class Page < ApplicationRecord
  include ResolvesMediaAudience
  include HasAudience
  include HasMetadata
  include TracksTags
  include HasMarkdownExtensions
  include HasInlineFootnotes
  include TouchesMediaUsageIndex
  include IndexesMediaReferences

  after_save    { Current.home_page_lookup = nil }
  after_destroy { Current.home_page_lookup = nil }

  # Public URL for the page on the live site. The home page is at `/`
  # (PagesController#home), whatever its url_name; everything else uses the
  # catch-all `:url_name` route.
  def public_url
    home? ? "/" : self.class.public_url_for(url_name)
  end

  # The address a page with this url_name has. Also used to work out the new
  # address when a page is renamed (RenameRedirect).
  def self.public_url_for(slug)
    slug.to_s == "home" ? "/" : "/#{slug}"
  end

  # The site's home page: `page_type: home`, else the file pages/home.md,
  # else the page with url_name `home` (SystemPages). It's the page at `/`
  # and in every link to it, so it can be renamed without losing either.
  def self.home
    Current.home_page_lookup ||= [ SystemPages.find("home")&.id ]
    id = Current.home_page_lookup.first
    id && find_by(id: id)
  end

  def home?
    id.present? && id == (Current.home_page_lookup ||= [ SystemPages.find("home")&.id ]).first
  end

  # The page's own class on its <article>, `page-<url_name>` (themes target
  # it: `article.page-store`). Left out when the name is also a layout part's
  # (`page-image`, `page-tags`, `page-field-…`): the article would match that
  # part's theme rules and the whole page would be styled as the part.
  def name_class
    "page-#{url_name}" unless name_class_clash?
  end

  def name_class_clash?
    name = url_name.to_s
    ContentLayout::PART_CLASS_NAMES.include?(name) || name.start_with?("field-")
  end

  def self.create_or_update_from_file(file_path)
    # Resolve symlinks (notably /rails/site → /data/site on prod) so
    # this lookup matches records created via other paths into this
    # model. See RoeSitePaths.normalize for the why.
    absolute_path = RoeSitePaths.normalize(file_path)

    # Parse with error handling
    begin
      parsed = FrontMatterParser::Parser.parse_file(file_path)
    rescue => e
      Rails.logger.error "Failed to parse #{file_path}: #{e.message}"
      puts "\n  ✗ Error parsing: #{File.basename(file_path)} - #{e.message}\n"
      return nil
    end

    # Find or create page - with duplicate handling
    existing_pages = where(file_path: absolute_path)

    if existing_pages.count > 1
      # Cleanup duplicates: keep newest, delete rest
      Rails.logger.warn "Found #{existing_pages.count} pages for #{file_path}, cleaning up duplicates"
      page = existing_pages.order(created_at: :desc).first
      existing_pages.where.not(id: page.id).destroy_all
      puts "  ℹ Removed #{existing_pages.count - 1} duplicate(s) for #{File.basename(file_path)}"
    else
      page = existing_pages.first_or_initialize(file_path: absolute_path)
    end

    if parsed.front_matter["tags"].is_a?(String)
      parsed.front_matter["tags"] = parsed.front_matter["tags"]
        .split(",")
        .map(&:strip)
        .reject(&:blank?)
    end

    # Store ALL frontmatter in metadata JSON
    page.metadata = parsed.front_matter
    page.content = parsed.content

    # Save with error handling
    begin
      page.save!
    rescue => e
      Rails.logger.error "Failed to save #{file_path}: #{e.message}"
      puts "\n  ✗ Error saving: #{File.basename(file_path)} - #{e.message}\n"
      return nil
    end

    page
  end

  def self.remove_by_file_path(file_path)
    absolute_path = RoeSitePaths.normalize(file_path)
    find_by(file_path: absolute_path)&.destroy
  end

  def self.public_pages
    where("json_extract(metadata, '$.status') = ?", "published")
  end

  def filename
    File.basename(file_path, ".md") if file_path.present?
  end

  # True for pages stored under site/pages/members/ — used by the public
  # page view to add a `member-page` CSS class so theme styles can target
  # signup / signin / upgrade / donate / etc. distinctly from regular pages.
  # What this page is FOR, as distinct from what it's called.
  #
  # Roe needs to find certain pages — the one members sign in on, the one the
  # store lives at — and it used to infer them from the filename, the url_name
  # or the directory. Every one of those is something Roe's own documentation
  # tells people they can change: rename store.md to bookshop.md and the theme's
  # `.page-store` selector stops matching; move signin.md and the sign-in link
  # disappears.
  #
  # Optional by design. Nothing requires it, the fallbacks below still work, and
  # an existing site keeps behaving exactly as it did. It's what a page can say
  # when it wants to be found reliably.
  def page_type = metadata["page_type"].to_s.strip.presence

  # A page belongs to the members feature. Declared type first; the old path
  # check stays for every page written before page_type existed.
  MEMBER_PAGE_TYPES = %w[signin signup upgrade donate unsubscribe account
                         check-email recovery unsubscribed checkout-success
                         checkout-cancel donation-success donation-cancel].freeze

  def member_page?
    return true if page_type.in?(MEMBER_PAGE_TYPES)

    file_path.to_s.include?("/site/pages/members/")
  end

  # Metadata fields that point at files under site/media/...
  MEDIA_FIELDS = %w[image].freeze

  # Returns names of site-gated metadata fields that are blank but should
  # be set on a published page. Pages support paid audience but never
  # newsletter delivery, so we only check audience here.
  # Nothing. A blank audience already means public — site_controller gates only
  # on `audience == "paid"` — so flagging it warned about a page that was
  # working exactly as intended. Kept as a method because callers ask for it and
  # a page may gain genuinely required fields later.
  def missing_site_gated_fields = []

  def media_refs
    MEDIA_FIELDS.filter_map do |field|
      path = metadata[field].to_s.strip
      next if path.empty?

      exists = if path.start_with?("/media/")
                 Post.media_file_set.include?(path)
      else
                 true
      end
      { field: field, path: path, exists: exists }
    end
  end

  def missing_media_refs
    media_refs.reject { |ref| ref[:exists] }
  end

  # A published page "needs attention" if its audience field is blank
  # (when paid memberships are enabled) or its image references a file
  # that doesn't exist on disk.
  def needs_attention?
    return false unless published?
    publish_warnings?
  end

  # Guardless version of needs_attention? — used to gate bulk publish on drafts.
  def publish_warnings?
    missing_site_gated_fields.any? || missing_media_refs.any?
  end

  # What publish_warnings? found, in words (the amber Draft badge's hover).
  # COPY: publish warning reasons
  def publish_warning_reasons
    missing_site_gated_fields.map { |name| "missing #{name}" } +
      missing_media_refs.map { |ref| "file not found: #{ref[:path]}" }
  end

  private

  # def to_html
  #   Kramdown::Document.new(
  #     content,
  #     footnote_backlink: '↩'
  #   ).to_html
  # end
end
