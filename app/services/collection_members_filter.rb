class CollectionMembersFilter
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
    #   show_lifetime: true  — include lifetime items for lifetime members & admins
    #   show_lifetime: only  — show ONLY lifetime items for lifetime members & admins
    show_lifetime = @config[:show_lifetime].to_s.strip.downcase
    if show_lifetime == "only"
      @items = can_see_lifetime? ? only_lifetime(@items) : @items.none
      return
    elsif show_lifetime == "true" && can_see_lifetime?
      # Viewer is an active lifetime member or admin and this collection opted in
    else
      @items = hide_lifetime(@items)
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
