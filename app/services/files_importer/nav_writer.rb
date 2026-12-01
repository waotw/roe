# Writes an extracted nav into a layout file — the header (inline links with
# `**|**` separators) or the sidebar (a bullet list) — and an extracted
# footer into footer.md. If the target already has content, it's backed up
# to <name>.replaced.md first so nothing is lost. Returns the path written.
class FilesImporter::NavWriter
  def self.write(links, target:)
    path = target.to_s == "sidebar" ? File.join(LayoutFiles.dir, "sidebar.md") : LayoutFiles.path("header")
    markdown = target.to_s == "sidebar" ? sidebar_markdown(links) : header_markdown(links)
    replace(path, markdown)
  end

  def self.write_footer(markdown)
    replace(LayoutFiles.path("footer"), "#{markdown.strip}\n")
  end

  # Does the layout file for header/sidebar/footer have anything in it yet?
  # The review only suggests filling an empty one.
  def self.empty?(name)
    path = name.to_s == "sidebar" ? File.join(LayoutFiles.dir, "sidebar.md") : LayoutFiles.path(name)
    !File.exist?(path) || File.read(path).sub(/\A---\s*\n(?:.*?\n)?---\s*(?:\n|\z)/m, "").strip.empty?
  end

  def self.replace(path, markdown)
    FileUtils.mkdir_p(File.dirname(path))
    if File.exist?(path) && File.read(path).strip.present?
      backup = File.join(File.dirname(path), "#{File.basename(path, '.md')}.replaced.md")
      FileUtils.cp(path, backup)
    end

    File.write(path, markdown)
    path
  end

  def self.header_markdown(links)
    links.each_with_index.map do |l, i|
      separator = i < links.size - 1 ? " **|**" : ""
      "[#{l[:text]}](#{l[:href]})#{separator}"
    end.join("\n") + "\n"
  end

  def self.sidebar_markdown(links)
    "---\nposition: left\nscope: all\n---\n\n" +
      links.map { |l| "- [#{l[:text]}](#{l[:href]})" }.join("\n") + "\n"
  end
end
