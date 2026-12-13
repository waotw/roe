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
    orig_deploy = SiteSync.method(:deploy_configured?)
    orig_recorded = SiteSync::Ledger.method(:recorded)
    orig_sync = SyncConfig.current.peer_url

    SyncConfig.current.update!(peer_url: nil)
    SiteSync.define_singleton_method(:deploy_configured?) { false }
    SiteSync::Ledger.define_singleton_method(:recorded) { nil }
    Rails.stubs(:env).returns(ActiveSupport::StringInquirer.new("development"))

    assert_nil SiteSync::Exchange.peer_url
    assert_not SiteSync::Exchange.can_call_peer?
  ensure
    SyncConfig.current.update!(peer_url: orig_sync) if defined?(orig_sync)
    SiteSync.define_singleton_method(:deploy_configured?, orig_deploy) if orig_deploy
    SiteSync::Ledger.define_singleton_method(:recorded, orig_recorded) if orig_recorded
    Rails.unstub(:env)
  end

  test "post-link to draft post is hidden from visitors and rendered dimmed (is-draft) for signed-in admins" do
    draft = Post.create!(
      file_path: "posts/secret-draft.md",
      metadata: {
        "title" => "Secret Draft",
        "url_name" => "secret-draft",
        "status" => "draft",
        "date" => "2026-06-05"
      },
      content: "Not published yet."
    )
    host = Page.new(
      metadata: { "title" => "Host", "url_name" => "host", "status" => "published" },
      content: "```card\ntype: post-link\npost: secret-draft\n```"
    )

    Current.session = nil
    visitor_html = host.to_html
    assert_not_includes visitor_html, "Secret Draft"
    assert_not_includes visitor_html, "post-link-small"

    user = User.first || User.create!(email_address: "admin@example.com", password: "password123")
    session = user.sessions.create!
    Current.session = session
    admin_html = host.to_html
    assert_includes admin_html, "Secret Draft"
    assert_includes admin_html, "is-draft"
  ensure
    Current.session = nil
    session&.destroy
    draft&.destroy
  end

  test "FileVersions.version_css_urls versions /media/, /system/, and /theme/ URLs and ignores data/external/relative" do
    theme_dir = File.join(RoeSitePaths::SITE_PATH, "theme")
    FileUtils.mkdir_p(theme_dir)
    css_file = File.join(theme_dir, "sample-bg.css")
    File.write(css_file, "body {}")

    css = <<~CSS
      .a { background: url(/theme/sample-bg.css); }
      .b { background: url('/theme/sample-bg.css#frag'); }
      .c { background: url("/theme/sample-bg.css?v=already"); }
      .d { background: url(data:image/svg+xml;utf8,<svg/>); }
      .e { background: url(https://example.com/bg.png); }
      .f { background: url(relative/bg.png); }
    CSS

    version = FileVersions.version_for_url("/theme/sample-bg.css")
    assert version.present?

    out = FileVersions.version_css_urls(css)
    assert_includes out, "url(/theme/sample-bg.css?v=#{version})"
    assert_includes out, "url('/theme/sample-bg.css?v=#{version}#frag')"
    assert_includes out, 'url("/theme/sample-bg.css?v=already")'
    assert_includes out, "url(data:image/svg+xml;utf8,<svg/>)"
    assert_includes out, "url(https://example.com/bg.png)"
    assert_includes out, "url(relative/bg.png)"
  ensure
    FileUtils.rm_f(css_file) if defined?(css_file) && css_file
  end

  test "FallbackMailer refuses without author_email while ApplicationMailer keeps fallback" do
    orig_get = SiteConfig.method(:get)
    SiteConfig.define_singleton_method(:get) { |key| key == "author_email" ? "" : orig_get.call(key) }

    assert_raises(FallbackMailer::MissingSenderError) do
      FallbackMailer.generic(to: "reader@example.com", subject: "Hi", html_content: "<p>Hi</p>").message
    end

    # PasswordsMailer inherits ApplicationMailer so admin password reset never locks anyone out
    from_proc = ApplicationMailer.default[:from]
    assert_match(/\Anoreply@/, from_proc.call)
  ensure
    SiteConfig.define_singleton_method(:get, orig_get) if defined?(orig_get) && orig_get
  end

  test "EmailRenderer enabled? and set_enabled toggle frontmatter cleanly and MemberMailer respects it" do
    emails_dir = File.join(RoeSitePaths::SITE_PATH, "emails")
    FileUtils.mkdir_p(emails_dir)
    path = File.join(emails_dir, "welcome.md")
    orig = File.exist?(path) ? File.read(path) : nil
    File.write(path, "# Welcome @member_name\n\nGlad you're here.")

    assert EmailRenderer.enabled?("welcome")
    EmailRenderer.set_enabled("welcome", false)
    assert_not EmailRenderer.enabled?("welcome")
    assert_includes File.read(path), "enabled: false"

    # Frontmatter is stripped from rendered HTML
    html = EmailRenderer.render("welcome", member_name: "Ben")
    assert_includes html, "Welcome Ben"
    assert_not_includes html, "enabled: false"

    # MemberMailer skips disabled templates cleanly
    member = Member.new(email: "ben@example.com", name: "Ben")
    orig_email_enabled = SiteFeature.method(:email_feature_enabled?)
    SiteFeature.define_singleton_method(:email_feature_enabled?) { true }
    result = MemberMailer.welcome(member)
    assert_equal true, result[:skipped]
    assert_equal "template disabled", result[:reason]

    # Re-enabling strips the frontmatter cleanly when no other keys remain
    EmailRenderer.set_enabled("welcome", true)
    assert EmailRenderer.enabled?("welcome")
    assert_not_includes File.read(path), "---"
  ensure
    SiteFeature.define_singleton_method(:email_feature_enabled?, orig_email_enabled) if defined?(orig_email_enabled) && orig_email_enabled
    if defined?(orig) && orig
      File.write(path, orig)
    elsif defined?(path) && path
      FileUtils.rm_f(path)
    end
  end
end
