# Generates a custom Roe theme in site/theme/ copied from Roe's bundled
# default.css with extracted :root variables (and optional dark-mode overrides)
# filled in. Leaves the theme outside Roe's built-in updater by rewriting the
# THEME INFO header.
class FilesImporter::ThemeWriter
  BUNDLED_DEFAULT = Rails.root.join("app", "themes", "default.css")

  def self.write(theme, name: "imported", activate: false)
    new(theme, name: name, activate: activate).write
  end

  # The colour variables a starter theme has, with Roe's default value:
  # the default theme's light :root, then the ones only a starter theme gets.
  # Read from the theme itself, so a variable added there shows up here.
  def self.color_variables
    @color_variables ||= begin
      root = File.read(BUNDLED_DEFAULT)[/:root\s*\{.*?\n\}/m].to_s
      vars = root.scan(/^\s*(--color-[\w-]+)\s*:\s*([^;]+);/).to_h { |k, v| [ k, v.strip ] }
      FilesImporter::ThemeExtractor::EXTRA_TOKENS.each { |k| vars[k] ||= nil if k.start_with?("--color-") }
      vars
    end
  end

  def initialize(theme, name:, activate:)
    @theme = theme
    @name = name
    @activate = activate
  end

  # Returns the written filename (e.g. "imported-site.css"), or nil if nothing to write.
  def write
    return nil if @theme.nil? || @theme.empty?

    theme_dir = File.join(RoeSitePaths::SITE_PATH, "theme")
    FileUtils.mkdir_p(theme_dir)

    slug = unique_slug(theme_dir, base_slug(@name))
    filename = "#{slug}.css"
    css = build_css(slug)

    SiteFile.write(File.join(theme_dir, filename), css)
    activate_theme!(slug) if @activate

    filename
  end

  private

  def base_slug(raw)
    cleaned = raw.to_s.downcase.gsub(/[^a-z0-9]+/, "-").gsub(/\A-+|-+\z/, "")
    cleaned = "imported" if cleaned.empty? || %w[default bare].include?(cleaned)
    cleaned.end_with?("-imported") || cleaned == "imported" ? cleaned : "#{cleaned}-imported"
  end

  def unique_slug(dir, base)
    return base unless File.exist?(File.join(dir, "#{base}.css"))

    n = 2
    n += 1 while File.exist?(File.join(dir, "#{base}-#{n}.css"))
    "#{base}-#{n}"
  end

  def build_css(slug)
    css = File.read(BUNDLED_DEFAULT)
    title = slug.tr("-", " ").split.map(&:capitalize).join(" ")

    # Replace the THEME INFO header so Roe treats this as a custom theme
    # rather than a bundled one managed by the theme updater.
    header = <<~CSS.chomp
      /* ==== THEME INFO ====
         Roe Theme: #{title}
         Generated from imported CSS (#{@theme.sources.first(3).join(", ")})
         Based on Roe Default theme. Edit freely in Admin → Themes → EDIT CSS.
      */
    CSS
    css = css.sub(%r{\A/\*\s*====\s*THEME INFO\s*====.*?\*/}m, header)

    # Replace light :root variables (first :root block, before DARK MODE)
    dark_marker = css.index("/* ==== DARK MODE ==== */")
    if dark_marker
      light_part = css[0...dark_marker]
      dark_and_rest = css[dark_marker..]

      light_part = apply_vars(light_part, @theme.tokens)
      if @theme.dark_tokens.any?
        base_marker = dark_and_rest.index("/* ==== BASE ==== */")
        if base_marker
          dark_part = apply_vars(dark_and_rest[0...base_marker], @theme.dark_tokens)
          dark_and_rest = dark_part + dark_and_rest[base_marker..]
        end
      end
      css = light_part + dark_and_rest
    else
      css = apply_vars(css, @theme.tokens)
    end

    css = light_only(css) if @theme.dark_tokens.empty?
    add_site_look(css)
  end

  # The old site had no dark mode, so the starter theme has none either:
  # otherwise a visitor whose computer is set to dark gets Roe's dark colours
  # instead of the site's own (the imported background and text are light-mode
  # only). The DARK MODE section keeps its heading so it's there to fill in.
  def light_only(css)
    css = css.sub(/color-scheme:\s*light dark;/, "color-scheme: light;")
    out = +""
    rest = css
    while (start = rest.index(/@media\s*\(prefers-color-scheme:\s*dark\)\s*\{/))
      open = rest.index("{", start)
      depth = 0
      stop = (open...rest.length).find do |i|
        depth += 1 if rest[i] == "{"
        depth -= 1 if rest[i] == "}"
        depth.zero?
      end
      break unless stop

      out << rest[0...start].sub(/\n+\z/, "\n")
      rest = rest[(stop + 1)..].sub(/\A\n+/, "\n")
    end
    out << rest
    out.sub("/* ==== DARK MODE ==== */\n", "/* ==== DARK MODE ==== */\n\n/* The imported site had no dark mode, so this theme is light only. */\n")
  end

  # Variables Roe's default theme doesn't have (ThemeExtractor::EXTRA_TOKENS)
  # go at the end of the first :root block, and the rules that use them at the
  # end of POST/PAGE GLOBAL, after the rules they adjust.
  def add_site_look(css)
    extras = @theme.tokens.slice(*FilesImporter::ThemeExtractor::EXTRA_TOKENS)
    return css if extras.empty?

    style = extras.delete("--link-underline-style")
    root = css[/:root\s*\{.*?\n\}/m].to_s
    # Ones the theme already declares were filled in by apply_vars.
    missing = extras.reject { |k, _| root.match?(/^\s*#{Regexp.escape(k)}\s*:/) }
    if missing.any?
      vars = missing.map { |k, v| "  #{k}: #{v};" }.join("\n")
      css = css.sub(/(:root\s*\{.*?)(\n\})/m) { "#{Regexp.last_match(1)}\n\n  /* From the imported site */\n#{vars}#{Regexp.last_match(2)}" }
    end

    rules = site_look_rules(extras, style, css)
    return css if rules.empty?

    block = "/* From the imported site: how links in posts and pages, and quotes, looked. */\n#{rules.join("\n\n")}\n\n"
    marker = "/* ==== POST/PAGE SINGLE ==== */"
    css.include?(marker) ? css.sub(marker) { block + marker } : css + "\n" + block
  end

  def site_look_rules(extras, style, css)
    link = %(:is(.post-content, .page-content) a:not(.heading-anchor):not([class*="btn-"]))
    rules = []
    if extras["--color-link-underline"]
      rules << if style == "highlight"
        <<~CSS.chomp
          #{link} {
            text-decoration: none;
            box-shadow: inset 0 calc(-1 * var(--link-underline-size)) 0 var(--color-link-underline);
          }
        CSS
      else
        thickness = extras["--link-underline-size"] ? "\n  text-decoration-thickness: var(--link-underline-size);" : ""
        <<~CSS.chomp
          #{link} {
            text-decoration-color: var(--color-link-underline);#{thickness}
          }
        CSS
      end
    end
    # Roe's default theme has this rule now; an older copy doesn't.
    if extras["--color-hover-bg"] && !css.include?("var(--color-hover-bg)")
      rules << <<~CSS.chomp
        :where(a:not([class*="btn-"]):hover) {
          background-color: var(--color-hover-bg);
        }
      CSS
    end
    if extras["--color-blockquote-border"]
      rules << <<~CSS.chomp
        .content blockquote {
          border-left-color: var(--color-blockquote-border);
        }
      CSS
    end
    rules
  end

  def apply_vars(section, tokens)
    result = section.dup
    tokens.each do |var_name, value|
      # Match single-line or multi-line CSS variable declarations like:
      #   --font-mono:\n    ui-monospace, ...;
      pattern = /(^[ \t]*#{Regexp.escape(var_name)}\s*:\s*)([^;]+)(;)/m
      result.sub!(pattern) { "#{Regexp.last_match(1)}#{value}#{Regexp.last_match(3)}" }
    end
    result
  end

  def activate_theme!(slug)
    site_file = SiteConfig::SITE_FILE
    data = File.exist?(site_file) ? (SiteFile.read_yaml(site_file) || {}) : {}
    data["theme"] = (data["theme"].is_a?(Hash) ? data["theme"] : {}).merge("active" => slug)
    yaml = data.to_yaml.sub(/\A---\s*\n/, "")
    SiteFile.write(site_file, yaml)
    SiteConfig.sync_from_file("site")
  end
end
