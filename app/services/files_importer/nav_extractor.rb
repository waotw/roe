# Finds the site's primary <nav> in an imported set of HTML files. A full HTML
# site repeats the same nav on every page, so we collect every <nav>'s link
# set, dedupe identical ones, prefer the home/index page, and return the most
# common one. Each nav's descendant <a href> links are collected (ignoring the
# structural noise), so both a simple <ul> nav and a deeply-nested one work.
class FilesImporter::NavExtractor
  # place: where it sat on the old site, "header" or "sidebar", which the
  # review suggests as where it goes.
  # side: when place == "sidebar", "left" or "right" deduced from CSS/DOM.
  Nav = Struct.new(:links, :sources, :place, :side, keyword_init: true)

  def self.extract(root)
    new(root).extract
  end

  def initialize(root)
    @root = File.expand_path(root)
  end

  # The primary nav (links + the files it appeared in), or nil when none found.
  def extract
    tally = {}
    html_files.each do |path|
      rel = relative(path)
      link_sets(path).each do |links, place, side|
        next if links.empty?
        key = links.map { |l| "#{l[:text]}|#{l[:href]}" }.join("\n")
        entry = (tally[key] ||= { links: links, sources: [], score: 0, place: place, side: side })
        entry[:sources] << rel
        entry[:score] += index_like?(rel) ? 100 : 1
        entry[:side] = side if side && entry[:side].nil?
      end
    end
    return nil if tally.empty?

    best = tally.values.max_by { |e| e[:score] }
    Nav.new(links: best[:links], sources: best[:sources].uniq, place: best[:place], side: best[:side] || "left")
  end

  private

  def html_files
    Dir.glob(File.join(@root, "**", "*"), File::FNM_DOTMATCH)
       .reject { |p| (p.split(File::SEPARATOR) & FilesImporter::Runner::IGNORE_DIRS).any? }
       .select { |p| File.file?(p) && %w[.html .htm].include?(File.extname(p).downcase) }
  end

  def link_sets(path)
    doc = Nokogiri::HTML(File.read(path, encoding: "UTF-8", invalid: :replace, undef: :replace))
    inline_css = doc.css("style").map(&:text).join("\n")
    doc.css("nav").map do |nav|
      links = nav.css("a[href]").filter_map do |a|
        text = a.text.strip.gsub(/\s+/, " ")
        href = a["href"].to_s.strip
        next if text.empty? || href.empty? || href.start_with?("#", "javascript:")
        { text: text, href: href }
      end
      place, container = place_of(nav)
      side = place == "sidebar" ? detect_sidebar_side(doc, container, inline_css) : "left"
      [ links, place, side ]
    end
  rescue StandardError
    []
  end

  SIDEBAR = /\b(?:sidebar|side-bar|aside)\b/i
  RIGHT_HINT = /\b(?:right[-_]?sidebar|sidebar[-_]?right|nav[-_]?right|right[-_]?col|col[-_]?right|aside[-_]?right)\b/i
  LEFT_HINT  = /\b(?:left[-_]?sidebar|sidebar[-_]?left|nav[-_]?left|left[-_]?col|col[-_]?left|aside[-_]?left)\b/i

  # A nav inside <aside> or a box named sidebar is a sidebar; anything else
  # (in <header>, at the top) is the header.
  def place_of(nav)
    nav.ancestors.each do |node|
      next unless node.element?
      return [ "sidebar", node ] if node.name == "aside" || "#{node['id']} #{node['class']}".match?(SIDEBAR)
      return [ "header", node ] if node.name == "header"
    end
    [ "header", nav ]
  end

  # Deduce whether a sidebar sat on the "left" or "right" using CSS rules
  # (inline style, <style>, and bundled .css), class/id hints, and DOM order
  # relative to <main> / <article>. Defaults to "left" when unsure.
  def detect_sidebar_side(doc, container, inline_css)
    return "left" unless container

    css = "#{bundled_css}\n#{inline_css}"
    from_css = side_from_css(container, css)
    return from_css if from_css

    tokens = "#{container['id']} #{container['class']}"
    return "right" if tokens.match?(RIGHT_HINT)
    return "left"  if tokens.match?(LEFT_HINT)

    side_from_dom_order(doc, container) || "left"
  end

  def side_from_css(container, css)
    rules = css_rules(css)
    own = declarations_for(container, rules, sidebar_targets(container))

    return "right" if own.match?(/float\s*:\s*right\b/i)
    return "left"  if own.match?(/float\s*:\s*left\b/i)

    if own.match?(/position\s*:\s*(?:fixed|absolute|sticky)\b/i)
      has_right = own.match?(/(?:^|[;\s])right\s*:\s*0(?:px|rem|em|%)?\b/i)
      has_left  = own.match?(/(?:^|[;\s])left\s*:\s*0(?:px|rem|em|%)?\b/i)
      return "right" if has_right && !has_left
      return "left"  if has_left && !has_right
    end

    parent = container.parent
    return nil unless parent&.element?

    around = declarations_for(parent, rules, all_targets(parent))
    side_from_grid_areas(own, around) || side_from_flex(own, around, parent, container)
  end

  # `grid-template-areas: "content sidebar"` on the wrapper, `grid-area:
  # sidebar` on the box: the box's column in the first row says the side.
  def side_from_grid_areas(own, around)
    area = own[/grid-area\s*:\s*([\w-]+)/i, 1]
    row = around[/grid-template-areas\s*:\s*["']([^"']+)["']/i, 1]
    return nil unless area && row

    columns = row.split
    return nil unless columns.size > 1 && columns.include?(area)
    return "left"  if columns.first == area && columns.last != area
    return "right" if columns.last == area && columns.first != area
    nil
  end

  # A flex row lays boxes out in document order unless `order:` or
  # `row-reverse` says otherwise, so those turn the DOM-order answer around.
  def side_from_flex(own, around, parent, container)
    return nil unless around.match?(/display\s*:\s*(?:inline-)?flex\b/i) || around.match?(/flex-direction/i)

    order = own[/(?:^|[;\s])order\s*:\s*(-?\d+)/i, 1]&.to_i
    return "right" if order&.positive?
    return "left"  if order&.negative?

    before = parent.element_children.index(container)&.zero?
    side = before ? "left" : "right"
    if around.match?(/flex-direction\s*:\s*row-reverse\b/i)
      side == "left" ? "right" : "left"
    elsif parent.element_children.size > 1
      side
    end
  end

  # Every declaration that applies to a node: its style attribute, then any
  # top-level rule whose subject (the last part of the selector) names it.
  # Rules inside @media are left out — a phone layout stacks the sidebar.
  def declarations_for(node, rules, targets)
    decls = +""
    decls << ";#{node['style']}" if node["style"].present?
    return decls if targets.empty?

    rules.each do |selectors, body|
      decls << ";#{body}" if selectors.any? { |s| subject_matches?(s, targets) }
    end
    decls
  end

  def subject_matches?(selector, targets)
    subject = selector.split(/\s*[>+~]\s*|\s+/).last.to_s
    targets.any? do |t|
      if t.start_with?(".", "#")
        subject.match?(/#{Regexp.escape(t)}(?![\w-])/)
      else
        subject.match?(/\A#{Regexp.escape(t)}(?![\w-])/i)
      end
    end
  end

  def sidebar_targets(node)
    targets = []
    targets << node.name if node.name == "aside"
    targets << "##{node['id']}" if node["id"].present?
    node["class"].to_s.split.each { |c| targets << ".#{c}" if c.match?(SIDEBAR) }
    targets
  end

  def all_targets(node)
    targets = []
    targets << node.name if %w[main body].include?(node.name)
    targets << "##{node['id']}" if node["id"].present?
    node["class"].to_s.split.each { |c| targets << ".#{c}" }
    targets
  end

  def css_rules(css)
    @css_rules ||= {}
    @css_rules[css.hash] ||= begin
      flat = without_at_blocks(css.gsub(%r{/\*.*?\*/}m, ""))
      flat.scan(/([^{}]+)\{([^{}]*)\}/m).map do |sel_str, body|
        [ sel_str.split(",").map { |s| s.strip.gsub(/\s+/, " ") }.reject(&:empty?), body ]
      end
    end
  end

  def without_at_blocks(css)
    out = +""
    depth = 0
    skipping = false
    css.scan(/@[^{;]*[{;]|[{}]|[^@{}]+|@/) do |tok|
      if !skipping && tok.start_with?("@") && tok.end_with?("{")
        skipping = true
        depth = 1
      elsif skipping
        depth += 1 if tok == "{"
        depth -= 1 if tok == "}"
        skipping = false if depth.zero?
      elsif !(tok.start_with?("@") && tok.end_with?(";"))
        out << tok
      end
    end
    out
  end

  def side_from_dom_order(doc, container)
    main = doc.at_css("main, article, #main, #content, .content, .main")
    return nil unless main
    return nil if main == container || container.ancestors.include?(main) || main.ancestors.include?(container)

    # Compare document order by walking elements in tree order
    doc.css("*").each do |el|
      return "left"  if el == container
      return "right" if el == main
    end
    nil
  end

  def bundled_css
    @bundled_css ||= Dir.glob(File.join(@root, "**", "*.css"), File::FNM_CASEFOLD)
                        .reject { |p| (p.split(File::SEPARATOR) & FilesImporter::Runner::IGNORE_DIRS).any? }
                        .select { |p| File.file?(p) }
                        .map { |p| File.read(p, encoding: "UTF-8", invalid: :replace, undef: :replace) }
                        .join("\n")
  end

  def index_like?(rel)
    %w[index home default].include?(File.basename(rel, ".*").downcase)
  end

  def relative(path)
    Pathname.new(File.expand_path(path)).relative_path_from(Pathname.new(@root)).to_s
  end
end
