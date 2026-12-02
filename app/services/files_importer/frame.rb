require "nokogiri"

# A site's frame: the parts of its pages that repeat on most of them (a
# sidebar of widgets, an "about this site" box, a notice at the top), found by
# comparing the pages. Themes without <header>/<nav>/<footer>/<main> (most
# older WordPress and hand-made sites) leave these in the content, so every
# imported post would carry them. Text in the frame is taken out of each
# page before it's converted.
#
# A block counts when its whole text appears on at least half the pages (and
# at least MIN_PAGES), so a post's own words, which appear on the post and
# maybe an archive or two, never do.
class FilesImporter::Frame
  MIN_PAGES = 3
  SHARE     = 0.5
  BLOCKS    = "div, aside, section, ul, ol, dl, p, h1, h2, h3, h4, h5, h6, table, form, blockquote, address".freeze
  # Shown in the review, longest first.
  EXAMPLES  = 4

  attr_reader :page_count

  # html_paths: absolute paths of the site's HTML pages.
  def self.build(html_paths)
    counts = Hash.new(0)
    html_paths.each do |path|
      body = body_of(File.read(path))
      next unless body

      body.css(BLOCKS).filter_map { |node| key(node) }.uniq.each { |text| counts[text] += 1 }
    rescue StandardError => e
      Rails.logger.warn "[FilesImporter::Frame] #{path}: #{e.message}"
    end
    needed = [ MIN_PAGES, (html_paths.size * SHARE).ceil ].max
    new(counts.select { |_, n| n >= needed }.keys.to_set, html_paths.size)
  end

  def self.body_of(html)
    doc = Nokogiri::HTML(html.sub(/\A---\s*\n.*?\n---\s*\n/m, ""))
    body = doc.at_css("body") || doc
    body.css("script, style, noscript, template").remove
    body
  end

  def self.key(node)
    text = node.text.squish
    text.empty? ? nil : text
  end

  def self.none = new(Set.new, 0)

  def initialize(texts, page_count)
    @texts = texts
    @page_count = page_count
    @removed = Hash.new(0)
  end

  def empty? = @texts.empty?

  # Take the frame out of a page's content. Only the outermost repeated
  # block goes (its insides go with it).
  def strip!(node)
    return node if empty?

    node.css(BLOCKS).each do |block|
      next if block.parent.nil? || block.ancestors.any? { |a| a.respond_to?(:[]) && a["data-frame"] }

      text = self.class.key(block)
      next unless text && @texts.include?(text)

      block["data-frame"] = "1"
    end
    node.css("[data-frame]").each do |block|
      @removed[self.class.key(block)] += 1
      block.remove
    end
    node
  end

  # What was taken out, for the review: the longest pieces, shortened.
  def examples
    @removed.keys.sort_by { |text| -text.length }.first(EXAMPLES).map { |text| text.truncate(90) }
  end

  def removed? = @removed.any?
end
