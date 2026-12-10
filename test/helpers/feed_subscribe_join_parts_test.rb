require "test_helper"

class FeedSubscribeJoinPartsTest < ActionView::TestCase
  include ContentLayoutHelper

  attr_accessor :authenticated_flag, :member_stub

  def authenticated?
    !!@authenticated_flag
  end

  def current_member
    @member_stub
  end

  def podcast_enabled?
    true
  end

  setup do
    @authenticated_flag = true
    @member_stub = nil

    test_case = self
    view.define_singleton_method(:authenticated?) { test_case.authenticated? }
    view.define_singleton_method(:current_member) { test_case.current_member }
    view.define_singleton_method(:podcast_enabled?) { true }

    @orig_all_podcasts = PodcastConfig.method(:all_podcasts)
    podcasts_hash = {
      "the-briefcase" => {
        "title" => "The Briefcase",
        "apple_podcasts" => "https://podcasts.apple.com/us/podcast/the-briefcase/id123",
        "overcast" => "https://overcast.fm/itunes123"
      },
      "paid-show" => {
        "title" => "Paid Show",
        "audience" => "paid",
        "apple_podcasts" => "https://podcasts.apple.com/us/podcast/paid-show/id456"
      }
    }
    PodcastConfig.define_singleton_method(:all_podcasts) { podcasts_hash }

    @free_ep = Post.create!(
      file_path: "posts/briefcase-ep-1.md",
      metadata: {
        "title" => "Ep 1",
        "url_name" => "briefcase-ep-1",
        "post_type" => "podcast",
        "podcast" => "the-briefcase",
        "status" => "published",
        "date" => "2026-06-01"
      },
      content: "Show notes"
    )
    @paid_ep = Post.create!(
      file_path: "posts/paid-ep-1.md",
      metadata: {
        "title" => "Paid Ep 1",
        "url_name" => "paid-ep-1",
        "post_type" => "podcast",
        "podcast" => "paid-show",
        "audience" => "paid",
        "status" => "published",
        "date" => "2026-06-02"
      },
      content: "Paid notes"
    )
  end

  teardown do
    @free_ep&.destroy
    @paid_ep&.destroy
    PodcastConfig.define_singleton_method(:all_podcasts, @orig_all_podcasts) if @orig_all_podcasts
  end

  test "free podcast never shows Private RSS Feed (Paid) even for admins" do
    page = Page.new(metadata: { "title" => "Podcast", "url_name" => "podcast", "podcast" => "the-briefcase" })
    layout = ContentLayout.parse("podcast-page", "[subscribe]\n[feed links]\n\n[body]")

    html = render_content_layout(page, layout: layout, body_html: "<p>Hi</p>".html_safe)
    assert_includes html, "/podcast/the-briefcase.xml"
    assert_includes html, "Apple Podcasts"
    assert_not_includes html, "private.xml"
    assert_not_includes html, "Private RSS Feed (Paid)"
  end

  test "paid podcast shows Private RSS Feed (Paid) to admins" do
    page = Page.new(metadata: { "title" => "Paid Podcast", "url_name" => "paid-podcast", "podcast" => "paid-show" })
    layout = ContentLayout.parse("podcast-page", "[feed links]\n\n[body]")

    html = render_content_layout(page, layout: layout, body_html: "<p>Hi</p>".html_safe)
    assert_includes html, "/podcast/paid-show/private.xml"
    assert_includes html, "Private RSS Feed (Paid)"
  end

  test "[subscribe] renders only external app links and never duplicates RSS" do
    page = Page.new(metadata: { "title" => "Podcast", "url_name" => "podcast", "podcast" => "the-briefcase" })
    layout = ContentLayout.parse("podcast-page", "[subscribe]\n\n[body]")

    html = render_content_layout(page, layout: layout, body_html: "<p>Hi</p>".html_safe)
    assert_includes html, "Apple Podcasts"
    assert_includes html, "Overcast"
    assert_not_includes html, ".xml"
    assert_not_includes html, "RSS"
  end

  test "[feed links: <key>] targets an explicit podcast, site, or custom path" do
    page = Page.new(metadata: { "title" => "Home", "url_name" => "home" })
    layout = ContentLayout.parse("custom", "[feed links: the-briefcase]\n[feed links: site]\n[feed links: /custom-feed.xml]\n\n[body]")

    html = render_content_layout(page, layout: layout, body_html: "<p>Hi</p>".html_safe)
    assert_includes html, "/podcast/the-briefcase.xml"
    assert_includes html, "/feed.xml"
    assert_includes html, "/custom-feed.xml"
  end

  test "[join] renders signup button with optional custom label when members are enabled" do
    page = Page.new(metadata: { "title" => "About", "url_name" => "about" })
    layout = ContentLayout.parse("about", "[join]\n[join: Become a member]\n\n[body]")

    orig_enabled = SiteFeature.method(:members_enabled?)
    orig_url = MemberPages.method(:url_for!)
    SiteFeature.define_singleton_method(:members_enabled?) { true }
    MemberPages.define_singleton_method(:url_for!) { |_key| "/sign-up" }

    html = render_content_layout(page, layout: layout, body_html: "<p>Hi</p>".html_safe)
    assert_includes html, %(<div class="content-join">)
    assert_includes html, %(<a href="/sign-up" class="btn-primary">Join</a>)
    assert_includes html, %(<a href="/sign-up" class="btn-primary">Become a member</a>)
  ensure
    SiteFeature.define_singleton_method(:members_enabled?, orig_enabled) if orig_enabled
    MemberPages.define_singleton_method(:url_for!, orig_url) if orig_url
  end
end
