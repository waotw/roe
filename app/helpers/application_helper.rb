module ApplicationHelper
  def site_title
    SiteConfig.get("title").presence || "(set site title in Settings → site)"
  end

  # True only while an admin preview action is re-rendering content from the
  # editor. This is what lets Roe's amber block warnings appear in a preview in
  # any environment while never appearing on a published URL.
  #
  # The test is which controller is rendering, because the preview actions
  # render the very same views and helpers as the public site — @preview_mode
  # alone can't tell them apart. It's also set by setup_theme_preview, which
  # runs on the real published URL from a public controller, and a published URL
  # showing diagnostics is the one thing this must never do.
  #
  # Both halves matter: @preview_mode is never true for an unauthenticated
  # visitor, and an admin controller never serves a public page.
  def editor_preview?
    @preview_mode.present? && controller_path.start_with?("admin/")
  end

  # The actual on-disk name of the Roe root folder. Usually "roe", but a user
  # may have it as "roe-v0.2.0" (versioned download) or renamed to their site
  # name. Use this — and roe_folder_path — anywhere a /roe path is shown so
  # the UI reflects what's really on their machine.
  def roe_folder_name
    File.basename(RoeSitePaths::ROE_ROOT)
  end

  # Display path rooted at the real Roe folder name, e.g.
  #   roe_folder_path("backups", "live", "database") => "roe/backups/live/database"
  def roe_folder_path(*segments)
    ([ roe_folder_name ] + segments.map(&:to_s)).join("/")
  end

  # Reads an SVG and returns it as inline HTML so CSS (currentColor, width/
  # height via class) can style it directly. Resolution: the site's own copy
  # at site/system/assets/images/ wins; otherwise fall back to the icon Roe
  # ships in app/assets/images/icons/ so bundled icons (e.g. search.svg) work
  # out of the box. Returns nil if the filename is blank or nothing is found.
  def inline_system_svg(filename, **html_options)
    return nil if filename.blank?
    return nil unless filename.end_with?(".svg")

    path = File.join(RoeSitePaths::SITE_PATH, "system", "assets", "images", filename)
    unless File.exist?(path)
      path = Rails.root.join("app", "assets", "images", "icons", filename).to_s
    end
    return nil unless File.exist?(path)

    svg = File.read(path)

    # Merge any html_options (class, title, aria-label, etc.) onto the root <svg> element
    unless html_options.empty?
      svg = svg.sub(/<svg([^>]*)>/i) do
        tag_attrs = $1
        html_options.each do |key, value|
          attr = key.to_s.dasherize
          if tag_attrs =~ /#{attr}="[^"]*"/
            tag_attrs = tag_attrs.gsub(/#{attr}="[^"]*"/, "#{attr}=\"#{value}\"")
          else
            tag_attrs += " #{attr}=\"#{value}\""
          end
        end
        "<svg#{tag_attrs}>"
      end
    end

    svg.html_safe
  end

  # Reads the persistent update-available flag written by CheckForUpdatesJob.
  # No network call — just a cache read. The flag has no TTL so the dot
  # stays visible across restarts until an update completes.
  def update_available?
    Rails.cache.read(RoeUpdater::VersionChecker::UPDATE_AVAILABLE_KEY) == true
  end

  # Themes and site scripts with a newer version shipped than the site has —
  # see ShippedFileInspector.pending_updates. Memoized per request: the nav
  # dot and the Updates page note can both ask on one render.
  def shipped_file_updates
    @shipped_file_updates ||= ShippedFileInspector.pending_updates
  end

  # Returns a CSP nonce safe to embed in inline <script>/<style> tags,
  # or nil when CSP isn't active for this render. The nil case matters
  # for the static-site generator: ApplicationController.render builds
  # a synthesized request whose middleware stack hasn't computed a
  # CSP nonce, and calling request.content_security_policy_nonce
  # there can raise or hang on configuration paths that assume a real
  # request lifecycle. Returning nil makes downstream HTML emit
  # <script> tags without a nonce attribute — which is correct for
  # the static path because the static server doesn't issue a CSP
  # header to enforce against, so absent nonces are silently allowed.
  def safe_csp_nonce
    return nil if @static_generation
    return nil unless defined?(request) && request.respond_to?(:content_security_policy_nonce)
    request.content_security_policy_nonce
  rescue StandardError => e
    Rails.logger.debug "[ApplicationHelper] safe_csp_nonce returned nil: #{e.class}: #{e.message}"
    nil
  end

  def safe_system_image_path(filename, **options)
    return nil if filename.blank?
    system_image_path(filename, **options)
  rescue ActionController::UrlGenerationError
    nil
  end

  # Resolve a config-stored image reference (logo, favicon, podcast artwork,
  # …) to a usable URL. These fields historically held a bare filename served
  # from /site/system/assets/images via /system/images/<name>. They may now
  # also hold an absolute path — e.g. /media/images/logo.svg uploaded through
  # the main Media browser — or a full URL, which is used as-is. This lets an
  # image uploaded to /media work in config without moving it into the
  # global-images folder. Returns nil for blank / "none".
  def config_image_path(value, **options)
    v = value.to_s.strip
    return nil if v.empty? || v == "none"
    return v if v.start_with?("http://", "https://", "/")

    safe_system_image_path(v, **options)
  end

  def safe_system_image_url(filename, **options)
    return nil if filename.blank?
    system_image_url(filename, **options)
  rescue ActionController::UrlGenerationError
    nil
  end

  # Safe media URL helpers for audio/video
  def safe_media_path(filename, **options)
    return nil if filename.blank?
    media_path(filename, **options)
  rescue ActionController::UrlGenerationError => e
    Rails.logger.warn "⚠️  Invalid media path: #{filename}"
    nil
  end

  def safe_media_url(filename, **options)
    return nil if filename.blank?
    media_url(filename, **options)
  rescue ActionController::UrlGenerationError => e
    Rails.logger.warn "⚠️  Invalid media URL: #{filename}"
    nil
  end

  # Feature flag predicates — delegated to SiteFeature so models can use
  # the same checks without pulling in the helper context.
  def members_enabled?            = SiteFeature.members_enabled?
  def always_show_member_icon?    = SiteFeature.always_show_member_icon?
  def payments_enabled?           = SiteFeature.payments_enabled?
  def memberships_enabled?        = SiteFeature.memberships_enabled?
  def memberships_configured?     = SiteFeature.memberships_configured?
  def donations_enabled?          = SiteFeature.donations_enabled?
  def email_enabled?              = SiteFeature.email_enabled?
  def email_feature_enabled?      = SiteFeature.email_feature_enabled?
  def newsletters_enabled?        = SiteFeature.newsletters_enabled?
  def postmark_configured?        = SiteFeature.postmark_configured?
  def store_enabled?              = SiteFeature.store_enabled?
  def snipcart_enabled?           = SiteFeature.snipcart_enabled?
  def integrations_to_enable?     = SiteFeature.integrations_to_enable?
  def stripe_configured?          = SiteFeature.stripe_configured?
  def snipcart_configured?        = SiteFeature.snipcart_configured?
  def podcast_enabled?            = SiteFeature.podcast_enabled?
  def custom_feeds_enabled?       = SiteFeature.custom_feeds_enabled?
  def music_enabled?              = SiteFeature.music_enabled?
  def payments_feature_enabled?    = SiteFeature.payments_feature_enabled?
  def newsletters_feature_enabled? = SiteFeature.newsletters_feature_enabled?
  def any_integration_unconfigured? = SiteFeature.any_integration_unconfigured?
  def settings_need_attention?    = SiteFeature.settings_need_attention?
  def payments_unconfigured?       = SiteFeature.payments_unconfigured?
  def newsletters_unconfigured?    = SiteFeature.newsletters_unconfigured?
  def snipcart_unconfigured?       = SiteFeature.snipcart_unconfigured?
  def payments_live_unconfigured?  = SiteFeature.payments_live_unconfigured?
  def email_live_unconfigured?     = SiteFeature.email_live_unconfigured?
  alias_method :newsletters_live_unconfigured?, :email_live_unconfigured?

  # The cart icon and the Snipcart script ask this. Off with Snipcart turned
  # off, whatever keys are still saved — there's no cart to show.
  def snipcart_connected?
    snipcart_enabled? && SnipcartConfig.current&.connected?
  end

  # Audience only matters when paid memberships are actually configured —
  # without memberships, there's no "paid only" tier to gate on. (Donations
  # don't grant any tier, so they don't make audience meaningful.)
  def requires_audience_on_publish?
    memberships_enabled?
  end

  # Distribution prompt fires when newsletters are enabled. Postmark
  # config is checked separately as a soft warning inside the modal so
  # the user can still set published_to even if Postmark isn't ready.
  def requires_published_to_on_publish?
    newsletters_enabled?
  end

  def store_currency_symbol
    currency = SiteConfig.feature("store", "currency") || "usd"
    case currency.downcase
    when "usd" then "$"
    when "eur" then "€"
    when "gbp" then "£"
    when "cad" then "CA$"
    when "aud" then "A$"
    when "jpy" then "¥"
    else currency.upcase
    end
  end

  # Home › <store page> › <category> › <product>. The store crumb is the page
  # marked `page_type: store` (StorePages), wherever it lives; without one it's
  # plain text. The category crumb goes to the category's page (`category:` on
  # a page), else Roe's listing at /products/category/<category>.
  def product_breadcrumbs(product)
    return "" unless product
    return "" if product.metadata["breadcrumbs"] == false

    crumbs = []
    crumbs << link_to("Home", "/", class: "breadcrumb-link")

    if (store = StorePages.store_page)
      crumbs << link_to(store.title.presence || "Store", store.public_url, class: "breadcrumb-link")
    else
      crumbs << content_tag(:span, "Store", class: "breadcrumb-text")
    end

    category = product.metadata["category"]
    if category.present?
      crumbs << link_to(StorePages.category_title(category), StorePages.category_url(category), class: "breadcrumb-link")
    end

    crumbs << content_tag(:span, product.title, class: "breadcrumb-current")

    content_tag(:nav, crumbs.join(" › ").html_safe, class: "breadcrumbs", 'aria-label': "Breadcrumb")
  end

  # Only with Snipcart on: a store that links out to buy has no SKUs to collide.
  def duplicate_sku_warning
    return nil unless snipcart_enabled?

    duplicates = Product.duplicate_skus
    return nil if duplicates.empty?

    count = duplicates.values.flatten.count
    {
      message: "#{duplicates.keys.count} duplicate SKU(s) found affecting #{count} products",
      path: duplicate_skus_admin_products_path,
      severity: :error
    }
  end

  # Cache parsed SVG icons in memory once per process so index tables don't
  # hit the filesystem or Nokogiri on every row.
  ICON_SYMBOL_CACHE = {}

  # Render an SVG icon from app/assets/images/icons/.
  # In admin views (which render render_icon_sprite in the layout), emits a
  # lightweight <use href="#icon-..."> reference (~75 bytes instead of ~1.3 KB).
  def icon_svg(name, options = {})
    icon = cached_icon_svg(name.to_s)
    return "" unless icon

    css_class = options[:class] || "w-5 h-5"
    merged_class = icon[:class].present? ? "#{icon[:class]} #{css_class}" : css_class

    if defined?(controller) && controller.is_a?(Admin::BaseController)
      (@used_icon_symbols ||= Set.new) << icon[:name]
      attrs = icon[:attrs].merge("class" => merged_class, "aria-hidden" => "true")
      tag.svg(**attrs) { tag.use(href: "#icon-#{icon[:name]}") }
    else
      attrs = icon[:attrs].merge("class" => merged_class)
      tag.svg(icon[:inner].html_safe, **attrs)
    end
  end

  # Emit a single hidden SVG sprite containing only the icons used on this page.
  def render_icon_sprite
    return "".html_safe if @used_icon_symbols.blank?

    symbols = @used_icon_symbols.filter_map do |name|
      icon = cached_icon_svg(name)
      next unless icon

      symbol_attrs = { id: "icon-#{icon[:name]}" }
      symbol_attrs[:viewBox] = icon[:attrs]["viewBox"] if icon[:attrs]["viewBox"]
      tag.symbol(icon[:inner].html_safe, **symbol_attrs)
    end

    tag.svg(safe_join(symbols), style: "display:none", "aria-hidden": "true")
  end

  private

  def cached_icon_svg(name)
    return ICON_SYMBOL_CACHE[name] if ICON_SYMBOL_CACHE.key?(name)

    file_path = Rails.root.join("app", "assets", "images", "icons", "#{name}.svg")
    return ICON_SYMBOL_CACHE[name] = nil unless File.exist?(file_path)

    doc = Nokogiri::HTML::DocumentFragment.parse(File.read(file_path))
    svg = doc.at_css("svg")
    return ICON_SYMBOL_CACHE[name] = nil unless svg

    attrs = svg.attributes.transform_values(&:value)
    existing_class = attrs.delete("class")
    ICON_SYMBOL_CACHE[name] = {
      name: name,
      class: existing_class,
      attrs: attrs,
      inner: svg.inner_html
    }
  end
end
