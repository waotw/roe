# Old and new addresses across one import, shared by the importers. Every
# item says where it lived on the old site; once all of them are written,
# this rewrites links between them to their new Roe addresses and works out
# each item's redirect_from: list (RedirectFrom).
#
#   addresses = ImportAddresses.new(items, hosts: [ "thebriefcase.org" ])
#   body, count = addresses.rewrite_links(body, item)
#   addresses.redirect_from(item)   # => [ "/articles/the-breakup.html" ]
#
# An address is matched loosely, the way static hosts serve them: with or
# without .html, a trailing slash or index.html, and percent-encoding.
class ImportAddresses
  # key:       anything that identifies the item to the caller
  # old_paths: where it lived: root paths or full URLs on the old site. These
  #            become redirect_from entries.
  # link_paths: more addresses links may use but nobody visited (a Markdown
  #            file's own path, linked as other-note.md). Links only.
  # base_path: its own old path, which relative links are resolved against
  # new_url:   its Roe address
  Item = Struct.new(:key, :old_paths, :link_paths, :base_path, :new_url, keyword_init: true)

  # Markdown [text](url "title"), not images; and href="…" in HTML left in it.
  MARKDOWN_LINK = /(?<!!)\[((?:[^\[\]]|\[[^\]]*\])*)\]\(\s*<?([^)\s>]+)>?((?:\s+"[^"]*")?)\s*\)/
  HTML_HREF = /(\shref=)(["'])([^"']+)\2/i
  OTHER_SCHEME = /\A(?:[a-z][a-z0-9+.-]*:(?!\/\/)|#)/i

  def initialize(items, hosts: [])
    @hosts = hosts.compact.map { |h| bare_host(h) }.uniq
    @items = items
    @lookup = {}
    items.each do |item|
      (Array(item.old_paths) + Array(item.link_paths)).each do |address|
        key = key_for(address)
        @lookup[key] ||= item if key
      end
    end
  end

  # [body with links to other items of the import pointing at their new
  # addresses, number of links changed]. Media and links elsewhere are left.
  def rewrite_links(body, item)
    count = 0
    swap = lambda do |href|
      target = target_for(href, item.base_path)
      count += 1 if target
      target
    end

    body = body.to_s.gsub(MARKDOWN_LINK) do
      text, href, title = $1, $2, $3
      (target = swap.call(href)) ? "[#{text}](#{target}#{title})" : $&
    end
    body = body.gsub(HTML_HREF) do
      attr, quote, href = $1, $2, $3
      (target = swap.call(href)) ? "#{attr}#{quote}#{target}#{quote}" : $&
    end
    [ body, count ]
  end

  # The new address for a link written on the old site's pages (a nav or
  # footer link), or the link as it was when it isn't to an imported item.
  # The old home page is this site's home page.
  def new_address(href)
    trimmed = href.to_s.strip
    return "/" if trimmed.present? && trimmed.match?(%r{\A(?:\./|/)?(?:index\.html?)?\z}i)

    target_for(href, "/") || href
  end

  # Links in Markdown (a footer) pointed at their new addresses.
  def rewrite_markdown(markdown)
    rewrite_links(markdown, Item.new(key: nil, base_path: "/")).first
  end

  # The other items a body links to (their keys), each once.
  def linked_keys(body, item)
    hrefs = body.to_s.scan(MARKDOWN_LINK).map { |m| m[1] } + body.to_s.scan(HTML_HREF).map { |m| m[2] }
    hrefs.filter_map { |href| found_item(href, item.base_path)&.key }.uniq - [ item.key ]
  end

  # The item's old addresses as root paths, minus its new one. A full URL
  # on one of the old site's hosts keeps its path; on another host it's
  # left out (it was never this site's address).
  # Compared exactly (only a trailing slash and encoding aside): /about.html
  # is a different address from /about, so a visitor to it needs the redirect.
  def redirect_from(item)
    new_path = RedirectFrom.normalize_path(item.new_url)
    Array(item.old_paths).filter_map { |address| visited_path(address) }
                         .reject { |path| RedirectFrom.normalize_path(path) == new_path }
                         .uniq
  end

  private

  # The new address (with the link's #part) for a link to another item, or
  # nil when it doesn't point at one.
  def target_for(href, base_path)
    found = found_item(href, base_path)
    return nil unless found

    fragment = href[/#.*\z/]
    "#{URI::RFC2396_PARSER.escape(found.new_url)}#{fragment}"
  end

  def found_item(href, base_path)
    return nil if href.blank? || href.match?(OTHER_SCHEME)

    @lookup[key_for(href, base_path)]
  end

  # A comparable form of an address: decoded path, no host, no query or
  # #part, no index.html, .html/.htm/.md or trailing slash. nil when it isn't
  # an address on the old site, or is its home page.
  def key_for(address, base_path = nil)
    path = path_of(address, base_path)
    return nil unless path

    path = RedirectFrom.decode(path.split(/[?#]/).first.to_s)
    path = path.sub(%r{/index\.(?:html?|md)\z}i, "/").sub(/\.(?:html?|md|markdown)\z/i, "").chomp("/")
    path.presence
  rescue ArgumentError
    nil
  end

  def path_of(address, base_path)
    address = address.to_s.strip
    return nil if address.empty?

    # Read by hand, not URI.parse: old addresses often have spaces in them.
    if (full = address.match(%r{\A(?:https?:)?//([^/?#]+)([^?#]*)}i))
      host = full[1].sub(/\A.*@/, "").sub(/:\d+\z/, "")
      return nil unless @hosts.include?(bare_host(host))

      return full[2].presence || "/"
    end
    return address if address.start_with?("/")
    return nil unless base_path

    # Relative to the item's folder. Not URI.join: old file names often
    # have spaces, which URI refuses.
    dir = File.dirname("/#{base_path.delete_prefix('/')}")
    File.expand_path(address.split(/[?#]/).first.to_s, dir)
  end

  # The address a visitor used: index.html as its folder (/articles/x/).
  def visited_path(address)
    path = path_of(address, nil)
    return nil unless path

    path = path.split(/[?#]/).first.to_s
    path = path.sub(%r{/index\.html?\z}i, "/")
    path == "/" ? nil : path
  end

  def bare_host(host)
    host.to_s.downcase.delete_prefix("www.")
  end
end
