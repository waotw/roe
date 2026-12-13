module HasAudience
  extend ActiveSupport::Concern

  AUDIENCES = %w[everyone paid only_paid lifetime].freeze
  RESTRICTED_AUDIENCES = %w[paid only_paid lifetime].freeze

  included do
    # NOTE: no audience validation. Roe is file-first — the user can edit
    # YAML directly with anything, and the publish modal gates audience
    # to a known value before content actually goes live. A model-level
    # validation here would silently block ContentSync/ContentWatcher
    # from updating the DB when a file is saved with an empty or unknown
    # audience, which makes the admin UI lie about what's on disk.

    # Scopes — treat NULL and empty string the same as 'everyone' so a
    # blank audience field doesn't accidentally hide a post from the
    # public listings.
    scope :public_content, -> {
      where(<<~SQL.squish)
        json_extract(metadata, '$.audience') IS NULL
          OR json_extract(metadata, '$.audience') = ''
          OR json_extract(metadata, '$.audience') = 'everyone'
      SQL
    }
    scope :premium_content, -> {
      where("json_extract(metadata, '$.audience') IN ('paid', 'only_paid', 'lifetime')")
    }
    scope :lifetime_content, -> {
      where("json_extract(metadata, '$.audience') = 'lifetime'")
    }
    scope :accessible_to, ->(member) {
      if member&.active_lifetime?
        all  # Lifetime members see everything
      elsif member&.active_paid?
        where("COALESCE(json_extract(metadata, '$.audience'), '') != 'lifetime'")
      else
        public_content  # Free/nil members see only public
      end
    }
  end

  # Read audience from metadata. Empty / nil reads as 'everyone' so the
  # rest of the app treats blank-audience posts as publicly accessible
  # (matching the default behavior when the field is omitted entirely).
  def audience
    value = metadata["audience"].to_s.strip
    value.empty? ? "everyone" : value
  end

  # Write audience to metadata
  def audience=(value)
    metadata["audience"] = value
  end

  def publicly_accessible?
    audience == "everyone"
  end

  def premium?
    audience == "paid" || audience == "lifetime"
  end

  def lifetime_only?
    audience == "lifetime"
  end

  def accessible_to?(member)
    return true if publicly_accessible?
    return false if member.nil?
    member.can_access?(self)
  end

  def newsletter_audience
    return "lifetime" if lifetime_only?
    premium? ? "paid" : "everyone"
  end

  def media_audience
    return "lifetime" if lifetime_only?
    audience == "paid" ? "paid" : "free"
  end
end
