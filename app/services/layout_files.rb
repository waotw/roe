# Canonical resolution for the fixed layout files (header, footer, sidebar).
#
# `header` supersedes the legacy `navigation.md`: both names point at the same
# slot (the top position), `header.md` wins, and a one-time migration renames
# navigation → header so header is canonical going forward. The read-fallback
# means an old `navigation.md` (e.g. arriving via Site Sync) still works.
module LayoutFiles
  # name => filenames to try, in preference order (first is canonical for writes)
  NAMES = {
    "header"     => %w[header navigation],
    "navigation" => %w[header navigation], # alias for legacy callers
    "footer"     => %w[footer],
    "sidebar"    => %w[sidebar]
  }.freeze

  KEYS = %w[header footer sidebar].freeze
  ACTIVE_FILES = NAMES.values.flatten.uniq.map { |n| "#{n}.md" }.freeze
  EXTRA_NAME_RE = /\A[a-z0-9][a-z0-9._-]*\.md\z/i

  module_function

  def dir
    File.join(RoeSitePaths::SITE_PATH, "layout")
  end

  # The existing file for `name`, or its canonical path when none exists yet.
  def path(name)
    candidates(name).map { |n| File.join(dir, "#{n}.md") }.find { |p| File.exist?(p) } ||
      File.join(dir, "#{candidates(name).first}.md")
  end

  def exist?(name)
    candidates(name).any? { |n| File.exist?(File.join(dir, "#{n}.md")) }
  end

  def candidates(name)
    NAMES[name.to_s] || [ name.to_s ]
  end

  # Inactive layout files sitting alongside header.md/footer.md/sidebar.md
  # (e.g. header.imported.md, footer.replaced.md), sorted by name.
  # Named sidebars (`sidebar-<name>.md`) are active and managed separately.
  def extra_files
    return [] unless Dir.exist?(dir)

    Dir.children(dir)
       .select { |f| f.end_with?(".md") && !ACTIVE_FILES.include?(f) && !f.match?(Sidebar::NAMED_RE) && File.file?(File.join(dir, f)) }
       .sort
  end

  # Safe absolute path for an inactive layout filename, or nil if invalid.
  # The path of an inactive layout file, for a name that came from a request.
  # Only ever a file already listed in the folder (extra_files), so the name
  # can't reach anywhere else — the path is built from the listing, never from
  # what was asked for.
  def extra_path(filename)
    name = filename.to_s
    return nil unless name.match?(EXTRA_NAME_RE)

    found = extra_files.find { |f| f == name }
    found && File.join(dir, found)
  end

  # True when the active layout file is missing, blank (ignoring frontmatter),
  # or still matches the template Roe ships with — so an import can safely
  # suggest replacing it directly.
  def default_or_empty?(name)
    file_path = name.to_s == "sidebar" ? File.join(dir, "sidebar.md") : path(name)
    return true unless File.exist?(file_path)

    raw = File.read(file_path).gsub(/\r\n/, "\n")
    body = raw.sub(/\A---\s*\n(?:.*?\n)?---\s*(?:\n|\z)/m, "").strip
    return true if body.empty?

    shipped = SiteTemplates::Loader.render(folder: "minimum", template: "layout/#{name}.md").gsub(/\r\n/, "\n")
    normalize_shipped(raw) == normalize_shipped(shipped)
  rescue ArgumentError
    false
  end

  def normalize_shipped(text)
    text.strip.gsub(/©\s*\d{4}/, "© YEAR")
  end

  # One-time: rename navigation.md → header.md so header is canonical. Safe and
  # idempotent — only fires when the old file is there and the new one isn't.
  def migrate_navigation_to_header!
    nav    = File.join(dir, "navigation.md")
    header = File.join(dir, "header.md")
    return unless File.exist?(nav) && !File.exist?(header)

    File.rename(nav, header)
    Rails.logger.info "[LayoutFiles] Renamed navigation.md → header.md"
  rescue => e
    Rails.logger.warn "[LayoutFiles] navigation→header migration skipped: #{e.class} #{e.message}"
  end
end
