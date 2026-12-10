class Admin::LayoutsController < Admin::BaseController
  # Every layout file is generated from its canonical template in
  # lib/site_templates/minimum/layout/ — the same files a fresh install seeds
  # (header/footer) or that the admin opts into (sidebar). One source of truth,
  # so a regenerated file can't drift from what ships. The rescue covers any
  # key without a template (there is none today; keys come from
  # LayoutFiles::KEYS) with a harmless placeholder.
  def default_layout_content(file_key)
    SiteTemplates::Loader.render(folder: "minimum", template: "layout/#{file_key}.md")
  rescue ArgumentError
    "<!-- #{file_key.capitalize} content - edit as needed -->\n\n"
  end

  before_action :ensure_layout_directory_exists
  before_action :ensure_layout_file_exists, only: [ :edit_header, :edit_footer, :edit_sidebar ]

  def index
    @layouts = [
      { name: "Header", file: "header", path: admin_layout_header_edit_path, exists: LayoutFiles.exist?("header") },
      { name: "Footer", file: "footer", path: admin_layout_footer_edit_path, exists: LayoutFiles.exist?("footer") },
      { name: "Sidebar", file: "sidebar", path: admin_layout_sidebar_edit_path, exists: LayoutFiles.exist?("sidebar") }
    ]
    @named_sidebars = Sidebar.names.map do |name|
      { name: name, filename: "sidebar-#{name}.md", path: admin_edit_named_sidebar_path(name: name) }
    end
    @extra_layouts = LayoutFiles.extra_files.map do |filename|
      { name: extra_layout_label(filename), filename: filename, path: admin_edit_extra_layout_path(filename: filename) }
    end
    @content_layouts = content_layouts
  end

  def edit_header
    @layout_name = "Header"
    @file_key = "header"
    @form_url = admin_layout_header_path
    @content = File.read(LayoutFiles.path("header"))
    render :edit
  end

  def edit_footer
    @layout_name = "Footer"
    @file_key = "footer"
    @form_url = admin_layout_footer_path
    @content = File.read(LayoutFiles.path("footer"))
    render :edit
  end

  def edit_sidebar
    @layout_name = "Sidebar"
    @file_key = "sidebar"
    @form_url = admin_layout_sidebar_path
    @content = File.read(LayoutFiles.path("sidebar"))
    render :edit
  end

  def update_header
    File.write(LayoutFiles.path("header"), params[:content].gsub(/\r\n/, "\n"))
    flash[:notice] = "Header updated"
    flash[:trigger_refresh] = true
    redirect_to admin_layout_header_edit_path
  end

  def update_footer
    File.write(LayoutFiles.path("footer"), params[:content].gsub(/\r\n/, "\n"))
    flash[:notice] = "Footer updated"
    flash[:trigger_refresh] = true
    redirect_to admin_layout_footer_edit_path
  end

  def update_sidebar
    File.write(LayoutFiles.path("sidebar"), params[:content].gsub(/\r\n/, "\n"))
    flash[:notice] = "Sidebar updated"
    flash[:trigger_refresh] = true
    redirect_to admin_layout_sidebar_edit_path
  end

  # Only the sidebar is optional. Header and footer ship with every site so
  # they have no destroy action — re-enable here only if that ever changes.
  def destroy_sidebar
    file_path = LayoutFiles.path("sidebar")
    if File.exist?(file_path)
      File.delete(file_path)
      flash[:notice] = "Sidebar deleted"
      flash[:trigger_refresh] = true
    else
      flash[:alert] = "Sidebar file was already gone"
    end
    redirect_to admin_layouts_path
  end

  def duplicate_sidebar
    raw_name = params[:name].to_s.strip.downcase
    auto_named = raw_name.blank?
    name = raw_name.presence || Sidebar.next_duplicate_name
    target_path = Sidebar.named_path(name)

    unless target_path
      flash[:alert] = "Sidebar name can only use letters, numbers, hyphens, and underscores."
      return redirect_to admin_layouts_path
    end

    if File.exist?(target_path)
      flash[:alert] = "sidebar-#{name}.md already exists."
      return redirect_to admin_layouts_path
    end

    source = Sidebar.exists? ? File.read(Sidebar.path) : default_layout_content("sidebar")
    File.write(target_path, source.gsub(/\r\n/, "\n"))
    flash[:notice] = "Created sidebar-#{name}.md"
    flash[:trigger_refresh] = true
    redirect_to admin_edit_named_sidebar_path(name: name, rename: (1 if auto_named))
  end

  def edit_named_sidebar
    name = params[:name].to_s.strip.downcase
    path = Sidebar.named_path(name)
    unless path && File.exist?(path)
      flash[:alert] = "Sidebar not found"
      return redirect_to admin_layouts_path
    end

    @layout_name = "Sidebar: #{name}"
    @file_key = "sidebar-#{name}"
    @named_sidebar_name = name
    @form_url = admin_named_sidebar_path(name: name)
    @content = File.read(path)
    render :edit
  end

  def update_named_sidebar
    name = params[:name].to_s.strip.downcase
    path = Sidebar.named_path(name)
    unless path && File.exist?(path)
      flash[:alert] = "Sidebar not found"
      return redirect_to admin_layouts_path
    end

    File.write(path, params[:content].gsub(/\r\n/, "\n"))

    new_name = params[:sidebar_name].to_s.strip.downcase
    if new_name.present? && new_name != name
      new_path = Sidebar.named_path(new_name)
      if new_path.nil?
        flash[:alert] = "Saved content, but sidebar name can only use letters, numbers, hyphens, and underscores."
        return redirect_to admin_edit_named_sidebar_path(name: name)
      elsif File.exist?(new_path)
        flash[:alert] = "Saved content, but sidebar-#{new_name}.md already exists."
        return redirect_to admin_edit_named_sidebar_path(name: name)
      end

      File.rename(path, new_path)
      name = new_name
      flash[:notice] = "Renamed to sidebar-#{name}.md and saved"
    else
      flash[:notice] = "Sidebar (#{name}) updated"
    end

    flash[:trigger_refresh] = true
    redirect_to admin_edit_named_sidebar_path(name: name)
  end

  def destroy_named_sidebar
    name = params[:name].to_s.strip.downcase
    path = Sidebar.named_path(name)
    if path && File.exist?(path)
      File.delete(path)
      flash[:notice] = "Deleted sidebar-#{name}.md"
      flash[:trigger_refresh] = true
    else
      flash[:alert] = "Sidebar was already gone"
    end
    redirect_to admin_layouts_path
  end

  def edit_extra
    path = extra_layout_path
    unless path && File.exist?(path)
      redirect_to admin_layouts_path, alert: "Layout file not found" and return
    end

    @filename = File.basename(path)
    @layout_name = extra_layout_label(@filename)
    @file_key = @filename.split(".").first
    @form_url = admin_extra_layout_path(filename: @filename)
    @inactive_layout = true
    @content = File.read(path)
    render :edit
  end

  def update_extra
    path = extra_layout_path
    unless path && File.exist?(path)
      redirect_to admin_layouts_path, alert: "Layout file not found" and return
    end

    File.write(path, params[:content].gsub(/\r\n/, "\n"))
    flash[:notice] = "#{File.basename(path)} updated"
    redirect_to admin_edit_extra_layout_path(filename: File.basename(path))
  end

  def destroy_extra
    path = extra_layout_path
    if path && File.exist?(path)
      File.delete(path)
      flash[:notice] = "#{File.basename(path)} deleted"
    else
      flash[:alert] = "Layout file was already gone"
    end
    redirect_to admin_layouts_path
  end

  def generate_missing
    file_key = params[:file_key]
    unless LayoutFiles::KEYS.include?(file_key)
      flash[:alert] = "Invalid layout file"
      redirect_to admin_layouts_path and return
    end

    file_path = LayoutFiles.path(file_key)
    if File.exist?(file_path)
      flash[:notice] = "#{file_key.capitalize} layout file already exists"
    else
      File.write(file_path, default_layout_content(file_key))
      flash[:notice] = "#{file_key.capitalize} layout file created successfully"
    end

    redirect_to send("admin_layout_#{file_key}_edit_path")
  end

  # Menu builder, step 1: find the link list in the text the editor sent
  # and guess a page for each link. Returns JSON for the modal; nothing is
  # written. Step 2 happens in the browser — the confirmed block replaces
  # the list in the textarea, and the person saves the layout as usual.
  def menu_builder
    found = MenuBuilder.find_list(params[:content].to_s)
    unless found
      render json: { error: "No list of links found. The builder looks for lines like “- [About](/about)”." }, status: :unprocessable_entity
      return
    end

    rows = MenuBuilder.rows_for(found[:lines])
    render json: {
      start:  found[:start],
      finish: found[:finish],
      pages:  MenuBuilder.page_options,
      rows:   rows.map { |r| { text: r.text, target: r.target, url_name: r.url_name, confidence: r.confidence } }
    }
  end

  private

  # The inactive layout file the request names, or nil. The name is matched
  # against the folder's own listing and the path built from the listed name,
  # so nothing typed into the URL ever becomes part of a path.
  def extra_layout_path
    name = LayoutFiles.extra_files.find { |f| f == params[:filename].to_s }
    name && File.join(LayoutFiles.dir, name)
  end

  def extra_layout_label(filename)
    stem = filename.delete_suffix(".md")
    base, tag = stem.split(".", 2)
    tag.present? ? "#{base.capitalize} (#{tag})" : stem
  end

  # The Content table, grouped like the Products table: Posts (one row per
  # post type), Pages, Products, Documentation, then the site's own extra
  # layouts. A row whose feature is off (podcasts, music, the store) is left
  # out to keep the list short — unless the site has customised it, so a
  # file it made never disappears from view.
  ContentLayoutGroup = Struct.new(:name, :rows)

  def content_layouts
    names = ->(dir) { Dir.glob(File.join(dir, "*#{ContentLayout::EXT}")).map { |f| File.basename(f, ContentLayout::EXT) } }
    roe = names.call(ContentLayout::ROE_DIR)
    site = names.call(ContentLayout::SITE_DIR)
    row = ->(name, label) { { name: name, label: label, customised: site.include?(name), extra: !roe.include?(name) } }
    shown = ->(name, feature) { roe.include?(name) && (feature.nil? || SiteFeature.public_send(feature) || site.include?(name)) }

    posts = Post::POST_TYPES.filter_map do |type, config|
      row.call(type.to_s, config[:label]) if shown.call(type.to_s, config[:feature])
    end
    pages = [ [ "page", "Page", nil ], [ "podcast-page", "Podcast page", :podcast_enabled? ], [ "music-page", "Music page", :music_enabled? ] ].filter_map do |name, label, feature|
      row.call(name, label) if shown.call(name, feature)
    end
    products = shown.call("product", :store_enabled?) ? [ row.call("product", "Product") ] : []
    docs = shown.call("documentation", nil) ? [ row.call("documentation", "Documentation") ] : []
    extras = (site - roe).sort.map { |name| row.call(name, name) }

    [
      ContentLayoutGroup.new("Posts", posts),
      ContentLayoutGroup.new("Pages", pages),
      ContentLayoutGroup.new("Products", products),
      ContentLayoutGroup.new("Documentation", docs),
      ContentLayoutGroup.new("Extra layouts", extras)
    ].reject { |group| group.rows.empty? }
  end

  def ensure_layout_directory_exists
    layout_dir = File.join(RoeSitePaths::SITE_PATH, "layout")
    unless File.directory?(layout_dir)
      flash[:alert] = "Layout directory is missing. Please create it manually at site/layout/"
      redirect_to admin_root_path
    end
  end

  def ensure_layout_file_exists
    file_key = action_name.to_s.sub(/\A(edit|update)_/, "")

    unless LayoutFiles.exist?(file_key)
      flash[:alert] = "#{file_key.capitalize} layout file is missing. <a href='#{admin_generate_missing_admin_layouts_path(file_key: file_key)}' class='underline'>Click here to create it</a>".html_safe
      redirect_to admin_layouts_path
    end
  end
end
