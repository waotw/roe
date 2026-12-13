module LayoutHelper
  def render_layout_file(filename, current_page: nil)
    file_path = LayoutFiles.path(filename)

    return "" unless File.exist?(file_path)

    content = File.read(file_path)

    # Run through the full roe-anji pipeline (Collections, Cards, Galleries,
    # etc.), not raw Kramdown — that's how a collection in header.md or
    # footer.md renders. to_html handles inline-pipe escaping itself.
    html = LayoutMarkdown.render(content, static: @static_generation)

    # Add styles to highlight the current/active page. The header/navigation file IS the site
    # nav, so it defaults on; the footer defaults off. Either way an individual
    # `menu` block's own `show_active:` overrides the file default for its links
    # (see render_menu / add_active_nav_class), so a footer menu can opt in and
    # a header menu can opt out.
    default_on = %w[header navigation].include?(filename.to_s)
    html = add_active_nav_class(html, current_page, default_on: default_on)

    html.html_safe
  rescue => e
    Rails.logger.error "Error rendering layout file #{filename}: #{e.message}"
    ""
  end

  # Whether the sidebar shows for what's being rendered now.
  #
  # The file always wins. Without a setting, Sidebar's scope decides — so the
  # field only ever exists to say the opposite of what the scope already does:
  # `false` on a page the scope covers, `true` on a post it doesn't.
  #
  # `true` used to do nothing. Only `false` was handled, so the editor offered
  # a choice with no effect, and a sidebar scoped to pages couldn't be turned
  # on for one post.
  def show_sidebar?
    content = current_sidebar_content
    if content.respond_to?(:metadata)
      # The metadata editor writes strings ("false"), so comparing to a boolean
      # missed every setting made through the admin.
      case content.metadata["show_sidebar"].to_s
      when "true"  then return Sidebar.exists? || named_sidebar_present?
      when "false" then return false
      end

      req = requested_sidebar_name
      return false if req == "none"
      return true  if req.present? && Sidebar.named_exist?(req)
    end

    return false unless Sidebar.exists?

    Sidebar.covers?(current_content_type)
  end

  # Which of Sidebar::TYPES is being rendered.
  def current_content_type
    return "posts" if @post
    return "pages" if @page
    return "documentation" if @doc
    return "products" if @product

    "unknown"
  end

  # Get sidebar position from frontmatter (default: left)
  def sidebar_position
    return @sidebar_position if defined?(@sidebar_position)

    @sidebar_position = parse_sidebar_frontmatter["position"] || "left"
  end

  # How the sidebar behaves on narrow screens (frontmatter `mobile:`):
  #   hidden (default) — hidden below the breakpoint
  #   top             — horizontal strip under the header, always visible
  #   bottom          — full-width below the content, always visible
  def sidebar_mobile
    return @sidebar_mobile if defined?(@sidebar_mobile)

    value = parse_sidebar_frontmatter["mobile"].to_s.strip.downcase
    @sidebar_mobile = %w[top bottom hidden].include?(value) ? value : "hidden"
  end

  # Optional override for a relocated sidebar menu's orientation on narrow
  # screens (frontmatter `mobile_style:`). Unset (nil) keeps the sensible
  # default: `mobile: top` flips the menu horizontal, `bottom` stays vertical.
  # Set `horizontal` or `vertical` to force it either way.
  def sidebar_mobile_style
    return @sidebar_mobile_style if defined?(@sidebar_mobile_style)

    value = parse_sidebar_frontmatter["mobile_style"].to_s.strip.downcase
    @sidebar_mobile_style = %w[horizontal vertical].include?(value) ? value : nil
  end

  # Get sidebar scope from frontmatter (default: ['all'])
  # Supports: 'all', 'pages', 'posts', 'products', 'documentation'
  # Can be a single value or array: 'pages, posts' or ['pages', 'posts']
  def sidebar_scope
    @sidebar_scope ||= Sidebar.scope
  end

  # Render sidebar with proper positioning class
  def render_sidebar
    return "" unless show_sidebar?

    file_path = sidebar_file_path
    content = File.read(file_path)

    # Parse out frontmatter if present (position/scope live there)
    body_content = extract_body_from_content(content)

    # Full roe-anji pipeline so Collections/Cards/Galleries work in the sidebar
    html = LayoutMarkdown.render(body_content, static: @static_generation)

    # Add styles to highlight the current/active page — but off by default here, unlike the
    # header. A sidebar is often a static link list or a table of contents where
    # a highlighted "you are here" is noise, not a cue. A sidebar menu that IS
    # navigation opts in per block with `show_active: true`.
    html = add_active_nav_class(html, @post || @page || @doc, default_on: false)

    html.html_safe
  rescue => e
    Rails.logger.error "Error rendering sidebar: #{e.message}"
    ""
  end

  private

  def current_sidebar_content
    @post || @page || @doc || @product
  end

  def requested_sidebar_name
    content = current_sidebar_content
    return nil unless content.respond_to?(:metadata)

    content.metadata["sidebar"].to_s.strip.downcase.presence
  end

  def named_sidebar_present?
    req = requested_sidebar_name
    req.present? && req != "none" && Sidebar.named_exist?(req)
  end

  def sidebar_file_path
    Sidebar.path_for(requested_sidebar_name)
  end

  def parse_sidebar_frontmatter
    Sidebar.frontmatter(requested_sidebar_name)
  rescue => e
    Rails.logger.error "Error parsing sidebar frontmatter: #{e.message}"
    {}
  end

  def parse_frontmatter(content)
    frontmatter = {}

    # Check for YAML frontmatter (--- at start)
    if content =~ /\A---\s*\n(.*?)^---\s*\n?/m
      yaml_content = $1
      frontmatter = YAML.safe_load(yaml_content) || {}
    end

    frontmatter
  rescue => e
    Rails.logger.error "Error parsing frontmatter: #{e.message}"
    {}
  end

  def extract_body_from_content(content)
    # Remove YAML frontmatter if present
    if content =~ /\A---\s*\n.*?^---\s*\n?/m
      content.sub(/\A---\s*\n.*?^---\s*\n?/m, "")
    else
      content
    end
  end

  def logo_classes
    logo_url = SiteConfig.get("logo")
    logo_style = SiteConfig.get("logo_style")
    has_logo = logo_url.present? && logo_url != "none"

    classes = []
    classes << "logo" if has_logo
    classes << "logo-#{logo_style}" if has_logo && logo_style.present?
    classes.join(" ")
  end

  private

  # Adds the `active` class to the link matching the current page. `default_on`
  # is the file-level default (header on, footer/sidebar off); an individual
  # `menu` block overrides it for its own links by carrying `data-show-active`
  # on its <ul> (emitted by render_menu only when the block sets `show_active:`
  # explicitly). So a link is highlighted only when it both matches and its
  # effective show_active is on.
  def add_active_nav_class(html, current_page, default_on: true)
    doc = Nokogiri::HTML::DocumentFragment.parse(html)

    # Get current URL name from the actual content object (not page number)
    current_url_name = if current_page.respond_to?(:url_name)
      current_page.url_name
    elsif defined?(@post) && @post&.respond_to?(:url_name)
      @post.url_name
    elsif defined?(@page) && @page&.respond_to?(:url_name)
      @page.url_name
    elsif defined?(@doc) && @doc&.respond_to?(:url_name)
      @doc.url_name
    end

    # Get current path, handling both dynamic requests and static generation
    current_path = begin
      request.path if defined?(request) && request.respond_to?(:path)
    rescue
      nil
    end

    doc.css("a").each do |link|
      next unless active_highlighting_on?(link, default_on)

      href = link["href"]
      next unless href

      # Normalize href for comparison (remove leading slash and .html)
      normalized_href = href.sub(/^\.\.\//, "").sub(/^\.\//, "").sub(/^\//, "").sub(/\.html$/, "")

      # Handle root/home - href is '/' or empty
      if href == "/" || href == "./" || href.end_with?("index.html") || normalized_href.empty?
        home_page = current_page.is_a?(Page) ? current_page : (@page if defined?(@page))
        if current_path == "/" || current_url_name == "home" || (home_page.is_a?(Page) && home_page.home?)
          add_active_class(link)
        end
        next
      end

      # Match other pages by url_name
      if normalized_href == current_url_name
        add_active_class(link)
      end
    end

    doc.to_html
  rescue => e
    Rails.logger.error "Error in add_active_nav_class: #{e.message}"
    html
  end

  # Whether this link should be highlighted: a `menu` block's own
  # `data-show-active` (on the nearest ancestor <ul> that carries it) wins over
  # the file-level default. `"true"`/`"false"` are the only values render_menu
  # emits; anything else falls through to the default.
  def active_highlighting_on?(link, default_on)
    marker = link.ancestors("ul[data-show-active]").first
    return default_on unless marker

    case marker["data-show-active"]
    when "true"  then true
    when "false" then false
    else default_on
    end
  end

  def add_active_class(link)
    existing_class = link["class"].to_s
    link["class"] = existing_class.blank? ? "active" : "#{existing_class} active"
  end

  def escape_inline_pipes_for_layout(content)
      lines = content.split("\n")
      in_table = false

      lines.map.with_index do |line, i|
        next_line = i < lines.length - 1 ? lines[i + 1] : nil

        # Check if we're entering a table (next line is separator)
        if next_line && table_separator_line?(next_line)
          in_table = true
        end

        # Check if this is a separator line
        if table_separator_line?(line)
          in_table = true
          next line
        end

        # If in table and line starts with pipe, it's a table row
        if in_table && line.match?(/^\s*>?\s*\|/)
          next line
        end

        # If we were in a table but this line doesn't start with pipe, we've exited
        if in_table && !line.match?(/^\s*>?\s*\|/)
          in_table = false
        end

        # Not in table, escape pipes
        line.gsub(/\|/, "&#124;")
      end.join("\n")
    end

    def table_separator_line?(line)
      line.match?(/^\s*>?\s*\|?\s*:?-+:?\s*\|[\s\|:-]+$/)
    end
end
