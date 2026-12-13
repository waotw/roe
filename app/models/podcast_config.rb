class PodcastConfig
  REQUIRED_FIELDS = %w[title description author email category language artwork link].freeze

  # Canonical iTunes-spec field set. Every podcast entry in
  # podcast.yml carries the full list so blank values become visible
  # "fill me in" prompts in the admin editor — missing keys are
  # invisible, present-but-blank ones aren't. PodcastConfigSeeder and
  # the "Enable Podcasts" modal both emit this exact set.
  #
  # Order matters: it's the order fields render in the YAML output
  # and in any all-canonical-fields admin form.
  CANONICAL_FIELDS = %w[
    title
    description
    author
    email
    owner_name
    category
    subcategory
    category_secondary
    subcategory_secondary
    language
    copyright
    explicit
    type
    artwork
    link
  ].freeze

  # Defaults applied when a canonical field has no value from any
  # source (form input, feed extraction, etc.). Anything not listed
  # defaults to "".
  FIELD_DEFAULTS = {
    "language" => "en",
    "type"     => "episodic",
    "explicit" => "false"
  }.freeze

  # Subscribe app/service links, in display order. Each key is a flat
  # podcast.yml field holding the show's URL on that platform (blank =
  # hidden); the value is the human label rendered on the button. Kept
  # separate from CANONICAL_FIELDS (the iTunes-spec set) — these never
  # go into the feed XML. Surfaced in the admin editor via the same
  # auto-backfill pattern as `audience`, so existing shows pick them up.
  SUBSCRIBE_APPS = {
    "apple_podcasts" => "Apple Podcasts",
    "spotify"        => "Spotify",
    "youtube"        => "YouTube",
    "overcast"       => "Overcast",
    "pocket_casts"   => "Pocket Casts",
    "amazon_music"   => "Amazon Music"
  }.freeze

  # All subscribe-related fields (the app URLs + the display toggle).
  SUBSCRIBE_FIELDS = (SUBSCRIBE_APPS.keys + %w[subscribe_display]).freeze

  # Where each app link is worth showing, or nil for "everywhere".
  #
  #   Overcast  — its web page can't subscribe a visitor to anything, so on a
  #               desktop the link is a dead end. iOS only.
  #   Apple     — no Android app; podcasts.apple.com there is a browser page
  #               offering nothing useful. Desktop and iOS.
  #
  # Spotify, YouTube, Pocket Casts and Amazon all open their native app on both
  # phones and work in a desktop browser, so they're unmarked.
  LINK_PLATFORMS = {
    "overcast"       => "ios",
    "apple_podcasts" => "desktop ios"
  }.freeze

  def self.link_platforms(field) = LINK_PLATFORMS[field.to_s]

  # Ordered [{ label:, url:, field: }] for every app/service field a podcast
  # has filled in (blank ones dropped). Feed links are added by the template.
  def self.subscribe_links(config)
    return [] unless config

    SUBSCRIBE_APPS.filter_map do |field, label|
      url = config[field].to_s.strip
      { label: label, url: url, field: field } if url.present?
    end
  end

  # How the subscribe section renders: "links" (show all inline, the
  # default) or "button + menu" (collapse behind a single Subscribe
  # button). Legacy configs may store the older "menu" value — treat it
  # as the button + menu mode.
  def self.subscribe_display(config)
    value = config&.dig("subscribe_display").to_s.strip
    return "button + menu" if value == "button + menu" || value == "menu"
    "links"
  end

  def self.default_entry
    CANONICAL_FIELDS.each_with_object({}) { |f, h| h[f] = FIELD_DEFAULTS.fetch(f, "") }
  end

  # Get a specific podcast config by key
  def self.get(podcast_key)
    config = all_podcasts[podcast_key.to_s]
    return nil unless config

    # If this is a series with a parent, merge parent config
    if config["parent"]
      parent_config = all_podcasts[config["parent"]]
      return nil unless parent_config

      # Parent fields + series overrides
      parent_config.merge(config).except("parent")
    else
      config
    end
  end

  # Get all podcast configs (raw)
  # No class-level memoization — rely on SiteConfig's own cache which
  # gets busted when the file changes via content sync
  def self.all_podcasts
    site_config = SiteConfig.current("features/podcast")
    site_config&.config || {}
  end

  # Clear cache
  # Whether this show serves a public feed.
  #
  # Not "is the show flagged paid" — a paid show with free openers has a public
  # feed carrying those, which is how someone samples it and then subscribes.
  # No public feed only when there's nothing public in it.
  #
  # Teasers count: a title and description with no audio is a legitimate thing
  # to advertise.
  #
  # Lives here because FeedsController#podcast and the two views that link to
  # the feed all need the same answer, and they had drifted — the controller
  # started serving a feed the views still hid.
  def self.public_feed?(key)
    return false if key.to_s.strip.blank?
    return true if SiteConfig.feature("members", "everyone.show_paid_content")

    published_episodes(key).any? { |episode| episode.audience != "paid" }
  end

  # Whether this show has any paid content — either the show itself is marked
  # paid, or at least one published episode is paid. Gates Private RSS Feed
  # links so free shows with no paid episodes never advertise a paid feed.
  def self.has_paid_content?(key)
    return false if key.to_s.strip.blank?
    return true if get(key)&.dig("audience").to_s.strip == "paid"

    published_episodes(key).any? { |episode| HasAudience::RESTRICTED_AUDIENCES.include?(episode.audience) }
  end

  def self.published_episodes(key)
    Post
      .published
      .where("json_extract(metadata, '$.post_type') = ?", "podcast")
      .where("json_extract(metadata, '$.podcast') = ?", key.to_s)
  end

  # Shows whose audience is paid. Their episodes inherit it unless they say
  # otherwise, so this is what "which posts are paid by inheritance" resolves
  # against — in Ruby and in the SQL that filters collections.
  def self.paid_keys
    all_podcasts.filter_map { |key, show| key if show.is_a?(Hash) && show["audience"].to_s.strip == "paid" }
  rescue StandardError
    []
  end

  def self.reload!
    SiteConfig.reload!("features/podcast")
  end

  # Get list of podcast keys for dropdown
  def self.podcast_keys
    all_podcasts.keys.reject { |key| all_podcasts[key]["parent"].present? }
  end

  # Validate a podcast config
  def self.valid?(podcast_key)
    config = get(podcast_key)
    return false unless config

    REQUIRED_FIELDS.all? { |field| config[field].present? }
  end

  # Get feed URL for a podcast
  def self.feed_url(podcast_key)
    config = get(podcast_key)
    return nil unless config

    if podcast_key == podcast_keys.first
      "/podcast/feed.rss"
    else
      "/podcast/#{podcast_key}/feed.rss"
    end
  end
end
