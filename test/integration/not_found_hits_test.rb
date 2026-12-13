require "test_helper"

# The 404 list: addresses visitors asked for that didn't exist, each one a
# redirect away.
class NotFoundHitsTest < ActionDispatch::IntegrationTest
  BROWSER = { "User-Agent" => "Mozilla/5.0 (Macintosh) Safari/605.1", "Accept" => "text/html" }.freeze

  setup do
    NotFoundHit.delete_all
    @saved_file = File.exist?(RedirectManager::CONFIG_PATH) ? File.read(RedirectManager::CONFIG_PATH) : nil
  end

  teardown do
    NotFoundHit.delete_all
    @saved_file ? File.write(RedirectManager::CONFIG_PATH, @saved_file) : FileUtils.rm_f(RedirectManager::CONFIG_PATH)
    SiteRedirectsMiddleware.reload!
  end

  test "a visitor's 404 is recorded, counted and kept with where they came from" do
    2.times { get "/old-services/", headers: BROWSER.merge("Referer" => "https://www.google.com/search?q=x") }

    hit = NotFoundHit.find_by!(path: "/old-services")
    assert_equal 2, hit.hits
    assert_equal "https://www.google.com/search", hit.referrer
  end

  test "probes, scanners, files and the admin are never recorded" do
    get "/wp-login.php", headers: BROWSER
    get "/.env", headers: BROWSER
    get "/old-page", headers: { "User-Agent" => "curl/8.4", "Accept" => "text/html" }
    get "/old-page", headers: { "Accept" => "text/html" }
    get "/wp-content/uploads/2020/old.jpg", headers: BROWSER

    assert_equal 0, NotFoundHit.count
  end

  test "the list stays at its limit, dropping the least-visited" do
    stub_const_limit(3) do
      %w[/a /b /c].each { |p| 3.times { NotFoundHit.record!(p, user_agent: "Mozilla") } }
      NotFoundHit.record!("/d", user_agent: "Mozilla")

      assert_equal 3, NotFoundHit.count
      assert_not NotFoundHit.exists?(path: "/d")
    end
  end

  test "ADD REDIRECT writes the rule, the address redirects, and it leaves the list" do
    get "/old-contact", headers: BROWSER
    sign_in_as(User.take)

    get admin_not_found_hits_path
    assert_select "[data-test=not-found-path]", "/old-contact"

    post admin_redirect_not_found_hit_path, params: { path: "/old-contact", to: "/about" }
    assert_redirected_to admin_not_found_hits_path
    assert_equal "/about", RedirectManager.rules.dig("/old-contact", "to")

    get "/old-contact"
    assert_redirected_to "/about"

    get admin_not_found_hits_path
    assert_select "[data-test=not-found-path]", count: 0
    assert_select "[data-test=not-found-empty]", /Redirects have been created for all previous 404s/
  end

  test "the dashboard counts addresses visited in the last 30 days, and the row opens the list" do
    NotFoundHit.record!("/recent", user_agent: "Mozilla")
    NotFoundHit.record!("/stale", user_agent: "Mozilla")
    NotFoundHit.where(path: "/stale").update_all(last_seen_at: 40.days.ago)
    sign_in_as(User.take)

    get admin_root_path

    assert_select "[data-test=dashboard-not-found] a[href=?]", admin_not_found_hits_path, text: "404s (last 30 days)"
    assert_select "[data-test=dashboard-not-found] td", text: "1"
  end

  test "an empty list that never had a 404 says so" do
    sign_in_as(User.take)
    get admin_not_found_hits_path

    assert_select "[data-test=not-found-empty]", /No visitor has hit your 404/
  end

  test "IGNORE leaves it a 404 and takes it off the list" do
    get "/never-mind", headers: BROWSER
    sign_in_as(User.take)

    post admin_ignore_not_found_hit_path, params: { path: "/never-mind" }
    get admin_not_found_hits_path

    assert_select "[data-test=not-found-path]", count: 0
    assert_select "[data-test=not-found-ignored]"
  end

  test "automated noise is hidden by default, toggleable, excluded from dashboard, and cleared with the list" do
    %w[/.well-known /.s3cfg /_profiler /telescope/requests /%2Eenv /Gemfile /nginx-status /cgi-bin].each do |p|
      NotFoundHit.record!(p, user_agent: "Mozilla")
    end
    NotFoundHit.record!("/old-services", user_agent: "Mozilla")
    NotFoundHit.record!("/contact", user_agent: "Mozilla")
    sign_in_as(User.take)

    get admin_root_path
    assert_select "[data-test=dashboard-not-found] td", text: "2"

    get admin_not_found_hits_path
    assert_select "[data-test=not-found-path]", count: 2
    assert_select "[data-test=not-found-noise-toggle]"
    assert_select "label", /Noise, spam, bots \(8\)/

    get admin_not_found_hits_path(noise: "1")
    assert_select "[data-test=not-found-path]", count: 10
    assert_select "[data-test=not-found-noise-badge]", count: 8

    delete admin_clear_not_found_hits_path
    assert_equal 0, NotFoundHit.count
  end

  test "trim drops noise before real visitor 404s" do
    stub_const_limit(2) do
      NotFoundHit.record!("/real-page", user_agent: "Mozilla")
      5.times { NotFoundHit.record!("/.s3cfg", user_agent: "Mozilla") }
      NotFoundHit.record!("/another-real-page", user_agent: "Mozilla")

      assert_equal 2, NotFoundHit.count
      assert NotFoundHit.exists?(path: "/real-page")
      assert NotFoundHit.exists?(path: "/another-real-page")
      assert_not NotFoundHit.exists?(path: "/.s3cfg")
    end
  end

  private

  def stub_const_limit(value)
    original = NotFoundHit::LIMIT
    NotFoundHit.send(:remove_const, :LIMIT)
    NotFoundHit.const_set(:LIMIT, value)
    yield
  ensure
    NotFoundHit.send(:remove_const, :LIMIT)
    NotFoundHit.const_set(:LIMIT, original)
  end
end
