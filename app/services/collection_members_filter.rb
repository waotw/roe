class CollectionMembersFilter
  CONTENT_KIND_ALIASES = {
    "article"  => "article",
    "articles" => "article",
    "podcast"  => "podcast",
    "podcasts" => "podcast",
    "music"    => "music",
    "audio"    => "audio",
    "video"    => "video",
    "videos"   => "video",
    "link"     => "link",
    "links"    => "link",
    "page"     => "page",
    "pages"    => "page"
  }.freeze

  def self.filter(items, config = {})
    new(items, config).filter
  end

  def initialize(items, config = {})
    @items = items
    @config = config
  end

  def filter
    apply_paid_content_filter
    # Returns filtered items
    @items
  end

  private

  def apply_paid_content_filter
    return unless SiteConfig.feature_enabled?("members")

    # Return early if items is an array (empty collection or already filtered)
    return @items if @items.is_a?(Array)

    # Lifetime-only content is hidden from normal collections (even when
    # everyone.show_paid_content is on). Opt in per collection with:
    #   show_lifetime: true             — include lifetime items for lifetime members & admins
    #   show_lifetime: only             — show ONLY lifetime items
    #   show_lifetime: podcasts         — show ONLY lifetime items of the given kind(s)
    show_lifetime = @config[:show_lifetime].to_s.strip.downcase
    lifetime_kinds = parse_content_kinds(show_lifetime)
    if show_lifetime == "only" || lifetime_kinds.any?
      unless can_see_lifetime?
        @items = @items.none
        return
      end

      @items = only_lifetime(@items)
      @items = filter_by_content_kinds(@items, lifetime_kinds) if lifetime_kinds.any?
      return
    elsif show_lifetime == "true" && can_see_lifetime?
      # Viewer is an active lifetime member or admin and this collection opted in
    else
      @items = hide_lifetime(@items)
    end

    # Paid content filter:
    #   show_paid: true     — include paid items alongside free items
    #   show_paid: false    — hide paid items
    #   show_paid: only     — show ONLY paid items
    #   show_paid: podcasts — show ONLY paid items of the given kind(s)
    show_paid = @config[:show_paid].to_s.strip.downcase
    paid_kinds = parse_content_kinds(show_paid)
    if show_paid == "only" || paid_kinds.any?
      @items = only_paid(@items)
      @items = filter_by_content_kinds(@items, paid_kinds) if paid_kinds.any?
      return
    end

    return if should_show_paid?

    @items = hide_paid(@items)
  end

  def can_see_lifetime?
    return false if Current.static_generation
    return true if Current.user.present? || Current.session&.user.present?

    viewer = @config[:current_member] || Current.member
    viewer&.active_lifetime? || false
  end

  def only_lifetime(scope)
    scope.where("json_extract(metadata, '$.audience') = 'lifetime'")
  end

  def only_paid(scope)
    own_paid = "json_extract(metadata, '$.audience') IN ('paid', 'only_paid')"
    blank_audience = <<~SQL.squish
      json_extract(metadata, '$.audience') IS NULL
        OR TRIM(json_extract(metadata, '$.audience')) = ''
    SQL

    paid_shows    = PodcastConfig.paid_keys
    paid_releases = ReleaseConfig.paid_keys
    return scope.where(own_paid) if paid_shows.empty? && paid_releases.empty?

    inherits_paid = []
    binds = []
    if paid_shows.any?
      inherits_paid << "json_extract(metadata, '$.podcast') IN (?)"
      binds << paid_shows
    end
    if paid_releases.any?
      inherits_paid << "json_extract(metadata, '$.release') IN (?)"
      binds << paid_releases
    end

    scope.where(
      [ "(#{own_paid}) OR ((#{blank_audience}) AND (#{inherits_paid.join(' OR ')}))", *binds ]
    )
  end

  def parse_content_kinds(raw)
    return [] if raw.blank? || %w[true false only].include?(raw)

    tokens = raw.split(",").map { |t| t.strip.downcase }.reject(&:blank?)
    return [] if tokens.empty?

    mapped = tokens.map { |t| CONTENT_KIND_ALIASES[t] }
    mapped.all? ? mapped.uniq : []
  end

  def filter_by_content_kinds(scope, kinds)
    return scope if kinds.empty?

    if scope.klass == Page
      kinds.include?("page") ? scope : scope.none
    elsif scope.klass == Post
      post_types = kinds - [ "page" ]
      return scope.none if post_types.empty?

      if post_types.include?("article")
        scope.where(
          "COALESCE(NULLIF(TRIM(json_extract(metadata, '$.post_type')), ''), 'article') IN (?)",
          post_types
        )
      else
        scope.where("json_extract(metadata, '$.post_type') IN (?)", post_types)
      end
    else
      scope
    end
  end

  def hide_lifetime(scope)
    scope.where(<<~SQL.squish)
      json_extract(metadata, '$.audience') IS NULL
        OR json_extract(metadata, '$.audience') != 'lifetime'
    SQL
  end

  # Hide paid posts — including ones that are paid only by inheritance.
  #
  # An episode on a paid show carries no audience of its own, so matching the
  # column alone left it in the collection while its audio 403'd. The paid show
  # and release keys are a short list from config, so they go into the query
  # rather than forcing this into Ruby.
  def hide_paid(scope)
    own_free = <<~SQL.squish
      json_extract(metadata, '$.audience') IS NULL
        OR json_extract(metadata, '$.audience') NOT IN ('paid', 'only_paid', 'lifetime')
    SQL

    blank_audience = <<~SQL.squish
      json_extract(metadata, '$.audience') IS NULL
        OR TRIM(json_extract(metadata, '$.audience')) = ''
    SQL

    scope = scope.where(own_free)

    paid_shows = PodcastConfig.paid_keys
    paid_releases = ReleaseConfig.paid_keys
    return scope if paid_shows.empty? && paid_releases.empty?

    # Of the ones that look free, drop any that inherit paid from their
    # container. NOT(blank AND in a paid container) keeps explicit opt-outs.
    inherits_paid = []
    binds = []
    if paid_shows.any?
      inherits_paid << "json_extract(metadata, '$.podcast') IN (?)"
      binds << paid_shows
    end
    if paid_releases.any?
      inherits_paid << "json_extract(metadata, '$.release') IN (?)"
      binds << paid_releases
    end

    scope.where.not(
      [ "(#{blank_audience}) AND (#{inherits_paid.join(' OR ')})", *binds ]
    )
  end

  def should_show_paid?
    # Paid members always see paid content
    return true if @config[:current_member]&.paid?

    # Per-collection override
    return @config[:show_paid] == "true" if @config.key?(:show_paid)

    # Global default from members.yml (shows to everyone with lock icon)
    SiteConfig.feature("members", "everyone.show_paid_content") || false
  end
end
