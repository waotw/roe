# Writes an extracted nav into a layout file — the header (inline links with
# `**|**` separators) or the sidebar (a bullet list) — and an extracted
# footer into footer.md. If the target already has content, it's backed up
# to <name>.replaced.md first so nothing is lost. Returns the path written.
class FilesImporter::NavWriter
  def self.write(links, target:, mode: :replace, side: "left")
    slot = target.to_s == "sidebar" ? "sidebar" : "header"
    markdown = slot == "sidebar" ? sidebar_markdown(links, side: side) : header_markdown(links)
    if mode.to_sym == :imported
      write_imported(slot, markdown)
    else
      path = slot == "sidebar" ? File.join(LayoutFiles.dir, "sidebar.md") : LayoutFiles.path("header")
      replace(path, markdown)
    end
  end

  def self.write_footer(markdown, mode: :replace)
    content = "#{markdown.strip}\n"
    if mode.to_sym == :imported
      write_imported("footer", content)
    else
      replace(LayoutFiles.path("footer"), content)
    end
  end

  def self.write_imported(slot, markdown)
    path = File.join(LayoutFiles.dir, "#{slot}.imported.md")
    FileUtils.mkdir_p(File.dirname(path))
    File.write(path, markdown)
    path
  end

  # True when the layout file is missing, blank, or still Roe's shipped
  # default — so replacing it directly is safe to recommend.
  def self.default_or_empty?(name)
    LayoutFiles.default_or_empty?(name)
  end

  def self.empty?(name)
    default_or_empty?(name)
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

  def self.sidebar_markdown(links, side: "left")
    pos = side.to_s == "right" ? "right" : "left"
    "---\nposition: #{pos}\nscope: all\n---\n\n" +
      links.map { |l| "- [#{l[:text]}](#{l[:href]})" }.join("\n") + "\n"
  end
end
