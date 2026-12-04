# frozen_string_literal: true

# Turns the HTML of a post or page from another tool into Roe Markdown. The
# general rules every importer shares: headings, paragraphs, emphasis, links,
# lists, quotes, code, images. A source with markup of its own adds its rules
# on top in a subclass (SubstackImporter::Converter), through the hooks:
#
#   special_element(node)  markup of the source's own; nil to fall through
#   rewrite_url(href)      links that point back at the old site
#   image_attributes(node) where the source keeps an image's src and alt
#   before_convert(doc) / after_convert(markdown)
#
# Pick the converter for some HTML with HtmlToMarkdown.for(html).
class HtmlToMarkdown
  # The converter for a piece of HTML: Substack's when the HTML carries
  # Substack's markup (a Substack feed, a saved Substack page), else this.
  def self.for(html)
    if SubstackImporter::Converter.substack_html?(html)
      SubstackImporter::Converter.new(insert_paywalls: false)
    else
      new
    end
  end

  def initialize
    @images = []
  end

  def convert(html)
    return "" if html.nil? || html.empty?

    @images = []
    doc = Nokogiri::HTML.fragment(html)
    before_convert(doc)

    markdown = cleanup(process_node(doc))
    after_convert(markdown).strip
  end

  # Every image met during the last convert: [{ src:, alt: }, ...]
  def collected_images
    @images
  end

  private

  # ── Hooks ────────────────────────────────────────────────────────────────

  def special_element(_node) = nil
  def rewrite_url(href) = href
  def before_convert(_doc) = nil
  def after_convert(markdown) = markdown

  def image_attributes(node)
    [ node["src"].to_s, node["alt"].to_s.strip ]
  end

  # ── Walking the tree ─────────────────────────────────────────────────────

  def process_node(node, depth: 0)
    return "" if node.nil?

    case node
    when Nokogiri::XML::DocumentFragment, Nokogiri::XML::Element
      process_element(node, depth: depth)
    when Nokogiri::XML::Text
      process_text(node)
    when Nokogiri::XML::NodeSet
      node.map { |child| process_node(child, depth: depth) }.join
    else
      ""
    end
  end

  def process_element(node, depth: 0)
    result = special_element(node)
    return result if result

    case node.name.downcase
    when "h1" then "# #{heading_text(node)}\n\n"
    when "h2" then "## #{heading_text(node)}\n\n"
    when "h3" then "### #{heading_text(node)}\n\n"
    when "h4" then "#### #{heading_text(node)}\n\n"
    when "h5" then "##### #{heading_text(node)}\n\n"
    when "h6" then "###### #{heading_text(node)}\n\n"
    when "p"
      text = process_children(node, depth: depth).strip
      text.empty? ? "" : "#{text}\n\n"
    when "br" then "\n"
    when "strong", "b"
      wrap_emphasis(process_children(node, depth: depth), "**")
    when "em", "i"
      wrap_emphasis(process_children(node, depth: depth), "*")
    when "s", "del"
      wrap_emphasis(process_children(node, depth: depth), "~~")
    when "a"
      process_link(node, depth: depth)
    when "ul"
      process_list(node, ordered: false, depth: depth)
    when "ol"
      process_list(node, ordered: true, depth: depth)
    when "li"
      process_children(node, depth: depth)
    when "blockquote"
      process_blockquote(node, depth: depth)
    when "pre"
      process_code_block(node)
    when "code"
      if node.parent&.name&.downcase == "pre"
        process_children(node, depth: depth)
      else
        "`#{inner_text(node)}`"
      end
    when "hr" then "---\n\n"
    when "audio", "video"
      process_media(node)
    when "iframe"
      process_iframe(node)
    when "img"
      process_image(node)
    when "figure"
      process_figure(node, depth: depth)
    when "figcaption"
      ""
    when "div", "section", "article", "main", "header", "footer", "aside", "details"
      process_block(node, depth: depth)
    when "span", "picture", "source"
      process_children(node, depth: depth)
    when "script", "style", "noscript"
      ""
    else
      process_children(node, depth: depth)
    end
  end

  # A box of other content (<div>, <section>, …) is its own block: kept apart
  # from what's around it, as a browser shows it. Without this, a <div>
  # ending in a bare link ran into the next one ("[more](/x)# Next post").
  def process_block(node, depth: 0)
    text = process_children(node, depth: depth)
    return text unless browser_whitespace?

    text.strip.empty? ? "" : "\n\n#{text.strip}\n\n"
  end

  # Headings are one line, however the HTML wraps them, and keep their
  # links and emphasis (a link post's title is its link).
  def heading_text(node)
    browser_whitespace? ? process_children(node).squish : inner_text(node)
  end

  # Whitespace handled the way a browser does (process_text, process_block).
  # A source whose HTML is never indented can keep its text as written.
  def browser_whitespace? = true

  # Elements a browser lays out as blocks. Whitespace next to them is only
  # the HTML's indentation, never a space in the text.
  BLOCK_TAGS = %w[
    address article aside audio blockquote body br dd details div dl dt
    fieldset figcaption figure footer form h1 h2 h3 h4 h5 h6 header hr iframe
    li main nav ol p pre section summary table tbody td tfoot th thead tr ul
    video
  ].to_set.freeze

  # Text the way a browser shows it: runs of spaces and newlines are one
  # space, and the indentation around blocks goes. Kept as written, HTML's
  # indentation became Markdown code blocks (four leading spaces).
  def process_text(node)
    return node.text unless browser_whitespace?

    text = node.text.gsub(/[ \t\r\n\f]+/, " ")
    text = text.lstrip if block_edge?(node.previous_sibling, node.parent)
    text = text.rstrip if block_edge?(node.next_sibling, node.parent)
    text
  end

  # Is this side of a text node a block boundary? A neighbouring block, or no
  # neighbour inside a block (or at the top). No neighbour inside an inline
  # element isn't: `a<em> b</em>` keeps its space.
  def block_edge?(sibling, parent)
    return block?(sibling) if sibling

    parent.nil? || parent.is_a?(Nokogiri::XML::DocumentFragment) || parent.is_a?(Nokogiri::XML::Document) || block?(parent)
  end

  def block?(node)
    node.element? && BLOCK_TAGS.include?(node.name.downcase)
  end

  def process_children(node, depth: 0)
    node.children.map { |child| process_node(child, depth: depth) }.join
  end

  def inner_text(node)
    node.inner_text.strip
  end

  # ── Elements ─────────────────────────────────────────────────────────────

  def process_link(node, depth: 0)
    format_link(rewrite_url(node["href"].to_s), process_children(node, depth: depth).strip)
  end

  def format_link(href, text)
    return href if text.empty?
    return text if href.empty?

    "[#{text}](#{href})"
  end

  def process_list(node, ordered:, depth:)
    items = node.css("> li")
    lines = items.each_with_index.map do |li, i|
      prefix = ordered ? "#{i + 1}." : "-"
      content = process_children(li, depth: depth + 1).strip
      "#{prefix} #{indent_continuation(content, prefix.length + 1)}"
    end

    "#{lines.join("\n")}\n\n"
  end

  # Indent every line of a list item's content after the first by the marker
  # width (e.g. 2 for "- ", 3 for "1. "). Block-level children — blockquotes,
  # nested lists, second paragraphs — must be indented to stay part of the
  # item; at column 0 they terminate the list (and can even swallow the next
  # item as plain text). Blank lines stay empty so paragraph/blockquote
  # separators survive.
  def indent_continuation(content, width)
    pad = " " * width
    content.split("\n", -1).each_with_index.map do |line, idx|
      idx.zero? || line.empty? ? line : "#{pad}#{line}"
    end.join("\n")
  end

  def process_blockquote(node, depth: 0)
    text = process_children(node, depth: depth).strip
    quoted = text.split("\n").map { |line| "> #{line}" }.join("\n")

    "#{quoted}\n\n"
  end

  def process_code_block(node)
    code = node.at_css("code")
    lang = ""

    if code
      lang_match = code["class"].to_s.match(/language-(\w+)/)
      lang = lang_match[1] if lang_match
      text = code.inner_text
    else
      text = node.inner_text
    end

    "```#{lang}\n#{text}\n```\n\n"
  end

  def process_image(node)
    src, alt = image_attributes(node)
    return "" if src.empty?

    @images << { src: src, alt: alt }

    "![#{alt}](#{src})\n\n"
  end

  # <audio> and <video>: ![label](file), which Roe plays with its own player.
  # A file Roe can't tell is audio or video (no extension it knows) becomes a
  # plain link, so it isn't lost.
  def process_media(node)
    src = absolute_src(node["src"].presence || node.at_css("source[src]")&.[]("src"))
    return "" if src.blank?

    label = (node["title"].presence || node["aria-label"].presence).to_s.strip
    extension = begin
      File.extname(URI.parse(src).path.to_s).downcase
    rescue URI::InvalidURIError
      File.extname(src.split(/[?#]/, 2).first.to_s).downcase
    end
    known = HasMarkdownExtensions::AUDIO_EMBED_EXTENSIONS + HasMarkdownExtensions::VIDEO_EMBED_EXTENSIONS
    return "![#{label}](#{src})\n\n" if known.include?(extension)

    "[#{label.presence || node.name.capitalize}](#{src})\n\n"
  end

  # An embedded YouTube video becomes ![title](link), which Roe plays. Any
  # other embed (a map, a form, another player) becomes a link to it.
  def process_iframe(node)
    src = absolute_src(node["src"])
    return "" unless src.to_s.match?(%r{\Ahttps?://}i)

    title = node["title"].to_s.strip
    return "![#{title}](#{src})\n\n" if VideoEmbed.for(src)

    "[#{title.presence || URI.parse(src).host}](#{src})\n\n"
  rescue URI::InvalidURIError
    ""
  end

  # Embeds often leave out the scheme (//www.youtube.com/embed/…).
  def absolute_src(src)
    src = src.to_s.strip
    src.start_with?("//") ? "https:#{src}" : src
  end

  def process_figure(node, depth: 0)
    img = node.at_css("img")
    figcaption = node.at_css("figcaption")

    parts = []
    if img
      parts << process_image(img)
    else
      body = process_children(node, depth: depth).strip
      parts << body unless body.empty?
    end

    if figcaption
      caption = figcaption.inner_text.strip
      parts << caption unless caption.empty?
    end

    "#{parts.join("\n\n")}\n\n"
  end

  # Wrap inline emphasis content (bold/italic/strikethrough) so that any
  # leading or trailing spaces/tabs end up *outside* the markdown
  # delimiters. HTML often has e.g. `<strong>foo </strong>`, which would
  # naively become `**foo **` — and CommonMark rejects that as bold because
  # the closing `**` is preceded by whitespace. Moving the space outside
  # (`**foo** `) renders correctly. Restricted to spaces/tabs (not all
  # whitespace) so multi-line content isn't reflowed across newlines.
  def wrap_emphasis(text, marker)
    return "" if text.nil?
    return text if text.strip.empty?

    leading = text[/\A[ \t]*/]
    trailing = text[/[ \t]*\z/]
    "#{leading}#{marker}#{text.strip}#{marker}#{trailing}"
  end

  def cleanup(text)
    text
      .gsub(/\n{3,}/, "\n\n")
      .gsub(/ +\n/, "\n")
      .strip
  end
end
