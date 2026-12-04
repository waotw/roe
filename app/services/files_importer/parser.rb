require "yaml"

# Parses a single markdown or HTML file into a normalized FilesImporter::Document.
# Pure: string (+ its source path) in, Document out. No writing, no DB.
class FilesImporter::Parser
  MARKDOWN_EXTS = %w[.md .markdown .mdown].freeze
  HTML_EXTS     = %w[.html .htm].freeze

  # Frontmatter keys Roe maps to first-class fields; everything else is kept
  # as a custom field. Keys are read in any case (Blot writes Title:, Tags:),
  # with the names other tools use for the same thing.
  MAPPED_KEYS = %w[
    title date slug permalink url link tags tag author subtitle
    summary excerpt description layout type status published draft
    redirect_from aliases page menu
  ].freeze

  # Folders that hold a tool's templates or an editor's settings, not
  # content (any case, at any depth).
  TEMPLATE_DIRS = %w[templates _layouts _includes layouts includes partials].freeze
  TEMPLATE_TAGS = /\{\{.*?\}\}|\{%.*?%\}/m

  YES = %w[yes y true on 1].freeze
  NO  = %w[no n false off 0].freeze

  JEKYLL_DATE = /\A(\d{4}-\d{1,2}-\d{1,2})-/
  AUDIO_LINK  = /\.(?:mp3|m4a|m4b|aac|wav|ogg|oga|opus|flac)(?![a-z0-9])/i
  EPISODE_DIRS = %w[audio podcast podcasts episode episodes].freeze

  # converter: nil picks one per file (HtmlToMarkdown.for), so a saved
  # Substack page still gets Substack's rules and everything else the
  # general ones.
  # frame: the site's repeated parts (FilesImporter::Frame), taken out of
  # each HTML page's content.
  def initialize(converter: nil, frame: nil)
    @converter = converter
    @frame = frame
  end

  attr_writer :frame

  def self.content_file?(path)
    ext = File.extname(path).downcase
    MARKDOWN_EXTS.include?(ext) || HTML_EXTS.include?(ext)
  end

  # abs_path: file on disk to read; source_path: its path relative to the
  # import root (used for the preserved filename, dedup, and classification).
  def parse(abs_path, source_path)
    content = File.read(abs_path)
    if MARKDOWN_EXTS.include?(File.extname(abs_path).downcase)
      parse_markdown(content, source_path)
    else
      parse_html(content, source_path)
    end
  end

  # ── Markdown ────────────────────────────────────────────────────────────
  def parse_markdown(content, source_path)
    raw, body = split_frontmatter(content)
    fm = lowercase_keys(raw)
    body = body.to_s.strip
    # No title in the front matter and a "# Title" opening the file: that's
    # the title, so it comes out of the body rather than showing twice.
    if fm["title"].to_s.strip.empty? && (top = body[/\A# +(.+)$/, 1])
      fm = fm.merge("title" => plain_heading(top))
      body = body.sub(/\A# +.+$/, "").strip
      top_heading = true
    end
    basename = File.basename(source_path, ".*")
    jekyll_date = basename[JEKYLL_DATE, 1]
    published = fm["published"]
    date = fm["date"].to_s.strip.presence || (published.to_s.strip if date_like?(published)) || jekyll_date
    address = address_value(fm)

    title_from = if top_heading then :heading
    elsif fm["title"].to_s.strip.present? then :frontmatter
    elsif first_heading(body) then :heading
    else :filename
    end

    FilesImporter::Document.new(
      source_path: source_path,
      format:      :markdown,
      basename:    basename,
      title_from:  title_from,
      title:       fm["title"].to_s.strip.presence || first_heading(body) || humanize(basename),
      slug:        (slug_from(fm["slug"].presence || address) unless home_address?(address)),
      old_paths:   [ address, fm["url"] ].filter_map { |a| old_path(a) }.uniq,
      link_paths:  [ "/#{source_path}" ],
      redirect_from: (Array(fm["redirect_from"]) + Array(fm["aliases"])).map(&:to_s).map(&:strip).reject(&:empty?),
      date:        date,
      date_from:   (:front_matter if date.present?),
      tags:        (normalize_tags(fm["tags"]) + normalize_tags(fm["tag"])).uniq,
      author:      fm["author"].to_s.strip.presence,
      subtitle:    fm["subtitle"].to_s.strip.presence,
      excerpt:     (fm["summary"].presence || fm["excerpt"].presence || fm["description"].presence)&.to_s&.strip,
      body:        body,
      custom:      fm.except(*MAPPED_KEYS).merge(link_post(fm)),
      type_hint:   yes?(fm["page"]) ? "page" : type_hint(fm),
      dated:       date.present?,
      episode_like: episode_like?(source_path, body, fm["audio"], fm["enclosure"]),
      old_site_status: old_site_status(source_path, fm),
      old_home:    home_address?(address),
      menu:        yes?(fm["menu"]),
      template_like: template_dir?(source_path)
    )
  end

  # ── HTML ────────────────────────────────────────────────────────────────
  def parse_html(content, source_path)
    # Strip YAML front matter when present (Jekyll/Hugo HTML pages) so it
    # doesn't end up as text in the converted body.
    html = content.start_with?("---") ? split_frontmatter(content).last : content
    doc = Nokogiri::HTML(html)
    basename = File.basename(source_path, ".*")

    # Prefer the semantic main content; strip chrome before converting so nav
    # links and scripts don't bleed into the body.
    main = doc.at_css("main") || doc.at_css("article") || doc.at_css("body") || doc
    main.css("nav, header, footer, script, style, noscript").remove
    @frame&.strip!(main)

    # The heading at the top of the content is the title as the reader saw
    # it; <title> usually adds the site name ("The Briefcase: About"). It's
    # taken out of the body so it doesn't show twice under Roe's own title.
    page_title = doc.at_css("title")&.text&.squish.presence
    heading = title_heading(main, source_path, page_title)
    heading_text = heading&.text&.squish.presence
    # What the old site called this kind of post (<div class="post audio">,
    # "link-post"), offered in the review; and a title that links to
    # another site makes a link post, its link kept as link:. A title
    # linking to this page's own address (a blog permalink) isn't one.
    markup_classes = heading&.parent&.[]("class").to_s.split
    canonical = canonical_url(doc)
    own_keys = [ canonical, "/#{source_path}" ].compact.map { |a| FilesImporter::FeedDates.key(a) }
    link_url = heading&.css("a[href]")&.map { |a| a["href"].to_s.strip }
                      &.find { |href| href.match?(%r{\Ahttps?://}i) && !own_keys.include?(FilesImporter::FeedDates.key(href)) }
    heading&.remove if heading_text
    title, title_from =
      if heading_text then [ heading_text, :heading ]
      elsif page_title then [ page_title, :page_title ]
      else [ humanize(basename), :filename ]
      end
    date, date_from =
      if (value = meta(doc, property: "article:published_time")) then [ value, :meta ]
      elsif (value = doc.at_css("time[datetime]")&.[]("datetime")&.strip.presence) then [ value, :time ]
      end
    # The date as the page showed it (<h3 class="date">12 Oct 2012</h3>, a
    # "November 11, 2010" heading): used when nothing better says, and
    # taken out of the body either way, as Roe shows the date itself.
    # Content that opens with a heading linking to another of the site's
    # pages is a list of posts (an archive, a category), however short.
    listing = opens_with_entry?(main, source_path)
    if !listing && (shown = page_date(main))
      date, date_from = shown[1], :page unless date
      shown[0].remove
    end
    filed_tags = filed_under_tags(main)

    FilesImporter::Document.new(
      source_path: source_path,
      format:      :html,
      basename:    basename,
      title:       title,
      title_from:  title_from,
      page_title:  page_title,
      slug:        nil,
      old_paths:   [ canonical, "/#{source_path}" ].compact.uniq,
      link_paths:  [],
      redirect_from: [],
      date:        date,
      date_from:   date_from,
      tags:        filed_tags,
      author:      meta(doc, name: "author"),
      subtitle:    nil,
      excerpt:     meta(doc, name: "description"),
      body:        convert_html(main.inner_html),
      custom:      link_url ? { "link" => link_url } : {},
      markup_classes: markup_classes,
      type_hint:   nil,
      dated:       date.present?,
      episode_like: episode_like?(source_path, main.inner_html),
      old_site_status: old_site_status(source_path, {}),
      template_like: template_dir?(source_path) || content.scan(TEMPLATE_TAGS).size >= 3,
      list_page:   listing || nil,
      stub:        stub?(doc, page_title, title) || (main.text.squish.empty? && main.at_css("img, audio, video, iframe, svg").nil?)
    )
  end

  private

  MONTH = "(?:jan|feb|mar|apr|may|jun|jul|aug|sep|sept|oct|nov|dec)[a-z]*\\.?"
  # A date on its own: "12 Oct 2012", "November 11, 2010", "Nov 11th 2010",
  # "2010-11-11", with an optional weekday and "Posted on".
  DATE_TEXT = /\A(?:(?:posted|published)(?: on)?:?\s+|on\s+)?(?:[a-z]+day,?\s+)?(\d{1,2}(?:st|nd|rd|th)?\s+#{MONTH},?\s+\d{4}|#{MONTH}\s+\d{1,2}(?:st|nd|rd|th)?,?\s+\d{4}|\d{4}-\d{2}-\d{2})\z/i
  DATE_CLASS = /date|time|published|posted|meta/i
  DATE_TAGS = "h1, h2, h3, h4, h5, h6, p, div, span, time, small, em, strong".freeze

  # The element near the top of the content that shows only the date, with
  # the date it shows; nil when there isn't one. Searched before the text
  # gets going (the first three paragraphs), so a date in a sentence later
  # on is left alone.
  def page_date(main)
    # Several dates on their own: a list of posts, each with its date. None
    # of them is this page's.
    shown = main.css(DATE_TAGS).count { |node| node.element_children.none? { |c| c.text.squish == node.text.squish } && node.text.squish.match?(DATE_TEXT) }
    return nil if shown > 1

    paragraphs = 0
    main.css(DATE_TAGS).each do |node|
      text = node.text.squish
      next if text.empty?

      if (match = text.match(DATE_TEXT))
        date = (Date.parse(match[1].sub(/(\d)(st|nd|rd|th)/i, "\\1")) rescue nil)
        node = node.parent while node.parent && node.parent != main && node.parent.text.squish == text
        return [ node, date.iso8601 ] if date
      end
      paragraphs += 1 if node.name == "p" && text.split.size > 12
      break if paragraphs >= 3
    end
    nil
  end

  STUB_TITLE = /\A(?:(?:error\s*)?404\b|(?:page|file)?\s*not found|page (?:has )?moved|moved permanently|redirect(?:ing)?\b)/i

  # A page the old site served for a missing address or a move (saved along
  # with the real pages when a site is copied), not content.
  def stub?(doc, page_title, title)
    # Every http-equiv tag: converting the page adds a Content-Type one first.
    return true if doc.css("meta[http-equiv]").any? { |m| m["http-equiv"].to_s.casecmp?("refresh") }

    # "The Briefcase » Page not found": any part of the title.
    [ page_title, title ].compact.flat_map { |text| text.squish.split(/\s+[»«|–—·:\/-]\s+|:\s+/) }
                         .any? { |part| part.strip.match?(STUB_TITLE) }
  end

  # The first heading left (the page's own title is already out) links to
  # another page of the site.
  def opens_with_entry?(main, source_path)
    first = main.css("h1, h2, h3").find { |h| h.text.squish.present? }
    first.present? && first.css("a[href]").any? && links_to_another_page?(first, source_path)
  end

  FILED_UNDER = /\A(?:posted in|filed under|categor(?:y|ies)|tags?|tagged(?: with| as)?)\s*:/i

  # "Posted in: design, education" or "Tags: …" linking to the site's
  # category or tag pages: those are the post's tags. The line comes out of
  # the body.
  def filed_under_tags(main)
    main.css("p, div, span, li, footer").each do |node|
      text = node.text.squish
      next unless text.match?(FILED_UNDER) && text.length < 400
      next if node.element_children.any? { |c| c.text.squish.match?(FILED_UNDER) }

      links = node.css("a").map { |a| a.text.squish }.reject(&:empty?)
      next if links.empty?

      node.remove
      return links.uniq
    end
    []
  end

  # Keys in lowercase (Title: → title). When a file has both (Site: and
  # site:), the first with a value wins.
  def lowercase_keys(fm)
    fm.each_with_object({}) do |(key, value), out|
      k = key.to_s.strip.downcase
      out[k] = value if out[k].blank?
    end
  end

  def yes?(value) = value == true || YES.include?(value.to_s.strip.downcase)
  def no?(value) = value == false || NO.include?(value.to_s.strip.downcase)

  def date_like?(value)
    value.is_a?(Date) || value.is_a?(Time) || value.to_s.match?(/\A\d{4}-\d{2}-\d{2}/)
  end

  # The item's own address: slug/permalink, or Blot's Link: (a name like
  # "info", or "/" for the home page). A Link: that's a web address is a link
  # post's link instead (link_post).
  def address_value(fm)
    link = fm["link"].to_s.strip
    link = nil if link.match?(%r{\A(?:https?:)?//}i)
    (fm["permalink"].presence || link.presence)&.to_s&.strip
  end

  def home_address?(address) = address.to_s.strip == "/"

  # An address as a root path: "info" → "/info"; full URLs kept for
  # ImportAddresses to check against the old site's host.
  def old_path(address)
    text = address.to_s.strip
    return nil if text.empty? || text == "/"
    return text if text.start_with?("/") || text.match?(%r{\Ahttps?://}i)

    "/#{text}"
  end

  # link: https://… is the page a link post points at (kept as a custom
  # field, as the link-post decision is still open).
  def link_post(fm)
    link = fm["link"].to_s.strip
    link.match?(%r{\Ahttps?://}i) ? { "link" => link } : {}
  end

  # Hidden (a _file or a _folder, as Blot and Jekyll treat them) or a draft
  # on the old site (a Drafts folder, Draft: yes, published: no).
  def old_site_status(source_path, fm)
    parts = source_path.split("/")
    return "hidden" if parts.any? { |part| part.start_with?("_") && part != "_posts" }
    return "draft" if parts[0...-1].any? { |dir| dir.casecmp?("drafts") || dir.casecmp?("_drafts") } ||
                      yes?(fm["draft"]) || no?(fm["published"])

    nil
  end

  def template_dir?(source_path)
    source_path.split("/")[0...-1].any? { |dir| TEMPLATE_DIRS.include?(dir.downcase) }
  end

  # A heading as a title: its link text, without the Markdown link.
  def plain_heading(text)
    text.to_s.gsub(/!?\[([^\]]*)\]\([^)]*\)/, "\\1").gsub(/[*_`]/, "").squish
  end

  # The page's own <h1>: the first whose words are in the <title>, or else
  # the first, when it opens the content (no paragraph text before it). A
  # page with several <h1>s (a list of episodes) uses the first.
  # Not an <h1> that links to another page of the site (the post's title or
  # its » permalink): that's an entry in a list of posts, as on a home page,
  # not this page's title.
  def title_heading(main, source_path, page_title)
    headings = main.css("h1").reject { |h| h.text.squish.empty? || links_to_another_page?(h, source_path) }
    named = headings.find { |h| page_title.to_s.downcase.include?(h.text.squish.downcase) }
    return named if named

    heading = headings.first
    return nil if heading.nil? || heading != main.at_css("h1")
    return nil if main.css("p").any? { |p| (p <=> heading).negative? && p.text.strip.present? }

    heading
  end

  def links_to_another_page?(heading, source_path)
    own_slug = own_page_slug(source_path)
    heading.css("a[href]").any? do |link|
      href = link["href"].to_s.strip
      next false if href.match?(%r{\A[a-z][a-z0-9+.-]*:|\A//}i) || href.start_with?("#")

      target = href.split(/[?#]/).first.to_s.sub(%r{\A\./}, "").delete_prefix("/").chomp("/")
      target_slug = target.empty? ? "" : own_page_slug(target)
      target_slug != own_slug
    end
  end

  def own_page_slug(path)
    base = File.basename(path, ".*")
    return base unless base == "index"

    dir = File.dirname(path)
    dir == "." ? "" : File.basename(dir)
  end

  # A permalink is an address (/2019/05/my-post/); the name Roe uses is its
  # last part.
  def slug_from(value)
    text = value.to_s.strip
    return nil if text.empty?
    return text unless text.include?("/")

    File.basename(text.split(/[?#]/).first.to_s.chomp("/"), ".*").presence
  end

  # The address the page said it lived at.
  def canonical_url(doc)
    (doc.at_css("link[rel=canonical]")&.[]("href") || meta(doc, property: "og:url"))&.strip.presence
  end

  def convert_html(html)
    (@converter || HtmlToMarkdown.for(html)).convert(html).to_s.strip
  end

  # Flags files that look like podcast episodes (an <audio> element or a link
  # to an audio file, or an audio/podcast folder) so the review can suggest
  # importing them via Feed Imports instead of as articles/pages.
  def episode_like?(source_path, *texts)
    dirs = File.dirname(source_path).split("/").map(&:downcase)
    return true if (dirs & EPISODE_DIRS).any?
    texts.map { |t| without_code(t) }.any? { |t| t.match?(/<audio\b/i) || t.match?(AUDIO_LINK) }
  end

  # Text without code (fenced, inline, <pre>/<code>): a tool's docs show
  # audio.mp3 in examples, which isn't audio on the page.
  def without_code(text)
    text.to_s.gsub(/^(```|~~~).*?^\1/m, "").gsub(/`[^`\n]*`/, "").gsub(%r{<(pre|code)\b.*?</\1>}mi, "")
  end

  def split_frontmatter(content)
    if content =~ /\A\s*---\s*\n(.*?)\n---\s*\n?(.*)\z/m
      parsed = YAML.safe_load($1, permitted_classes: [ Date, Time ]) rescue nil
      fm = parsed.is_a?(Hash) ? parsed.transform_keys(&:to_s) : {}
      [ fm, $2 ]
    else
      bare_metadata(content) || [ {}, content ]
    end
  end

  BARE_LINE = /\A([A-Za-z][\w -]{0,40}):[ \t]*(.*)\z/

  # Blot's other form: Key: value lines opening the file, then a blank line,
  # with no --- around them. Only when every opening line is one and a key
  # is one Roe knows, so a body starting "Note: …" stays body.
  def bare_metadata(content)
    head, body = content.sub(/\A\s*\n/, "").split(/\r?\n[ \t]*\r?\n/, 2)
    lines = head.to_s.lines.map(&:chomp)
    return nil if body.nil? || lines.empty? || lines.any? { |line| !line.match?(BARE_LINE) }

    fm = lines.to_h { |line| line.match(BARE_LINE).captures.map(&:strip) }
    return nil unless fm.keys.any? { |key| MAPPED_KEYS.include?(key.downcase) }

    [ fm, body ]
  end

  def type_hint(fm)
    value = (fm["type"].presence || fm["layout"].presence).to_s.downcase
    return "post" if %w[post posts article articles episode].include?(value)
    return "page" if value == "page"
    nil
  end

  # A list, or a string: comma-separated when it has commas (Blot's
  # "country music, live"), else space-separated (Jekyll's "ruby rails").
  def normalize_tags(value)
    case value
    when Array then value.map { |t| t.to_s.strip }.reject(&:empty?)
    when String then value.split(value.include?(",") ? /\s*,\s*/ : /\s+/).map(&:strip).reject(&:empty?)
    else []
    end
  end

  def first_heading(body)
    heading = body.to_s[/^\#{1,6}\s+(.+)$/, 1]
    heading && plain_heading(heading).presence
  end

  def humanize(basename)
    basename.to_s.sub(JEKYLL_DATE, "").tr("-_", "  ").strip.split.map(&:capitalize).join(" ")
  end

  def meta(doc, name: nil, property: nil)
    selector = name ? "meta[name='#{name}']" : "meta[property='#{property}']"
    doc.at_css(selector)&.[]("content")&.strip.presence
  end
end
