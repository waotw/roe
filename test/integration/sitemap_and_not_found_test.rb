require "test_helper"

# Two things a site moving to Roe needs on day one: a sitemap on the site Roe
# serves (not only static builds), and a 404 page in the site's own theme.
class SitemapAndNotFoundTest < ActionDispatch::IntegrationTest
  setup do
    @files = []
    SiteConfig.stubs(:site_url).returns("https://example.com")
  end

  teardown do
    @files.each { |file| FileUtils.rm_f(file) }
    Post.where(file_path: @files.map { |f| RoeSitePaths.normalize(f) }).destroy_all
    Page.where(file_path: @files.map { |f| RoeSitePaths.normalize(f) }).destroy_all
    Product.where(file_path: @files.map { |f| f.delete_prefix("#{RoeSitePaths::SITE_PATH}/") }).destroy_all
  end

  def write(rel, yaml, body = "Body.")
    path = File.join(RoeSitePaths::SITE_PATH, rel)
    FileUtils.mkdir_p(File.dirname(path))
    File.write(path, "---\n#{yaml}---\n#{body}\n")
    @files << path
    ContentSync.sync_file(path)
    path
  end

  def locs
    Nokogiri::XML(response.body).remove_namespaces!.css("url loc").map(&:text)
  end

  # ── Sitemap ───────────────────────────────────────────────────────────────

  test "the sitemap lists published posts and pages, and leaves out drafts, unlisted and paid-only items" do
    write("posts/sm-live.md", "title: Live\nurl_name: sm-live\nstatus: published\n")
    write("posts/sm-draft.md", "title: Draft\nurl_name: sm-draft\nstatus: draft\n")
    write("posts/sm-unlisted.md", "title: Unlisted\nurl_name: sm-unlisted\nstatus: unlisted\n")
    write("posts/sm-only-paid.md", "title: Paid\nurl_name: sm-only-paid\nstatus: published\naudience: only_paid\n")
    write("pages/sm-about.md", "title: About\nurl_name: sm-about\nstatus: published\n")
    write("pages/sm-signin.md", "title: In\nurl_name: sm-signin\nstatus: published\npage_type: signin\n")

    get "/sitemap.xml"

    assert_response :success
    assert_equal "application/xml", response.media_type
    assert_includes locs, "https://example.com/posts/sm-live"
    assert_includes locs, "https://example.com/sm-about"
    %w[/posts/sm-draft /posts/sm-unlisted /posts/sm-only-paid /sm-signin].each do |path|
      assert_not_includes locs, "https://example.com#{path}"
    end
    assert_equal locs.uniq, locs
  end

  test "products are listed when the store is on" do
    SiteFeature.stubs(:store_enabled?).returns(true)
    write("products/sm-mug.md", "title: Mug\nurl_name: sm-mug\ncategory: kitchen\nprice: 10\nstatus: published\n")

    get "/sitemap.xml"

    assert_includes locs, "https://example.com/products/sm-mug"
    assert_includes locs, "https://example.com/products/category/kitchen"
  end

  test "the static build writes the same list" do
    write("posts/sm-live.md", "title: Live\nurl_name: sm-live\nstatus: published\n")
    get "/sitemap.xml"
    served = locs

    dir = Rails.root.join("tmp", "sitemap-static-test")
    FileUtils.rm_rf(dir)
    generator = StaticGenerator.new(output_dir: dir)
    generator.stubs(:site_url_base).returns("https://example.com")
    generator.send(:generate_sitemap)

    static = Nokogiri::XML(File.read(dir.join("sitemap.xml"))).remove_namespaces!.css("url loc").map(&:text)
    assert_equal served.sort, static.sort
  ensure
    FileUtils.rm_rf(dir) if dir
  end

  # ── 404 ───────────────────────────────────────────────────────────────────

  test "an address nothing answers gets the themed 404 page, with a 404 status" do
    get "/wp-content/old-section/gone"

    assert_response :not_found
    assert_select ".error-page h1"
    assert_select "title", /\APage not found/
    assert_select "link[rel=stylesheet]", minimum: 1
  end

  test "a missing post gets the same page" do
    get "/posts/no-such-post-anywhere"

    assert_response :not_found
    assert_select ".error-page"
  end

  test "a page marked page_type: not_found replaces Roe's message, still as a 404, and stays out of the sitemap" do
    write("pages/sm-404.md", "title: Lost?\nurl_name: sm-lost\nstatus: published\npage_type: not_found\n", "Try the [home page](/).")

    get "/nothing-here-at-all"
    assert_response :not_found
    assert_select ".error-page.page-type-not-found", text: /Try the home page/

    get "/sitemap.xml"
    assert_not_includes locs, "https://example.com/sm-lost"
  end

  test "only page_type: not_found makes a page the 404 page, not its file or url_name" do
    SystemPages.stubs(:installed).returns(nil)
    write("pages/sm-plain.md", "title: Missing\nurl_name: \"404\"\nstatus: published\n", "Not the 404 page.")

    get "/sm-no-such-page"
    assert_response :not_found
    assert_no_match "Not the 404 page.", response.body
    assert_nil SystemPages.find("not_found")
  end

  test "a page titled with a number (title: 404) still loads" do
    write("pages/sm-404.md", "title: 404\nstatus: published\npage_type: not_found\n", "Numbered.")

    get "/sm-no-such-page"
    assert_response :not_found
    assert_match "Numbered.", response.body
  end

  test "a draft 404 page isn't used" do
    write("pages/sm-404.md", "title: Lost?\nurl_name: sm-lost\nstatus: draft\npage_type: not_found\n", "Custom words.")

    get "/nothing-here-at-all"
    assert_response :not_found
    assert_no_match(/Custom words/, response.body)
  end

  test "files, feeds and the admin get a plain 404" do
    get "/wp-content/uploads/2020/01/old.jpg"
    assert_response :not_found
    assert_select ".error-page", count: 0

    get "/wp-login.php"
    assert_response :not_found
    assert_select ".error-page", count: 0
  end
end
