class Medium < ApplicationRecord
  IMAGE_EXTENSIONS = %w[png jpg jpeg webp gif svg bmp heic heif].freeze
  AUDIO_EXTENSIONS = %w[mp3 m4a wav ogg flac aac].freeze
  VIDEO_EXTENSIONS = %w[mp4 webm ogv mov avi mkv].freeze
  FONT_EXTENSIONS  = %w[woff woff2 ttf otf].freeze

  def self.media_type_for_extension(extension)
    case extension.to_s.delete_prefix(".").downcase
    when *IMAGE_EXTENSIONS then "images"
    when *FONT_EXTENSIONS  then "fonts"
    when *AUDIO_EXTENSIONS then "audio"
    when *VIDEO_EXTENSIONS then "video"
    end
  end
  has_many :media_references, dependent: :destroy
  # `source: :referenceable` with a type is how a polymorphic through-association
  # narrows to one class. Kept because the media browser lists posts by name;
  # pages and products get the same treatment.
  has_many :posts, through: :media_references, source: :referenceable, source_type: "Post"
  has_many :pages, through: :media_references, source: :referenceable, source_type: "Page"
  has_many :products, through: :media_references, source: :referenceable, source_type: "Product"
  belongs_to :import, optional: true

  before_save :normalize_media_type
  after_save    { PublicRenderCache.bump! }
  after_destroy { PublicRenderCache.bump! }
  before_destroy :delete_variants, if: :image?
  before_destroy :delete_video_variants, if: :video?
  # Production included: both deploy targets run Solid Queue inside Puma
  # (SOLID_QUEUE_IN_PUMA in the generated fly.toml and config/deploy.yml), so
  # the job actually runs there. Skipping it meant the first visitor to every
  # image was served the full-size original while the on-demand path caught up.
  after_create :queue_variant_generation, if: :image?
  # Video web versions are made where ffmpeg is — normally the local
  # install. queue! is a no-op without it (a live site serves what Site
  # Sync brought).
  after_create :queue_video_variants, if: :video?

  # Scope helpers for filtering
  scope :images, -> { where(media_type: "images") }
  scope :audio, -> { where(media_type: "audio") }
  scope :video, -> { where(media_type: "video") }
  scope :fonts, -> { where(media_type: "fonts") }
  scope :unused, -> {
      left_joins(:media_references)
        .where(media_references: { id: nil })
    }
  # Add this scope
  scope :originals_only, -> { where.not("file_path LIKE ?", "%/variants/%") }

  # Whether this file may be served to anyone, cached so the check on every
  # image request is one indexed column read rather than a join across posts
  # and pages.
  scope :paid, -> { where(audience: "paid") }
  scope :lifetime, -> { where(audience: "lifetime") }
  scope :free, -> { where(audience: "free") }
  scope :protected_media, -> { where(audience: %w[paid lifetime]) }

  def paid?
    audience == "paid"
  end

  def lifetime?
    audience == "lifetime"
  end

  # Whether a requested /media/ path may only be served to someone entitled to
  # it. Handles variants, which have no Medium row of their own.
  #
  # A variant is a resized copy of its source living at
  # <dir>/variants/<base>-<size><ext>, and the extension may differ (WebP
  # siblings are generated for every native variant). So a paid image's
  # variants were being served to anyone — the lookup missed, because nothing
  # in the database has that path.
  def self.protected_path?(web_path)
    protected_media.exists?(file_path: source_paths_for(web_path))
  end

  def self.lifetime_path?(web_path)
    lifetime.exists?(file_path: source_paths_for(web_path))
  end

  # The path itself, or — for a variant — every path its source could have.
  # Built as an exact list rather than a LIKE, because filenames routinely
  # contain underscores and `_` is a single-character wildcard in SQL.
  #
  # Image variants end in a size (-small, -xl …) and keep an image
  # extension. Video variants end in a rendition, poster or manifest suffix
  # (-720p.mp4, -poster.jpg, -video.json) and their original can be any
  # video format — so a members-only clip.mov protects clip-720p.mp4 too.
  def self.source_paths_for(web_path)
    path = web_path.to_s
    segments = path.split("/")
    return [ path ] unless segments.include?("variants")

    filename = segments.pop
    segments.delete_at(segments.rindex("variants"))
    dir = segments.join("/")

    base = File.basename(filename, ".*")
    candidates = []

    sizes = ImageVariantGenerator::VARIANTS.keys.map(&:to_s)
    image_base = base.sub(/-(#{Regexp.union(sizes)})\z/, "")
    if image_base != base
      candidates += ImageVariantGenerator::IMAGE_EXTENSIONS.map { |ext| "#{dir}/#{image_base}#{ext}" }
    end

    video_base = base.sub(/-(#{Regexp.union(VideoVariantGenerator.variant_suffixes)})\z/, "")
    if video_base != base
      candidates += VideoVariantGenerator::VIDEO_EXTENSIONS.flat_map { |ext| [ "#{dir}/#{video_base}#{ext}", "#{dir}/#{video_base}#{ext.upcase}" ] }
    end

    # A file sitting in a variants directory that doesn't end in a known
    # suffix isn't one of ours — judge it on its own path rather than
    # guessing.
    candidates.empty? ? [ path ] : candidates.uniq
  end

  # Files referenced by BOTH paid and free content. These resolve to free —
  # public wins — so they're the ones to check when something you meant to
  # protect is readable: the file is also used somewhere public.
  def self.mixed_audience_ids
    restricted_ids = MediaReference
      .joins("INNER JOIN posts ON posts.id = media_references.referenceable_id AND media_references.referenceable_type = 'Post'")
      .where("json_extract(posts.metadata, '$.audience') IN ('paid', 'lifetime')")
      .distinct.pluck(:medium_id)

    restricted_ids |= MediaReference
      .joins("INNER JOIN pages ON pages.id = media_references.referenceable_id AND media_references.referenceable_type = 'Page'")
      .where("json_extract(pages.metadata, '$.audience') IN ('paid', 'lifetime')")
      .distinct.pluck(:medium_id)

    return [] if restricted_ids.empty?

    # Of those, the ones that ended up free — i.e. something public uses them too.
    where(id: restricted_ids, audience: "free").pluck(:id)
  end

  # Medium IDs referenced by content of a given audience ("paid", "lifetime", "free").
  # Used by the Media Browser when multiple audience checkboxes are ticked together
  # (e.g. Paid + Free, Lifetime + Free, Paid + Lifetime) to find shared files.
  def self.referenced_by_audience_ids(audience_name)
    case audience_name.to_s
    when "paid", "lifetime"
      ids = MediaReference
        .joins("INNER JOIN posts ON posts.id = media_references.referenceable_id AND media_references.referenceable_type = 'Post'")
        .where("json_extract(posts.metadata, '$.audience') = ?", audience_name.to_s)
        .distinct.pluck(:medium_id)
      ids |= MediaReference
        .joins("INNER JOIN pages ON pages.id = media_references.referenceable_id AND media_references.referenceable_type = 'Page'")
        .where("json_extract(pages.metadata, '$.audience') = ?", audience_name.to_s)
        .distinct.pluck(:medium_id)
      ids
    when "free"
      where(audience: "free").pluck(:id)
    else
      []
    end
  end

  # Which post type's media a config file's audience affects. A show or a
  # release carries an audience its episodes and tracks inherit, so changing
  # one has to re-resolve their files — nothing else would, since no post is
  # saved when you edit podcast.yml.
  AUDIENCE_BEARING_CONFIGS = {
    "features/podcast" => "podcast",
    "features/music"   => "music"
  }.freeze

  # Re-resolve every file referenced by posts of the type this config governs.
  # No-op for any other config.
  def self.recompute_for_config(config_type)
    post_type = AUDIENCE_BEARING_CONFIGS[config_type.to_s] or return

    ids = MediaReference
      .joins("INNER JOIN posts ON posts.id = media_references.referenceable_id AND media_references.referenceable_type = 'Post'")
      .where("json_extract(posts.metadata, '$.post_type') = ?", post_type)
      .distinct.pluck(:medium_id)

    recompute_audience!(ids)
  end

  # Re-resolve every file currently marked paid.
  #
  # audience is a cached column, so a change to what counts as protected leaves
  # existing rows saying the old thing. Only paid rows can be stale: every rule
  # here moves files toward public — a featured image, anything above a paywall
  # — and nothing that resolved free could later become paid. So this visits the
  # small set rather than the whole library, which is what makes it cheap enough
  # to run on boot instead of asking someone to run a task.
  #
  # Idempotent: a row that resolves to what it already holds isn't written.
  def self.recompute_paid!
    ids = protected_media.pluck(:id) | referenced_by_audience_ids("lifetime")
    recompute_audience!(ids)
  end

  # Recalculate the cached audience for the given media.
  #
  # A file is protected only when it has references and every one of them is
  # paid. Public wins deliberately: a file used by both a paid post and a free
  # page stays public, because the alternative is that editing an unrelated
  # paid post silently breaks an image on a page anyone can read. An
  # unreferenced file is free — nothing is gating it.
  def self.recompute_audience!(ids)
    ids = Array(ids).compact.uniq
    return if ids.empty?

    where(id: ids).includes(media_references: :referenceable).find_each do |medium|
      audiences = medium.media_references.filter_map do |ref|
        record = ref.referenceable
        next unless record

        # Ask about THIS file, not the record as a whole. A paid post's featured
        # image and anything above its paywall are public — see
        # ResolvesMediaAudience. Records without the concern (products,
        # documentation) answer for themselves as before.
        if record.respond_to?(:media_audience_for)
          record.media_audience_for(medium.file_path)
        else
          record.media_audience
        end
      end

      resolved = if audiences.empty? || audiences.include?("free")
        "free"
      elsif audiences.all?("lifetime")
        "lifetime"
      else
        "paid"
      end
      medium.update_column(:audience, resolved) unless medium.audience == resolved
    end
  end

  # Variant status scopes — back the indexed `variants_status` column.
  # Stamped by ImageVariantGenerator.mark_complete_for after a successful
  # generation run; row stays at the "pending" default until then. The
  # pending scope treats NULL the same as "pending" since older rows
  # predate the column default.
  scope :with_complete_variants, -> { where(variants_status: "complete") }
  scope :with_pending_variants, -> { where("variants_status IS NULL OR variants_status != ?", "complete") }

  def image?
    media_type == "images"
  end

  def video?
    media_type == "video"
  end

  # The video's web versions, as recorded in its manifest — nil when none
  # have been made (or they belong to a since-replaced original).
  def video_manifest
    return nil unless video?

    VideoVariantGenerator.current_manifest(file_path)
  end

  def variants_ready?
    return false unless image?
    # Fast path: trust the column when it says complete. mark_complete_for
    # only stamps "complete" after a post-loop variants_exist? check, so
    # a true here is a real "all on-disk variants present" signal.
    return true if variants_status == "complete"

    # Slow path / self-heal: column might not have been backfilled yet
    # (rows that predate the wired-up status). Confirm against the
    # filesystem and stamp the column on the way out so subsequent calls
    # take the fast path.
    source_path = File.join(RoeSitePaths::SITE_PATH, file_path.sub(%r{^/}, "")).to_s
    return false unless ImageVariantGenerator.variants_exist?(source_path)

    update_columns(variants_status: "complete", variants_generated_at: Time.current) if persisted?
    true
  end


  def variant_path(variant_name)
    return nil unless image?
    ImageVariantGenerator.variant_path_for(file_path, variant_name)
  end

  def variant_stats
    ImageVariantGenerator.stats_for(self)
  end

  def queue_variant_generation
    return unless image?

    # Proactively build only the cheap baseline preview; the rest of the
    # ladder is generated on-demand when the image is actually rendered.
    ImageVariantGenerator.queue_baseline!(file_path)
  end

  def queue_video_variants
    VideoVariantGenerator.queue!(file_path)
  rescue => e
    Rails.logger.warn "[Medium] Couldn't queue video variants for #{file_path}: #{e.message}"
  end

  # True once the upload-time baseline (ImageVariantGenerator
  # .baseline_variant_names — small + largest non-upscaled size) is on disk.
  # The admin grid serves that preview and gates on this rather than the
  # full ladder, so an image that's only ever a baseline (never rendered
  # on the site) still shows a proper thumbnail instead of the original.
  def baseline_ready?
    return false unless image?
    # Fast path: a "complete" full ladder trivially includes the baseline,
    # so trust the column and skip the filesystem stat on the common case.
    return true if variants_status == "complete"

    ImageVariantGenerator.baseline_exists?(
      File.join(RoeSitePaths::SITE_PATH, file_path.sub(%r{^/}, "")).to_s
    )
  end

  def self.remove_by_file_path(file_path)
    medium = find_by(file_path: file_path)
    medium&.destroy
  end

  private

  def delete_video_variants
    VideoVariantGenerator.delete_variants(File.join(RoeSitePaths::SITE_PATH, file_path.sub(%r{^/}, "")))
  rescue => e
    Rails.logger.error "[Medium] Failed to delete video variants: #{e.message}"
  end

  def delete_variants
    return unless image?

    source_path = File.join(RoeSitePaths::SITE_PATH, file_path.sub(%r{^/}, ""))
    variants_dir = File.join(File.dirname(source_path), "variants")

    return unless Dir.exist?(variants_dir)

    # Delegate variant-path construction to ImageVariantGenerator so
    # naming stays in one place — this matters for HEIC/HEIF sources
    # where variants are emitted as .jpg, not .heic.
    ImageVariantGenerator::VARIANTS.keys.each do |variant_name|
      variant_file = ImageVariantGenerator.variant_path_for(source_path, variant_name)

      if File.exist?(variant_file)
        File.delete(variant_file)
        Rails.logger.info "[Medium] Deleted variant: #{variant_file}"
      end

      # Also check for .webp variant if it exists
      webp_file = variant_file.sub(File.extname(variant_file), ".webp")
      if File.exist?(webp_file)
        File.delete(webp_file)
        Rails.logger.info "[Medium] Deleted webp variant: #{webp_file}"
      end
    end
  rescue => e
    Rails.logger.error "[Medium] Failed to delete variants: #{e.message}"
  end

  def normalize_media_type
    # If media_type is blank, extract from file_path
    if media_type.blank? && file_path.present?
      self.media_type = File.extname(file_path).delete_prefix(".").downcase
    end

    resolved = self.class.media_type_for_extension(media_type)
    self.media_type = resolved if resolved
  end
end
