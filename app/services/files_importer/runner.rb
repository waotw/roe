require "time"

# Orchestrates a Files import: walk the extracted tree, parse + classify each
# content file, copy its bundled media, and write it as a draft post or page
# through the shared ContentWriter. Dedupes on the source path so re-running a
# ZIP skips what's already in.
class FilesImporter::Runner
  # missing_media:   media the content points at that wasn't in the import.
  # skipped_files:   [[source path, why], ...]
  # links_rewritten: links between imported files pointed at their new address
  # old_addresses:   { new address => [old addresses] } written to redirect_from:
  # addresses:       the import's ImportAddresses (nav and footer links use it)
  Result = Struct.new(:posts, :pages, :skipped, :assets, :ambiguous, :warnings, :missing_media,
                      :skipped_files, :links_rewritten, :old_addresses, :addresses, keyword_init: true)

  IGNORE_DIRS = %w[.git node_modules .well-known __MACOSX].freeze

  # overrides: { "source/path.md" => "post" | "page" | "skip" } from the review
  # step, taking precedence over the classifier.
  # media_mode: :referenced (default) copies only media a doc references;
  # :all also copies every other media file bundled in the ZIP/folder.
  # keep_old_addresses: write each item's old address into its
  # redirect_from:, for a site moving to this Roe site's domain.
  def initialize(root:, overrides: {}, import_ref: nil, media_mode: :referenced, keep_old_addresses: true,
                 posts_dir: RoeSitePaths::SITE_POSTS_PATH,
                 pages_dir: RoeSitePaths::SITE_PAGES_PATH,
                 media_root: File.join(RoeSitePaths::SITE_PATH, "media"))
    @root       = effective_root(File.expand_path(root))
    @overrides  = (overrides || {}).transform_values(&:to_s)
    @import_ref = import_ref
    @media_mode = media_mode.to_sym
    @keep_old_addresses = keep_old_addresses
    @parser     = FilesImporter::Parser.new
    @writer     = ContentWriter.new(posts_dir: posts_dir, pages_dir: pages_dir)
    @copier     = FilesImporter::MediaCopier.new(root: @root, media_root: media_root)
  end

  # Parse + classify every content file without writing — powers the preview /
  # review screen.
  def documents
    parsed_documents.map do |_abs, rel, doc|
      doc.kind = FilesImporter::Classifier.classify(doc)
      doc
    end
  end

  # COPY: why a file was skipped (import report)
  SKIP_REASONS = {
    chosen: "Skipped in the review",
    episode: "Looks like a podcast episode: bring those in with Feed Imports",
    already: "Already imported"
  }.freeze

  def import
    result = Result.new(posts: 0, pages: 0, skipped: 0, assets: [], ambiguous: [], warnings: [],
                        skipped_files: [], links_rewritten: 0, old_addresses: {})
    written = []
    parsed_documents(warnings: result.warnings).each do |_abs, rel, doc|
      kind = resolved_kind(doc, rel)
      next result.skipped_files << [ rel, SKIP_REASONS[doc.episode_like ? :episode : :chosen] ] if kind == :skip

      if already_imported?(rel)
        result.skipped += 1
        result.skipped_files << [ rel, SKIP_REASONS[:already] ]
        next
      end

      metadata, meta_assets = @copier.rewrite_metadata(metadata_for(doc, kind), rel)
      body, body_assets = @copier.rewrite(doc.body, rel)
      result.assets.concat(meta_assets).concat(body_assets)

      target = (kind == :page ? :page : :post)
      slug = @writer.write(kind: target, filename: doc.basename, metadata: metadata, body: body)
      # The url_name ContentWriter settled on (it follows the file name unless
      # the source set a different one).
      url_name = metadata["url_name"].blank? || metadata["url_name"].to_s == doc.basename ? slug : metadata["url_name"]
      written << { doc: doc, kind: target, slug: slug, metadata: metadata.merge("url_name" => url_name), body: body }

      target == :page ? result.pages += 1 : result.posts += 1
      result.ambiguous << rel if kind == :ambiguous
    rescue => e
      result.warnings << "#{rel}: #{e.class} #{e.message}"
      Rails.logger.error "[FilesImporter] #{rel}: #{e.class} #{e.message}"
    end

    result.addresses = ImportAddresses.new([])
    link_and_redirect(written, result)

    # "Import all media" — sweep in any bundled files nothing referenced.
    result.assets.concat(@copier.copy_unreferenced) if @media_mode == :all
    result.missing_media = @copier.missing.to_a.sort
    result
  end

  private

  # Second pass, once every file has its new address: links between them
  # point at the new addresses, and each keeps its old one in redirect_from:
  # (ImportAddresses). Only files that change are written again.
  def link_and_redirect(written, result)
    items = written.map do |entry|
      doc = entry[:doc]
      url = entry[:metadata]["url_name"]
      ImportAddresses::Item.new(
        key: entry, old_paths: doc.old_paths, link_paths: doc.link_paths,
        base_path: "/#{doc.source_path}",
        new_url: entry[:kind] == :page ? Page.public_url_for(url) : Post.public_url_for(url)
      )
    end
    hosts = items.flat_map { |item| Array(item.old_paths) }.filter_map { |a| a[%r{\A(?:https?:)?//([^/?#:]+)}i, 1] }
    addresses = ImportAddresses.new(items, hosts: hosts)
    result.addresses = addresses

    items.each do |item|
      entry = item.key
      body, count = addresses.rewrite_links(entry[:body], item)
      old = (@keep_old_addresses ? addresses.redirect_from(item) : []) + Array(entry[:doc].redirect_from)
      old = old.uniq
      next if count.zero? && old.empty?

      metadata = entry[:metadata].dup
      metadata["redirect_from"] = (Array(metadata["redirect_from"]) + old).uniq if old.any?
      @writer.overwrite(kind: entry[:kind], path: @writer.path_for(entry[:kind], entry[:slug]), metadata: metadata, body: body)
      result.links_rewritten += count
      result.old_addresses[item.new_url] = old if old.any?
    rescue => e
      result.warnings << "#{entry[:doc].source_path}: #{e.class} #{e.message}"
      Rails.logger.error "[FilesImporter] #{entry[:doc].source_path}: #{e.class} #{e.message}"
    end
  end

  # A ZIP made from a folder unwraps to a single top-level directory (often
  # alongside __MACOSX / dotfiles). Descend into that wrapper so root-absolute
  # asset paths (/images/x) resolve and top-level files classify as pages.
  # Don't descend into a real content folder (posts/, _posts/, pages/) — that
  # would change how its files classify.
  def effective_root(dir)
    entries = Dir.children(dir).reject { |e| e.start_with?(".") || IGNORE_DIRS.include?(e) }
    return dir unless entries.size == 1

    only = entries.first
    full = File.join(dir, only)
    return dir unless File.directory?(full)

    content_folder = (FilesImporter::Classifier::POST_DIRS + FilesImporter::Classifier::PAGE_DIRS).include?(only.downcase)
    content_folder ? dir : effective_root(full)
  end

  # Every content file parsed, with the site name taken off titles that came
  # from <title>, which needs all the files to tell what the site name is.
  def parsed_documents(warnings: nil)
    parsed = content_files.filter_map do |abs, rel|
      [ abs, rel, @parser.parse(abs, rel) ]
    rescue => e
      warnings << "#{rel}: #{e.class} #{e.message}" if warnings
      Rails.logger.error "[FilesImporter] #{rel}: #{e.class} #{e.message}"
      nil
    end
    remove_site_name(parsed.map(&:last))
    parsed
  end

  TITLE_SEPARATORS = [ " | ", " » ", " « ", " – ", " — ", " - ", " · ", " / ", " :: ", ": " ].freeze

  # "The Briefcase: About", "The Briefcase: Contact" → "About", "Contact".
  # The site name is the start (or end) that at least half the pages'
  # <title>s share, two at the least, cut at a separator. Only titles taken
  # from <title> change; a page whose whole title is the site name keeps it.
  def remove_site_name(docs)
    titles = docs.filter_map(&:page_title)
    return if titles.size < 2

    affix = shared_affix(titles)
    return unless affix

    docs.each do |doc|
      next unless doc.title_from == :page_title

      trimmed = affix[:start] ? doc.title.delete_prefix(affix[:text]) : doc.title.delete_suffix(affix[:text])
      doc.title = trimmed.strip if trimmed.strip.present?
    end
  end

  def shared_affix(titles)
    counts = Hash.new(0)
    titles.uniq.each do |title|
      TITLE_SEPARATORS.each do |sep|
        if (i = title.index(sep)) && i.positive?
          counts[[ true, title[0, i + sep.length] ]] += 1
        end
        if (i = title.rindex(sep)) && i + sep.length < title.length
          counts[[ false, title[i..] ]] += 1
        end
      end
    end
    (start, text), count = counts.max_by { |_, n| n }
    return nil unless count && count >= 2 && count * 2 >= titles.uniq.size

    { start: start, text: text }
  end

  def resolved_kind(doc, rel)
    case @overrides[rel]
    when "post" then :post
    when "page" then :page
    when "skip" then :skip
    else FilesImporter::Classifier.classify(doc)
    end
  end

  # Ambiguous files still import (as posts) so nothing is silently dropped; the
  # review step is where a user can redirect or skip them.
  def metadata_for(doc, kind)
    page = (kind == :page)
    meta = {
      "title"       => doc.title,
      "date"        => normalize_date(doc.date),
      "status"      => "draft",
      "post_type"   => (page ? nil : "article"),
      "tags"        => doc.tags.presence,
      "author"      => doc.author,
      "subtitle"    => doc.subtitle,
      "excerpt"     => doc.excerpt,
      "source_file" => doc.source_path,
      "import_ref"  => @import_ref
    }
    meta["url_name"] = doc.slug if doc.slug.present?
    meta.compact.merge(stringify_custom(doc.custom))
  end

  # Keep unmapped frontmatter, but only scalar/simple values the YAML writer
  # can round-trip; anything nested is dropped from frontmatter (it stays in
  # the original file we don't delete).
  def stringify_custom(custom)
    (custom || {}).each_with_object({}) do |(k, v), h|
      next if v.is_a?(Hash)
      h[k.to_s] = v.is_a?(Array) ? v.map(&:to_s) : v
    end
  end

  def normalize_date(raw)
    return nil if raw.blank?
    Time.parse(raw.to_s).utc.iso8601
  rescue ArgumentError
    nil
  end

  # Deduped on the stored source path, across both posts and pages.
  def already_imported?(rel)
    Post.exists?([ "json_extract(metadata, '$.source_file') = ?", rel ]) ||
      Page.exists?([ "json_extract(metadata, '$.source_file') = ?", rel ])
  end

  def content_files
    Dir.glob(File.join(@root, "**", "*"), File::FNM_DOTMATCH)
       .reject { |p| (p.split(File::SEPARATOR) & IGNORE_DIRS).any? }
       .select { |p| File.file?(p) && FilesImporter::Parser.content_file?(p) }
       .map { |abs| [ abs, relative(abs) ] }
       .sort_by { |_, rel| rel }
  end

  def relative(abs)
    Pathname.new(File.expand_path(abs)).relative_path_from(Pathname.new(@root)).to_s
  end
end
