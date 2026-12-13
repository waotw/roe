# frozen_string_literal: true

# What the sidebar covers, asked from outside a view.
#
# This lived in LayoutHelper, which meant only the layout could ask. The
# metadata editor needs the same answers — whether to offer a `show_sidebar`
# field at all, and what it should default to — and a helper reachable only
# from a rendering view can't supply them.
#
# The rules, in order:
#
#   No sidebar file       → no sidebar anywhere. The field is pointless, so
#                           the editor doesn't offer it.
#   No scope (or "all")   → the sidebar is on for the whole site.
#   A scope               → on only for the content types it names.
#
# A file's own `show_sidebar` overrides whatever this says. That's
# LayoutHelper's job; this only answers what happens without one.
class Sidebar
  FILE = -> { File.join(RoeSitePaths::SITE_PATH, "layout", "sidebar.md") }
  NAME_RE  = /\A[a-z0-9][a-z0-9_-]*\z/i
  NAMED_RE = /\Asidebar-([a-z0-9][a-z0-9_-]*)\.md\z/i

  # The content types a scope can name, matching what LayoutHelper works out
  # from the current request.
  TYPES = %w[posts pages documentation products].freeze

  # Editor resource types are singular; scopes are plural.
  RESOURCE_TYPES = { "post" => "posts", "page" => "pages", "product" => "products",
                     "documentation" => "documentation" }.freeze

  class << self
    def path = FILE.call

    def exists? = File.exist?(path)

    def names
      dir = LayoutFiles.dir
      return [] unless Dir.exist?(dir)

      Dir.children(dir)
         .filter_map { |f| f[NAMED_RE, 1]&.downcase if File.file?(File.join(dir, f)) }
         .sort
    end

    def named_path(name)
      clean = name.to_s.strip.downcase
      return nil unless clean.match?(NAME_RE)

      File.join(LayoutFiles.dir, "sidebar-#{clean}.md")
    end

    def named_exist?(name)
      p = named_path(name)
      p.present? && File.exist?(p)
    end

    def read_named(name)
      p = named_path(name)
      return nil unless p && File.exist?(p)

      File.read(p)
    end

    def write_named(name, content)
      p = named_path(name)
      return false unless p && File.exist?(p)

      File.write(p, content)
      true
    end

    def rename_named(old_name, new_name)
      old_p = named_path(old_name)
      new_p = named_path(new_name)
      return :invalid unless old_p && new_p && File.exist?(old_p)
      return :exists if File.exist?(new_p)

      File.rename(old_p, new_p)
      :ok
    end

    def delete_named(name)
      p = named_path(name)
      return false unless p && File.exist?(p)

      File.delete(p)
      true
    end

    def path_for(name = nil)
      return named_path(name) if name.present? && named_exist?(name)

      path
    end

    def next_duplicate_name(base = "copy")
      candidate = base
      n = 2
      while named_exist?(candidate)
        candidate = "#{base}-#{n}"
        n += 1
      end
      candidate
    end

    # The scope as a list. "all" means every type.
    def scope
      return [ "all" ] unless exists?

      value = frontmatter["scope"] || "all"
      case value
      when String then value.split(",").map(&:strip).reject(&:blank?).presence || [ "all" ]
      when Array  then value.map(&:to_s)
      else             [ "all" ]
      end
    end

    # Whether the sidebar shows for this content type when the file says
    # nothing. `type` may be singular (the editor's resource type) or plural.
    def covers?(type)
      return false unless exists?

      plural = RESOURCE_TYPES.fetch(type.to_s, type.to_s)
      s = scope
      s.include?("all") || s.include?(plural)
    end

    # Frontmatter for the default sidebar, or for a named sidebar merged over
    # the default sidebar so position/mobile/mobile_style are inherited.
    def frontmatter(name = nil)
      base = read_frontmatter(path)
      return base if name.blank?

      named = named_path(name)
      return base unless named && File.exist?(named)

      base.merge(read_frontmatter(named))
    end

    private

    def read_frontmatter(file_path)
      return {} unless File.exist?(file_path)

      parsed = FrontMatterParser::Parser.parse_file(file_path)
      parsed.front_matter || {}
    rescue StandardError => e
      Rails.logger.error "[Sidebar] Couldn't parse #{file_path}: #{e.message}"
      {}
    end
  end
end
