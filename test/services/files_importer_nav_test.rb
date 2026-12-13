require "test_helper"
require "tmpdir"

class FilesImporterNavTest < ActiveSupport::TestCase
  test "extractor picks the shared site nav, deduped, index preferred" do
    Dir.mktmpdir do |root|
      # A simple sidebar-style nav and a deeply-nested one; the shared one wins.
      shared = %(<nav><ul>
        <li><a href="/feed.xml">RSS Feed</a></li>
        <li><a href="/archive.html">Archive</a></li>
        <li><a href="/about.html">About</a></li>
      </ul></nav>)
      File.write(File.join(root, "index.html"), "<html><body>#{shared}<main>home</main></body></html>")
      File.write(File.join(root, "about.html"), "<html><body>#{shared}<main>about</main></body></html>")
      # a one-off nav on a stray page shouldn't win
      File.write(File.join(root, "weird.html"), %(<html><body><nav><a href="/x">X</a></nav></body></html>))

      nav = FilesImporter::NavExtractor.extract(root)
      assert_equal 3, nav.links.size
      assert_equal({ text: "RSS Feed", href: "/feed.xml" }, nav.links.first)
      assert_includes nav.sources, "index.html"
    end
  end

  test "extractor collects links from a deeply nested nav, ignoring noise" do
    Dir.mktmpdir do |root|
      html = %(<html><body><nav class="x" id="nav">
        <div><div><div class="dot"></div><a href="/">About</a></div>
        <div><div class="dot"></div><a href="/writing">Writing</a></div></div>
      </nav></body></html>)
      File.write(File.join(root, "index.html"), html)
      nav = FilesImporter::NavExtractor.extract(root)
      assert_equal [ { text: "About", href: "/" }, { text: "Writing", href: "/writing" } ], nav.links
    end
  end

  test "extractor returns nil when there's no nav" do
    Dir.mktmpdir do |root|
      File.write(File.join(root, "index.html"), "<html><body><main>no nav here</main></body></html>")
      assert_nil FilesImporter::NavExtractor.extract(root)
    end
  end

  test "writer formats header (inline, separators) and sidebar (bullet list)" do
    links = [ { text: "Home", href: "/" }, { text: "About", href: "/about.html" } ]

    header = FilesImporter::NavWriter.header_markdown(links)
    assert_includes header, "[Home](/) **|**"
    assert_includes header, "[About](/about.html)"
    assert_not header.include?("[About](/about.html) **|**"), "last link has no trailing separator"

    sidebar = FilesImporter::NavWriter.sidebar_markdown(links)
    assert_includes sidebar, "position: left"
    assert_includes sidebar, "- [Home](/)"
    assert_includes sidebar, "- [About](/about.html)"
  end

  test "default_or_empty? recognizes missing, blank, and shipped defaults, but not customized layouts" do
    Dir.mktmpdir do |dir|
      LayoutFiles.stubs(:dir).returns(dir)

      assert LayoutFiles.default_or_empty?("header"), "missing counts as default/empty"

      File.write(File.join(dir, "header.md"), SiteTemplates::Loader.render(folder: "minimum", template: "layout/header.md"))
      assert LayoutFiles.default_or_empty?("header"), "shipped header counts as default"

      File.write(File.join(dir, "footer.md"), "---\n\nBuilt with [Roe](https://go-roe.com) • © 2025 • [Docs](/documentation/roe)\n")
      assert LayoutFiles.default_or_empty?("footer"), "shipped footer with any year counts as default"

      File.write(File.join(dir, "header.md"), "[My Custom Nav](/about)\n")
      assert_not LayoutFiles.default_or_empty?("header"), "customized header is not default"
    end
  end

  test "imported mode writes *.imported.md without touching active layouts" do
    Dir.mktmpdir do |dir|
      LayoutFiles.stubs(:dir).returns(dir)
      File.write(File.join(dir, "header.md"), "My Active Header\n")
      File.write(File.join(dir, "footer.md"), "My Active Footer\n")

      links = [ { text: "Home", href: "/" }, { text: "About", href: "/about" } ]
      FilesImporter::NavWriter.write(links, target: "header", mode: :imported)
      FilesImporter::NavWriter.write_footer("Imported footer text", mode: :imported)

      assert_equal "My Active Header\n", File.read(File.join(dir, "header.md"))
      assert_equal "My Active Footer\n", File.read(File.join(dir, "footer.md"))
      assert_includes File.read(File.join(dir, "header.imported.md")), "[About](/about)"
      assert_equal "Imported footer text\n", File.read(File.join(dir, "footer.imported.md"))
      assert_equal %w[footer.imported.md header.imported.md], LayoutFiles.extra_files
    end
  end

  test "detects right sidebar from CSS float and DOM order, and writes position: right" do
    Dir.mktmpdir do |dir|
      File.write(File.join(dir, "style.css"), "aside.sidebar { float: right; width: 200px; }\n")
      File.write(File.join(dir, "index.html"), <<~HTML)
        <html><body>
          <aside class="sidebar"><nav><a href="/">Home</a><a href="/about">About</a></nav></aside>
          <main><p>Content</p></main>
        </body></html>
      HTML

      nav = FilesImporter::NavExtractor.extract(dir)
      assert_equal "sidebar", nav.place
      assert_equal "right", nav.side
    end

    Dir.mktmpdir do |dir|
      File.write(File.join(dir, "index.html"), <<~HTML)
        <html><body>
          <main><p>Content</p></main>
          <aside><nav><a href="/">Home</a><a href="/about">About</a></nav></aside>
        </body></html>
      HTML

      nav = FilesImporter::NavExtractor.extract(dir)
      assert_equal "sidebar", nav.place
      assert_equal "right", nav.side
    end

    md = FilesImporter::NavWriter.sidebar_markdown([ { text: "Home", href: "/" } ], side: "right")
    assert_includes md, "position: right"
  end

  test "sidebar side from CSS: compound selectors, grid areas and flex, ignoring phone rules and descendants" do
    side = lambda do |css, body|
      Dir.mktmpdir do |dir|
        File.write(File.join(dir, "style.css"), css)
        File.write(File.join(dir, "index.html"), "<html><body>#{body}</body></html>")
        FilesImporter::NavExtractor.extract(dir).side
      end
    end
    nav = %(<nav><a href="/">Home</a><a href="/about">About</a></nav>)
    left_dom = %(<div class="wrap"><div class="sidebar">#{nav}</div><main>Text</main></div>)

    assert_equal "right", side.call("div.sidebar { float: right }", left_dom), "a tag before the class still names the box"
    assert_equal "left", side.call("@media (max-width: 600px) { .sidebar { float: right } }", left_dom),
      "a phone rule doesn't decide the side"
    assert_equal "left", side.call(".sidebar nav { float: right }", left_dom), "a rule for something inside the box doesn't count"
    assert_equal "right", side.call(%(.wrap { display: grid; grid-template-areas: "main side"; } .sidebar { grid-area: side; }), left_dom)
    assert_equal "right", side.call(".wrap { display: flex; flex-direction: row-reverse; }", left_dom)
    assert_equal "right", side.call(".wrap { display: flex } .sidebar { order: 2 }", left_dom)
  end
end
