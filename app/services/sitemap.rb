# The site's sitemap: every public page, so search engines find them without
# waiting to come across them through links. One list for both the site Roe
# serves (/sitemap.xml, SitemapsController) and the static build
# (StaticGenerator#generate_sitemap), so the two can't disagree.
#
# Listed: the home page as /, published pages and posts, published docs (Roe's
# own only when the site publishes them), published products and the category
# listings that have no page of their own (with the store on).
#
# Left out: drafts and unlisted items (`status: unlisted` is Roe's "don't
# surface this"), anything only paid members can open (`audience: only_paid`),
# the member pages (sign-in, checkout and the like, which are steps, not
# pages), and the 404 page.
module Sitemap
  module_function

  # [[address, last changed], ...] for `host` ("https://example.com").
  def entries(host)
    host = host.to_s.chomp("/")
    home = Page.home
    hidden = [ home&.id, SystemPages.find("not_found")&.id ].compact

    list = []
    list << [ "#{host}/", home.updated_at ] if home&.published?
    pages.each { |page| list << [ "#{host}#{page.public_url}", page.updated_at ] unless hidden.include?(page.id) }
    open_to_all(Post.published).each { |post| list << [ "#{host}#{post.public_url}", post.updated_at ] }
    docs.each { |doc| list << [ "#{host}#{doc.public_url}", doc.updated_at ] }
    store_entries(host).each { |entry| list << entry }
    list.uniq(&:first)
  end

  def xml(host)
    out = +%(<?xml version="1.0" encoding="UTF-8"?>\n)
    out << %(<urlset xmlns="http://www.sitemaps.org/schemas/sitemap/0.9">\n)
    entries(host).each do |loc, lastmod|
      out << "  <url>\n"
      out << "    <loc>#{ERB::Util.html_escape(loc)}</loc>\n"
      out << "    <lastmod>#{lastmod.utc.iso8601}</lastmod>\n" if lastmod
      out << "  </url>\n"
    end
    out << "</urlset>\n"
  end

  def pages
    open_to_all(Page.published)
      .where.not("file_path LIKE ?", "%/pages/members/%")
      .where("COALESCE(json_extract(metadata, '$.page_type'), '') NOT IN (?)", Page::MEMBER_PAGE_TYPES)
  end

  def docs
    scope = Documentation.published
    scope = scope.where("file_path NOT LIKE ?", "%/documentation/roe/%") unless Documentation.roe_docs_published?
    scope
  end

  def store_entries(host)
    return [] unless SiteFeature.store_enabled?

    products = open_to_all(Product.published).map { |product| [ "#{host}#{product.public_url}", product.updated_at ] }
    listings = StorePages.categories.reject { |category| StorePages.category_page(category) }
                         .map { |category| [ "#{host}#{StorePages.listing_url(category)}", nil ] }
    products + listings
  end

  def open_to_all(scope)
    scope.where("COALESCE(json_extract(metadata, '$.audience'), '') NOT IN (?, ?)", "only_paid", "lifetime")
  end
end
