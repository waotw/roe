require "yaml"

# Parses a single markdown or HTML file into a normalized FilesImporter::Document.
# Pure: string (+ its source path) in, Document out. No writing, no DB.
class FilesImporter::Parser
  MARKDOWN_EXTS = %w[.md .markdown .mdown].freeze
  HTML_EXTS     = %w[.html .htm].freeze

  # Frontmatter keys Roe maps to first-class fields; everything else is kept
  # as a custom field.
  MAPPED_KEYS = %w[
    title date slug permalink url tags author subtitle
    summary excerpt description layout type status published draft
    redirect_from aliases
  ].freeze

  JEKYLL_DATE = /\A(\d{4}-\d{2}-\d{2})-/
  AUDIO_LINK  = /\.(?:mp3|m4a|m4b|aac|wav|ogg|oga|opus|flac)(?![a-z0-9])/i
  EPISODE_DIRS = %w[audio podcast podcasts episode episodes].freeze

  # converter: nil picks one per file (HtmlToMarkdown.for), so a saved
  # Substack page still gets Substack's rules and everything else the
  # general ones.
  def initialize(converter: nil)
    @converter = converter
  end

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
    fm, body = split_frontmatter(content)
    body = body.to_s.strip
    # No title in the front matter and a "# Title" opening the file: that's
    # the title, so it comes out of the body rather than showing twice.
    if fm["title"].to_s.strip.empty? && (top = body[/\A# +(.+)$/, 1])
      fm = fm.merge("title" => top.strip)
      body = body.sub(/\A# +.+$/, "").strip
      top_heading = true
    end
    basename = File.basename(source_path, ".*")
    jekyll_date = basename[JEKYLL_DATE, 1]
    date = fm["date"].to_s.strip.presence || jekyll_date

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
      slug:        slug_from(fm["slug"].presence || fm["permalink"].presence),
      old_paths:   [ fm["permalink"], fm["url"] ].map(&:to_s).select { |a| a.start_with?("/") || a.match?(%r{\Ahttps?://}i) },
      link_paths:  [ "/#{source_path}" ],
      redirect_from: (Array(fm["redirect_from"]) + Array(fm["aliases"])).map(&:to_s).map(&:strip).reject(&:empty?),
      date:        date,
      tags:        normalize_tags(fm["tags"]),
      author:      fm["author"].to_s.strip.presence,
      subtitle:    fm["subtitle"].to_s.strip.presence,
      excerpt:     (fm["summary"].presence || fm["excerpt"].presence || fm["description"].presence)&.to_s&.strip,
      body:        body,
      custom:      fm.except(*MAPPED_KEYS),
      type_hint:   type_hint(fm),
      dated:       date.present?,
      episode_like: episode_like?(source_path, body, fm["audio"], fm["enclosure"])
    )
  end

  # ── HTML ────────────────────────────────────────────────────────────────
  def parse_html(content, source_path)
    doc = Nokogiri::HTML(content)
    basename = File.basename(source_path, ".*")

    # Prefer the semantic main content; strip chrome before converting so nav
    # links and scripts don't bleed into the body.
    main = doc.at_css("main") || doc.at_css("article") || doc.at_css("body") || doc
    main.css("nav, header, footer, script, style, noscript").remove

    # The heading at the top of the content is the title as the reader saw
    # it; <title> usually adds the site name ("The Briefcase: About"). It's
    # taken out of the body so it doesn't show twice under Roe's own title.
    page_title = doc.at_css("title")&.text&.squish.presence
    heading = title_heading(main, source_path, page_title)
    heading_text = heading&.text&.squish.presence
    heading&.remove if heading_text
    title, title_from =
      if heading_text then [ heading_text, :heading ]
      elsif page_title then [ page_title, :page_title ]
      else [ humanize(basename), :filename ]
      end
    date  = meta(doc, property: "article:published_time") ||
            doc.at_css("time[datetime]")&.[]("datetime")&.strip.presence

    FilesImporter::Document.new(
      source_path: source_path,
      format:      :html,
      basename:    basename,
      title:       title,
      title_from:  title_from,
      page_title:  page_title,
      slug:        nil,
      old_paths:   [ canonical_url(doc), "/#{source_path}" ].compact.uniq,
      link_paths:  [],
      redirect_from: [],
      date:        date,
      tags:        [],
      author:      meta(doc, name: "author"),
      subtitle:    nil,
      excerpt:     meta(doc, name: "description"),
      body:        convert_html(main.inner_html),
      custom:      {},
      type_hint:   nil,
      dated:       date.present?,
      episode_like: episode_like?(source_path, content)
    )
  end

  private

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
    texts.any? { |t| t.to_s.match?(/<audio\b/i) || t.to_s.match?(AUDIO_LINK) }
  end

  def split_frontmatter(content)
    if content =~ /\A\s*---\s*\n(.*?)\n---\s*\n?(.*)\z/m
      parsed = YAML.safe_load($1, permitted_classes: [ Date, Time ]) rescue nil
      fm = parsed.is_a?(Hash) ? parsed.transform_keys(&:to_s) : {}
      [ fm, $2 ]
    else
      [ {}, content ]
    end
  end

  def type_hint(fm)
    value = (fm["type"].presence || fm["layout"].presence).to_s.downcase
    return "post" if %w[post posts article articles episode].include?(value)
    return "page" if value == "page"
    nil
  end

  def normalize_tags(value)
    case value
    when Array then value.map { |t| t.to_s.strip }.reject(&:empty?)
    when String then value.split(/[,\s]+/).map(&:strip).reject(&:empty?)
    else []
    end
  end

  def first_heading(body)
    body.to_s[/^\#{1,6}\s+(.+)$/, 1]&.strip
  end

  def humanize(basename)
    basename.to_s.sub(JEKYLL_DATE, "").tr("-_", "  ").strip.split.map(&:capitalize).join(" ")
  end

  def meta(doc, name: nil, property: nil)
    selector = name ? "meta[name='#{name}']" : "meta[property='#{property}']"
    doc.at_css(selector)&.[]("content")&.strip.presence
  end
end
