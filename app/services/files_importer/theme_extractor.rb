require "nokogiri"

# Extracts global visual tokens (colors, fonts, text sizes, widths, and dark
# mode overrides) from an imported site's .css files and HTML <style> blocks.
# Works whether or not the imported CSS uses custom properties (--vars): any
# :root custom properties are resolved first, then standard element/class
# selectors (body, html, h1/h2, a, code/pre, hr/blockquote, main/.container,
# aside/.sidebar) are mapped onto Roe's theme variables.
#
# Beyond those, it looks for the site's own look (add_accent_tokens): the
# colour it uses most that isn't a grey (its accent), the logo's colour, and
# how links in posts are marked — underline or highlighter colour and size,
# hover background, blockquote rule. Roe's default theme has no variables for
# some of these, so FilesImporter::ThemeWriter adds them, with the rules that
# use them, to the starter theme only (EXTRA_TOKENS).
class FilesImporter::ThemeExtractor
  # palette: the site's colours, most used first —
  # [{ color: "#a8e7ff", uses: 14, where: [".logo a", ...] }] (where: the first
  # PALETTE_WHERE selectors that use it)
  Theme = Struct.new(:tokens, :dark_tokens, :sources, :font_links, :palette, keyword_init: true) do
    def empty?
      tokens.empty? && dark_tokens.empty?
    end

    # The reviewer's choice of colour per variable ({ "--color-link" => "#323131" },
    # blank for Roe's default) replaces what was detected. Variables left out
    # keep the detected colour; values that aren't a plain colour are ignored.
    def with_colors(choices)
      return self if choices.blank?

      chosen = tokens.dup
      choices.to_h.each do |var, value|
        var = var.to_s
        next unless var.start_with?("--color-")

        value = value.to_s.strip
        if value.empty?
          chosen.delete(var)
          chosen.delete("--link-underline-size") if var == "--color-link-underline"
          chosen.delete("--link-underline-style") if var == "--color-link-underline"
        elsif value.match?(COLOR_VALUE)
          chosen[var] = value
        end
      end
      dup.tap { |t| t.tokens = chosen }
    end

    def color_tokens
      tokens.select { |k, _| k.start_with?("--color-") }
    end

    def font_tokens
      tokens.select { |k, _| k.start_with?("--font-") }
    end

    def size_tokens
      tokens.select { |k, _| k.start_with?("--text-", "--container-", "--sidebar-") }
    end
  end

  IGNORE_CSS = /\A(?:normalize|reset|sanitize|bootstrap|tailwind|prism|highlight|hljs|font-?awesome|bulma|foundation|milligram|skeleton|pure|mediaelement\w*|jquery\w*|slick|swiper|fancybox|lightbox|magnific\w*|plyr|video-?js)(?:[.-].*)?\.css\z/i
  SKIP_VALUES = /\A(?:inherit|initial|unset|revert|none|auto|transparent|currentcolor|normal)\z/i

  HEX_COLOR_RE   = /#(?:[0-9a-f]{3}|[0-9a-f]{4}|[0-9a-f]{6}|[0-9a-f]{8})\b/i
  FUNC_COLOR_RE  = /\b(?:rgba?|hsla?|hwb|lab|lch|oklab|oklch)\([^)]+\)/i
  NAMED_COLORS   = %w[
    black white red green blue yellow orange purple pink gray grey silver maroon
    navy teal olive lime aqua fuchsia cyan magenta brown gold ivory beige cream
    coral crimson indigo khaki lavender linen mintcream moccasin orchid plum
    salmon sienna skyblue slategray slategrey snow tan thistle tomato turquoise
    violet wheat whitesmoke
  ].freeze
  NAMED_COLOR_RE = /\b(?:#{NAMED_COLORS.join("|")})\b/i

  LENGTH_RE = /\A(\d+(?:\.\d+)?)(px|rem|em|ch)\z/i

  # Variables the starter theme gets that Roe's default theme doesn't have.
  # --color-hover-bg is in Roe's default and bare themes now; it's listed so a
  # starter theme made from an older copy of default.css still gets it.
  EXTRA_TOKENS = %w[
    --color-accent --color-link-underline --link-underline-size --link-underline-style
    --color-hover-bg --color-blockquote-border
  ].freeze

  LOGO_RE = /\A(?:\.(?:logo|site-logo|site-title|site-name|blog-title|brand|masthead)|#(?:logo|site-title|site-name|blog-title)|header h1)(?: a)?\z/i
  # Links in the body of a post, most specific first; plain `a` last.
  CONTENT_LINK_RES = [
    /\A(?:\.(?:post-content|entry-content|post-body|article-body|content|entry|post|article)|article|main)(?: \S+)? a\z/i,
    /\Aa\z/i
  ].freeze
  CONTENT_LINK_HOVER_RES = [
    /\A(?:\.(?:post-content|entry-content|post-body|article-body|content|entry|post|article)|article|main)(?: \S+)? a:hover\z/i,
    /\Aa:hover\z/i
  ].freeze
  # What a reviewer may assign to a colour variable: a hex colour, rgb()/hsl(),
  # or a colour name — nothing that could close the declaration.
  COLOR_VALUE = /\A(?:#[0-9a-f]{3,8}|(?:rgba?|hsla?)\([\d\s.,%\/]+\)|[a-z]{3,20})\z/i
  PALETTE_SIZE = 16
  # How many of the rules using a colour the review lists.
  PALETTE_WHERE = 10

  # An accent needs this many uses across the CSS to count.
  ACCENT_MIN_USES = 3

  def self.extract(root)
    new(root).extract
  end

  # "#FFF" → "#ffffff", "white" → "#ffffff": one spelling per colour, so a
  # variable's colour can be found in the palette.
  def self.normalize_color(color)
    new(".").send(:normalize_hex, color.to_s.downcase.strip.gsub(/\s+/, " "))
  end

  def initialize(root)
    @root = File.expand_path(root)
  end

  def extract
    css_sources = collect_css_sources
    font_links = collect_font_links
    return nil if css_sources.empty?

    light_rules = []
    dark_rules  = []

    css_sources.each do |entry|
      light_css, dark_blocks = split_media_blocks(strip_comments(entry[:css]))
      light_rules.concat(parse_rules(light_css))
      dark_blocks.each { |blk| dark_rules.concat(parse_rules(blk)) }
    end

    light_vars = extract_custom_vars(light_rules)
    dark_vars  = light_vars.merge(extract_custom_vars(dark_rules))

    tokens      = map_tokens(light_rules, light_vars)
    dark_tokens = map_tokens(dark_rules, dark_vars)
    add_accent_tokens(tokens, light_rules, light_vars)

    # Drop dark tokens that are identical to light tokens
    dark_tokens.reject! { |k, v| tokens[k]&.downcase == v.downcase }

    # Need at least 2 meaningful tokens to offer a starter theme
    return nil if (tokens.size + dark_tokens.size) < 2

    Theme.new(
      tokens: tokens,
      dark_tokens: dark_tokens,
      sources: css_sources.map { |s| s[:source] }.uniq,
      font_links: font_links,
      palette: palette(light_rules, light_vars, tokens)
    )
  end

  private

  def collect_css_sources
    sources = []

    css_files.each do |path|
      rel = relative(path)
      next if File.basename(path).match?(IGNORE_CSS)
      content = File.read(path, encoding: "UTF-8", invalid: :replace, undef: :replace)
      next if content.strip.empty?
      sources << { source: rel, css: content }
    end

    # Also read inline <style> blocks from HTML pages (preferring index/home first)
    seen_styles = Set.new
    html_files.sort_by { |p| index_like?(p) ? 0 : 1 }.each do |path|
      doc = Nokogiri::HTML(File.read(path, encoding: "UTF-8", invalid: :replace, undef: :replace))
      doc.css("style").each do |style|
        css = style.text.to_s.strip
        next if css.empty? || seen_styles.include?(css)
        seen_styles << css
        sources << { source: relative(path), css: css }
      end
    rescue StandardError
      next
    end

    sources
  end

  def collect_font_links
    links = []
    html_files.sort_by { |p| index_like?(p) ? 0 : 1 }.first(10).each do |path|
      doc = Nokogiri::HTML(File.read(path, encoding: "UTF-8", invalid: :replace, undef: :replace))
      doc.css('link[rel="stylesheet"][href]').each do |el|
        href = el["href"].to_s.strip
        links << href if href.match?(%r{fonts\.googleapis\.com|use\.typekit\.net|fonts\.bunny\.net}i)
      end
    rescue StandardError
      next
    end
    links.uniq
  end

  def css_files
    Dir.glob(File.join(@root, "**", "*.css"), File::FNM_CASEFOLD)
       .reject { |p| (p.split(File::SEPARATOR) & FilesImporter::Runner::IGNORE_DIRS).any? }
       .select { |p| File.file?(p) }
       .sort
  end

  def html_files
    Dir.glob(File.join(@root, "**", "*"), File::FNM_DOTMATCH)
       .reject { |p| (p.split(File::SEPARATOR) & FilesImporter::Runner::IGNORE_DIRS).any? }
       .select { |p| File.file?(p) && %w[.html .htm].include?(File.extname(p).downcase) }
  end

  def index_like?(path)
    %w[index home default].include?(File.basename(path, ".*").downcase)
  end

  def relative(path)
    Pathname.new(File.expand_path(path)).relative_path_from(Pathname.new(@root)).to_s
  end

  def strip_comments(css)
    css.gsub(%r{/\*.*?\*/}m, "")
  end

  # Pulls nested @-blocks (@media, @supports, @keyframes, @layer, @font-face)
  # out of top-level CSS so mobile media queries or keyframes don't pollute
  # global tokens. Dark-mode @media blocks are returned separately.
  def split_media_blocks(css)
    light = +""
    dark_blocks = []
    i = 0
    len = css.length

    while i < len
      if css[i] == "@"
        at_start = i
        # Scan until '{' or ';'
        while i < len && css[i] != "{" && css[i] != ";"
          i += 1
        end
        if i < len && css[i] == ";"
          i += 1
          next
        end
        header = css[at_start...i].strip
        if i < len && css[i] == "{"
          body_start = i + 1
          depth = 1
          i += 1
          while i < len && depth > 0
            depth += 1 if css[i] == "{"
            depth -= 1 if css[i] == "}"
            i += 1
          end
          body = css[body_start...(i - 1)]
          if header.match?(/\A@media\b.*prefers-color-scheme\s*:\s*dark/i)
            dark_blocks << body
          end
        end
      else
        light << css[i]
        i += 1
      end
    end

    [ light, dark_blocks ]
  end

  # Parse flat `selector { prop: val; }` blocks into [{ selectors: [...], decls: { prop => val } }]
  def parse_rules(css)
    rules = []
    css.scan(/([^{}]+)\{([^{}]*)\}/m) do |sel_str, body|
      selectors = sel_str.split(",").map { |s| s.strip.gsub(/\s+/, " ") }.reject(&:empty?)
      next if selectors.empty?

      decls = {}
      body.split(";").each do |decl|
        colon = decl.index(":")
        next unless colon
        prop = decl[0...colon].strip.downcase
        val  = decl[(colon + 1)..].to_s.sub(/\s*!important\s*\z/i, "").strip
        next if prop.empty? || val.empty?
        decls[prop] = val
      end
      rules << { selectors: selectors, decls: decls } if decls.any?
    end
    rules
  end

  def extract_custom_vars(rules)
    vars = {}
    rules.each do |rule|
      next unless rule[:selectors].any? { |s| s.match?(/\A(?::root|html|body)\z/i) }
      rule[:decls].each do |prop, val|
        vars[prop] = val if prop.start_with?("--")
      end
    end
    vars
  end

  def resolve_vars(value, vars, depth = 0)
    return value if depth > 4 || !value.include?("var(")

    resolved = value.gsub(/var\(\s*(--[a-zA-Z0-9_-]+)(?:\s*,\s*([^)]+))?\s*\)/) do
      name = Regexp.last_match(1).downcase
      fallback = Regexp.last_match(2)&.strip
      vars[name] || fallback || ""
    end
    resolve_vars(resolved.strip, vars, depth + 1)
  end

  def map_tokens(rules, vars)
    tokens = {}

    # Helper to find the last matching declaration across a prioritized list of selector regexes
    pick = lambda do |selector_res, *props|
      selector_res.each do |sel_re|
        found = nil
        rules.each do |rule|
          next unless rule[:selectors].any? { |s| s.match?(sel_re) }
          props.each do |prop|
            raw = rule[:decls][prop]
            next unless raw
            val = resolve_vars(raw, vars)
            found = val unless val.empty? || val.match?(SKIP_VALUES)
          end
        end
        return found if found
      end
      nil
    end

    # Colors
    if (bg = extract_color(pick.call([ /\Abody\z/i, /\Ahtml\z/i ], "background-color", "background")))
      tokens["--color-bg"] = bg
    end
    if (text = extract_color(pick.call([ /\Abody\z/i, /\Ahtml\z/i ], "color")))
      tokens["--color-text"] = text
    end
    if (heading = extract_color(pick.call([ /\Ah1\z/i, /\Ah2\z/i, /\Ah[1-6]\z/i ], "color")))
      tokens["--color-heading"] = heading
    end
    if (link = extract_color(pick.call([ /\Aa\z/i, /\Aa:link\z/i ], "color")))
      tokens["--color-link"] = link
    end
    if (hover = extract_color(pick.call([ /\Aa:hover\z/i ], "color")))
      tokens["--color-hover"] = hover
    end
    if (visited = extract_color(pick.call([ /\Aa:visited\z/i ], "color")))
      tokens["--color-visited"] = visited
    end
    if (muted = extract_color(pick.call([ /\A(?:\.muted|\.meta|\.subtitle|figcaption|small|time|footer)\z/i ], "color")))
      tokens["--color-muted"] = muted
    end
    if (border = extract_color(pick.call([ /\A(?:hr|blockquote|table|th|td)\z/i ], "border-color", "border", "border-top", "border-bottom", "border-left")))
      tokens["--color-border"] = border
    end
    if (code_bg = extract_color(pick.call([ /\Apre\z/i, /\Acode\z/i ], "background-color", "background")))
      tokens["--color-code-bg"] = code_bg
    end
    if (code_text = extract_color(pick.call([ /\Acode\z/i, /\Apre\z/i ], "color")))
      tokens["--color-code-text"] = code_text
    end

    # Typography
    if (font_body = sanitize_font_family(pick.call([ /\Abody\z/i, /\Ahtml\z/i ], "font-family")))
      tokens["--font-body"] = font_body
    end
    if (font_heading = sanitize_font_family(pick.call([ /\Ah1\z/i, /\Ah2\z/i ], "font-family")))
      tokens["--font-heading"] = font_heading if font_heading != tokens["--font-body"]
    end
    if (font_mono = sanitize_font_family(pick.call([ /\Acode\z/i, /\Apre\z/i ], "font-family")))
      tokens["--font-mono"] = font_mono
    end

    # Font sizes
    if (base_size = sanitize_font_size(pick.call([ /\Abody\z/i, /\Ahtml\z/i ], "font-size"), min_px: 13, max_px: 26))
      tokens["--text-base"] = base_size
    end
    if (h1_size = sanitize_font_size(pick.call([ /\Ah1\z/i ], "font-size"), min_px: 20, max_px: 72))
      tokens["--text-4xl"] = h1_size
    end
    if (h2_size = sanitize_font_size(pick.call([ /\Ah2\z/i ], "font-size"), min_px: 16, max_px: 56))
      tokens["--text-3xl"] = h2_size
    end

    # Layout widths
    if (container = sanitize_width(pick.call([ /\Amain\z/i, /\Aarticle\z/i, /\A\.(?:container|wrapper|content|site|page|main)\z/i, /\Abody\z/i ], "max-width"), min_px: 480, max_px: 1600))
      tokens["--container-width"] = container
    end
    if (sidebar = sanitize_width(pick.call([ /\Aaside\z/i, /\A\.(?:sidebar|side-bar)\z/i, /\A#sidebar\z/i ], "width", "flex-basis"), min_px: 120, max_px: 420))
      tokens["--sidebar-width"] = sidebar
    end

    # Drop colors that would be invisible against the page background (e.g. white
    # text copied from a dark footer or button rule).
    bg_norm = normalize_hex(tokens["--color-bg"] || "#ffffff")
    %w[--color-muted --color-hover --color-link].each do |key|
      next unless tokens[key]
      tokens.delete(key) if normalize_hex(tokens[key]) == bg_norm
    end

    tokens
  end

  # The site's look beyond Roe's standard colours. Only for the light colours:
  # dark mode keeps whatever these are unless the site said otherwise.
  def add_accent_tokens(tokens, rules, vars)
    resolved = rules.map { |r| { selectors: r[:selectors], decls: r[:decls].transform_values { |v| resolve_vars(v, vars) } } }
    decl = lambda do |selector_res, prop|
      selector_res.each do |re|
        found = resolved.reverse_each.find { |r| r[:selectors].any? { |s| s.match?(re) } && r[:decls][prop].present? }
        return found[:decls][prop] if found
      end
      nil
    end

    if (logo = extract_color(decl.call([ LOGO_RE ], "color")))
      tokens["--color-logo"] = logo
    end

    # Roe colours links with --color-visited; a site that never set a visited
    # colour shows visited links in its link colour.
    tokens["--color-visited"] ||= tokens["--color-link"] if tokens["--color-link"]

    accent = accent_color(resolved, tokens)
    if accent
      tokens["--color-accent"] = accent
      # Roe puts text-coloured words on the highlight (<mark>), so only a
      # light accent will do there.
      tokens["--color-highlight-text"] = accent if light?(accent)
    end

    add_link_underline(tokens, decl)

    # A hover background: the site's own links first, then post links. With
    # one, the hover text colour stands even when it matches the page
    # background (white on a coloured stripe), so it's put back.
    hover_res = CONTENT_LINK_HOVER_RES.reverse
    if (hover_bg = extract_color(decl.call(hover_res, "background-color") || decl.call(hover_res, "background")))
      tokens["--color-hover-bg"] = hover_bg
      hover_text = extract_color(decl.call(hover_res, "color"))
      tokens["--color-hover"] = hover_text if hover_text
    end

    quote_res = [ /\A(?:\.\S+ )?blockquote\z/i ]
    quote = decl.call(quote_res, "border-left") || decl.call(quote_res, "border-left-color") || decl.call(quote_res, "border")
    if (quote_color = extract_color(quote)) && normalize_hex(quote_color) != normalize_hex(tokens["--color-border"])
      tokens["--color-blockquote-border"] = quote_color
    end
  end

  # How post links are marked: an inset box-shadow (a highlighter stripe),
  # a border-bottom, or a coloured text-decoration.
  def add_link_underline(tokens, decl)
    shadow = decl.call(CONTENT_LINK_RES, "box-shadow")
    if shadow && (size = shadow[/inset\s+0\S*\s+-(\d+(?:\.\d+)?(?:px|em|rem))/i, 1]) && (color = extract_color(shadow))
      tokens["--color-link-underline"] = color
      tokens["--link-underline-size"] = size
      tokens["--link-underline-style"] = "highlight"
      return
    end

    border = decl.call(CONTENT_LINK_RES, "border-bottom")
    if border && (color = extract_color(border))
      tokens["--color-link-underline"] = color
      tokens["--link-underline-size"] = border[/(\d+(?:\.\d+)?px)/, 1] || "1px"
      tokens["--link-underline-style"] = "line"
      return
    end

    line = decl.call(CONTENT_LINK_RES, "text-decoration-color") || decl.call(CONTENT_LINK_RES, "text-decoration")
    if line && (color = extract_color(line))
      tokens["--color-link-underline"] = color
      tokens["--link-underline-style"] = "line"
    end
  end

  # The colour used most that isn't a grey, the page background or the text
  # colour. Counted per declaration, so one colour set on many parts wins.
  def accent_color(rules, tokens)
    skip = [ tokens["--color-bg"], tokens["--color-text"], "#ffffff", "#000000" ].compact.map { |c| normalize_hex(c) }
    counts = Hash.new(0)
    rules.each do |rule|
      rule[:decls].each do |prop, val|
        next if prop.start_with?("--") || val.include?("gradient(")

        val.scan(HEX_COLOR_RE).each do |hex|
          c = normalize_hex(hex.downcase)
          next if skip.include?(c) || grey?(c)

          counts[c] += 1
        end
      end
    end
    best, uses = counts.max_by { |_, n| n }
    best if uses.to_i >= ACCENT_MIN_USES
  end

  def light?(hex)
    return false unless hex.match?(/\A#[0-9a-f]{6}/)

    r, g, b = [ hex[1, 2], hex[3, 2], hex[5, 2] ].map { |h| h.to_i(16) }
    (0.299 * r + 0.587 * g + 0.114 * b) > 170
  end

  # Close to grey: the red, green and blue values sit within 24 of each other.
  def grey?(hex)
    return false unless hex.match?(/\A#[0-9a-f]{6}/)

    rgb = [ hex[1, 2], hex[3, 2], hex[5, 2] ].map { |h| h.to_i(16) }
    rgb.max - rgb.min <= 24
  end

  # Every colour the site's CSS sets, counted per declaration, most used
  # first. Colours a variable was given are always in it.
  def palette(rules, vars, tokens)
    found = {}
    rules.each do |rule|
      rule[:decls].each do |prop, raw|
        next if prop.start_with?("--")

        val = resolve_vars(raw, vars)
        val.scan(/#{HEX_COLOR_RE}|#{FUNC_COLOR_RE}/o).each do |c|
          key = normalize_hex(c.downcase.gsub(/\s+/, " "))
          entry = (found[key] ||= { color: key, uses: 0, where: [] })
          entry[:uses] += 1
          entry[:where] << rule[:selectors].first if entry[:where].size < PALETTE_WHERE && !entry[:where].include?(rule[:selectors].first)
        end
      end
    end

    top = found.values.sort_by { |e| [ -e[:uses], e[:color] ] }.first(PALETTE_SIZE)
    tokens.each do |k, v|
      next unless k.start_with?("--color-") && v.is_a?(String) && v.match?(COLOR_VALUE)

      key = normalize_hex(v.downcase)
      top << (found[key] || { color: key, uses: 0, where: [] }) unless top.any? { |e| e[:color] == key }
    end
    top
  end

  def normalize_hex(color)
    c = color.to_s.strip.downcase
    return "#ffffff" if c == "white"
    return "#000000" if c == "black"
    if c.match?(/\A#[0-9a-f]{3}\z/)
      "##{c[1] * 2}#{c[2] * 2}#{c[3] * 2}"
    else
      c
    end
  end

  def extract_color(raw)
    return nil if raw.nil? || raw.empty?
    return nil if raw.include?("gradient(") || raw.include?("url(")

    if (m = raw.match(HEX_COLOR_RE))
      m[0].downcase
    elsif (m = raw.match(FUNC_COLOR_RE))
      m[0]
    elsif (m = raw.match(NAMED_COLOR_RE))
      m[0].downcase
    end
  end

  def sanitize_font_family(raw)
    return nil if raw.nil? || raw.empty?
    return nil if raw.match?(/[;{}<>]|url\(/i)
    cleaned = raw.gsub(/\s+/, " ").strip
    cleaned.empty? ? nil : cleaned
  end

  def sanitize_font_size(raw, min_px:, max_px:)
    return nil if raw.nil?
    m = raw.strip.match(LENGTH_RE)
    return nil unless m
    num = m[1].to_f
    unit = m[2].downcase
    px = case unit
    when "px" then num
    when "rem", "em" then num * 16.0
    else return nil
    end
    return nil if px < min_px || px > max_px
    "#{m[1]}#{unit}"
  end

  def sanitize_width(raw, min_px:, max_px:)
    return nil if raw.nil?
    m = raw.strip.match(LENGTH_RE)
    return nil unless m
    num = m[1].to_f
    unit = m[2].downcase
    px = case unit
    when "px" then num
    when "rem", "em" then num * 16.0
    when "ch" then num * 9.0
    else return nil
    end
    return nil if px < min_px || px > max_px
    "#{m[1]}#{unit}"
  end
end
