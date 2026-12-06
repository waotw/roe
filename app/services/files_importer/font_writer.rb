# Puts an imported site's fonts (FilesImporter::FontExtractor) to work:
#
# - Copies the font files into site/system/assets/fonts/. A file already there
#   with the same content is reused under its own name; a different file with
#   the same name is kept, and the new one gets "-2".
# - Writes the families into fonts.yml, limited to the starter theme the
#   import made, or to the default theme when it made none. When fonts.yml
#   already names fonts, the review asks first: replace it (the old one is kept
#   as fonts.replaced.yml) or save the imported settings as fonts.imported.yml
#   to copy from.
# - Adds hosted font stylesheets (Google Fonts, Adobe Fonts) to Custom Code's
#   head_html, once each, and adds that same theme to Custom Code's theme list.
class FilesImporter::FontWriter
  FIXED_ROLES = %w[heading body mono accent].freeze
  IMPORTED_CONFIG = "fonts.imported.yml".freeze
  REPLACED_CONFIG = "fonts.replaced.yml".freeze
  DEFAULT_THEME = "default".freeze

  Result = Struct.new(:copied, :reused, :config_file, :backup_file, :links_added, keyword_init: true)

  def self.fonts_dir
    File.join(RoeSitePaths::SITE_PATH, "system", "assets", "fonts")
  end

  # True when fonts.yml names at least one font — the case the review asks
  # about before replacing it.
  def self.config_in_use?
    data = File.exist?(SiteConfig::FONTS_FILE) ? SiteFile.read_yaml(SiteConfig::FONTS_FILE) : nil
    fonts = data.is_a?(Hash) ? data["fonts"] : nil
    return false unless fonts.is_a?(Hash)

    fonts.values.any? { |v| v.is_a?(Hash) && v["family"].to_s.strip.present? }
  end

  # config: "replace" or "imported" — only asked when config_in_use?; with an
  # empty fonts.yml the imported settings go straight in.
  def self.write(fonts, config: "imported", links: true, theme: nil)
    new(fonts, config: config, links: links, theme: theme).write
  end

  def initialize(fonts, config:, links:, theme:)
    @fonts = fonts
    @config = config.to_s
    @links = links
    @theme = theme.presence || DEFAULT_THEME
  end

  def write
    result = Result.new(copied: [], reused: [], config_file: nil, backup_file: nil, links_added: [])
    return result if @fonts.nil?

    names = copy_files(result)
    write_config(names, result) if @fonts.families.any?
    add_links(result) if @links && @fonts.links.any?
    result
  end

  def config_hash(names_by_family)
    fonts = FIXED_ROLES.index_with { { "family" => "", "regular" => "" } }
    @fonts.families.each do |family, entry|
      key = entry[:role] || custom_key(family, fonts)
      fonts[key] = { "family" => family }.merge(names_by_family[family].sort_by { |v, _| variant_order(v) }.to_h)
    end
    { "fonts" => fonts, "themes" => [ @theme ] }
  end

  private

  # Returns { family => { variant => filename in site/system/assets/fonts } }.
  def copy_files(result)
    dir = self.class.fonts_dir
    FileUtils.mkdir_p(dir)
    existing = Dir.children(dir).select { |f| File.file?(File.join(dir, f)) }
                  .index_by { |f| Digest::SHA256.file(File.join(dir, f)).hexdigest }

    placed = {}
    @fonts.files.each do |src|
      digest = Digest::SHA256.file(src).hexdigest
      if (same = existing[digest])
        placed[src] = same
        result.reused << same
        next
      end

      name = unique_name(dir, File.basename(src))
      FileUtils.cp(src, File.join(dir, name))
      existing[digest] = name
      placed[src] = name
      result.copied << name
    end

    @fonts.families.transform_values { |e| e[:variants].transform_values { |src| placed[src] } }
  end

  def unique_name(dir, name)
    return name unless File.exist?(File.join(dir, name))

    ext = File.extname(name)
    stem = File.basename(name, ext)
    n = 2
    n += 1 while File.exist?(File.join(dir, "#{stem}-#{n}#{ext}"))
    "#{stem}-#{n}#{ext}"
  end

  def write_config(names, result)
    config = config_hash(names)
    in_use = self.class.config_in_use?
    if in_use && @config != "replace"
      path = File.join(SiteConfig::SITE_PATH, IMPORTED_CONFIG)
    else
      path = SiteConfig::FONTS_FILE
      if in_use
        backup = File.join(SiteConfig::SITE_PATH, REPLACED_CONFIG)
        FileUtils.cp(path, backup)
        result.backup_file = REPLACED_CONFIG
      end
    end

    SiteFile.write(path, config.to_yaml.sub(/\A---\s*\n/, ""))
    SiteConfig.sync_from_file("fonts") if path == SiteConfig::FONTS_FILE
    result.config_file = File.basename(path)
  end

  # Custom Code only loads on the themes in its list (none when it's empty),
  # so the fonts' theme joins it.
  def add_links(result)
    path = SiteConfig::CUSTOM_CODE_FILE
    data = File.exist?(path) ? (SiteFile.read_yaml(path) || {}) : {}
    data = {} unless data.is_a?(Hash)
    head = data["head_html"].to_s

    tags = []
    if @fonts.google? && !head.include?("fonts.gstatic.com")
      tags << %(<link rel="preconnect" href="https://fonts.googleapis.com">)
      tags << %(<link rel="preconnect" href="https://fonts.gstatic.com" crossorigin>)
    end
    @fonts.links.each do |url|
      next if head.include?(url) || head.include?(CGI.escapeHTML(url))

      tags << %(<link rel="stylesheet" href="#{CGI.escapeHTML(url)}">)
      result.links_added << url
    end
    data["themes"] = Array(data["themes"])
    theme_added = !data["themes"].include?(@theme)
    return if result.links_added.empty? && !theme_added

    data["themes"] << @theme if theme_added
    if result.links_added.any?
      data["head_html"] = [ head.rstrip.presence, "<!-- Fonts from the imported site -->", *tags ].compact.join("\n") + "\n"
    end
    data["footer_html"] = data["footer_html"].to_s
    FileUtils.mkdir_p(File.dirname(path))
    SiteFile.write(path, data.slice("themes", "head_html", "footer_html").merge(data).to_yaml.sub(/\A---\s*\n/, ""))
    SiteConfig.clear_request_cache!
  end

  def custom_key(family, fonts)
    key = family.parameterize(separator: "_").presence || "imported"
    key = "#{key}_font" if FIXED_ROLES.include?(key)
    return key unless fonts.key?(key)

    n = 2
    n += 1 while fonts.key?("#{key}_#{n}")
    "#{key}_#{n}"
  end

  def variant_order(variant)
    order = %w[regular italic bold bold_italic]
    order.index(variant) || order.size
  end
end
