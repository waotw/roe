# StaticGenerator - Incremental static site generator for Roe
#
# Generates a complete static HTML site from Markdown content with smart
# incremental builds that only regenerate changed content.
#
# Architecture:
#   - Source of truth: Markdown files in /site directory
#   - Database: Synchronized cache for querying/filtering
#   - Output: Static HTML files in /static_site directory
#   - Change detection: Manifest-based tracking with microsecond timestamps
#
# Incremental Build Strategy:
#   - Tracks content, configs, layouts, and assets via generation manifest
#   - Only regenerates files when source content has changed
#   - Config/layout changes trigger full site regeneration
#   - Asset sync only copies new/modified files
#
# Manifest Format (.generation_manifest.json):
#   {
#     "generated_at": "2026-03-22T20:48:30.856227Z",
#     "posts": { "1": { "updated_at": "...", "html_file": "posts/slug.html" } },
#     "pages": { "2": { "updated_at": "...", "html_file": "about.html" } },
#     "documentation": { ... },
#     "configs": {
#       "site": "2026-03-22T...",
#       "defaults/collections": "2026-03-22T...",
#       "defaults/cards": "2026-03-22T..."
#     },
#     "layouts": { "/path/to/navigation.md": 1234567890, ... },
#     "assets": { "fonts": {...}, "images": {...}, "media": {...} }
#   }
#
# Generated URL Structure:
#   - Home: /index.html
#   - Posts: /posts/{url_name}.html
#   - Pages: /{url_name}.html
#   - Documentation: /documentation/{url_name}.html
#   - Post archive: /posts.html, /posts/page-2.html, etc.
#   - Filtered collections: /collections/{slug}.html, /collections/{slug}/page-2.html
#   - Feeds: /feed.rss, /feed.atom
#   - Assets: /system/fonts/*, /system/images/*, /media/*
#
# Usage:
#   generator = StaticGenerator.new
#   stats = generator.generate_all
#   # => { posts: 10, pages: 5, collections: 15, duration: 0.5, errors: [] }
#
# Performance:
#   - Full generation: ~0.5s for typical site
#   - Incremental (no changes): ~0.05s
#   - Single post update: ~0.1s
#
class StaticGenerator
  attr_reader :output_dir, :stats

  def initialize(output_dir: RoeSitePaths::STATIC_SITE_PATH)
    @output_dir = Pathname.new(output_dir)
    @stats = {
      posts: 0,
      pages: 0,
      documentation: 0,
      products: 0,
      collections: 0,
      collection_pages: 0,
      errors: [],
      start_time: nil,
      end_time: nil
    }
  end

  def generate_all
    @stats[:start_time] = Time.current
    @manifest = load_manifest

    puts "🚀 Starting static site generation..."

    # Static output can't fill image variants in later (no server, no
    # on-demand), so the renderer generates each image's full needed set
    # synchronously as pages bake. The first build after adding images is
    # therefore slower; subsequent builds only fill what's missing.
    if ImageVariantGenerator.available?
      puts "  🖼️  Generating image variants inline (first build may take longer)…"
    end

    prepare_output_directory

    # Check what changed
    changes = detect_changes

    # Clean up deleted content
    cleanup_deleted_files
    remove_legacy_store_files

    # Reload only the configs that actually changed
    if changes[:changed_configs][:site]
      puts "  🔄 Reloading site config..."
      SiteConfig.reload!("site")
    end

    if changes[:changed_configs][:collections]
      puts "  🔄 Reloading collections config..."
      SiteConfig.reload!("defaults/collections")
    end

    if changes[:changed_configs][:podcast]
      puts "  🔄 Reloading podcast config..."
      SiteConfig.reload!("features/podcast")
      PodcastConfig.reload!
    end

    if changes[:changed_configs][:members]
      puts "  🔄 Reloading members config..."
      SiteConfig.reload!("defaults/members")
      Rails.cache.clear
    end

    # Log what changed
    puts "📊 Change detection:"
    puts "  Home: #{changes[:home] ? 'changed' : 'unchanged'}"
    puts "  Posts: #{changes[:posts].count} changed"
    puts "  Pages: #{changes[:pages].count} changed"
    puts "  Documentation: #{changes[:documentation].count} changed"
    puts "  Products: #{changes[:products].count} changed"
    puts "  Collections: #{changes[:collections] ? 'regenerate' : 'skip'}"
    puts "  Feeds: #{changes[:feeds] ? 'regenerate' : 'skip'}"
    puts "  Assets: #{changes[:assets] ? 'changed' : 'unchanged'}"
    puts "  Media: #{changes[:media] ? 'changed' : 'unchanged'}"

    # Generate based on what changed
    generate_home if changes[:home]
    generate_posts(changes[:posts]) if changes[:posts].any?
    generate_pages(changes[:pages]) if changes[:pages].any?
    generate_documentation(changes[:documentation]) if changes[:documentation].any?
    generate_documentation_index if changes[:documentation].any? || changes[:home]
    generate_products(changes[:products]) if changes[:products].any?
    generate_collection_archives if changes[:collections]
    generate_feeds if changes[:feeds]
    generate_podcast_feeds if changes[:podcast_feeds]

    copy_assets if changes[:assets]
    copy_media if changes[:media]

    generate_404 if changes[:config]
    generate_sitemap
    generate_redirects
    generate_robots
    generate_search_index
    copy_site_javascript

    save_manifest
    @stats[:end_time] = Time.current
    log_summary

    @stats
  end

  private

  # ============================================================================
  # SETUP
  # ============================================================================

  def prepare_output_directory
    puts "📁 Preparing output directory..."
    [ @output_dir ].each do |dir|
      FileUtils.mkdir_p(dir) unless dir.exist?
    end
  end

  # ============================================================================
  # MANIFEST / CHANGE DETECTION
  # ============================================================================

  def load_manifest
    manifest_file = @output_dir.join(".generation_manifest.json")

    puts "📖 Loading manifest from: #{manifest_file}"

    unless manifest_file.exist?
      puts "   ⊘ No manifest found (first run)"
      return {}
    end

    manifest = JSON.parse(File.read(manifest_file))
    puts "   ✓ Loaded manifest (generated at: #{manifest['generated_at']})"

    manifest
  rescue => e
    puts "   ✗ Failed to load manifest: #{e.message}"
    {}
  end

  def save_manifest
    manifest = {
      generated_at: Time.current.iso8601(6),
      posts: build_content_manifest(Post),
      pages: build_content_manifest(static_pages_scope),
      documentation: build_content_manifest(Documentation),
      products: build_content_manifest(Product),
      configs: {
        "site" => SiteConfig.find_by("file_path LIKE ?", "%site.yml")&.updated_at&.iso8601(6),
        "custom_code" => SiteConfig.find_by("file_path LIKE ?", "%custom_code.yml")&.updated_at&.iso8601(6),
        "fonts" => SiteConfig.find_by("file_path LIKE ?", "%fonts.yml")&.updated_at&.iso8601(6),
        "content" => SiteConfig.find_by("file_path LIKE ?", "%content.yml")&.updated_at&.iso8601(6),
        "defaults/collections" => SiteConfig.find_by("file_path LIKE ?", "%collections.yml")&.updated_at&.iso8601(6),
        "defaults/cards" => SiteConfig.find_by("file_path LIKE ?", "%cards.yml")&.updated_at&.iso8601(6),
        "features/podcast" => SiteConfig.find_by("file_path LIKE ?", "%podcast.yml")&.updated_at&.iso8601(6),
        "features/members" => SiteConfig.find_by("file_path LIKE ?", "%features/members.yml")&.updated_at&.iso8601(6)
      },
      layouts: layout_checksums,
      layout_collections: layout_collection_fingerprint,
      assets: asset_checksums
    }

    manifest_path = @output_dir.join(".generation_manifest.json")
    puts "💾 Saving manifest to: #{manifest_path}"
    File.write(manifest_path, JSON.pretty_generate(manifest))
    puts "   ✓ Manifest saved"
  rescue => e
    puts "   ✗ Failed to save manifest: #{e.message}"
  end

  def detect_changes
    posts = changed_items(Post.not_draft, "posts")
    pages = changed_items(static_pages_scope, "pages")
    docs = changed_items(Documentation.not_draft, "documentation")
    products = changed_items(Product.published, "products") | products_missing_output

    # Track which specific configs changed
    site_config_changed = config_file_changed?("site")
    custom_code_changed = config_file_changed?("custom_code")
    fonts_config_changed = config_file_changed?("fonts")
    content_config_changed = config_file_changed?("content")
    collections_config_changed = config_file_changed?("defaults/collections")
    cards_config_changed = config_file_changed?("defaults/cards")
    podcast_config_changed = config_file_changed?("features/podcast")
    members_config_changed = config_file_changed?("features/members")

    # A layout file edit (nav/footer/sidebar mtime) OR a change to what its
    # embedded collections list — e.g. a page joining `collection: nav` — alters
    # every page's chrome, so it forces a full rebuild.
    layout_collections_changed = layout_collections_changed?
    global_changed = site_config_changed || custom_code_changed || fonts_config_changed || content_config_changed || collections_config_changed || cards_config_changed || members_config_changed || layouts_changed? || layout_collections_changed

    # Pull in host pages whose EMBEDDED collections changed membership/content —
    # a new glossary definition, a retagged post, a deleted member — even though
    # the host file's own updated_at is untouched. Skipped under global_changed,
    # which already regenerates every page of each type.
    unless global_changed
      posts    |= collection_dependents(Post.not_draft, "posts", posts)
      pages    |= collection_dependents(static_pages_scope, "pages", pages)
      docs     |= collection_dependents(Documentation.not_draft, "documentation", docs)
      products |= collection_dependents(Product.published, "products", products)
    end

    podcast_posts = posts.select { |p| p.metadata["post_type"] == "podcast" }

    {
      home: home_changed? || global_changed,
      posts: global_changed ? Post.not_draft.to_a : posts,
      pages: global_changed ? static_pages_scope.to_a : pages,
      documentation: global_changed ? Documentation.not_draft.to_a : docs,
      products: global_changed ? Product.published.to_a : products,
      collections: collections_config_changed || members_config_changed || posts.any? || pages.any? || products.any? || @manifest["generated_at"].nil?,
      feeds: site_config_changed || posts.any? || @manifest["generated_at"].nil?,
      podcast_feeds: podcast_config_changed || podcast_posts.any? || @manifest["generated_at"].nil?,
      assets: assets_changed?,
      media: media_changed?,
      config: global_changed,

      # Track which configs actually changed
      changed_configs: {
        site: site_config_changed,
        collections: collections_config_changed,
        cards: cards_config_changed,
        podcast: podcast_config_changed,
        members: members_config_changed
      }
    }
  end

  # Products whose page isn't in the output yet. Before 0.5.1 products were
  # written to store/<name>.html; an unchanged product wouldn't be rebuilt at
  # its new address without this.
  def products_missing_output
    Product.published.reject { |product| @output_dir.join("products", "#{product.url_name}.html").exist? }
  end

  def changed_items(scope, type)
    scope.select do |item|
      manifest_entry = @manifest.dig(type, item.id.to_s)
      if manifest_entry.nil?
        true
      else
        last_generated = manifest_entry.is_a?(Hash) ? manifest_entry["updated_at"] : manifest_entry
        !last_generated || item.updated_at > Time.parse(last_generated)
      end
    end
  end

  # Records in `scope` that embed a collection whose current membership
  # fingerprint differs from the manifest — an aggregation page (glossary,
  # index, "see also") that must regenerate because a member changed even
  # though its own file didn't. `already` are records already flagged changed;
  # those are skipped (they'll regenerate anyway). Legacy manifests have no
  # stored fingerprint, so a page with a collection regenerates once.
  def collection_dependents(scope, type, already)
    already_ids = already.map(&:id).to_set
    with_static_context do
      scope.where("content LIKE ?", "%```collection%").select do |rec|
        next false if already_ids.include?(rec.id)
        rec.embedded_collection_fingerprint != @manifest.dig(type, rec.id.to_s, "collections_fp")
      end
    end
  end

  # Fingerprint of every collection embedded in the layout files (nav / footer /
  # sidebar). These render into every page's chrome, so a membership change here
  # (e.g. a page joining `collection: nav`) means a full rebuild. Keyed by
  # filename; only files that actually embed a collection are included.
  def layout_collection_fingerprint
    layout_dir = Pathname.new(File.join(RoeSitePaths::SITE_PATH, "layout"))
    return {} unless layout_dir.exist?

    with_static_context do
      Dir.glob(layout_dir.join("*.md")).sort.each_with_object({}) do |f, acc|
        fp = LayoutMarkdown.new(File.read(f)).embedded_collection_fingerprint
        acc[File.basename(f)] = fp if fp
      end
    end
  end

  def layout_collections_changed?
    (@manifest["layout_collections"] || {}) != layout_collection_fingerprint
  end

  # Resolve collections the way the static build renders them — anonymous
  # viewer, static_generation on — so fingerprints match the generated HTML
  # regardless of who triggered the build (e.g. a logged-in admin on Rebuild).
  # Safe to nest: it saves and restores whatever was set.
  def with_static_context
    prior_static = Current.static_generation
    prior_member = Current.member
    prior_user   = Current.user
    Current.static_generation = true
    Current.member = nil
    Current.user   = nil
    yield
  ensure
    Current.static_generation = prior_static
    Current.member            = prior_member
    Current.user              = prior_user
  end

  def home_changed?
    home = Page.home
    return true unless home

    manifest_entry = @manifest.dig("pages", home.id.to_s)
    return true unless manifest_entry

    last_generated = manifest_entry.is_a?(Hash) ? manifest_entry["updated_at"] : manifest_entry
    !last_generated || home.updated_at > Time.parse(last_generated)
  end

  def podcast_config_changed?
    config_file_changed?("defaults/podcast")
  end

  def config_changed?
    # Check all config files
    site_changed = config_file_changed?("site")
    collections_changed = config_file_changed?("defaults/collections")
    cards_changed = config_file_changed?("defaults/cards")

    site_changed || collections_changed || cards_changed
  end

  def config_file_changed?(config_type)
    last = @manifest.dig("configs", config_type)
    config = SiteConfig.find_by("file_path LIKE ?", "%#{config_type}.yml")

    if last && config
      manifest_time = Time.parse(last)
      db_time = config.updated_at
    end

    changed = !last || !config || config.updated_at > Time.parse(last)

    changed
  end

  def layouts_changed?
    @manifest["layouts"] != layout_checksums
  end

  def assets_changed?
    @manifest["assets"] != asset_checksums
  end

  def media_changed?
    @manifest.dig("assets", "media") != asset_checksums[:media]
  end

  def layout_checksums
    layout_dir = Pathname.new(File.join(RoeSitePaths::SITE_PATH, "layout"))
    return nil unless layout_dir.exist?

    Dir.glob(layout_dir.join("*.md")).map { |f| [ f, File.mtime(f).to_i ] }.to_h
  end

  def asset_checksums
    {
      fonts: dir_checksum(Pathname.new(File.join(RoeSitePaths::SITE_PATH, "system", "assets", "fonts"))),
      images: dir_checksum(Pathname.new(File.join(RoeSitePaths::SITE_PATH, "system", "assets", "images"))),
      media: dir_checksum(Pathname.new(File.join(RoeSitePaths::SITE_PATH, "media"))),
      theme: dir_checksum(Pathname.new(File.join(RoeSitePaths::SITE_PATH, "theme")))
    }
  end

  def dir_checksum(path)
    return nil unless path.exist?
    files = Dir.glob(path.join("**", "*")).select { |f| File.file?(f) }
    files.map do |f|
      stat = File.stat(f)
      [ f, "#{stat.mtime.to_i}:#{stat.size}" ]
    end.to_h
  end

  def build_content_manifest(scope)
    klass_name = scope.respond_to?(:klass) ? scope.klass.name : scope.name

    # Membership fingerprint for items that embed a collection, so change
    # detection can regenerate an aggregation page when a member changed even
    # though the page's own file didn't. Only items with a collection block are
    # resolved; computed as the anonymous static viewer to match the output.
    fingerprints = with_static_context do
      scope.where("content LIKE ?", "%```collection%").each_with_object({}) do |rec, acc|
        fp = rec.embedded_collection_fingerprint
        acc[rec.id] = fp if fp
      end
    end

    items = scope.pluck(:id, :updated_at, Arel.sql("json_extract(metadata, '$.url_name')"))
    items.map do |id, updated_at, url_name|
      entry = {
        updated_at: updated_at.iso8601(6),
        html_file: html_filename_for_type(klass_name, url_name)
      }
      entry[:collections_fp] = fingerprints[id] if fingerprints.key?(id)
      [ id.to_s, entry ]
    end.to_h
  end

  def html_filename_for_type(model_name, url_name)
    case model_name
    when "Post" then "posts/#{url_name}.html"
    when "Page" then "#{url_name}.html"
    when "Documentation" then "documentation/#{url_name}.html"
    when "Product" then "products/#{url_name}.html"
    end
  end

  def cleanup_deleted_files
    deleted = 0

    # Records that have been removed from the database entirely.
    %w[posts pages documentation products].each do |type|
      @manifest.fetch(type, {}).each do |id, data|
        model = type.singularize.capitalize.constantize
        unless model.exists?(id.to_i)
          html_file = data.is_a?(Hash) ? data["html_file"] : nil
          if html_file
            file_to_delete = @output_dir.join(html_file)
            if file_to_delete.exist?
              File.delete(file_to_delete)
              deleted += 1
            end
          end
        end
      end
    end

    # Pages that still exist as records but are no longer eligible for
    # static generation (e.g. member pages added to the exclusion list
    # after a previous run). Without this, stale signin/signup/donate
    # html files would linger in the output.
    eligible_ids = static_pages_scope.pluck(:id).map(&:to_s).to_set
    @manifest.fetch("pages", {}).each do |id, data|
      next if eligible_ids.include?(id)
      html_file = data.is_a?(Hash) ? data["html_file"] : nil
      next unless html_file
      file_to_delete = @output_dir.join(html_file)
      if file_to_delete.exist?
        File.delete(file_to_delete)
        deleted += 1
      end
    end

    # Records whose address changed (a renamed url_name): the file at the
    # old address is a stale copy, and it would stand in for the redirect
    # StaticRedirects writes there.
    { "posts" => Post, "pages" => Page, "documentation" => Documentation, "products" => Product }.each do |type, model|
      entries = @manifest.fetch(type, {})
      next if entries.empty?

      current = model.where(id: entries.keys.map(&:to_i)).to_h { |record| [ record.id.to_s, html_filename_for_type(model.name, record.url_name) ] }
      entries.each do |id, data|
        old_file = data.is_a?(Hash) ? data["html_file"] : nil
        next if old_file.blank? || current[id].nil? || current[id] == old_file

        file_to_delete = @output_dir.join(old_file)
        next unless file_to_delete.file?

        File.delete(file_to_delete)
        deleted += 1
      end
    end

    puts "🗑️  Deleted #{deleted} orphaned files" if deleted > 0
  end

  # ============================================================================
  # HOME PAGE
  # ============================================================================

  def generate_home
    puts "🏠 Generating home page..."
    home_page = Page.home

    unless home_page
      puts "  ⚠ Home page not found (page_type: home, pages/home.md or url_name home)"
      return
    end

    html = render_with_layout(template: "pages/show", assigns: { page: home_page })
    write_file("index.html", html)
    puts "  ✓ Home page generated"
  rescue => e
    log_error("home", nil, e)
  end

  # ============================================================================
  # POSTS
  # ============================================================================

  def generate_posts(posts)
    return puts "📝 No post changes detected" if posts.empty?

    puts "📝 Generating #{posts.count} changed posts..."
    posts.each do |post|
      generate_post(post)
      @stats[:posts] += 1
    rescue => e
      log_error("post", post.slug, e)
    end
    puts "  ✓ Generated #{@stats[:posts]} posts"
  end

  def generate_post(post)
    html = render_with_layout(template: "posts/show", assigns: { post: post })
    write_file("posts/#{post.url_name}.html", html)
  end

  # ============================================================================
  # PAGES
  # ============================================================================

  def generate_pages(pages)
    return puts "📄 No page changes detected" if pages.empty?

    puts "📄 Generating #{pages.count} changed pages..."
    pages.each do |page|
      generate_page(page)
      @stats[:pages] += 1
    rescue => e
      log_error("page", page.slug, e)
    end
    puts "  ✓ Generated #{@stats[:pages]} pages"
  end

  def generate_page(page)
    html = render_with_layout(template: "pages/show", assigns: { page: page })
    write_file("#{page.url_name}.html", html)
  end

  # ============================================================================
  # DOCUMENTATION
  # ============================================================================

  def generate_documentation(docs)
    return unless defined?(Documentation)
    return puts "📚 No documentation changes detected" if docs.empty?

    puts "📚 Generating #{docs.count} changed documentation pages..."
    docs.each do |doc|
      next if doc.content.blank?
      # Skip Roe's bundled docs when they're excluded (search.roe_docs off) —
      # excluded from search means not published to the static site.
      next unless doc.publishable?
      generate_documentation_page(doc)
      @stats[:documentation] += 1
    rescue => e
      log_error("documentation", doc.slug, e)
    end
    puts "  ✓ Generated #{@stats[:documentation]} documentation pages"
  end

  def generate_documentation_page(doc)
    # Pass a back_path explicitly. The controller's show action sets
    # @back_path (preferring the user's /documentation page if it
    # exists, falling back to /roe/documentation), but the static
    # generator bypasses the controller and renders the template
    # directly. Without @back_path set, the template's
    # `link_to "...", @back_path` becomes `link_to(..., nil)`, which
    # raises ActionController::UrlGenerationError. Use a static-safe
    # default that works regardless of which page the user has authored.
    html = render_with_layout(
      template: "documentation/show",
      assigns: { doc: doc, back_path: documentation_back_path_for_static }
    )
    # Mirror the doc's directory under site/documentation (public_url does the
    # same) so Roe's docs land under documentation/roe/ and a user's own docs
    # keep their place — instead of everything being flattened into one folder.
    write_file("#{doc.public_url.delete_prefix('/')}.html", html)
  end

  # Resolves the back-link target for docs in static mode. Mirrors the
  # controller's logic: prefer the user's /documentation page if a
  # published Page with that slug exists, otherwise fall back to the
  # always-available /roe/documentation. Memoized — same answer for
  # every doc in a single build.
  def documentation_back_path_for_static
    @documentation_back_path_for_static ||= begin
      if Page.public_pages.any? { |p| p.url_name == "documentation" }
        "/documentation"
      elsif Documentation.roe_docs_published?
        "/roe/documentation"
      else
        # No docs landing is published (user authored none, Roe's are excluded).
        "/"
      end
    end
  end

  # Generate /roe/documentation/index.html — the system-guaranteed
  # docs landing page that DocumentationController#index serves
  # dynamically. Mirrors that controller's logic exactly: reads
  # the index markdown from app/views/documentation/index.md (the
  # file synced from /site/pages/documentation.md via bin/sync-
  # from-site) and runs it through Page#to_html so the
  # ```collection``` block inside renders the same theme-styled
  # docs list the dynamic route produces.
  def generate_documentation_index
    # The /roe/documentation index lists Roe's bundled docs; skip it when they
    # aren't published so it can't link to pages the build didn't produce.
    return unless defined?(Documentation) && Documentation.roe_docs_published?

    puts "📚 Generating /roe/documentation/ index..."
    markdown_path = Rails.root.join("app", "views", "documentation", "index.md")
    markdown = if File.exist?(markdown_path)
      File.read(markdown_path)
    else
      "# Documentation\n\nRoe documentation is not available.\n"
    end
    docs_html = Page.new(content: markdown).to_html
    html = render_with_layout(
      template: "documentation/index",
      assigns: { docs_html: docs_html }
    )
    write_file("roe/documentation/index.html", html)
    puts "  ✓ Generated /roe/documentation/index.html"
  rescue => e
    log_error("documentation-index", "roe/documentation", e)
  end

  # ============================================================================
  # PRODUCTS (STORE)
  # ============================================================================

  # Generate static product pages at /products/<url_name>.html. Mirrors
  # generate_posts / generate_pages — same render-and-write pattern,
  # change detection via the products manifest, errors logged but
  # don't abort the whole build.
  #
  # Snipcart's cart UI is JS-only and loads from Snipcart's CDN at
  # runtime, so static product pages are fully functional: the
  # `data-item-*` attributes ProductButtonRenderer emits are picked
  # up by Snipcart's snippet when a visitor adds to cart. No
  # backend round-trip needed for the cart, checkout, or payment
  # flow — Snipcart handles all of that on their own domain.
  #
  # NB: The Snipcart snippet itself is skipped in static output via
  # the layout's `!@static_generation` guard. So product pages
  # generate but the cart popup won't appear on the static site
  # unless a user later wires Snipcart in via their custom head_html
  # or by extending this generator. Acceptable for the "SSG without
  # integrations" phase.
  def generate_products(products)
    return puts "🛒 No product changes detected" if products.empty?

    puts "🛒 Generating #{products.count} changed products..."
    products.each do |product|
      generate_product(product)
      @stats[:products] += 1
    rescue => e
      log_error("product", product.slug, e)
    end
    puts "  ✓ Generated #{@stats[:products]} products"
  end

  def generate_product(product)
    html = render_with_layout(template: "products/show", assigns: { product: product })
    write_file("products/#{product.url_name}.html", html)
  end

  # Builds before 0.5.1 wrote products to store/<name>.html. Static builds
  # don't keep those copies (a site Roe serves still answers /store/<name>):
  # a store/ folder next to a store page's store.html can make a static host
  # serve the folder instead of the page. Anything a page writes there stays.
  def remove_legacy_store_files
    folder = @output_dir.join("store")
    return unless folder.directory?

    kept = static_pages_scope.filter_map { |page| html_filename_for_type("Page", page.url_name) }.to_set
    removed = 0
    Dir.glob(folder.join("**", "*.html").to_s).each do |file|
      next if kept.include?(Pathname(file).relative_path_from(@output_dir).to_s)

      File.delete(file)
      removed += 1
    end
    Dir.glob(folder.join("**", "*").to_s).select { |d| File.directory?(d) }.sort.reverse.each do |dir|
      Dir.rmdir(dir) if Dir.empty?(dir)
    end
    Dir.rmdir(folder) if Dir.empty?(folder)
    puts "🗑️  Removed #{removed} old store/ product pages" if removed > 0
  end

  # /products/category/<category>.html for each category without a page of
  # its own (`category:` on a page). A category with a page is reached
  # through it: the breadcrumbs link there.
  def generate_product_categories
    folder = @output_dir.join("products", "category")
    FileUtils.rm_rf(folder)
    StorePages.categories.each do |category|
      next if StorePages.category_page(category)

      html = render_with_layout(template: "pages/show", assigns: { page: StorePages.listing_page(category) })
      write_file("products/category/#{StorePages.slug(category)}.html", html)
    rescue => e
      log_error("product category", category, e)
    end
  end

  # ============================================================================
  # COLLECTION ARCHIVES
  # ============================================================================

  def generate_collection_archives
    puts "📚 Generating collection archives..."

    generate_posts_archive
    generate_embedded_collections
    generate_product_categories

    puts "  ✓ Generated #{@stats[:collection_pages]} collection pages"
  end

  def generate_posts_archive
    posts = Post.published.regular_posts.by_date

    generate_paginated_collection(
      items: posts,
      slug: "posts",
      title: "All Posts",
      per_page: default_per_page
    )
  end

  def generate_embedded_collections
    collections = extract_collection_configs

    collections.each do |config|
      generate_named_collection(config)
    rescue => e
      log_error("collection", config[:heading] || "unnamed", e)
    end
  end

  def extract_collection_configs
    configs = []

    [ Post, Page ].each do |model|
      model.not_draft.each do |item|
        item.content.scan(/```collection\r?\n(.*?)```/m) do
          config = parse_collection_config($1)
          if config[:show_more] == "true" || config[:show_more] == true
            configs << config
          end
        end
      end
    end

    configs.uniq { |c| generate_collection_url_path(c) }
  end

  def parse_collection_config(text)
    config = {}
    text.split("\n").each do |line|
      next if line.strip.empty?
      key, value = line.split(":", 2).map(&:strip)
      config[key.to_sym] = value if key && value
    end
    config
  end

  def generate_named_collection(config)
    slug = generate_collection_slug(config)
    items = fetch_collection_items(config)

    generate_paginated_collection(
      items: items,
      slug: slug,
      title: config[:heading] || generate_title_from_config(config),
      per_page: default_per_page
    )
  end

  def default_per_page
    SiteConfig.default("collections", "items_per_page")&.to_i || 20
  end

  def generate_collection_slug(config)
    heading = config[:heading]
    tags = config[:tags]
    post_type = config[:post_type] unless config[:post_type] == "all"
    podcast_key = config[:podcast]

    if heading.present?
      heading.parameterize
    elsif post_type || tags.present? || podcast_key.present?
      segments = []
      segments << "type-#{post_type.parameterize}" if post_type
      segments << "podcast-#{podcast_key.parameterize}" if podcast_key.present?

      if tags.present?
        positive_tags = tags.split(",").map(&:strip).reject { |t| t.start_with?("-") }
        segments << positive_tags.map(&:parameterize).join(",") if positive_tags.any?
      end

      segments.join("/")
    else
      "all"
    end
  end

  def generate_collection_url_path(config)
    slug = generate_collection_slug(config)
    "/collections/#{slug}"
  end

  def fetch_collection_items(config)
    source = config[:source] || "posts"
    tags = config[:tags]
    post_type = config[:post_type] unless config[:post_type] == "all"
    order = config[:order] || "date"
    podcast_key = config[:podcast]

    items = case source
    when "posts"
      collection = Post.published.regular_posts
      collection = collection.by_type(post_type) if post_type
      collection = collection.where("json_extract(metadata, '$.podcast') = ?", podcast_key.strip) if podcast_key.present?
      collection = apply_tag_filters(collection, tags) if tags
      collection
    when "pages"
      Page.public_pages
    when "documentation"
      Documentation.not_draft
    else
      Post.published.regular_posts
    end

    # Apply paid content filter (before ordering!)
    items = CollectionMembersFilter.filter(items, config)

    apply_collection_order(items, order)
  end

  def apply_tag_filters(collection, tag_string)
    return collection if tag_string.blank?

    tags = tag_string.split(",").map(&:strip)
    positive_tags = tags.reject { |t| t.start_with?("-") }
    negative_tags = tags.select { |t| t.start_with?("-") }.map { |t| t[1..-1] }

    collection = collection.tagged_with(positive_tags) if positive_tags.any?

    # Whole tag, case ignored: -lab drops lab and LAB, not lab-image.
    negative_tags.each do |neg_tag|
      collection = collection.not_tagged_with(neg_tag)
    end

    collection
  end

  # Delegates to CollectionQuery so the static site and the Rails site put a
  # collection in the same order.
  #
  # This was a second implementation of the same four keywords — the others in
  # SQL against the raw `$.date` string. That worked by accident for ISO dates
  # (lexicographic order matches chronological for same-shaped strings) but
  # had no tie-break for identical values, and couldn't see an explicit `time:`
  # at all. So a static build could order a collection differently from the
  # site it was generated from.
  def apply_collection_order(items, order_by)
    CollectionQuery.order_items(items, order_by)
  end

  def generate_title_from_config(config)
    if config[:tags].present?
      tags = config[:tags].split(",").map(&:strip).reject { |t| t.start_with?("-") }
      tags.map(&:titleize).join(", ")
    elsif config[:post_type].present?
      pluralize_post_type(config[:post_type])
    else
      "Collection"
    end
  end

  def pluralize_post_type(type)
    # Media types remain singular
    uncountable = %w[music audio video]

    if uncountable.include?(type.downcase)
      type.titleize
    else
      type.titleize.pluralize
    end
  end

  def generate_paginated_collection(items:, slug:, title:, per_page: 20)
    items_array = items.is_a?(Array) ? items : items.to_a
    total_items = items_array.count
    total_pages = (total_items.to_f / per_page).ceil

    # Determine if this is a root-level archive or a filtered collection
    is_root_archive = slug == "posts"
    base_path = is_root_archive ? slug : "collections/#{slug}"

    total_pages.times do |page_num|
      page = page_num + 1
      page_items = items_array[(page - 1) * per_page, per_page] || []

      html = render_with_layout(
        template: "collections/show",
        assigns: {
          page_heading: title,
          page_description: "latest",
          items: page_items,
          page: page,
          total_pages: total_pages,
          base_url: "/#{base_path}",
          # Use the same configured pagination_template as the dynamic
          # controller so static archives match dynamic ones. Falls
          # back to "list" if the config is missing or unrecognised —
          # matches the controller's SUPPORTED_PAGINATION_TEMPLATES
          # safety list.
          pagination_template: pagination_template_default
        }
      )

      if page == 1
        write_file("#{base_path}.html", html)
      else
        write_file("#{base_path}/page-#{page}.html", html)
      end

      @stats[:collection_pages] += 1
    end
  end

  # ============================================================================
  # FEEDS
  # ============================================================================

  def generate_feeds
    puts "📡 Generating RSS/Atom feeds..."

    rss_xml = render_feed(format: :rss)
    write_file("feed.rss", rss_xml) if rss_xml.present?

    atom_xml = render_feed(format: :atom)
    write_file("feed.atom", atom_xml) if atom_xml.present?

    generate_named_feeds

    puts "  ✓ Generated feeds"
  rescue => e
    log_error("feeds", nil, e)
  end

  # Named feeds from feeds.yml. Only free feeds are emitted statically — a paid
  # feed is token-gated, so a static file would just leak its content.
  def generate_named_feeds
    FeedConfig.feed_names.each do |name|
      next if FeedConfig.paid?(name)

      posts = FeedContent.for(FeedConfig.get(name), include_paid: false)
      write_file("feed/#{name}.xml", FeedGenerator.new(posts: posts, format: :rss, site_config: feed_site_config).generate)
      write_file("feed/#{name}.atom", FeedGenerator.new(posts: posts, format: :atom, site_config: feed_site_config).generate)
    rescue => e
      log_error("named_feed", name, e)
    end
  end

  def feed_site_config
    {
      title: SiteConfig.get("title") || "My Blog",
      description: SiteConfig.get("description") || "Blog posts and updates",
      url: "https://#{site_host}",
      author: SiteConfig.get("author") || "Site Author"
    }
  end

  def generate_podcast_feeds
    puts "🎙️  Generating podcast RSS feeds..."

    podcast_keys = PodcastConfig.podcast_keys
    return puts "  ⊘ No podcasts configured" if podcast_keys.empty?

    podcast_keys.each do |podcast_key|
      generate_podcast_feed(podcast_key)
    rescue => e
      log_error("podcast_feed", podcast_key, e)
    end

    puts "  ✓ Generated #{podcast_keys.count} podcast feeds"
  end

  def generate_podcast_feed(podcast_key)
    podcast_config = PodcastConfig.get(podcast_key)
    episodes = Post.published
      .where("json_extract(metadata, '$.post_type') = ?", "podcast")
      .where("json_extract(metadata, '$.podcast') = ?", podcast_key)
      .order(Arel.sql("json_extract(metadata, '$.date') DESC"))

    feed_xml = FeedGenerator.new(
      posts: episodes,
      format: :podcast,
      site_config: {
        title: podcast_config["title"],
        description: podcast_config["description"],
        url: "https://#{site_host}",
        author: podcast_config["author"]
      },
      podcast_config: podcast_config
    ).generate

    write_file("podcast/#{podcast_key}.xml", feed_xml)
  end

  def render_feed(format:)
    controller = FeedsController.new
    controller.request = ActionDispatch::TestRequest.create("HTTP_HOST" => site_host, "HTTPS" => "on")
    controller.response = ActionDispatch::TestResponse.new

    case format
    when :rss then controller.rss
    when :atom then controller.atom
    end

    controller.response.body
  rescue => e
    puts "  ⚠ Could not generate #{format} feed: #{e.message}"
    nil
  end

  # ============================================================================
  # ASSETS & MEDIA
  # ============================================================================

  def copy_assets
    puts "🎨 Copying changed assets..."
    sync_directory(File.join(RoeSitePaths::SITE_PATH, "system", "assets", "fonts"), @output_dir.join("system", "fonts"))
    sync_directory(File.join(RoeSitePaths::SITE_PATH, "system", "assets", "images"), @output_dir.join("system", "images"))
    sync_directory(File.join(RoeSitePaths::SITE_PATH, "theme"), @output_dir.join("theme"))
    copy_bundled_themes
    puts "  ✓ Assets synced"
  end

  # Roe's own public JavaScript (search, …) — self-contained vanilla files
  # served from /javascript, distinct from the theme's own scripts. Copied
  # every build so the output always has them; sync_directory skips unchanged
  # files and prunes orphans.
  # Publish site JS to /javascript/. The shipped source is the base; the
  # per-site copies in site/javascript/ overlay it so the site's own files
  # win — the same site-first resolution the dynamic controller uses.
  def copy_site_javascript
    out = @output_dir.join("javascript")
    sync_directory(SiteJavascript.source_dir, out) # shipped base

    return unless File.directory?(SiteJavascript.site_dir)

    Dir.glob(File.join(SiteJavascript.site_dir, "*")).each do |f|
      FileUtils.cp(f, out.join(File.basename(f))) if File.file?(f)
    end
  end

  # If the active theme isn't installed under site/theme/, fall back to
  # the bundled copy in app/themes/. Without this, sites running the
  # out-of-box default theme would publish with no stylesheet.
  def copy_bundled_themes
    theme_name = SiteConfig.get("theme.active") || "default"
    %W[#{theme_name}.css].each do |filename|
      dest = @output_dir.join("theme", filename)
      next if dest.exist? # site/theme/<file> already won the copy

      bundled = Rails.root.join("app", "themes", filename)
      next unless bundled.exist?

      FileUtils.mkdir_p(dest.dirname)
      FileUtils.cp(bundled, dest)
    end
  end

  # Pattern for image originals at the top of media/images/ (NOT inside
  # the variants/ subdir). These are the source-of-truth files that the
  # site no longer references — every served `<img>`/`<picture>` points
  # at a variant under media/images/variants/. Copying originals to
  # static_site/ would just bloat the build.
  IMAGE_ORIGINAL_PATTERN = %r{\Aimages/[^/]+\.(?:jpg|jpeg|png|gif|webp|heic|heif)\z}i.freeze

  def copy_media
    puts "🖼️  Copying changed media..."
    sync_directory(
      File.join(RoeSitePaths::SITE_PATH, "media"),
      @output_dir.join("media"),
      skip_if: ->(rel) { rel =~ IMAGE_ORIGINAL_PATTERN || video_original_served_as_variant?(rel) || video_manifest?(rel) }
    )
    puts "  ✓ Media synced"
  end

  # A video original whose web versions exist isn't referenced by any page
  # (VideoRenderer serves the renditions), so a 1 GB source needn't ship.
  # Videos without renditions still ship — they're what the page plays.
  def video_original_served_as_variant?(rel)
    return false unless rel.start_with?("video/") && !rel.include?("/variants/")
    return false unless VideoVariantGenerator.video_file?(rel)

    VideoVariantGenerator.available_renditions(File.join(RoeSitePaths::SITE_PATH, "media", rel)).any?
  end

  # The manifest is for Roe, not for visitors.
  def video_manifest?(rel)
    rel.include?("/variants/") && rel.end_with?(VideoVariantGenerator::MANIFEST_SUFFIX)
  end

  def sync_directory(source, dest, skip_if: nil)
    source = Pathname.new(source) unless source.is_a?(Pathname)
    dest = Pathname.new(dest) unless dest.is_a?(Pathname)
    return unless source.exist?

    FileUtils.mkdir_p(dest)
    copied = skipped = deleted = 0
    source_files = Set.new

    Dir.glob(source.join("**", "*")).each do |source_file|
      next unless File.file?(source_file)

      relative_path = Pathname.new(source_file).relative_path_from(source)
      relative_str = relative_path.to_s

      # Caller-supplied skip predicate (e.g. don't copy image originals).
      # Skipped files are also kept out of source_files so the orphan
      # cleanup pass below doesn't delete an already-skipped destination
      # — but we still want to clear any stale copy of one that was
      # synced before the predicate existed.
      next if skip_if&.call(relative_str)

      source_files << relative_str
      dest_file = dest.join(relative_path)

      if !dest_file.exist? || File.mtime(source_file) > File.mtime(dest_file) || File.size(source_file) != File.size(dest_file)
        FileUtils.mkdir_p(dest_file.dirname)
        FileUtils.cp(source_file, dest_file)
        copied += 1
      else
        skipped += 1
      end
    end

    Dir.glob(dest.join("**", "*")).each do |dest_file|
      next unless File.file?(dest_file)
      relative_path = Pathname.new(dest_file).relative_path_from(dest).to_s
      unless source_files.include?(relative_path)
        File.delete(dest_file)
        deleted += 1
      end
    end

    puts "     Copied: #{copied}, Skipped: #{skipped}, Deleted: #{deleted}"
  end

  # ============================================================================
  # 404 PAGE
  # ============================================================================

  def generate_404
    puts "🔍 Generating 404 page..."
    page = SystemPages.find("not_found")
    page = nil unless page && (page.published? || page.unlisted?)
    html = render_with_layout(template: "errors/not_found", assigns: { page: page, page_heading: (page ? nil : "Page not found") })
    write_file("404.html", html)
    puts "  ✓ 404 page generated"
  rescue => e
    puts "  ⚠ Using basic 404"
    write_file("404.html", basic_404_html)
  end

  def basic_404_html
    <<~HTML
      <!DOCTYPE html>
      <html><head><title>404 - Page Not Found</title></head>
      <body><h1>404 - Page Not Found</h1><p><a href="/">Return home</a></p></body>
      </html>
    HTML
  end

  # ============================================================================
  # PAGES SCOPE
  # ============================================================================

  # Pages eligible for static generation. Excludes member-only pages
  # (signup, signin, donate, checkout flows) which depend on Rails
  # endpoints that don't exist in a static build.
  def static_pages_scope
    # Excluded by what the page IS, not only where it sits. A sign-in page moved
    # out of pages/members/ still depends on Rails endpoints a static build
    # hasn't got, so baking it produces a page whose form silently fails.
    #
    # Expressed in SQL rather than Page#member_page? because callers chain
    # .pluck and .to_a onto this — rejecting in Ruby returns an Array and breaks
    # them. COALESCE matters: a NULL page_type is not IN the list under SQL's
    # three-valued logic, which would have excluded every ordinary page.
    Page.not_draft
        .where.not("file_path LIKE ?", "%/pages/members/%")
        .where("COALESCE(json_extract(metadata, '$.page_type'), '') NOT IN (?)",
               Page::MEMBER_PAGE_TYPES)
  end

  # ============================================================================
  # SITEMAP + ROBOTS
  # ============================================================================

  # The same list the site Roe serves at /sitemap.xml (Sitemap).
  def generate_sitemap
    puts "🗺️  Generating sitemap.xml..."
    entries = Sitemap.entries(site_url_base)
    write_file("sitemap.xml", Sitemap.xml(site_url_base))
    puts "  ✓ sitemap.xml (#{entries.size} urls)"
  end

  # redirects.yml as redirect files at the old addresses (StaticRedirects).
  # Every build: cheap, and a removed rule's file goes with it.
  def generate_redirects
    puts "↪️  Writing redirects..."
    result = StaticRedirects.write(@output_dir, site_url_base)
    puts "  ✓ #{result.written.size} redirect files"
    puts "  🗑️  Removed #{result.removed.size} for rules that are gone" if result.removed.any?
    result.skipped.each { |from, reason| puts "  ⊘ #{from}: #{reason}" }
  rescue => e
    log_error("redirects", nil, e)
  end

  def generate_robots
    puts "🤖 Generating robots.txt..."
    body = AiCrawlers.robots_txt(sitemap_url: "#{site_url_base}/sitemap.xml")
    write_file("robots.txt", body)
    puts "  ✓ robots.txt (#{AiCrawlers.blocked.size} AI crawlers disallowed)"
  end

  # Bake the public search index so client-side site search works with no
  # backend. Same JSON the dynamic /search-index.json endpoint serves.
  def generate_search_index
    unless SiteConfig.search_enabled?
      stale = @output_dir.join("search-index.json")
      File.delete(stale) if stale.exist?
      return
    end

    puts "🔎 Generating search-index.json..."
    write_file("search-index.json", SearchIndexGenerator.build.to_json)
    puts "  ✓ search-index.json"
  end

  # Resolved pagination template, memoized per build. Mirrors the
  # controller's resolve_pagination_template: reads
  # defaults/collections.yml's pagination_template, falls back to
  # "list" for missing or unrecognised values.
  def pagination_template_default
    @pagination_template_default ||= begin
      value = SiteConfig.default("collections", "pagination_template").to_s
      %w[list compact links full].include?(value) ? value : "list"
    end
  end

  def site_url_base
    raw = SiteConfig.get("url").to_s.strip
    return "https://#{site_host}" if raw.empty?
    raw.match?(/\Ahttps?:\/\//) ? raw.sub(/\/+\z/, "") : "https://#{raw.sub(/\/+\z/, '')}"
  end

  # ============================================================================
  # RENDERING & FILE OPERATIONS
  # ============================================================================

  def render_with_layout(template:, assigns: {})
    # Force anonymous-visitor state for the duration of this render.
    # Without this, auth helpers see whatever Current.member /
    # Current.user were set to by the admin request that triggered
    # the build and bake admin-only markup into the static HTML.
    prior_static = Current.static_generation
    prior_member = Current.member
    prior_user   = Current.user
    Current.static_generation = true
    Current.member = nil
    Current.user   = nil

    ApplicationController.render(
      template: template,
      assigns: assigns.merge(static_generation: true),
      layout: "site"
    )
  rescue ActionController::UrlGenerationError => e
    # Extract context from error
    context_info = [ "Template: #{template}" ]

    # Identify which content item is being rendered
    if assigns[:post]
      context_info << "Post: '#{assigns[:post].title}' (#{assigns[:post].file_path})"
    elsif assigns[:page]
      context_info << "Page: '#{assigns[:page].title}' (#{assigns[:page].file_path})"
    elsif assigns[:doc]
      context_info << "Doc: '#{assigns[:doc].title}' (#{assigns[:doc].file_path})"
    elsif assigns[:items]&.any?
      context_info << "Collection with #{assigns[:items].count} items"
    end

    # Extract the parameter causing the issue
    if e.message.match(/filename=>"([^"]*)"/)
      param_value = $1
      context_info << "Problem: Empty filename parameter (filename='#{param_value}')"
      context_info << "💡 Check for empty image/media/audio/video fields in metadata"
    end

    puts "\n" + "=" * 70
    puts "❌ URL GENERATION ERROR"
    puts "=" * 70
    context_info.each { |info| puts "   #{info}" }
    puts "\n   Error: #{e.message}"
    puts "=" * 70 + "\n"

    raise e # Re-raise to stop generation
  rescue StandardError => e
    puts "\n" + "=" * 70
    puts "❌ RENDERING ERROR"
    puts "=" * 70
    puts "   Template: #{template}"
    puts "   Error: #{e.class}: #{e.message}"
    if e.backtrace
      puts "\n   Backtrace:"
      e.backtrace.first(5).each { |line| puts "      #{line}" }
    end
    puts "=" * 70 + "\n"

    raise e
  ensure
    Current.static_generation = prior_static
    Current.member            = prior_member
    Current.user              = prior_user
  end

  def site_host
    @site_host ||= SiteConfig.site_url.to_s.sub(%r{\Ahttps?://}i, "").sub(%r{/.*\z}, "").presence || "localhost"
  end

  def write_file(relative_path, content)
    full_path = @output_dir.join(relative_path)
    FileUtils.mkdir_p(full_path.dirname)
    content = post_process_html(content, relative_path) if relative_path.end_with?(".html")
    File.write(full_path, content)
  end

  def post_process_html(html, relative_path)
    doc = Nokogiri::HTML(html)
    rewrite_urls(doc, relative_path)
    add_generator_meta(doc)
    doc.to_html
  end

  def rewrite_urls(doc, current_path)
    depth = current_path.count("/")
    prefix = depth > 0 ? ("../" * depth) : "./"

    doc.css('a[href^="/"]').each do |link|
      href = link["href"]
      next if href.start_with?("/media/", "/system/", "/assets/")

      # Split off any ?query / #fragment first so the .html suffix lands on
      # the path, not after the anchor: /docs/glossary#sec must become
      # /docs/glossary.html#sec, never /docs/glossary#sec.html.
      path, sep, tail = href.partition(/[?#]/)
      suffix = "#{sep}#{tail}"

      # Editor-generated internal post links (/p/123 or /p/123#heading) rely on
      # a Rails redirect route that doesn't exist in static HTML. Resolve them
      # straight to the post's static .html path while preserving the #anchor.
      if (m = path.match(%r{\A/p/(\d+)\z}))
        slug = static_post_slug_for_id(m[1].to_i)
        if slug.present?
          link["href"] = "#{prefix}posts/#{slug}.html#{suffix}"
          next
        end
      end

      clean_href = path[1..-1]

      # Keep root path as-is (don't convert / to /index.html)
      if clean_href.empty? || clean_href == "index"
        link["href"] = prefix.chomp("./") + "/" + suffix
      elsif !clean_href.match?(/\.\w+$/)
        link["href"] = "#{prefix}#{clean_href}.html#{suffix}"
      end
    end
  end

  def static_post_slug_for_id(id)
    @static_post_slugs ||= Post.all.each_with_object({}) { |p, h| h[p.id] = p.url_name if p.url_name.present? }
    @static_post_slugs[id]
  end

  def add_generator_meta(doc)
    meta = Nokogiri::XML::Node.new("meta", doc)
    meta["name"] = "generator"
    meta["content"] = "Roe"
    doc.at_css("head")&.add_child(meta)
  end

  # ============================================================================
  # ERROR HANDLING & LOGGING
  # ============================================================================

  def log_error(type, identifier, error)
    message = identifier ? "#{type} '#{identifier}'" : type
    puts "  ✗ Failed to generate #{message}: #{error.message}"
    @stats[:errors] << { type: type, identifier: identifier, message: error.message }
  end

  def log_summary
    duration = @stats[:end_time] - @stats[:start_time]
    puts "\n" + "=" * 60
    puts "✨ Static site generation complete!"
    puts "=" * 60
    puts "  Posts:            #{@stats[:posts]}"
    puts "  Pages:            #{@stats[:pages]}"
    puts "  Documentation:    #{@stats[:documentation]}"
    puts "  Collections:      #{@stats[:collection_pages]}"
    puts "  Errors:           #{@stats[:errors].count}"
    puts "  Duration:         #{duration.round(2)}s"
    puts "  Output:           #{@output_dir}"
    puts "=" * 60

    if @stats[:errors].any?
      puts "\n⚠️  Errors encountered:"
      @stats[:errors].each { |e| puts "  - #{e[:type]}: #{e[:message]}" }
    end
  end
end
