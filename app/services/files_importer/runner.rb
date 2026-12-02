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
  # notes:           things to tell the person (the old home page)
  Result = Struct.new(:posts, :pages, :skipped, :assets, :ambiguous, :warnings, :missing_media,
                      :skipped_files, :links_rewritten, :old_addresses, :addresses, :notes, keyword_init: true)

  IGNORE_DIRS = %w[.git node_modules .well-known __MACOSX].freeze

  # overrides: { "source/path.md" => "post" | "page" | "skip" } from the review
  # step, taking precedence over the classifier.
  # media_mode: :referenced (default) copies only media a doc references;
  # :all also copies every other media file bundled in the ZIP/folder.
  # keep_old_addresses: write each item's old address into its
  # redirect_from:, for a site moving to this Roe site's domain.
  # folder_tags: source paths whose folder name becomes a tag (the review's
  # choice per group, FilesImporter::Review#folder_tag_paths).
  # strip_frame: leave out text repeated on most pages (FilesImporter::Frame).
  # markup_choices: class → "tag:<name>", "type:audio"/"type:video" or
  # "nothing" (FilesImporter::Review#markup_choices).
  def initialize(root:, overrides: {}, import_ref: nil, media_mode: :referenced, keep_old_addresses: true, folder_tags: [], strip_frame: true,
                 markup_choices: {},
                 posts_dir: RoeSitePaths::SITE_POSTS_PATH,
                 pages_dir: RoeSitePaths::SITE_PAGES_PATH,
                 media_root: File.join(RoeSitePaths::SITE_PATH, "media"))
    @root       = effective_root(File.expand_path(root))
    @profile    = FilesImporter::Profile.detect(@root)
    @overrides  = (overrides || {}).transform_values(&:to_s)
    @import_ref = import_ref
    @media_mode = media_mode.to_sym
    @keep_old_addresses = keep_old_addresses
    @folder_tags = folder_tags.to_set
    @strip_frame = strip_frame
    @markup_choices = (markup_choices || {}).transform_keys(&:to_s)
    @parser     = FilesImporter::Parser.new
    @writer     = ContentWriter.new(posts_dir: posts_dir, pages_dir: pages_dir)
    @copier     = FilesImporter::MediaCopier.new(root: @root, media_root: media_root)
  end

  # Parse + classify every content file without writing — powers the preview /
  # review screen.
  # The tool the site was made with (FilesImporter::Profile), or nil.
  attr_reader :profile

  # The site's repeated parts (sidebar, notices), left out of every page
  # unless the review says to keep them.
  def frame
    @frame ||= if @strip_frame
      FilesImporter::Frame.build(content_files.map(&:first).select { |abs| FilesImporter::Parser::HTML_EXTS.include?(File.extname(abs).downcase) })
    else
      FilesImporter::Frame.none
    end
  end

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
                        skipped_files: [], links_rewritten: 0, old_addresses: {}, notes: [])
    written = []
    parsed_documents(warnings: result.warnings).each do |_abs, rel, doc|
      kind = resolved_kind(doc, rel)
      next result.skipped_files << [ rel, SKIP_REASONS[doc.episode_like ? :episode : :chosen] ] if kind == :skip

      if already_imported?(rel)
        result.skipped += 1
        result.skipped_files << [ rel, SKIP_REASONS[:already] ]
        next
      end

      metadata, body = apply_markup_kinds(doc, metadata_for(doc, kind), doc.body, kind)
      metadata, meta_assets = @copier.rewrite_metadata(metadata, rel)
      body, body_assets = @copier.rewrite(body, rel)
      result.assets.concat(meta_assets).concat(body_assets)

      target = (kind == :page ? :page : :post)
      name = file_name(doc)
      slug = @writer.write(kind: target, filename: name, metadata: metadata, body: body)
      # The url_name ContentWriter settled on (it follows the file name unless
      # the source set a different one).
      url_name = metadata["url_name"].blank? || metadata["url_name"].to_s == name ? slug : metadata["url_name"]
      written << { doc: doc, kind: target, slug: slug, metadata: metadata.merge("url_name" => url_name), body: body }

      target == :page ? result.pages += 1 : result.posts += 1
      result.ambiguous << rel if kind == :ambiguous
      # COPY: the old site's home page (import report)
      if doc.old_home
        result.notes << "#{doc.title} (#{rel}) was the old site's home page. To make it this site's home page, " \
                        "add page_type: home to it when it's ready: a page with page_type: home is the home page even as a draft."
      end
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
    @parser.frame = frame
    parsed = content_files.filter_map do |abs, rel|
      doc = @parser.parse(abs, rel)
      [ abs, rel, @profile ? @profile.apply(doc) : doc ]
    rescue => e
      warnings << "#{rel}: #{e.class} #{e.message}" if warnings
      Rails.logger.error "[FilesImporter] #{rel}: #{e.class} #{e.message}"
      nil
    end
    remove_site_name(parsed.map(&:last))
    remove_site_excerpt(parsed.map(&:last))
    date_from_feeds(parsed.map(&:last))
    parsed
  end

  # A description on most pages is the site's (a theme's one <meta
  # name="description">), not each post's summary.
  def remove_site_excerpt(docs)
    counts = docs.filter_map(&:excerpt).tally
    shared = counts.select { |_, n| n >= [ 3, (docs.size * 0.5).ceil ].max }.keys
    docs.each { |doc| doc.excerpt = nil if shared.include?(doc.excerpt) }
  end

  # A feed or sitemap saved with the site dates its pages; it beats a date
  # read off the page, but not one the page or file states outright.
  def date_from_feeds(docs)
    feeds = FilesImporter::FeedDates.build(@root, ignore_dirs: IGNORE_DIRS)
    return if feeds.empty?

    docs.each do |doc|
      next if %i[front_matter meta].include?(doc.date_from)

      date = feeds.for(doc.old_paths + [ "/#{doc.source_path}" ])
      next unless date

      doc.date = date
      doc.date_from = :feed
      doc.dated = true
    end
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
    custom = stringify_custom(doc.custom)
    meta = {
      "title"       => doc.title,
      "date"        => normalize_date(doc.date),
      "status"      => "draft",
      "post_type"   => (page ? nil : "article"),
      "tags"        => (doc.tags + folder_tag(doc)).uniq.presence,
      "author"      => doc.author,
      "subtitle"    => doc.subtitle,
      "excerpt"     => doc.excerpt,
      "source_file" => doc.source_path,
      # hidden or draft on the old site; everything comes in as a draft, so
      # this keeps which ones were live there.
      "old_site_status" => doc.old_site_status,
      "import_ref"  => @import_ref
    }
    meta["url_name"] = clean_name(doc.slug) if doc.slug.present?
    # Menu: yes → joins the menu Roe's header builds from collection: nav.
    custom["collection"] = (Array(custom["collection"].to_s.split(",").map(&:strip)) + [ "nav" ]).reject(&:empty?).uniq.join(", ") if doc.menu
    meta.compact.merge(custom)
  end

  MEDIA_EMBED = /^!\[[^\]]*\]\(([^)\n]+)\)[ \t]*\n?/
  MEDIA_EXT = { "audio" => FilesImporter::Parser::AUDIO_LINK, "video" => /\.(?:mp4|m4v|mov|webm)(?![a-z0-9])/i }.freeze

  # The review's choice for each class the old site gave this post: a tag,
  # or Roe's audio/video post type, which takes the page's first audio or
  # video file as its file (out of the body, so it doesn't play twice).
  def apply_markup_kinds(doc, metadata, body, kind)
    Array(doc.markup_classes).each do |name|
      case @markup_choices[name].to_s
      when /\Atag:(.+)\z/
        metadata["tags"] = (Array(metadata["tags"]) + [ Regexp.last_match(1) ]).uniq
      when /\Atype:(audio|video)\z/
        field = Regexp.last_match(1)
        next if kind == :page

        embed = body.to_s.to_enum(:scan, MEDIA_EMBED).map { Regexp.last_match }.find { |m| m[1].strip.match?(MEDIA_EXT[field]) }
        next unless embed

        metadata["post_type"] = field
        metadata[field] = embed[1].strip
        body = (body[0...embed.begin(0)] + body[embed.end(0)..]).strip
      end
    end
    [ metadata, body ]
  end

  # The file name, and so the address: the source's own when it's already a
  # clean one (2024-01-05-hello, the_ryman), else made clean ("Cafe Roze" →
  # cafe-roze). The old address is kept in redirect_from: either way.
  def file_name(doc)
    clean_name(doc.basename)
  end

  def clean_name(name)
    name = name.to_s
    name.match?(/\A[a-z0-9_.\-]+\z/) ? name : (name.parameterize.presence || name)
  end

  # The file's folder as a tag, when the review chose it for its group:
  # recommendation/ → "recommendation". Not a folder that only says what
  # the files are (Posts, Pages, Drafts).
  def folder_tag(doc)
    @folder_tags.include?(doc.source_path) ? [ File.basename(File.dirname(doc.source_path)) ] : []
  end

  # Keep unmapped frontmatter, but only scalar/simple values the YAML writer
  # can round-trip; anything nested is dropped from frontmatter (it stays in
  # the original file we don't delete).
  # Custom fields as they were, nested ones included (HasMetadata writes
  # them as YAML blocks); a plain list's items as text.
  def stringify_custom(custom)
    (custom || {}).each_with_object({}) do |(k, v), h|
      h[k.to_s] = v.is_a?(Array) && v.none? { |item| item.is_a?(Hash) || item.is_a?(Array) } ? v.map(&:to_s) : v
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

  # Not inside an editor's or tool's hidden folder (.nova, .obsidian,
  # .vscode, .git): those hold settings, not content.
  def content_files
    Dir.glob(File.join(@root, "**", "*"), File::FNM_DOTMATCH)
       .reject { |p| (p.split(File::SEPARATOR) & IGNORE_DIRS).any? }
       .reject { |p| relative(p).split("/")[0...-1].any? { |dir| dir.start_with?(".") } }
       .select { |p| @profile.nil? || @profile.content?(relative(p)) }
       .select { |p| File.file?(p) && FilesImporter::Parser.content_file?(p) }
       .map { |abs| [ abs, relative(abs) ] }
       .sort_by { |_, rel| rel }
  end

  def relative(abs)
    Pathname.new(File.expand_path(abs)).relative_path_from(Pathname.new(@root)).to_s
  end
end
