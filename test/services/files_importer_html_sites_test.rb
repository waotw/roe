require "test_helper"

# Hand-made and older generated HTML sites: the repeated frame, dates from a
# feed or the page, tags from "Posted in:", error pages, link posts, kinds of
# post from the markup, and nav links to skipped pages.
class FilesImporterHtmlSitesTest < ActiveSupport::TestCase
  SIDEBAR = "<div id='side'><h2>Follow me</h2><ul><li><a href='http://x.com'>RSS</a></li></ul></div>".freeze
  NOTICE  = "<div class='notice'><p>This version of the site is no longer.</p></div>".freeze

  def page(title, body, head: "")
    "<html><head><title>My Site » #{title}</title>#{head}<meta name='description' content='A site about things.'></head>" \
      "<body><div id='wrap'>#{NOTICE}<div id='content'>#{body}</div>#{SIDEBAR}</div></body></html>"
  end

  def site(files)
    root = Dir.mktmpdir
    files.each do |path, content|
      FileUtils.mkdir_p(File.dirname(File.join(root, path)))
      File.write(File.join(root, path), content)
    end
    root
  end

  def post(title, date: "12 Oct 2012", klass: "post", link: nil, extra: "")
    heading = link ? "<a href='#{link}'>#{title}</a>" : title
    "<div class='#{klass}'><h1 class='title'>#{heading}</h1><h3 class='date'>#{date}</h3><div class='content'><p>#{title} body text.</p>#{extra}</div></div>"
  end

  def sample_site
    site(
      "one.html" => page("One", post("One", extra: "<p>Posted in: <a href='category/design.html'>design</a>, <a href='category/web.html'>web</a></p>")),
      "two.html" => page("Two", post("Two", date: "November 11, 2010", klass: "link-post", link: "https://example.com/read")),
      "three.html" => page("Three", post("Three", date: "3 Feb 2013", klass: "link-post", link: "https://example.com/other")),
      "ep.html" => page("Ep", post("Ep", date: "4 Mar 2013", klass: "post audio", extra: "<audio src='http://s3.example.com/ep.mp3'></audio>")),
      "archive.html" => page("Archive", "<h1><a href='one.html'>One</a></h1><h3 class='date'>12 Oct 2012</h3><h1><a href='two.html'>Two</a></h1><h3 class='date'>11 Nov 2010</h3>"),
      "missing.html" => page("Page not found", "<p>I couldn't find that.</p>"),
      "moved.html" => "<html><head><meta http-equiv='refresh' content='0; url=one.html'></head><body><p>Moved</p></body></html>",
      "feed.xml" => <<~XML
        <?xml version="1.0"?><feed xmlns="http://www.w3.org/2005/Atom">
          <entry><link rel="alternate" href="http://mysite.com/one.html"/><published>2012-10-13T05:00:00Z</published></entry>
        </feed>
      XML
    )
  end

  test "the repeated frame, the site's description, the date line and Posted in: come out of each post" do
    root = sample_site
    runner = FilesImporter::Runner.new(root: root)
    docs = runner.documents.index_by(&:source_path)
    one = docs["one.html"]

    assert_not_includes one.body, "no longer"
    assert_not_includes one.body, "Follow me"
    assert_not_includes one.body, "12 Oct 2012", "the date line is out of the body"
    assert_not_includes one.body, "Posted in"
    assert_equal %w[design web], one.tags
    assert_nil one.excerpt, "a description on every page is the site's"
    assert runner.frame.examples.any? { |text| text.include?("no longer") }
  ensure
    FileUtils.rm_rf(root)
  end

  test "dates: the feed's first, then the page's" do
    root = sample_site
    docs = FilesImporter::Runner.new(root: root).documents.index_by(&:source_path)

    assert_equal "2012-10-13T05:00:00Z", docs["one.html"].date
    assert_equal :feed, docs["one.html"].date_from
    assert_equal "2010-11-11", docs["two.html"].date
    assert_equal :page, docs["two.html"].date_from
    assert docs["archive.html"].list_page, "a page opening with a link to another post is a list"
    assert_nil docs["archive.html"].date, "a list's dates are its entries'"
  ensure
    FileUtils.rm_rf(root)
  end

  test "error pages and redirects the old site saved are grouped and skipped" do
    root = sample_site
    review = FilesImporter::Review.new(FilesImporter::Runner.new(root: root).documents)
    stubs = review.groups.find { |g| g.key == "stubs" }

    assert_equal %w[missing.html moved.html], stubs.docs.map(&:source_path).sort
    assert_equal "skip", stubs.default
  ensure
    FileUtils.rm_rf(root)
  end

  test "keeping the frame is a choice" do
    root = sample_site
    docs = FilesImporter::Runner.new(root: root, strip_frame: false).documents.index_by(&:source_path)

    assert_includes docs["one.html"].body, "no longer"
  ensure
    FileUtils.rm_rf(root)
  end

  test "kinds of post from the markup, link posts, and audio posts with their file" do
    root = sample_site
    docs = FilesImporter::Runner.new(root: root).documents
    review = FilesImporter::Review.new(docs)
    kinds = review.markup_kinds.index_by(&:name)

    assert_equal "tag:link", kinds["link-post"].default
    assert_equal "link", kinds["link-post"].tag
    assert_nil kinds["post"], "a class every post has says nothing"
    assert_equal({ "link" => "https://example.com/read" }, docs.find { |d| d.source_path == "two.html" }.custom)

    Dir.mktmpdir do |posts|
      overrides = { "ep.html" => "post", "one.html" => "post", "two.html" => "post", "three.html" => "post" }
      choices = review.markup_choices({}).merge("audio" => "type:audio")
      FilesImporter::Runner.new(root: root, posts_dir: posts, pages_dir: Dir.mktmpdir, media_root: Dir.mktmpdir,
                                overrides: overrides, markup_choices: choices).import

      two = File.read(File.join(posts, "two.md"))
      assert_match(/tags: \["link"\]/, two)
      ep = File.read(File.join(posts, "ep.md"))
      assert_match(/post_type: "audio"/, ep)
      assert_match(%r{audio: "http://s3.example.com/ep.mp3"}, ep)
      assert_not_includes ep.split("---", 3).last, "ep.mp3", "the audio isn't also in the body"
    end
  ensure
    FileUtils.rm_rf(root)
  end

  test "nav links to skipped pages go to Roe's archive or feed, or are left out" do
    root = sample_site
    review = FilesImporter::Review.new(FilesImporter::Runner.new(root: root).documents)
    overrides = review.overrides({}, {})

    assert_equal :list, review.nav_link("/archive.html", overrides).first
    assert_equal [ :feed, "/feed.xml" ], review.nav_link("/feed.xml", overrides)
    assert_equal [ :dropped, nil ], review.nav_link("/missing.html", overrides)
    assert_equal :imported, review.nav_link("one.html", overrides).first
    assert_equal [ :home, "/" ], review.nav_link("/", overrides)
    assert_equal :outside, review.nav_link("https://twitter.com/x", overrides).first
  ensure
    FileUtils.rm_rf(root)
  end

  test "a date in a sentence later on is left in the text" do
    doc = FilesImporter::Parser.new.parse_html(
      "<main><h1>Title</h1><p>#{'Words here to make a real paragraph of text. ' * 3}</p><p>#{'More words in the second paragraph go here. ' * 3}</p>" \
      "<p>#{'And a third paragraph with plenty of words. ' * 3}</p><p>12 Oct 2012</p></main>", "x.html"
    )

    assert_nil doc.date
    assert_includes doc.body, "12 Oct 2012"
  end

  test "a title linking to its own page is a permalink, not a link post" do
    doc = FilesImporter::Parser.new.parse_html(
      "<html><head><link rel='canonical' href='https://mysite.com/posts/hello/'></head>" \
      "<body><main><h1><a href='https://mysite.com/posts/hello/'>Hello</a></h1><p>Body.</p></main></body></html>",
      "posts/hello/index.html"
    )

    assert_empty doc.custom
  end

  test "an image-only page isn't a stub, and audio in stripped chrome isn't an episode" do
    photo = FilesImporter::Parser.new.parse_html(
      "<main><h1>Comic 42</h1><img src='comic.png' alt='Comic'></main>", "comic.html"
    )
    assert_not photo.stub

    sidebar_audio = FilesImporter::Parser.new.parse_html(
      "<body><header><audio src='jingle.mp3'></audio></header><main><h1>About</h1><p>Just text.</p></main></body>",
      "about.html"
    )
    assert_not sidebar_audio.episode_like
  end

  test "Posted in inside a wrapper div removes only the tag line, not sibling text" do
    doc = FilesImporter::Parser.new.parse_html(
      "<main><h1>Post</h1><div class='meta'><p>Posted in: <a href='/t/design'>design</a></p><p>By <a href='/alice'>Alice</a></p></div></main>",
      "post.html"
    )

    assert_equal %w[design], doc.tags
    assert_includes doc.body, "Alice"
  end

  test "active_markup_count ignores skipped and page groups, and recounts when switched to post" do
    root = site(
      "ep1.html" => page("Ep 1", post("Ep 1", date: "10 Oct 2012", klass: "post audio", extra: "<audio src='http://s3.example.com/1.mp3'></audio>")),
      "ep2.html" => page("Ep 2", post("Ep 2", date: "11 Oct 2012", klass: "post audio", extra: "<audio src='http://s3.example.com/2.mp3'></audio>")),
      "link1.html" => page("Link 1", post("Link 1", date: "12 Oct 2012", klass: "link-post", link: "https://example.com/1")),
      "link2.html" => page("Link 2", post("Link 2", date: "13 Oct 2012", klass: "link-post", link: "https://example.com/2"))
    )
    review = FilesImporter::Review.new(FilesImporter::Runner.new(root: root).documents)
    defaults = review.overrides({}, {})

    assert_equal 0, review.active_markup_count("audio", defaults), "episodes are skipped by default"
    assert_equal 2, review.active_markup_count("link-post", defaults)

    as_posts = review.overrides({ "episodes" => "post" }, {})
    assert_equal 2, review.active_markup_count("audio", as_posts)

    as_pages = review.overrides({ "episodes" => "page" }, {})
    assert_equal 0, review.active_markup_count("audio", as_pages)
  ensure
    FileUtils.rm_rf(root)
  end
end
