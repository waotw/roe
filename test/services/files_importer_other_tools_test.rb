require "test_helper"

# Reading sites made with other tools (Blot, Jekyll, Hugo): metadata keys in
# any case, yes/no switches, hidden and draft files, templates, folder tags.
class FilesImporterOtherToolsTest < ActiveSupport::TestCase
  def parse(content, path = "post.md")
    parser = FilesImporter::Parser.new
    path.end_with?(".html") ? parser.parse_html(content, path) : parser.parse_markdown(content, path)
  end

  def site(files)
    root = Dir.mktmpdir
    files.each do |path, content|
      FileUtils.mkdir_p(File.dirname(File.join(root, path)))
      File.write(File.join(root, path), content)
    end
    root
  end

  test "Blot's capitalised keys and comma tags" do
    doc = parse("Title: Cafe Roze\nTags: food, east nashville\nSummary: Our go-to.\nArea: East\n\nBody.")

    assert_equal "Cafe Roze", doc.title
    assert_equal [ "food", "east nashville" ], doc.tags
    assert_equal "Our go-to.", doc.excerpt
    assert_equal({ "area" => "East" }, doc.custom)
  end

  test "front matter between --- also reads in any case, and space tags stay Jekyll's" do
    doc = parse("---\nTitle: Hello\ntags: ruby rails\n---\nBody")

    assert_equal "Hello", doc.title
    assert_equal %w[ruby rails], doc.tags
  end

  test "Page: yes makes a page, Menu: yes joins the menu, Link: is the address" do
    doc = parse("Title: Info\nPage: yes\nMenu: yes\nLink: info\n\nBody")

    assert_equal "page", doc.type_hint
    assert doc.menu
    assert_equal "info", doc.slug
    assert_equal [ "/info" ], doc.old_paths
  end

  test "Link: / was the home page; Link: to a web address is a link post" do
    home = parse("Title: Home\nLink: /\n\nWelcome")
    link = parse("Title: A good read\nLink: https://example.com/read\n\nWhy.")

    assert home.old_home
    assert_nil home.slug
    assert_equal({ "link" => "https://example.com/read" }, link.custom)
    assert_nil link.slug
  end

  test "hidden and draft files on the old site" do
    assert_equal "hidden", parse("Title: x\n\nx", "Posts/_note.md").old_site_status
    assert_equal "draft", parse("Title: x\n\nx", "Drafts/idea.md").old_site_status
    assert_equal "draft", parse("Title: x\nDraft: yes\n\nx").old_site_status
    assert_equal "draft", parse("---\npublished: false\n---\nx").old_site_status
    assert_nil parse("Title: x\n\nx", "_posts/2024-01-01-x.md").old_site_status
  end

  test "templates are found by folder or by template tags" do
    assert parse("<p>x</p>", "Templates/blog/entry.html").template_like
    assert parse("{{#entry}}<h1>{{title}}</h1>{{/entry}} {% if x %}", "entry.html").template_like
    assert_not parse("<p>Hello</p>", "about.html").template_like
  end

  test "a body that opens with Note: stays body" do
    doc = parse("Note: this is a sentence.\n\nMore.")

    assert_match(/\ANote: this is a sentence/, doc.body)
    assert_empty doc.custom
  end

  test "a heading that's a link makes a title without the link" do
    assert_equal "Closer", parse("# [Closer](https://example.com)\n\nText").title
  end

  test "the review groups templates and offers folder tags for posts" do
    root = site(
      "Templates/entry.html" => "{{title}} {{body}} {{date}}",
      "recommendation/cafe.md" => "Title: Cafe\n\nx",
      "recommendation/park.md" => "Title: Park\n\nx",
      "Pages/video/video.md" => "Title: Video\nPage: yes\n\nx"
    )
    review = FilesImporter::Review.new(FilesImporter::Runner.new(root: root).documents)
    templates = review.groups.find { |g| g.key == "templates" }
    rec = review.groups.find { |g| g.key.start_with?("folder:recommendation") }

    assert_equal "skip", templates.default
    assert_equal [ "recommendation" ], rec.folder_tags
    assert_equal [], review.groups.find { |g| g.key.start_with?("folder:Pages") }.folder_tags
    assert_equal %w[recommendation/cafe.md recommendation/park.md], review.folder_tag_paths({}).sort
    assert_empty review.folder_tag_paths(rec.key => "0")
  ensure
    FileUtils.rm_rf(root)
  end

  test "nested metadata comes in as it was" do
    root = site("home.md" => "---\ntitle: Home\nslides:\n- Caption: One\n  Image: one.jpg\n- Caption: Two\n---\nWelcome")
    Dir.mktmpdir do |pages|
      FilesImporter::Runner.new(root: root, pages_dir: pages, posts_dir: Dir.mktmpdir, media_root: Dir.mktmpdir,
                                overrides: { "home.md" => :page }).import
      slides = YAML.safe_load(File.read(File.join(pages, "home.md"))[/\A---\n(.*?)\n---/m, 1])["slides"]

      assert_equal [ { "Caption" => "One", "Image" => "one.jpg" }, { "Caption" => "Two" } ], slides
    end
  ensure
    FileUtils.rm_rf(root)
  end

  test "the import writes clean names, menu, old status, folder tags and a home-page note" do
    root = site(
      "recommendation/Cafe Roze.md" => "Title: Cafe Roze\nTags: food\n\nx",
      "recommendation/park.md" => "Title: Park\n\nx",
      "Posts/_note.md" => "Title: Note\nDate: 2020-06-06\n\nx",
      ".nova/settings.md" => "Title: Not content\n\nx",
      "home.md" => "Title: Home\nPage: yes\nLink: /\nMenu: yes\n\nWelcome"
    )
    Dir.mktmpdir do |posts|
      Dir.mktmpdir do |pages|
        runner = FilesImporter::Runner.new(root: root, posts_dir: posts, pages_dir: pages, media_root: Dir.mktmpdir,
                                           overrides: { "recommendation/Cafe Roze.md" => :post, "recommendation/park.md" => :post },
                                           folder_tags: [ "recommendation/Cafe Roze.md" ])
        result = runner.import

        cafe = File.read(File.join(posts, "cafe-roze.md"))
        assert_match(/tags: \["food", "recommendation"\]/, cafe)
        assert_match(/old_site_status: "hidden"/, File.read(Dir[File.join(posts, "*note*.md")].first))
        home = File.read(File.join(pages, "home.md"))
        assert_match(/collection: "nav"/, home)
        assert_equal 1, result.notes.size
        assert_empty Dir[File.join(posts, "*settings*")] + Dir[File.join(pages, "*settings*")]
      end
    end
  ensure
    FileUtils.rm_rf(root)
  end
end
