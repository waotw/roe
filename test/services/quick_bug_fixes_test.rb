require "test_helper"

class QuickBugFixesTest < ActiveSupport::TestCase
  test "StaticGenerator rewrites /p/:id and /p/:id#anchor to static post html path" do
    post = Post.create!(
      file_path: "posts/anchor-target.md",
      metadata: {
        "title" => "Anchor Target",
        "url_name" => "anchor-target",
        "status" => "published",
        "date" => "2026-06-01"
      },
      content: "## My Heading\n\nBody."
    )

    gen = StaticGenerator.new
    html = %(<p><a href="/p/#{post.id}#my-heading">Jump</a> and <a href="/p/#{post.id}">Plain</a></p>)
    doc = Nokogiri::HTML(html)
    gen.send(:rewrite_urls, doc, "posts/other.html")

    hrefs = doc.css("a").map { |a| a["href"] }
    assert_equal [ "../posts/anchor-target.html#my-heading", "../posts/anchor-target.html" ], hrefs
  ensure
    post&.destroy
  end

  test "Medium and ContentWatcher share single extension list including heic and heif" do
    assert_equal "images", Medium.media_type_for_extension("heic")
    assert_equal "images", Medium.media_type_for_extension(".HEIF")
    assert_equal "audio",  Medium.media_type_for_extension("mp3")
    assert_equal "video",  Medium.media_type_for_extension("mp4")
    assert_equal "fonts",  Medium.media_type_for_extension("woff2")
    assert_nil Medium.media_type_for_extension("pdf")

    assert_includes ContentWatcher::MEDIA_EXTENSIONS, "heic"
    assert_includes ContentWatcher::MEDIA_EXTENSIONS, "heif"
  end

  test "SiteSync::Exchange.peer_url returns nil on fresh install with no deploy_target or prior ledger" do
    orig_env = Rails.env
    orig_deploy = SiteSync.method(:deploy_target)
    orig_recorded = SiteSync::Ledger.method(:recorded)
    orig_sync = SyncConfig.current.peer_url

    SyncConfig.current.update!(peer_url: nil)
    SiteSync.define_singleton_method(:deploy_target) { nil }
    SiteSync::Ledger.define_singleton_method(:recorded) { nil }
    Rails.stubs(:env).returns(ActiveSupport::StringInquirer.new("development"))

    assert_nil SiteSync::Exchange.peer_url
    assert_not SiteSync::Exchange.can_call_peer?
  ensure
    SyncConfig.current.update!(peer_url: orig_sync) if defined?(orig_sync)
    SiteSync.define_singleton_method(:deploy_target, orig_deploy) if orig_deploy
    SiteSync::Ledger.define_singleton_method(:recorded, orig_recorded) if orig_recorded
    Rails.unstub(:env)
  end
end
