require "test_helper"
require "zip"
require "tmpdir"

class Admin::FileImportsControllerTest < ActionDispatch::IntegrationTest
  setup { sign_in_as(User.take) }

  def build_zip(path)
    Zip::File.open(path, create: true) do |z|
      z.get_output_stream("_posts/2024-01-05-hello.md") { |f| f.write "---\ntitle: Hello\n---\n# Hi\n\ntext\n" }
      z.get_output_stream("about.html") { |f| f.write "<html><head><title>About</title></head><body><main><p>Us</p></main></body></html>" }
      z.get_output_stream("notes/thing.md") { |f| f.write "no signals here" }
    end
  end

  test "index renders the upload form" do
    get admin_file_imports_path
    assert_response :success
    assert_select "input[type=file]"
    assert_select "form[data-controller=auto-submit] input#archive[data-action='change->auto-submit#submit']", true, "choosing a ZIP sends it"
  end

  test "upload shows the review with a choice for ambiguous files, then import creates drafts" do
    before_posts = Dir[File.join(RoeSitePaths::SITE_POSTS_PATH, "*.md")]
    before_pages = Dir[File.join(RoeSitePaths::SITE_PAGES_PATH, "*.md")]

    Dir.mktmpdir do |dir|
      zip = File.join(dir, "site.zip")
      build_zip(zip)

      post admin_file_imports_path,
           params: { file_import: { archive: Rack::Test::UploadedFile.new(zip, "application/zip") } }
      assert_response :success
      assert_select "input[name=token]"
      assert_select "[data-test=review-group][data-group='folder:notes:unsure'] input[name='groups[folder:notes:unsure]']", 3, "one choice for the unsure group"
      assert_select "select[name='kinds[notes/thing.md]']", true, "and a choice per file inside it"
      token = css_select("input[name=token]").first["value"]

      assert_select "[data-test=keep-old-addresses] input[type=checkbox][checked]"

      post run_admin_file_imports_path, params: { token: token, groups: { "folder:notes:unsure" => "page" }, kinds: { "notes/thing.md" => "group" }, keep_old_addresses: "1" }
      import = Import.where(source_type: "files").order(:id).last
      assert_redirected_to admin_file_import_path(import)
      assert_match(/Imported/, flash[:notice])
      follow_redirect!
      assert_select "[data-test=import-report]"
      # A _posts folder makes it a Jekyll site, so all three keep the address
      # Jekyll gave them (about.html, /2024/01/05/hello.html, /notes/thing.html).
      assert_select "[data-test=report-old-addresses]", /3/, "every file keeps its old address"

      assert File.exist?(File.join(RoeSitePaths::SITE_POSTS_PATH, "2024-01-05-hello.md")), "post filename preserved"
      assert File.exist?(File.join(RoeSitePaths::SITE_PAGES_PATH, "about.md")), "html imported as page"
      assert File.exist?(File.join(RoeSitePaths::SITE_PAGES_PATH, "thing.md")), "ambiguous forced to page"
    end
  ensure
    (Dir[File.join(RoeSitePaths::SITE_POSTS_PATH, "*.md")] - before_posts).each { |f| File.delete(f) }
    (Dir[File.join(RoeSitePaths::SITE_PAGES_PATH, "*.md")] - before_pages).each { |f| File.delete(f) }
  end

  test "a bad token is handled gracefully" do
    post run_admin_file_imports_path, params: { token: "nope" }
    assert_redirected_to admin_file_imports_path
    assert_match(/expired/, flash[:alert])
  end

  test "run records an import, index lists it, and delete removes its draft content" do
    before_posts = Dir[File.join(RoeSitePaths::SITE_POSTS_PATH, "*.md")]
    before_pages = Dir[File.join(RoeSitePaths::SITE_PAGES_PATH, "*.md")]

    Dir.mktmpdir do |dir|
      zip = File.join(dir, "site.zip")
      build_zip(zip)

      post admin_file_imports_path,
           params: { file_import: { archive: Rack::Test::UploadedFile.new(zip, "application/zip") } }
      token = css_select("input[name=token]").first["value"]

      assert_difference -> { Import.where(source_type: "files").count }, 1 do
        post run_admin_file_imports_path, params: { token: token, kinds: { "notes/thing.md" => "post" } }
      end

      import = Import.where(source_type: "files").order(:id).last
      assert_equal 2, import.stats["posts"].to_i, "hello + thing"
      assert_equal 1, import.stats["pages"].to_i, "about.html"
      assert_operator import.ref_draft_count, :>=, 3, "content tagged with import_ref"

      get admin_file_imports_path
      assert_response :success
      assert_select "a", text: "Import ##{import.id}"

      hello = File.join(RoeSitePaths::SITE_POSTS_PATH, "2024-01-05-hello.md")
      assert File.exist?(hello)

      assert_difference -> { Import.count }, -1 do
        delete admin_file_import_path(import)
      end
      assert_not File.exist?(hello), "draft file removed with the import"
      assert_equal 0, Post.where("json_extract(metadata, '$.import_ref') = ?", import.id).count
    end
  ensure
    (Dir[File.join(RoeSitePaths::SITE_POSTS_PATH, "*.md")] - before_posts).each { |f| File.delete(f) }
    (Dir[File.join(RoeSitePaths::SITE_PAGES_PATH, "*.md")] - before_pages).each { |f| File.delete(f) }
  end

  test "deleting an import removes its *.imported.md layout files without touching active layouts" do
    Dir.mktmpdir do |dir|
      LayoutFiles.stubs(:dir).returns(dir)
      File.write(File.join(dir, "header.md"), "[Active](/)\n")
      File.write(File.join(dir, "header.imported.md"), "[Imported](/)\n")
      File.write(File.join(dir, "footer.imported.md"), "Imported footer\n")

      import = Import.create!(
        source_type: "files", phase: 1, status: :completed,
        stats: { "imported_layouts" => %w[header.imported.md footer.imported.md header.md] }
      )

      delete admin_file_import_path(import)
      assert_redirected_to admin_file_imports_path
      assert_not File.exist?(File.join(dir, "header.imported.md"))
      assert_not File.exist?(File.join(dir, "footer.imported.md"))
      assert File.exist?(File.join(dir, "header.md")), "active layout is never deleted"
    end
  end

  test "theme colours: the review presets each variable to the detected colour, and the import uses the reviewer's choice" do
    before_posts = Dir[File.join(RoeSitePaths::SITE_POSTS_PATH, "*.md")]
    before_pages = Dir[File.join(RoeSitePaths::SITE_PAGES_PATH, "*.md")]
    theme_path = nil

    Dir.mktmpdir do |dir|
      zip = File.join(dir, "site.zip")
      Zip::File.open(zip, create: true) do |z|
        z.get_output_stream("about.html") { |f| f.write %(<html><head><title>About</title></head><body><main><p>Us</p></main></body></html>) }
        z.get_output_stream("css/site.css") do |f|
          f.write "body { color: #323131; background: #fff; } a { color: #323131; } .logo a { color: #a8e7ff; } " \
                  ".content a { box-shadow: inset 0 -8px 0 #a8e7ff; } .content blockquote { border-left: 2px solid #a8e7ff; }"
        end
      end

      post admin_file_imports_path, params: { file_import: { archive: Rack::Test::UploadedFile.new(zip, "application/zip") } }
      assert_select "[data-test=theme-palette]", /#a8e7ff/
      assert_select "[data-test=theme-palette] [role=tooltip] li", ".logo a"
      assert_select "select[name='theme_colors[--color-logo]'] option", text: /×/, count: 0
      assert_select "select[name='theme_colors[--color-logo]'] option[selected][value='#a8e7ff']"
      assert_select "select[name='theme_colors[--color-heading]'] option[selected][value='']", 1, "nothing detected: Roe's default"
      token = css_select("input[name=token]").first["value"]

      post run_admin_file_imports_path, params: {
        token: token, theme_action: "create", import_fonts: "0",
        theme_colors: { "--color-logo" => "#323131", "--color-heading" => "#a8e7ff", "--color-link-underline" => "" }
      }
      import = Import.where(source_type: "files").order(:id).last
      theme_path = File.join(RoeSitePaths::SITE_PATH, "theme", import.stats["imported_theme"])
      root = File.read(theme_path)[/:root\s*\{.*?\n\}/m]
      assert_includes root, "--color-logo: #323131;"
      assert_includes root, "--color-heading: #a8e7ff;"
      assert_includes root, "--color-blockquote-border: #a8e7ff;", "a variable left as detected keeps its colour"
      assert_not_includes File.read(theme_path), "var(--color-link-underline)", "Roe's default chosen: no underline rule"
    end
  ensure
    FileUtils.rm_f(theme_path) if theme_path
    (Dir[File.join(RoeSitePaths::SITE_POSTS_PATH, "*.md")] - before_posts.to_a).each { |f| File.delete(f) }
    (Dir[File.join(RoeSitePaths::SITE_PAGES_PATH, "*.md")] - before_pages.to_a).each { |f| File.delete(f) }
  end

  test "fonts: the review asks before replacing fonts.yml, the import copies and saves them, and delete takes them back" do
    before_posts = Dir[File.join(RoeSitePaths::SITE_POSTS_PATH, "*.md")]
    before_pages = Dir[File.join(RoeSitePaths::SITE_PAGES_PATH, "*.md")]
    fonts_dir = FilesImporter::FontWriter.fonts_dir
    imported_config = File.join(SiteConfig::SITE_PATH, "fonts.imported.yml")
    saved = [ SiteConfig::FONTS_FILE, SiteConfig::CUSTOM_CODE_FILE ].index_with { |p| File.exist?(p) ? File.read(p) : nil }
    mine = { "fonts" => { "body" => { "family" => "Mine", "regular" => "mine.woff2" } }, "themes" => [] }.to_yaml
    File.write(SiteConfig::FONTS_FILE, mine)

    Dir.mktmpdir do |dir|
      zip = File.join(dir, "site.zip")
      Zip::File.open(zip, create: true) do |z|
        z.get_output_stream("about.html") do |f|
          f.write %(<html><head><title>About</title><link rel="stylesheet" href="https://use.typekit.net/zzkit1.css"></head><body><main><p>Us</p></main></body></html>)
        end
        z.get_output_stream("css/site.css") { |f| f.write %(@font-face { font-family: "ZZ Face"; src: url("../fonts/zz-face.woff2"); }\nbody { font-family: "ZZ Face", serif; color: #222; background: #fff; }) }
        z.get_output_stream("fonts/zz-face.woff2") { |f| f.write "zz font bytes" }
      end

      post admin_file_imports_path, params: { file_import: { archive: Rack::Test::UploadedFile.new(zip, "application/zip") } }
      assert_select "[data-test=fonts-offer] [data-test=font-family]", /ZZ Face.*body font/m
      assert_select "[data-test=fonts-config-choice] input[name=fonts_config][value=imported][checked]"
      assert_select "[data-test=fonts-offer] input[name=font_links][checked]"
      token = css_select("input[name=token]").first["value"]

      post run_admin_file_imports_path, params: { token: token, import_fonts: "1", fonts_config: "imported", font_links: "1" }
      import = Import.where(source_type: "files").order(:id).last
      assert_match(/Copied 1 font file and saved their settings as fonts\.imported\.yml\. Added 1 hosted font to Custom Code\./, flash[:notice])
      assert File.exist?(File.join(fonts_dir, "zz-face.woff2"))
      assert_equal mine, File.read(SiteConfig::FONTS_FILE), "the fonts in use stay"
      assert_equal "ZZ Face", SiteFile.read_yaml(imported_config)["fonts"]["body"]["family"]
      assert_includes SiteConfig.custom_code("head_html"), "https://use.typekit.net/zzkit1.css"

      delete admin_file_import_path(import)
      assert_not File.exist?(File.join(fonts_dir, "zz-face.woff2"))
      assert_not File.exist?(imported_config)
      assert_match(/1 font file/, flash[:notice])
    end
  ensure
    saved&.each { |path, body| body ? File.write(path, body) : FileUtils.rm_f(path) }
    FileUtils.rm_f(File.join(fonts_dir, "zz-face.woff2")) if fonts_dir
    FileUtils.rm_f(imported_config) if imported_config
    (Dir[File.join(RoeSitePaths::SITE_POSTS_PATH, "*.md")] - before_posts.to_a).each { |f| File.delete(f) }
    (Dir[File.join(RoeSitePaths::SITE_PAGES_PATH, "*.md")] - before_pages.to_a).each { |f| File.delete(f) }
  end
end
