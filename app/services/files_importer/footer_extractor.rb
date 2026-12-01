# Finds the footer an imported HTML site repeats on its pages: <footer>, or a
# box whose id or class is footer. The most common one (by its text) wins
# when at least two pages share it, converted to Markdown for the layout's
# footer.md (NavWriter.write_footer). Returns nil when there's none.
class FilesImporter::FooterExtractor
  Footer = Struct.new(:markdown, :sources, keyword_init: true)

  SELECTOR = "footer, #footer, .footer, #site-footer, .site-footer"

  def self.extract(root)
    new(root).extract
  end

  def initialize(root)
    @root = File.expand_path(root)
  end

  def extract
    tally = {}
    html_files.each do |path|
      node = footer_in(path)
      next unless node

      text = node.text.squish
      next if text.empty?

      entry = (tally[text] ||= { html: node.inner_html, sources: [] })
      entry[:sources] << relative(path)
    end
    best = tally.values.max_by { |e| e[:sources].size }
    return nil unless best && best[:sources].size >= 2

    markdown = HtmlToMarkdown.new.convert(best[:html])
    markdown.present? ? Footer.new(markdown: markdown, sources: best[:sources]) : nil
  end

  private

  # The outermost footer on the page (a .footer inside <footer> is the same one).
  def footer_in(path)
    doc = Nokogiri::HTML(File.read(path))
    doc.css(SELECTOR).find { |node| node.ancestors.none? { |a| a.element? && a.matches?(SELECTOR) } }
  rescue StandardError
    nil
  end

  def html_files
    Dir.glob(File.join(@root, "**", "*"), File::FNM_DOTMATCH)
       .reject { |p| (p.split(File::SEPARATOR) & FilesImporter::Runner::IGNORE_DIRS).any? }
       .select { |p| File.file?(p) && %w[.html .htm].include?(File.extname(p).downcase) }
  end

  def relative(path)
    Pathname.new(File.expand_path(path)).relative_path_from(Pathname.new(@root)).to_s
  end
end
