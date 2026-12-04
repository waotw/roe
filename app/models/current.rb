class Current < ActiveSupport::CurrentAttributes
  attribute :session, :user, :member  # user = admin, member = public

  # Set true during StaticGenerator runs so auth helpers (current_member,
  # authenticated?) return the anonymous-visitor state regardless of
  # whose session triggered the build. Otherwise admin-only markup
  # (member icon, paywall bypass) gets baked into the static HTML.
  attribute :static_generation

  # Per-request cache of files under site/media/. Lazily populated by
  # Post.media_file_set so admin views that ask needs_attention? on many
  # posts only pay for one directory glob, not one File.exist? per ref.
  attribute :media_file_set

  # Per-request answer to "which page is the home page" (Page.home), as
  # [id] so a site with none is remembered too. Cleared when a page is saved.
  attribute :home_page_lookup

  # Per-request cache of SiteConfig.current(type) records so loops over many
  # posts/pages don't hit Solid Cache (SQLite) on every row.
  attribute :site_configs

  # Per-request memoization of PublicRenderCache.version so public pages check
  # the version token at most once per request.
  attribute :public_cache_version

  # Admin helpers
  def admin?
    user.present?
  end

  # Member helpers
  def can_access_premium?
    member&.paid? && member&.active?
  end
end
