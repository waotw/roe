require "test_helper"
require "tmpdir"

# The review asks once per pattern: lists, episodes, and each folder with
# its guessed kind; the site's navigation and footer are offered for the
# layout.
class FilesImporterReviewTest < ActiveSupport::TestCase
  def doc(path, kind:, body: "Text.", episode: false)
    FilesImporter::Document.new(source_path: path, title: File.basename(path, ".*"), body: body, kind: kind,
                                episode_like: episode, old_paths: [ "/#{path}" ], link_paths: [], custom: {})
  end

  def site
    posts = (1..6).map { |n| doc("articles/p#{n}.html", kind: :post, body: "Filed under [a](/about.html) and [b](/contact.html).") }
    archive = doc("archive.html", kind: :page, body: (1..6).map { |n| "## [Post #{n}](/articles/p#{n}.html)" }.join("\n\n"))
    posts + [ archive, doc("about.html", kind: :page), doc("contact.html", kind: :page),
              doc("articles/ep.html", kind: :post, episode: true), doc("articles/ep2.html", kind: :post, episode: true),
              doc("notes/n.md", kind: :ambiguous) ]
  end

  test "files are grouped: lists, episodes, then each top folder by kind, unsure first" do
    groups = FilesImporter::Review.new(site).groups

    assert_equal [ "lists", "episodes", "folder:notes:unsure", "folder::page", "folder:articles:post" ], groups.map(&:key)
    assert_equal [ "archive.html" ], groups.first.docs.map(&:source_path), "links in a sentence don't make a list"
    assert_equal %w[skip skip post page post], groups.map(&:default)
  end

  test "a group's choice applies to its files, and a file's own choice wins" do
    review = FilesImporter::Review.new(site)

    overrides = review.overrides({ "folder:articles:post" => "page", "lists" => "page" }, { "articles/p2.html" => "skip", "articles/p3.html" => "group" })

    assert_equal "page", overrides["articles/p1.html"]
    assert_equal "skip", overrides["articles/p2.html"]
    assert_equal "page", overrides["articles/p3.html"]
    assert_equal "skip", overrides["articles/ep.html"], "an episode stays skipped by default"
    assert_equal "page", overrides["archive.html"]
  end

  test "a footer repeated across pages is found and converted; a one-off isn't" do
    Dir.mktmpdir do |root|
      footer = %(<footer><div class="footer"><p>Copyright © <a href="/about.html">Ben</a>. Made in LA.</p></div></footer>)
      File.write(File.join(root, "a.html"), "<html><body><p>A</p>#{footer}</body></html>")
      File.write(File.join(root, "b.html"), "<html><body><p>B</p>#{footer}</body></html>")

      found = FilesImporter::FooterExtractor.extract(root)
      assert_equal "Copyright © [Ben](/about.html). Made in LA.", found.markdown
      assert_equal %w[a.html b.html], found.sources.sort

      File.delete(File.join(root, "b.html"))
      assert_nil FilesImporter::FooterExtractor.extract(root)
    end
  end

  test "the nav says where it sat: a sidebar box, or the header" do
    Dir.mktmpdir do |root|
      File.write(File.join(root, "index.html"), %(<html><body><div id="sidebar"><nav><a href="/about.html">About</a></nav></div></body></html>))
      assert_equal "sidebar", FilesImporter::NavExtractor.extract(root).place

      File.write(File.join(root, "index.html"), %(<html><body><header><nav><a href="/about.html">About</a></nav></header></body></html>))
      assert_equal "header", FilesImporter::NavExtractor.extract(root).place
    end
  end

  test "nav and footer links point to the imported pages' new addresses" do
    item = ImportAddresses::Item.new(key: :about, old_paths: [ "/about.html" ], base_path: "/about.html", new_url: "/about")
    addresses = ImportAddresses.new([ item ])

    assert_equal "/about", addresses.new_address("/about.html")
    assert_equal "/", addresses.new_address("/index.html")
    assert_equal "/", addresses.new_address("index.html")
    assert_equal "/", addresses.new_address("./")
    assert_equal "https://itunes.apple.com/x", addresses.new_address("https://itunes.apple.com/x")
    assert_equal "Made by [Ben](/about).", addresses.rewrite_markdown("Made by [Ben](/about.html).")
  end

  test "a list page using full URLs on the old site is still recognised as a list" do
    posts = (1..6).map do |n|
      FilesImporter::Document.new(
        source_path: "articles/p#{n}.html", title: "Post #{n}", body: "Text.", kind: :post,
        episode_like: false, old_paths: [ "https://oldsite.com/articles/p#{n}.html", "/articles/p#{n}.html" ],
        link_paths: [], custom: {}
      )
    end
    archive = doc("archive.html", kind: :page, body: (1..6).map { |n| "## [Post #{n}](https://oldsite.com/articles/p#{n}.html)" }.join("\n\n"))

    groups = FilesImporter::Review.new(posts + [ archive ]).groups

    assert_equal "lists", groups.first.key
    assert_equal [ "archive.html" ], groups.first.docs.map(&:source_path)
  end

  test "footer and nav extractors skip __MACOSX and other ignored directories" do
    Dir.mktmpdir do |root|
      FileUtils.mkdir_p(File.join(root, "__MACOSX"))
      File.write(File.join(root, "a.html"), "<html><body><footer><p>Real</p></footer></body></html>")
      File.write(File.join(root, "__MACOSX/._a.html"), "<html><body><footer><p>Real</p></footer></body></html>")

      assert_nil FilesImporter::FooterExtractor.extract(root)
    end
  end
end
