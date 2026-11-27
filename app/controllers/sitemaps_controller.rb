# /sitemap.xml for a site Roe serves: every public page (Sitemap), at the
# Site URL's address. Static builds write the same list to sitemap.xml.
class SitemapsController < ApplicationController
  skip_before_action :require_authentication

  def show
    render xml: Sitemap.xml(helpers.full_site_url)
  end
end
