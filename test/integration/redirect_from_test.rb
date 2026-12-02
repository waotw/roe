require "test_helper"

# redirect_from: an item lists its own old addresses, and visitors to them
# are sent to it.
class RedirectFromTest < ActionDispatch::IntegrationTest
  setup do
    @files = []
    RedirectFrom.reset!
    SiteConfig.stubs(:get).returns(nil)
    SiteConfig.stubs(:get).with("url").returns("https://example.com")
  end

  teardown do
    @files.each { |file| FileUtils.rm_f(file) }
    [ Post, Page ].each { |model| model.where(file_path: @files.map { |f| RoeSitePaths.normalize(f) }).destroy_all }
    RedirectFrom.reset!
  end

  def write(rel, yaml)
    path = File.join(RoeSitePaths::SITE_PATH, rel)
    FileUtils.mkdir_p(File.dirname(path))
    File.write(path, "---\n#{yaml}---\nBody.\n")
    @files << path
    ContentSync.sync_file(path)
  end

  def essay(redirect_from, status: "published")
    write("posts/rf-essay.md", "title: Essay\nurl_name: rf-essay\nstatus: #{status}\nredirect_from: #{redirect_from}\n")
  end

  test "an old address, with or without its slash, leads to the item, keeping the query" do
    essay(%(["/2019/05/my-essay/", "/old-essay"]))

    get "/2019/05/my-essay"
    assert_redirected_to "/posts/rf-essay"
    assert_equal 301, response.status

    get "/old-essay/?utm=x"
    assert_redirected_to "/posts/rf-essay?utm=x"
  end

  test "an old address with a query (/?p=12) works ahead of the home page" do
    essay(%("/?p=12"))

    get "/?p=12"
    assert_redirected_to "/posts/rf-essay"

    get "/?p=13"
    assert_not_equal 301, response.status
  end

  test "a live item at the address wins, and a draft doesn't redirect" do
    write("pages/rf-live.md", "title: Live\nurl_name: rf-live\nstatus: published\n")
    essay(%(["/rf-live", "/rf-gone"]), status: "draft")
    get "/rf-gone"
    assert_response :not_found

    essay(%(["/rf-live", "/rf-gone"]))
    get "/rf-live"
    assert_response :success
  end

  test "full addresses on this site are trimmed; other sites and the home page are ignored" do
    assert_equal [ "/old", "/a?b=1" ], RedirectFrom.normalize_list([ "https://www.example.com/old/", "/a?b=1#top", "https://elsewhere.com/x", "/", "" ])
    assert_equal [ "/one", "/two" ], RedirectFrom.normalize_list("/one, /two/")
  end

  test "two items claiming one address: the first gets it, and the Links page says so" do
    essay(%("/shared"))
    write("pages/rf-other.md", "title: Other\nurl_name: rf-other\nstatus: published\nredirect_from: /shared\n")

    get "/shared"
    assert_redirected_to "/posts/rf-essay"

    problems = LinkCheck.new.call["problems"].select { |p| p["field"] == "redirect_from" }
    assert_equal [ "Other" ], problems.map { |p| p["title"] }
    assert_match(/already in redirect_from on the post “Essay”/, problems.first["message"])
  end

  test "the editor shows the list comma-separated, not as [\"…\"]" do
    essay(%(["/old-a/", "/old-b"]))
    sign_in_as(User.take)

    get edit_admin_post_path(Post.find_by(file_path: RoeSitePaths.normalize(@files.last)))

    assert_select "input#metadata-field-redirect_from[value=?]", "/old-a/, /old-b"
  end

  test "the editor shows a date written without a time, so saving doesn't empty it" do
    write("posts/rf-dated.md", "title: Dated\nurl_name: rf-dated\nstatus: published\ndate: 2019-05-04\n")
    write("posts/rf-timed.md", "title: Timed\nurl_name: rf-timed\nstatus: published\ndate: \"2019-05-04T10:30Z\"\n")
    sign_in_as(User.take)

    get edit_admin_post_path(Post.find_by(file_path: RoeSitePaths.normalize(@files[-2])))
    assert_select "input#metadata-field-date[value=?]", "2019-05-04T00:00"
    get edit_admin_post_path(Post.find_by(file_path: RoeSitePaths.normalize(@files[-1])))
    assert_select "input#metadata-field-date[value=?]", "2019-05-04T10:30"
  end

  test "a link in the text to an old address is an old address to update" do
    essay(%(["/old-essay", "/2019/05/my-essay"]))
    assert_equal [ :moved, "/posts/rf-essay" ], LinkTargets.address_status("/old-essay")
    assert_equal [ :moved, "/posts/rf-essay" ], LinkTargets.address_status("/2019/05/my-essay")
  end

  test "a prefix rule in redirects.yml shadowing redirect_from is flagged on the Links page" do
    essay(%("/p/my-essay"))
    RedirectManager.stubs(:rules).returns({ "/p/*" => { "to" => "/posts" } })

    problems = LinkCheck.new.call["problems"].select { |p| p["field"] == "redirect_from" }
    assert_equal [ "Essay" ], problems.map { |p| p["title"] }
    assert_match(/already handled by redirects\.yml/, problems.first["message"])
  end

  test "POST to an old address gets 404 rather than a redirect, and self-redirects are ignored" do
    essay(%(["/old-essay", "/posts/rf-essay"]))

    post "/old-essay"
    assert_response :not_found

    assert_nil RedirectFrom.target_for("/posts/rf-essay")
  end

  test "the 404 list leaves out an address an item has taken" do
    NotFoundHit.create!(path: "/old-essay", hits: 3, first_seen_at: 1.day.ago, last_seen_at: 1.hour.ago)
    essay(%("/old-essay"))

    assert_not_includes NotFoundHit.waiting.map(&:path), "/old-essay"
  end

  test "static builds write a redirect page for each old address of built items, queries left out" do
    essay(%(["/old-essay", "/?p=12"]))
    write("pages/rf-unbuilt.md", "title: Unbuilt\nurl_name: rf-unbuilt\nstatus: published\nredirect_from: /old-unbuilt\n")
    SiteRedirectsMiddleware.stubs(:rules).returns([])
    out = Pathname.new(Dir.mktmpdir("rf-static"))
    FileUtils.mkdir_p(out.join("posts"))
    File.write(out.join("posts/rf-essay.html"), "<html></html>")

    result = StaticRedirects.write(out, "https://example.com")

    assert_equal [ "old-essay/index.html" ], result.written
    assert_includes out.join("old-essay/index.html").read, "url=../posts/rf-essay.html"
    assert_equal [ "/?p=12", "/old-unbuilt" ], result.skipped.map(&:first)
    assert_equal "its page isn't in the build", result.skipped.last.last
  ensure
    FileUtils.rm_rf(out) if out
  end
end
