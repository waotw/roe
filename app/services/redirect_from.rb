# Old addresses listed on an item itself, in its `redirect_from:` field:
#
#   redirect_from:
#     - /2019/05/my-essay/
#     - /?p=1234
#
# A visitor to any of them is sent (301) to the item's current address. The
# name is the one Jekyll (GitHub Pages), Gatsby and Astro's plugin use.
#
# Why on the item and not in redirects.yml: an importer would otherwise write
# a rule per item, thousands for a big site, burying the hand-written ones.
# On the item, the old addresses go when the item is deleted, follow it when
# it's renamed, and travel with its file through Site Sync.
#
# Where it's answered:
#   - addresses without a query, when the address would otherwise be a 404
#     (ApplicationController#render_not_found), so a live item at the same
#     address always wins and normal requests never look here;
#   - addresses with a query (/?p=1234, the old WordPress form), ahead of
#     routing (SiteRedirectsMiddleware), since /?p=1234 is the home page to the
#     router and never reaches a 404;
#   - static builds: a redirect page per address (StaticRedirects); queries
#     can't be.
#
# Only items that aren't drafts redirect. Two items claiming one address: the
# first wins (posts, pages, products, docs, then oldest first), and
# `conflicts` lists the rest for the Links page.
module RedirectFrom
  MODELS = %w[Post Page Product Documentation].freeze
  RECHECK_SECONDS = Rails.env.test? ? 0 : 5

  Entry = Struct.new(:from, :model, :id, keyword_init: true) do
    def record = model.constantize.find_by(id: id)
  end

  @mutex = Mutex.new

  module_function

  # The item's current address for a request, or nil. `query` is the raw
  # query string. A path match keeps the request's query on the way through;
  # a query match (/?p=12) doesn't, since the query was the old address.
  def target_for(path, query = nil)
    index = current_index
    return nil if index[:paths].empty?

    normalized = normalize_path(path)
    if query.present?
      entry = index[:paths]["#{normalized}?#{query}"]
      if entry
        target = address_of(entry)
        return target if target && target != "#{normalized}?#{query}"
      end
    end

    entry = index[:paths][normalized]
    target = address_of(entry)
    return nil unless target && normalize_path(target) != normalized

    query.present? ? "#{target}?#{query}" : target
  end

  # Ahead of routing, for a request with a query: only an old address that
  # includes the query (/?p=12). A plain path match waits for the 404, so a
  # live item at that address wins.
  def target_for_query(path, query)
    return nil if query.blank?

    index = current_index
    return nil unless index[:query]

    address_of(index[:paths]["#{normalize_path(path)}?#{query}"])
  end

  # Every old address and where it goes, for static builds and the 404 list.
  def entries
    current_index[:paths].values
  end

  def paths
    current_index[:paths].keys
  end

  # [[address, winning item, losing item], ...]
  def conflicts
    current_index[:conflicts]
  end

  # One value from a file: an address, a full URL on this site, or a
  # comma-separated list (what the editor writes back). Returns the
  # normalized addresses: /path or /path?query, no trailing slash, no #part.
  def normalize_list(value)
    list = value.is_a?(Array) ? value : value.to_s.split(",")
    list.filter_map { |item| normalize(item) }.uniq
  end

  def normalize(value)
    text = value.to_s.strip.delete_prefix('"').delete_suffix('"').strip
    return nil if text.empty?

    if text.match?(%r{\Ahttps?://}i)
      uri = URI.parse(text) rescue nil
      return nil unless uri && own_host?(uri.host)

      text = uri.path.presence || "/"
      text += "?#{uri.query}" if uri.query.present?
    end
    return nil unless text.start_with?("/") && !text.start_with?("//")

    path, _, query = text.split("#", 2).first.partition("?")
    path = normalize_path(path)
    return nil if path == "/" && query.blank? # the home page itself

    query.present? ? "#{path}?#{query}" : path
  end

  # Decoded, so /Closer:%20a%20video.html and "/Closer: a video.html" (as
  # an importer writes it) are the same address.
  def normalize_path(path)
    path = decode(path).chomp("/")
    path.empty? ? "/" : path
  end

  # %20 → space and so on; unlike CGI.unescape, a + stays a + (it's only a
  # space in a query).
  def decode(path)
    decoded = path.to_s.gsub(/%\h\h/) { |code| code[1..].hex.chr }.force_encoding(Encoding::UTF_8)
    decoded.valid_encoding? ? decoded : path.to_s
  end

  def own_host?(host)
    site = URI.parse(SiteConfig.get("url").to_s).host rescue nil
    return false if host.blank? || site.blank?

    host.downcase.delete_prefix("www.") == site.downcase.delete_prefix("www.")
  end

  # Percent-encoded: an imported item can keep a file name with spaces
  # ("Closer: a music video"), and Rails won't redirect to an address with a
  # raw space in it (OpenRedirectError, answered as a 404).
  def address_of(entry)
    url = entry&.record&.public_url
    url && URI::RFC2396_PARSER.escape(url)
  end

  # Built from the items that list old addresses, rebuilt when any of the
  # four tables changes. Checked at most every RECHECK_SECONDS per process,
  # so a new redirect_from works within seconds without a query per request.
  def current_index
    @mutex.synchronize do
      now = Process.clock_gettime(Process::CLOCK_MONOTONIC)
      if @index.nil? || now - @checked_at > RECHECK_SECONDS
        @checked_at = now
        stamp = MODELS.map { |name| model = name.constantize; [ model.maximum(:updated_at), model.count ] }
        if stamp != @stamp
          @index = build_index
          @stamp = stamp
        end
      end
      @index
    end
  end

  def reset!
    @mutex.synchronize { @index = nil; @stamp = nil }
  end

  def build_index
    paths = {}
    conflicts = []
    MODELS.each do |name|
      name.constantize.not_draft.where("json_extract(metadata, '$.redirect_from') IS NOT NULL").order(:id).each do |record|
        normalize_list(record.metadata["redirect_from"]).each do |from|
          entry = Entry.new(from: from, model: name, id: record.id)
          if (winner = paths[from])
            conflicts << [ from, winner, entry ]
          else
            paths[from] = entry
          end
        end
      end
    end
    { paths: paths, query: paths.keys.any? { |p| p.include?("?") }, conflicts: conflicts }
  end
end
