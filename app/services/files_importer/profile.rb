require "yaml"

# What a site-building tool adds to the general rules, found from its files:
# where its content lives, what isn't content (its templates, its built
# output), and the address each page had on the old site, worked out the
# way the tool did, so the import can keep it as an old address.
#
# The general rules (Parser, Classifier) still do the reading; a profile only
# adjusts what they found. A site that isn't from a known tool has no
# profile, and imports as before.
class FilesImporter::Profile
  attr_reader :root

  def self.detect(root)
    [ Jekyll, Hugo ].each do |kind|
      profile = kind.new(root)
      return profile if profile.match?
    end
    nil
  end

  def initialize(root)
    @root = root
  end

  # Files that aren't content: the tool's templates and settings, the site
  # it built (which would import every page twice), and the repository's
  # own README/LICENSE.
  def content?(rel)
    return false if skipped_dir?(rel)

    rel.include?("/") || !REPO_FILES.include?(File.basename(rel, ".*").downcase)
  end

  REPO_FILES = %w[readme license licence changelog contributing code_of_conduct security agents].freeze

  # Adjust a parsed document: its old address, and whether it's a page that
  # lists others or one the old site never showed.
  def apply(doc) = doc

  def label = self.class.name.demodulize

  # The folder its content sits in, which the review leaves out when
  # grouping by folder (Hugo's content/), or nil.
  def content_dir = nil

  private

  def skipped_dir?(_rel) = false

  def read_yaml(path)
    data = YAML.safe_load(File.read(path), permitted_classes: [ Date, Time ]) rescue nil
    data.is_a?(Hash) ? data : {}
  end

  # A name as the tools make it for an address: "Hello World!" → hello-world.
  def slugify(text) = text.to_s.parameterize

  def add_old_address(doc, address)
    return doc if address.blank? || doc.old_paths.any?

    doc.old_paths = [ address.gsub(%r{/{2,}}, "/") ]
    doc
  end

  # The date as written in the file, in its own offset (Jekyll and Hugo
  # use the written time; converting to this server's zone could move a
  # late post to the next day).
  def date_parts(doc)
    time = doc.date.is_a?(Time) ? doc.date : (Time.parse(doc.date.to_s) rescue nil)
    return {} unless time

    { year: time.strftime("%Y"), month: time.strftime("%m"), day: time.strftime("%d"),
      i_month: time.month.to_s, i_day: time.day.to_s, short_year: time.strftime("%y"),
      hour: time.strftime("%H"), minute: time.strftime("%M"), second: time.strftime("%S"),
      y_day: time.strftime("%j") }
  end

  # Fill :name placeholders; nil when the pattern needs a value the page
  # hasn't got (a date for an undated page).
  def fill(pattern, values)
    missing = false
    address = pattern.to_s.gsub(/:([a-z_]+)/) do
      key = Regexp.last_match(1).to_sym
      values.key?(key) ? values[key].to_s : (missing = true; "")
    end
    missing ? nil : address
  end

  # Jekyll: _config.yml, _posts/, collections (_name/ with output: true).
  class Jekyll < FilesImporter::Profile
    STYLES = {
      "date"    => "/:categories/:year/:month/:day/:title:output_ext",
      "pretty"  => "/:categories/:year/:month/:day/:title/",
      "ordinal" => "/:categories/:year/:y_day/:title:output_ext",
      "none"    => "/:categories/:title:output_ext"
    }.freeze
    TOOL_DIRS = %w[_site _includes _layouts _sass _data _plugins .jekyll-cache .sass-cache vendor].freeze

    def match?
      File.file?(File.join(root, "_config.yml")) || File.directory?(File.join(root, "_posts"))
    end

    def config = @config ||= read_yaml(File.join(root, "_config.yml"))

    def apply(doc)
      rel = doc.source_path
      first = rel.split("/").first
      read_html_front_matter(doc) if doc.format == :html
      # Posts and collections live in _folders and were published; only
      # _drafts were not.
      if first == "_posts" || collections.key?(first.delete_prefix("_"))
        doc.old_site_status = nil if doc.old_site_status == "hidden" && rel.split("/")[1..].none? { |p| p.start_with?("_") }
      end
      address =
        if first == "_posts" || first == "_drafts"
          post_address(doc)
        elsif (collection = collections[first.delete_prefix("_")]) && first.start_with?("_")
          # Only _posts are posts in Jekyll; a collection's items are pages
          # unless they say otherwise.
          doc.type_hint ||= "page"
          collection_address(doc, first.delete_prefix("_"), collection)
        elsif !first.start_with?("_") || !rel.include?("/")
          page_address(rel)
        end
      add_old_address(doc, address)
    end

    private

    # An HTML page in Jekyll can open with front matter (title, permalink)
    # like a Markdown one; the HTML reader doesn't see it.
    def read_html_front_matter(doc)
      text = File.read(File.join(root, doc.source_path), 4000) rescue ""
      return unless (yaml = text[/\A---\s*\n(.*?)\n---\s*$/m, 1])

      fm = YAML.safe_load(yaml, permitted_classes: [ Date, Time ]) rescue nil
      return unless fm.is_a?(Hash)

      doc.title = fm["title"].to_s.strip if fm["title"].present?
      doc.old_paths = [ fm["permalink"].to_s ] if fm["permalink"].to_s.start_with?("/")
    end

    def skipped_dir?(rel)
      dirs = rel.split("/")[0...-1]
      return true if dirs.any? { |d| TOOL_DIRS.include?(d) }

      Array(config["exclude"]).any? { |ex| rel == ex.to_s.chomp("/") || rel.start_with?("#{ex.to_s.chomp('/')}/") }
    end

    def collections
      @collections ||= case config["collections"]
      when Hash then config["collections"].transform_values { |v| v.is_a?(Hash) ? v : {} }
      when Array then config["collections"].to_h { |name| [ name.to_s, {} ] }
      else {}
      end
    end

    def global_pattern
      value = config["permalink"].presence || "date"
      STYLES.fetch(value.to_s, value.to_s)
    end

    # Posts use the posts collection's permalink when the site sets one.
    def post_pattern
      value = collections.dig("posts", "permalink").presence
      value ? STYLES.fetch(value.to_s, value.to_s) : global_pattern
    end

    def post_address(doc)
      name = File.basename(doc.source_path, ".*").sub(/\A\d{4}-\d{1,2}-\d{1,2}-/, "")
      categories = Array(doc.custom["categories"].presence || doc.custom["category"].presence)
                   .flat_map { |c| c.to_s.split }.map { |c| slugify(c) }
      fill(post_pattern, date_parts(doc).merge(title: name, slug: slugify(name), categories: categories.join("/"),
                                                 output_ext: ".html", name: name))
    end

    def collection_address(doc, name, settings)
      return nil unless settings["output"]

      path = doc.source_path.split("/", 2).last.sub(/\.[^.\/]+\z/, "")
      title = File.basename(path)
      pattern = settings["permalink"].presence || "/:collection/:path:output_ext"
      fill(STYLES.fetch(pattern.to_s, pattern.to_s),
           date_parts(doc).merge(collection: name, path: path, name: title, title: title, slug: slugify(title),
                                 output_ext: ".html", categories: ""))
    end

    # A page lives at its path: about.md → /about.html, or /about/ when the
    # site's addresses end in a slash; index.md → its folder.
    def page_address(rel)
      path = rel.sub(/\.[^.\/]+\z/, "")
      return "/#{File.dirname(path)}/".sub(%r{\A/\./\z}, "/") if File.basename(path) == "index"

      global_pattern.end_with?("/") ? "/#{path}/" : "/#{path}.html"
    end
  end

  # Hugo: hugo.toml (or config.toml) and a content folder. Each page's
  # address comes from its path under content/, a [permalinks] pattern for
  # its section, or its own url:/slug:.
  class Hugo < FilesImporter::Profile
    CONFIGS = %w[hugo.toml hugo.yaml hugo.yml hugo.json config.toml config.yaml config.yml].freeze

    def match?
      config_file.present? && File.directory?(File.join(root, content_dir))
    end

    def config_file = @config_file ||= CONFIGS.map { |name| File.join(root, name) }.find { |path| File.file?(path) }

    def config_text = @config_text ||= (config_file ? File.read(config_file) : "")

    # content/, or the folder mounted as content (hugoDocs mounts content/en).
    def content_dir
      @content_dir ||= begin
        text = config_text
        mount = text.scan(/source\s*[=:]\s*["']([^"']+)["']\s*\n\s*target\s*[=:]\s*["']content["']/).flatten.first
        dir = text[/^\s*contentDir\s*[=:]\s*["']([^"']+)["']/, 1]
        (mount || dir || "content").delete_prefix("./").chomp("/")
      end
    end

    def apply(doc)
      rel = doc.source_path
      return doc unless rel.start_with?("#{content_dir}/")

      path = rel.delete_prefix("#{content_dir}/").sub(/\.[^.\/]+\z/, "")
      # Inside the content folder everything is content (hugoDocs has a
      # templates/ section about templates).
      doc.template_like = false
      section = path.include?("/") ? path.split("/").first : ""
      doc.type_hint ||= "page" unless doc.dated || FilesImporter::Classifier::POST_DIRS.include?(section.downcase)
      if File.basename(path) == "_index"
        doc.list_page = true
        return add_old_address(doc, "/#{File.dirname(path)}/".sub(%r{\A/\./\z}, "/"))
      end
      doc.old_site_status ||= "hidden" if headless?(doc)
      address = page_address(doc, path)
      # Hugo lowercases addresses unless the site says not to.
      address = address&.downcase unless config_text.match?(/disablePathToLower\s*[=:]\s*true/i)
      add_old_address(doc, address)
    end

    private

    # Only what's under the content folder is content.
    def skipped_dir?(rel) = !rel.start_with?("#{content_dir}/")

    def headless?(doc)
      return true if doc.custom["headless"] == true || never_rendered?(doc.custom["build"])

      rel = doc.source_path
      hidden_sections.any? { |dir| rel.start_with?("#{dir}/") && File.basename(rel, ".*") != "_index" }
    end

    def never_rendered?(build) = build.is_a?(Hash) && %w[never false].include?(build["render"].to_s)

    # Sections whose _index.md cascades build: render: never to the pages
    # below it (hugoDocs' glossary terms): those pages never had addresses.
    def hidden_sections
      @hidden_sections ||= Dir.glob(File.join(root, content_dir, "**", "_index.md")).filter_map do |path|
        yaml = File.read(path, 8000)[/\A---\s*\n(.*?)\n---\s*$/m, 1]
        fm = (YAML.safe_load(yaml.to_s, permitted_classes: [ Date, Time ]) rescue nil)
        next unless fm.is_a?(Hash)

        cascades = fm["cascade"].is_a?(Array) ? fm["cascade"] : [ fm["cascade"] ]
        next unless cascades.any? { |c| c.is_a?(Hash) && never_rendered?(c["build"]) }

        File.dirname(path).delete_prefix("#{root}/")
      end
    end

    def page_address(doc, path)
      bundle = File.basename(path) == "index"
      dir = bundle ? File.dirname(path) : path
      section = dir.split("/").first
      name = File.basename(dir)
      name = doc.slug if doc.slug.present?
      if (pattern = permalinks[section]) && dir.include?("/")
        filled = fill(pattern, date_parts(doc).merge(section: section, slug: doc.slug.presence || slugify(doc.title),
                                                     title: slugify(doc.title), filename: name, contentbasename: name))
        return filled if filled
      end
      parent = File.dirname(dir)
      "/#{parent == '.' ? '' : "#{parent}/"}#{name}/"
    end

    def permalinks
      @permalinks ||= begin
        if config_file&.end_with?(".yaml", ".yml", ".json")
          raw = read_yaml(config_file)["permalinks"]
          raw.is_a?(Hash) ? raw.transform_keys(&:to_s).transform_values(&:to_s) : {}
        else
          block = config_text[/^\[permalinks\]\s*\n(.*?)(?=^\[|\z)/m, 1].to_s
          block.lines.each_with_object({}) do |line, out|
            next if line.strip.start_with?("#")
            if (m = line.match(/^\s*["']?([\w.-]+)["']?\s*=\s*["']([^"']+)["']/))
              out[m[1]] = m[2]
            end
          end
        end
      end
    end
  end
end
