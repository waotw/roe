# Finds external http(s) media referenced across content — frontmatter media
# fields and markdown/HTML in the body — for posts, pages, and products.
# Reads the files (single source of truth for the later rewrite). Pure: no
# downloads, no writes.
class MediaImporter::Scanner
  DEFAULT_MODELS = [ Post, Page, Product ].freeze

  # import_ref: only the items one import brought in (an import offering to
  # fetch its own remote media), and not the podcast artwork.
  def self.scan(models: DEFAULT_MODELS, import_ref: nil)
    new(models, import_ref: import_ref).scan
  end

  # { images: {urls:, records:}, audio: {...}, video: {...} } — unique-URL and
  # affected-record counts per type, for the preview screen.
  def self.summary(refs)
    refs.group_by(&:type).transform_values do |group|
      { urls: group.map(&:url).uniq.size, records: group.map(&:record).uniq.size }
    end
  end

  def initialize(models, import_ref: nil)
    @models = models
    @import_ref = import_ref
  end

  def scan
    refs = []
    @models.each do |model|
      records(model).find_each { |record| refs.concat(refs_for(record)) }
    end
    refs.concat(podcast_artwork_refs) unless @import_ref
    refs
  end

  private

  # import_ref is written as a number or a string depending on the importer,
  # so it's compared as text.
  def records(model)
    return model.all unless @import_ref

    model.where("CAST(json_extract(metadata, '$.import_ref') AS TEXT) = ?", @import_ref.to_s)
  end

  # Show-level artwork in podcast.yml that's still an external URL. One shared
  # target (the file) so the rewrite touches podcast.yml once.
  def podcast_artwork_refs
    return [] unless File.exist?(PodcastConfigSeeder::PODCAST_YML)

    target = MediaImporter::ConfigTarget.new(
      PodcastConfigSeeder::PODCAST_YML,
      resync: -> { SiteConfig.sync_from_file("features/podcast") }
    )
    PodcastConfig.all_podcasts.filter_map do |key, cfg|
      artwork = cfg.is_a?(Hash) ? cfg["artwork"].to_s : ""
      next unless MediaImporter.external?(artwork)
      MediaImporter::Ref.new(url: artwork, type: :images, record: target, location: "artwork (#{key})")
    end
  end

  def refs_for(record)
    path = MediaImporter.content_path(record)
    return [] unless path && File.exist?(path)

    fm, body = MediaImporter.split_frontmatter(File.read(path))
    MediaImporter.external_media(fm, body).map do |url, type, location|
      MediaImporter::Ref.new(url: url, type: type, record: record, location: location)
    end
  end
end
