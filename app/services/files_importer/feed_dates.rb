require "nokogiri"

# Dates from the feeds and sitemaps saved with a site (feed.xml, an Atom
# feed, sitemap.xml), by the address of each page they list. A feed's date is
# when the post was published; a sitemap's is when the page last changed, so
# a feed wins.
class FilesImporter::FeedDates
  FILES = %w[.xml .rss .atom].freeze

  def self.build(root, ignore_dirs: [])
    dates = {}
    weak = {}
    Dir.glob(File.join(root, "**", "*")).sort.each do |path|
      next unless File.file?(path) && FILES.include?(File.extname(path).downcase)
      next if (path.delete_prefix("#{root}/").split("/") & ignore_dirs).any?

      read(path).each do |address, date, kind|
        target = kind == :sitemap ? weak : dates
        target[key(address)] ||= date
      end
    rescue StandardError => e
      Rails.logger.warn "[FilesImporter::FeedDates] #{path}: #{e.message}"
    end
    new(weak.merge(dates))
  end

  # [address, date, :feed|:sitemap] for each entry with both.
  def self.read(path)
    xml = Nokogiri::XML(File.read(path, 20_000_000))
    xml.remove_namespaces!
    rows = []
    xml.css("entry").each do |entry|
      link = entry.at_css("link[rel=alternate]") || entry.at_css("link")
      rows << [ link&.[]("href"), text(entry, "published") || text(entry, "updated"), :feed ]
    end
    xml.css("item").each do |item|
      address = text(item, "link") || (item.at_css("guid")&.[]("isPermaLink") != "false" && text(item, "guid"))
      rows << [ address, text(item, "pubDate") || text(item, "date"), :feed ]
    end
    xml.css("url").each { |url| rows << [ text(url, "loc"), text(url, "lastmod"), :sitemap ] }
    rows.filter_map do |address, raw, kind|
      date = (Time.zone.parse(raw.to_s) rescue nil) || (Time.rfc2822(raw.to_s) rescue nil)
      address.present? && date ? [ address, date.utc.iso8601, kind ] : nil
    end
  end

  def self.text(node, name) = node.at_css(name)&.text&.strip.presence

  # The same page however it's written: with or without the host, .html,
  # index.html or a trailing slash, percent-encoded or not.
  def self.key(address)
    path = address.to_s.strip.sub(%r{\A[a-z][a-z0-9+.-]*://[^/]+}i, "").split(/[?#]/).first.to_s
    path = CGI.unescape(path.gsub("+", "%2B"))
    path = "/#{path}" unless path.start_with?("/")
    path.sub(%r{/index\.html?\z}i, "/").sub(/\.html?\z/i, "").chomp("/").downcase.presence || "/"
  end

  def self.none = new({})

  def initialize(dates)
    @dates = dates
  end

  def empty? = @dates.empty?

  # The date for a page, looked up by any of its addresses.
  def for(addresses)
    Array(addresses).each do |address|
      date = @dates[self.class.key(address)]
      return date if date
    end
    nil
  end
end
