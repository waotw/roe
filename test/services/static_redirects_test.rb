require "test_helper"

# redirects.yml in a static build: a redirect file at each old address, since
# no Roe answers the rule on a site pushed by SFTP or downloaded as a zip.
class StaticRedirectsTest < ActiveSupport::TestCase
  setup do
    @out = Pathname.new(Dir.mktmpdir("static-redirects"))
  end

  teardown do
    FileUtils.rm_rf(@out)
  end

  def rules(hash)
    SiteRedirectsMiddleware.stubs(:rules).returns(hash.map { |from, to| SiteRedirectsMiddleware.send(:build_rule, from, to) })
  end

  def write
    StaticRedirects.write(@out, "https://example.com")
  end

  def page(file)
    path = @out.join(file)
    FileUtils.mkdir_p(path.dirname)
    File.write(path, "<html><head><title>Real</title></head></html>")
  end

  test "an old address gets <address>/index.html pointing at the new one" do
    rules("/old-post" => "/posts/new-post")
    result = write

    assert_equal [ "old-post/index.html" ], result.written
    html = @out.join("old-post/index.html").read
    assert_includes html, %(<link rel="canonical" href="https://example.com/posts/new-post">)
    assert_includes html, %(<meta http-equiv="refresh" content="0; url=../posts/new-post.html">)
  end

  test "nested and trailing-slash addresses, .html addresses and other sites" do
    rules("/2019/05/my-post/" => "/posts/my-post", "/contact.html" => "/contact", "/shop" => "https://shop.example.com/")
    write

    assert_includes @out.join("2019/05/my-post/index.html").read, "url=../../../posts/my-post.html"
    assert_includes @out.join("contact.html").read, "url=./contact.html"
    assert_includes @out.join("shop/index.html").read, "url=https://shop.example.com/"
  end

  test "what a static host can't answer is listed, not written" do
    rules("/p/*" => "/posts", "/?p=12" => "/posts/a", "/feed.xml" => "/feed", "/store/old-mug" => "/products/mug", "/admin/x" => "/", "/" => "/home")
    result = write

    assert_empty result.written
    assert_equal [ "/p/*", "/?p=12", "/feed.xml", "/store/old-mug", "/admin/x", "/" ], result.skipped.map(&:first)
  end

  test "a prefix rule gives a file for every item in the build it covers" do
    create(:post, metadata: { "title" => "One", "status" => "published", "url_name" => "sr-one" })
    create(:post, metadata: { "title" => "Two", "status" => "published", "url_name" => "sr-two" })
    create(:post, metadata: { "title" => "Draft", "status" => "draft", "url_name" => "sr-draft" })
    create(:post, metadata: { "title" => "Unbuilt", "status" => "published", "url_name" => "sr-unbuilt" })
    page("posts/sr-one.html")
    page("posts/sr-two.html")
    page("posts/sr-draft.html")

    rules("/p/*" => "/posts")
    result = write

    assert_equal [ "p/sr-one/index.html", "p/sr-two/index.html" ], result.written
    assert_includes @out.join("p/sr-one/index.html").read, "url=../../posts/sr-one.html"
  end

  test "a prefix rule to another site, to the home page, or over nothing is listed" do
    rules("/git/*" => "https://code.example.com", "/blog/*" => "/", "/old/*" => "/nothing-here")
    result = write

    assert_empty result.written
    assert_equal [ "/git/*", "/blog/*", "/old/*" ], result.skipped.map(&:first)
  end

  test "an earlier prefix rule decides where a known address goes, as on Roe" do
    rules("/blog/*" => "/posts", "/blog/hello" => "/elsewhere")
    write

    assert_includes @out.join("blog/hello/index.html").read, "url=../../posts/hello.html"
  end

  test "a page in the build at the old address wins" do
    page("about.html")
    rules("/about" => "/team")
    result = write

    assert_empty result.written
    assert_equal "/about", result.skipped.first.first
  end

  test "a rule that's gone takes its file with it; other files are left alone" do
    rules("/old-a" => "/a", "/old-b" => "/b")
    write
    page("old-c/index.html")

    rules("/old-a" => "/a")
    result = write

    assert_equal [ "old-b/index.html" ], result.removed
    assert_not @out.join("old-b").exist?
    assert @out.join("old-a/index.html").exist?
    assert @out.join("old-c/index.html").exist?
  end

  test "addresses and targets are escaped" do
    rules("/old" => "/posts/a\"><script>")
    html = (write && @out.join("old/index.html").read)

    assert_not_includes html, "<script>\""
    assert_includes html, "&quot;&gt;&lt;script&gt;"
  end
end
