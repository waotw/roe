# Generates a custom Roe theme in site/theme/ copied from Roe's bundled
# default.css with extracted :root variables (and optional dark-mode overrides)
# filled in. Leaves the theme outside Roe's built-in updater by rewriting the
# THEME INFO header.
class FilesImporter::ThemeWriter
  BUNDLED_DEFAULT = Rails.root.join("app", "themes", "default.css")

  def self.write(theme, name: "imported", activate: false)
    new(theme, name: name, activate: activate).write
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

    css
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
