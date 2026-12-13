require "test_helper"

class FilesImporterFontsTest < ActiveSupport::TestCase
  Theme = Struct.new(:tokens)

  setup do
    @fonts_dir = FilesImporter::FontWriter.fonts_dir
    @saved = [ SiteConfig::FONTS_FILE, SiteConfig::CUSTOM_CODE_FILE,
               File.join(SiteConfig::SITE_PATH, "fonts.imported.yml"),
               File.join(SiteConfig::SITE_PATH, "fonts.replaced.yml") ].index_with { |p| File.exist?(p) ? File.binread(p) : nil }
    @fonts_before = Dir.exist?(@fonts_dir) ? Dir.children(@fonts_dir) : []
  end

  teardown do
    @saved.each { |path, body| body ? File.binwrite(path, body) : FileUtils.rm_f(path) }
    (Dir.children(@fonts_dir) - @fonts_before).each { |f| File.delete(File.join(@fonts_dir, f)) } if Dir.exist?(@fonts_dir)
  end

  def site(dir, files)
    files.each do |rel, body|
      path = File.join(dir, rel)
      FileUtils.mkdir_p(File.dirname(path))
      File.binwrite(path, body)
    end
    dir
  end

  test "reads families from @font-face, names the rest from their files, and finds hosted fonts" do
    Dir.mktmpdir do |dir|
      site(dir,
        "css/style.css" => <<~CSS,
          @import url("https://fonts.googleapis.com/css2?family=Inter&display=swap");
          @font-face { font-family: "Brand Sans"; src: url("../fonts/brand.woff2") format("woff2"), url("../fonts/brand.woff") format("woff"); }
          @font-face { font-family: 'Brand Sans'; src: url("/fonts/brand-bold.woff2"); font-weight: 700; font-style: italic; }
          @font-face { font-family: "Gone"; src: url("/fonts/gone.woff2"); }
          @font-face { font-family: "Remote"; src: url("https://cdn.example.com/r.woff2"); }
        CSS
        "fonts/brand.woff2" => "a", "fonts/brand.woff" => "b", "fonts/brand-bold.woff2" => "c",
        "fonts/Mono-SemiBoldItalic.ttf" => "d", "fonts/Mono-Regular.otf" => "e",
        "index.html" => <<~HTML)
          <html><head>
            <link rel="stylesheet" href="//use.typekit.net/abc1def.css">
            <script src="http://use.typekit.net/old2kit.js"></script>
          </head><body></body></html>
        HTML

      fonts = FilesImporter::FontExtractor.extract(dir, theme: Theme.new({ "--font-body" => %("Brand Sans", sans-serif), "--font-mono" => "Mono, monospace" }))

      brand = fonts.families["Brand Sans"]
      assert_equal "body", brand[:role]
      assert_equal "brand.woff2", File.basename(brand[:variants]["regular"]), "woff2 beats woff"
      assert_equal "brand-bold.woff2", File.basename(brand[:variants]["bold_italic"])
      assert_equal({ "semibold_italic" => "Mono-SemiBoldItalic.ttf", "regular" => "Mono-Regular.otf" },
        fonts.families["Mono"][:variants].transform_values { |f| File.basename(f) })
      assert_equal "mono", fonts.families["Mono"][:role]
      assert_not fonts.families.key?("Remote")
      assert_equal [ "gone.woff2" ], fonts.missing
      assert_equal 5, fonts.files.size, "every font file in the upload is copied, other formats too"
      assert_equal [ "https://use.typekit.net/abc1def.css", "https://use.typekit.net/old2kit.css",
                     "https://fonts.googleapis.com/css2?family=Inter&display=swap" ], fonts.links
    end
  end

  test "with no fonts set up, the files go in and fonts.yml names them; the same file isn't copied twice" do
    File.write(SiteConfig::FONTS_FILE, { "fonts" => { "body" => { "family" => "", "regular" => "" } }, "themes" => [ "egg" ] }.to_yaml)
    FileUtils.mkdir_p(@fonts_dir)
    File.binwrite(File.join(@fonts_dir, "zz-already.woff2"), "same")
    File.binwrite(File.join(@fonts_dir, "zz-clash.woff2"), "mine")

    Dir.mktmpdir do |dir|
      site(dir, "zz-copy.woff2" => "same", "zz-clash.woff2" => "theirs", "zz-new-Bold.woff2" => "new")
      fonts = FilesImporter::FontExtractor.extract(dir)
      result = FilesImporter::FontWriter.write(fonts, config: "imported", links: false)

      assert_equal %w[zz-already.woff2], result.reused
      assert_equal %w[zz-clash-2.woff2 zz-new-Bold.woff2], result.copied.sort
      assert_equal "mine", File.binread(File.join(@fonts_dir, "zz-clash.woff2")), "a different file of the same name stays"
      assert_equal "fonts.yml", result.config_file

      saved = SiteFile.read_yaml(SiteConfig::FONTS_FILE)
      assert_equal [ "default" ], saved["themes"], "with no starter theme, the fonts are for the default theme only"
      assert_equal({ "family" => "zz copy", "regular" => "zz-already.woff2" }, saved["fonts"]["zz_copy"])
      assert_equal "zz-new-Bold.woff2", saved["fonts"]["zz_new"]["bold"]
    end
  end

  test "fonts.yml in use: kept unless the reviewer chooses to replace it" do
    mine = { "fonts" => { "body" => { "family" => "Mine", "regular" => "mine.woff2" } }, "themes" => [] }.to_yaml
    Dir.mktmpdir do |dir|
      site(dir, "zz-Theirs-Regular.woff2" => "t")
      fonts = FilesImporter::FontExtractor.extract(dir)

      File.write(SiteConfig::FONTS_FILE, mine)
      assert FilesImporter::FontWriter.config_in_use?
      result = FilesImporter::FontWriter.write(fonts, config: "imported", links: false)
      assert_equal "fonts.imported.yml", result.config_file
      assert_equal mine, File.read(SiteConfig::FONTS_FILE)
      assert_equal "zz Theirs", SiteFile.read_yaml(File.join(SiteConfig::SITE_PATH, "fonts.imported.yml"))["fonts"]["body"]["family"],
        "a site's only font is its body font"

      result = FilesImporter::FontWriter.write(fonts, config: "replace", links: false, theme: "site-imported")
      assert_equal "fonts.replaced.yml", result.backup_file
      assert_equal [ "site-imported" ], SiteFile.read_yaml(SiteConfig::FONTS_FILE)["themes"], "only the theme the import made"
      assert_equal mine, File.read(File.join(SiteConfig::SITE_PATH, "fonts.replaced.yml"))
      assert_equal "zz Theirs", SiteConfig.fonts("fonts.body.family")
    end
  end

  test "hosted fonts go into Custom Code once, and join its theme list when it has one" do
    File.write(SiteConfig::CUSTOM_CODE_FILE, { "themes" => [ "default" ], "head_html" => "<meta name=\"x\">\n", "footer_html" => "" }.to_yaml)
    Dir.mktmpdir do |dir|
      site(dir, "index.html" => %(<link rel="stylesheet" href="https://fonts.googleapis.com/css2?family=Inter&amp;display=swap">))
      fonts = FilesImporter::FontExtractor.extract(dir)

      result = FilesImporter::FontWriter.write(fonts, links: true, theme: "site-imported")
      assert_equal 1, result.links_added.size
      code = SiteFile.read_yaml(SiteConfig::CUSTOM_CODE_FILE)
      assert_equal %w[default site-imported], code["themes"]
      assert code["head_html"].start_with?("<meta name=\"x\">\n")
      assert_includes code["head_html"], %(<link rel="preconnect" href="https://fonts.gstatic.com" crossorigin>)
      assert_includes code["head_html"], %(href="https://fonts.googleapis.com/css2?family=Inter&amp;display=swap")

      again = FilesImporter::FontWriter.write(fonts, links: true, theme: "site-imported")
      assert_empty again.links_added
      assert_equal code, SiteFile.read_yaml(SiteConfig::CUSTOM_CODE_FILE)

      # Re-importing under a new theme slug still adds that theme to Custom Code's
      # list even though the stylesheet link is already present.
      second = FilesImporter::FontWriter.write(fonts, links: true, theme: "site-imported-2")
      assert_empty second.links_added
      updated = SiteFile.read_yaml(SiteConfig::CUSTOM_CODE_FILE)
      assert_equal %w[default site-imported site-imported-2], updated["themes"]
      assert_equal code["head_html"], updated["head_html"]
    end
  end

  test "Custom Code with no themes listed loads nowhere, so the fonts' theme is added" do
    File.write(SiteConfig::CUSTOM_CODE_FILE, { "themes" => [], "head_html" => "", "footer_html" => "" }.to_yaml)
    Dir.mktmpdir do |dir|
      site(dir, "index.html" => %(<link rel="stylesheet" href="https://use.typekit.net/zz1kit.css">))
      FilesImporter::FontWriter.write(FilesImporter::FontExtractor.extract(dir), links: true)

      assert_equal [ "default" ], SiteFile.read_yaml(SiteConfig::CUSTOM_CODE_FILE)["themes"]
    end
  end
end
