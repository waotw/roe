require "nokogiri"

# Finds an imported site's fonts so they can work on the new site:
#
# - Font files in the upload (.woff2, .woff, .ttf, .otf), with the family and
#   weight/style each was used as. @font-face rules in the bundled CSS and in
#   <style> blocks say that; a file no rule mentions gets its family and
#   variant from its name ("Inter-SemiBoldItalic.woff2").
# - Hosted fonts the old pages loaded — Google Fonts, Adobe Fonts (Typekit),
#   Bunny Fonts — from <link> tags, CSS @import and the old Typekit script.
#
# Families keep the name the old CSS used, so the starter theme's font stacks
# (FilesImporter::ThemeExtractor) find them. A family the old body, headings
# or code used becomes that role in fonts.yml; the rest become custom families.
class FilesImporter::FontExtractor
  FONT_EXTS = %w[.woff2 .woff .ttf .otf].freeze
  HOSTED = %r{fonts\.googleapis\.com|use\.typekit\.net|p\.typekit\.net|fonts\.bunny\.net}i
  ROLE_TOKENS = { "body" => "--font-body", "heading" => "--font-heading", "mono" => "--font-mono" }.freeze
  WEIGHTS = {
    100 => "thin", 200 => "extralight", 300 => "light", 400 => "regular", 500 => "medium",
    600 => "semibold", 700 => "bold", 800 => "extrabold", 900 => "black"
  }.freeze
  WEIGHT_WORDS = {
    "thin" => 100, "hairline" => 100, "extralight" => 200, "ultralight" => 200, "light" => 300,
    "regular" => 400, "book" => 400, "normal" => 400, "roman" => 400, "medium" => 500,
    "semibold" => 600, "demibold" => 600, "bold" => 700, "extrabold" => 800, "ultrabold" => 800,
    "black" => 900, "heavy" => 900
  }.freeze
  STYLE_PART = /\A(#{WEIGHT_WORDS.keys.join("|")})?(italic|oblique)?\z/i

  # families: { "Inter" => { role: "body" | nil, variants: { "regular" => abs_path } } }
  # files: every font file in the upload (absolute paths)
  # missing: font files an @font-face named that aren't in the upload
  # links: hosted font stylesheet URLs, https, deduped
  Fonts = Struct.new(:families, :files, :missing, :links, keyword_init: true) do
    def empty?
      files.empty? && links.empty?
    end

    def google?
      links.any? { |l| l.include?("fonts.googleapis.com") }
    end

    def typekit?
      links.any? { |l| l.include?("typekit.net") }
    end
  end

  def self.extract(root, theme: nil)
    new(root, theme: theme).extract
  end

  def initialize(root, theme: nil)
    @root = File.expand_path(root)
    @theme = theme
  end

  def extract
    files = font_files
    links = hosted_links
    return nil if files.empty? && links.empty?

    families = {}
    used = Set.new
    missing = []

    font_faces.each do |face|
      file = best_file(face[:urls], face[:base])
      if file.nil?
        local = face[:urls].reject { |u| u.start_with?("data:") || u.match?(%r{\A(?:[a-z]+:)?//}i) }
        missing.concat(local.map { |u| File.basename(u.split(/[?#]/, 2).first.to_s) })
        next
      end
      used.merge(same_font_files(file))
      add_variant(families, face[:family], variant_for(face[:weight], face[:style]), file)
    end

    (files - used.to_a).group_by { |f| f.delete_suffix(File.extname(f)) }.each_value do |same|
      file = same.min_by { |f| FONT_EXTS.index(File.extname(f).downcase) }
      family, variant = from_filename(file)
      add_variant(families, family, variant, file)
    end

    assign_roles(families)
    Fonts.new(families: families, files: files, missing: missing.uniq, links: links)
  end

  private

  def add_variant(families, family, variant, file)
    entry = (families[family] ||= { role: nil, variants: {} })
    entry[:variants][variant] ||= file
  end

  # The family the old site set on body, headings or code becomes that role.
  # Headings only when they differ from the body. Others stay custom families.
  def assign_roles(families)
    tokens = @theme&.tokens || {}
    by_name = families.keys.index_by(&:downcase)
    ROLE_TOKENS.each do |role, token|
      first = first_family(tokens[token])
      family = first && by_name[first.downcase]
      next unless family && families[family][:role].nil?

      families[family][:role] = role
    end
    return if families.values.any? { |e| e[:role] == "body" }

    # Some sites set the font on the page wrapper rather than <body>; and a
    # site with one font uses it for everything.
    family = wrapper_family && by_name[wrapper_family.downcase]
    family ||= families.keys.first if families.size == 1
    families[family][:role] = "body" if family && families[family][:role].nil?
  end

  WRAPPER = /\A(?:main|article|\.(?:container|wrapper|content|site|page|main)|#(?:container|wrapper|content|main|page|site))\z/i

  def wrapper_family
    css_sources.each do |source|
      source[:css].gsub(%r{/\*.*?\*/}m, "").scan(/([^{}@]+)\{([^{}]*)\}/m) do |sel_str, body|
        next unless sel_str.split(",").any? { |s| s.strip.match?(WRAPPER) }

        found = first_family(body[/font-family\s*:\s*([^;]+)/i, 1])
        return found if found && !found.include?("{")
      end
    end
    nil
  end

  def first_family(stack)
    return nil if stack.blank?

    stack.split(",").first.to_s.strip.delete("\"'").presence
  end

  # ── Font files and @font-face ────────────────────────────────────────────

  def font_files
    @font_files ||= Dir.glob(File.join(@root, "**", "*"), File::FNM_DOTMATCH)
                       .reject { |p| ignored?(p) }
                       .select { |p| File.file?(p) && FONT_EXTS.include?(File.extname(p).downcase) }
                       .sort
  end

  def font_faces
    faces = []
    css_sources.each do |source|
      source[:css].gsub(%r{/\*.*?\*/}m, "").scan(/@font-face\s*\{([^}]*)\}/im) do |(body)|
        family = body[/font-family\s*:\s*["']?([^"';]+?)["']?\s*(?:;|\z)/i, 1]&.strip
        next if family.blank? || family.include?("{")

        urls = body.scan(/url\(\s*["']?([^"')]+)["']?\s*\)/i).flatten
        faces << {
          family: family, urls: urls, base: source[:base],
          weight: body[/font-weight\s*:\s*([^;]+)/i, 1], style: body[/font-style\s*:\s*([^;]+)/i, 1]
        }
      end
    end
    faces
  end

  # The best file a rule's src list points at that's in the upload: woff2
  # over woff over ttf over otf.
  def best_file(urls, base)
    found = urls.filter_map { |url| resolve(url, base) }.uniq
    found.min_by { |f| FONT_EXTS.index(File.extname(f).downcase) || FONT_EXTS.size }
  end

  def resolve(url, base)
    path = url.strip.split(/[?#]/, 2).first.to_s
    return nil if path.empty? || path.start_with?("data:") || path.match?(%r{\A(?:[a-z]+:)?//}i)
    return nil unless FONT_EXTS.include?(File.extname(path).downcase)

    path = CGI.unescape(path)
    abs = path.start_with?("/") ? File.join(@root, path) : File.expand_path(path, base)
    abs = File.expand_path(abs)
    return abs if abs.start_with?(@root + File::SEPARATOR) && File.file?(abs)

    # Old sites move folders around; a name that's unique in the upload is
    # the same file.
    named = font_files.select { |f| File.basename(f).casecmp?(File.basename(path)) }
    named.one? ? named.first : nil
  end

  # The same font in other formats (Font.woff beside Font.woff2), so it isn't
  # also offered as a family of its own.
  def same_font_files(file)
    stem = file.delete_suffix(File.extname(file))
    font_files.select { |f| f.delete_suffix(File.extname(f)) == stem }
  end

  def variant_for(weight, style)
    w = case weight.to_s.strip.downcase
    when "", "normal" then 400
    when "bold" then 700
    when /\A(\d{3})\z/ then Regexp.last_match(1).to_i.round(-2).clamp(100, 900)
    else 400 # a range ("100 900") is a variable font: one file, used as regular
    end
    variant_name(w, style.to_s.match?(/italic|oblique/i))
  end

  def variant_name(weight, italic)
    name = WEIGHTS[weight] || "regular"
    return name unless italic

    name == "regular" ? "italic" : "#{name}_italic"
  end

  # "Inter-SemiBoldItalic" → ["Inter", "semibold_italic"]; "Obviously-Wide_Light"
  # → ["Obviously Wide", "light"].
  def from_filename(file)
    parts = File.basename(file, ".*").split(/[-_ ]+/).reject(&:empty?)
    weight = nil
    italic = false
    while parts.size > 1 && (m = parts.last.downcase.match(STYLE_PART)) && (m[1] || m[2])
      weight ||= WEIGHT_WORDS[m[1]] if m[1]
      italic ||= m[2].present?
      parts.pop
    end
    family = parts.join(" ").presence || File.basename(file, ".*")
    [ family, variant_name(weight || 400, italic) ]
  end

  # ── Hosted fonts ─────────────────────────────────────────────────────────

  def hosted_links
    links = []
    page_docs.each do |doc|
      doc.css("link[href]").each do |el|
        next unless el["rel"].to_s.match?(/stylesheet/i)

        links << el["href"] if el["href"].to_s.match?(HOSTED)
      end
      # The old Typekit loader (use.typekit.net/<kit>.js + Typekit.load());
      # the same kit is served as a stylesheet now.
      doc.css("script[src]").each do |el|
        kit = el["src"].to_s[%r{use\.typekit\.net/([a-z0-9]+)\.(?:js|css)}i, 1]
        links << "https://use.typekit.net/#{kit}.css" if kit
      end
    end
    css_sources.each do |source|
      source[:css].scan(/@import\s+(?:url\()?\s*["']?([^"')\s;]+)/i).flatten.each do |url|
        links << url if url.match?(HOSTED)
      end
    end
    links.map { |l| normalize_link(l) }.select { |l| l.start_with?("https://") }.uniq
  end

  def normalize_link(url)
    url.strip.sub(%r{\A(?:https?:)?//}i, "https://")
  end

  # ── Reading the upload ───────────────────────────────────────────────────

  def css_sources
    @css_sources ||= begin
      sources = Dir.glob(File.join(@root, "**", "*.css"), File::FNM_CASEFOLD)
                   .reject { |p| ignored?(p) || !File.file?(p) }
                   .map { |p| { css: read(p), base: File.dirname(p) } }
      page_docs_with_paths.each do |path, doc|
        doc.css("style").each { |style| sources << { css: style.text.to_s, base: File.dirname(path) } }
      end
      sources
    end
  end

  def page_docs
    page_docs_with_paths.map(&:last)
  end

  # Home pages first; 25 pages is plenty for a site's <head>.
  def page_docs_with_paths
    @page_docs ||= Dir.glob(File.join(@root, "**", "*.{html,htm}"), File::FNM_CASEFOLD)
                      .reject { |p| ignored?(p) || !File.file?(p) }
                      .sort_by { |p| [ %w[index home default].include?(File.basename(p, ".*").downcase) ? 0 : 1, p ] }
                      .first(25)
                      .filter_map { |p| [ p, Nokogiri::HTML(read(p)) ] rescue nil }
  end

  def read(path)
    File.read(path, encoding: "UTF-8", invalid: :replace, undef: :replace)
  end

  def ignored?(path)
    (path.split(File::SEPARATOR) & FilesImporter::Runner::IGNORE_DIRS).any?
  end
end
