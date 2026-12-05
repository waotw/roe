require "zip"

# File Imports — upload a ZIP or a folder of markdown/HTML (a blog export, a
# static site, a pile of notes), review the page/post split, then import
# everything as drafts. The files are held in tmp between the review and the
# import; both steps run through FilesImporter::Runner.
#
# A folder arrives in batches (folder_upload_controller.js, folder_files):
# Rack takes at most 128 files per request, and a site's folder has more.
class Admin::FileImportsController < Admin::BaseController
  IMPORTS_ROOT = Rails.root.join("tmp", "file_imports")
  TOKEN_RE     = /\A[a-f0-9]{16}\z/
  # An upload left at its review (or half-sent) is removed after this.
  KEEP_FOR     = 1.day
  # Per request, under Rack's multipart_file_limit (128).
  FOLDER_BATCH = 100

  def index
    @imports = Import.where(source_type: "files").order(created_at: :desc)
  end

  # Summary of a single import + its current content breakdown.
  def show
    @import = Import.where(source_type: "files").find(params[:id])
  end

  # Upload + extract + classify → render the review screen.
  def create
    upload = params.dig(:file_import, :archive)
    unless upload.respond_to?(:read)
      return redirect_to admin_file_imports_path, alert: "Choose a .zip file to import."
    end

    @token = new_upload_dir
    dir = IMPORTS_ROOT.join(@token)

    begin
      extract_zip(upload, dir)
    rescue => e
      FileUtils.rm_rf(dir)
      return redirect_to admin_file_imports_path, alert: "Couldn't read that ZIP: #{e.message}"
    end

    render_review(dir, empty_alert: "No markdown or HTML files found in that ZIP.")
  end

  # One batch of a folder's files, each with its path in the folder. The
  # first batch has no token and starts the upload; the reply carries the
  # token the rest are sent with.
  def folder_files
    token = params[:token].presence
    if token && !safe_dir(token)
      return render json: { error: "That upload expired. Choose the folder again." }, status: :not_found
    end

    files = Array(params[:files])
    paths = Array(params[:paths])
    if files.empty? || files.size != paths.size || files.size > FOLDER_BATCH
      return render json: { error: "Send between 1 and #{FOLDER_BATCH} files, each with its path." }, status: :unprocessable_entity
    end

    # Every path checked before anything is written, so a refused batch
    # leaves nothing behind.
    probe = File.expand_path(IMPORTS_ROOT.join(token || "0" * 16).to_s)
    if (unsafe = paths.find { |path| path.to_s.strip.empty? || path.to_s.end_with?("/") || !File.expand_path(File.join(probe, path.to_s)).start_with?(probe + File::SEPARATOR) })
      return render json: { error: "Unsafe file path: #{unsafe}" }, status: :unprocessable_entity
    end

    token ||= new_upload_dir
    root = File.expand_path(IMPORTS_ROOT.join(token).to_s)
    files.zip(paths).each do |file, path|
      next unless file.respond_to?(:path)

      target = File.expand_path(File.join(root, path.to_s))
      next if File.directory?(target)

      FileUtils.mkdir_p(File.dirname(target))
      FileUtils.cp(file.path, target)
    end
    render json: { token: token, received: files.size }
  end

  # The review for a folder once its last batch is in.
  def review
    dir = safe_dir(params[:token])
    return redirect_to admin_file_imports_path, alert: "That upload expired. Choose the folder again." unless dir

    @token = params[:token]
    render_review(dir, empty_alert: "No markdown or HTML files found in that folder.")
  end

  # Import with the reviewer's per-file choices for ambiguous files.
  def run
    dir = safe_dir(params[:token])
    unless dir
      return redirect_to admin_file_imports_path, alert: "That import expired. Upload the ZIP or folder again."
    end

    groups = params[:groups].is_a?(ActionController::Parameters) ? params[:groups].to_unsafe_h : {}
    kinds  = params[:kinds].is_a?(ActionController::Parameters) ? params[:kinds].to_unsafe_h : {}
    strip_frame = params[:strip_frame] != "0"
    runner = FilesImporter::Runner.new(root: dir, strip_frame: strip_frame)
    review = FilesImporter::Review.new(runner.documents, content_dir: runner.profile&.content_dir)
    overrides = review.overrides(groups, kinds)
    markup = review.markup_choices(params[:markup].is_a?(ActionController::Parameters) ? params[:markup].to_unsafe_h : {})
    folder_tags = review.folder_tag_paths(params[:folder_tags].is_a?(ActionController::Parameters) ? params[:folder_tags].to_unsafe_h : {})

    import = Import.create!(
      source_type: "files", phase: 1, status: :importing_posts,
      started_at: Time.current, configuration: { "source" => params[:source_name].presence || "ZIP upload" }
    )
    media_mode = (params[:media_mode] == "all" ? :all : :referenced)
    result = FilesImporter::Runner.new(
      root: dir, overrides: overrides, import_ref: import.id, media_mode: media_mode,
      keep_old_addresses: params[:keep_old_addresses] != "0", folder_tags: folder_tags,
      strip_frame: strip_frame, markup_choices: markup
    ).import

    # Optionally place the detected nav in the header or sidebar (replacing the
    # active layout or saving alongside as *.imported.md), and the footer in
    # footer.md or footer.imported.md (before the temp dir is cleaned up), with
    # their links pointed at the imported pages' new addresses.
    nav_note = ""
    imported_layouts = []
    nav_action = params[:nav_action].presence || (params[:nav_target] == "skip" ? "skip" : "replace")
    if %w[replace imported].include?(nav_action) && %w[header sidebar].include?(params[:nav_target]) && (nav = FilesImporter::NavExtractor.extract(dir))
      # Links to skipped pages go to Roe's own (the archive, the feed) or
      # are left out (FilesImporter::Review#nav_link).
      links = nav.links.filter_map do |l|
        status, path = review.nav_link(l[:href], overrides)
        case status
        when :imported, :outside then l.merge(href: result.addresses.new_address(l[:href]))
        when :dropped then nil
        else l.merge(href: path)
        end
      end
      if links.any?
        mode = nav_action.to_sym
        side = params[:nav_side].to_s == "right" ? "right" : "left"
        FilesImporter::NavWriter.write(links, target: params[:nav_target], mode: mode, side: side)
        if mode == :imported
          imported_layouts << "#{params[:nav_target]}.imported.md"
          nav_note = " Saved #{helpers.pluralize(links.size, 'nav link')} to #{params[:nav_target]}.imported.md in Layouts."
        else
          nav_note = " Added #{helpers.pluralize(links.size, 'nav link')} to the #{params[:nav_target]}."
        end
      end
    end
    if %w[footer imported].include?(params[:footer_target]) && (footer = FilesImporter::FooterExtractor.extract(dir))
      mode = params[:footer_target] == "imported" ? :imported : :replace
      FilesImporter::NavWriter.write_footer(result.addresses.rewrite_markdown(footer.markdown), mode: mode)
      if mode == :imported
        imported_layouts << "footer.imported.md"
        nav_note += " Saved the footer to footer.imported.md in Layouts."
      else
        nav_note += " Replaced the footer with the imported site's."
      end
    end

    imported_theme = nil
    extracted_theme = FilesImporter::ThemeExtractor.extract(dir)
    if %w[create activate].include?(params[:theme_action]) && extracted_theme
      colors = params[:theme_colors].is_a?(ActionController::Parameters) ? params[:theme_colors].permit(*FilesImporter::ThemeWriter.color_variables.keys) : {}
      extracted_theme = extracted_theme.with_colors(colors.to_h)
      activate = params[:theme_action] == "activate"
      imported_theme = FilesImporter::ThemeWriter.write(
        extracted_theme,
        name: params[:source_name].presence || "imported",
        activate: activate
      )
      if imported_theme
        nav_note += activate ? " Created and activated starter theme #{imported_theme}." : " Saved starter theme #{imported_theme} in Themes."
      end
    end

    fonts_written = nil
    if params[:import_fonts] == "1" && (fonts = FilesImporter::FontExtractor.extract(dir, theme: extracted_theme))
      fonts_written = FilesImporter::FontWriter.write(
        fonts, config: params[:fonts_config], links: params[:font_links] == "1",
        theme: imported_theme&.delete_suffix(".css")
      )
      nav_note += fonts_note(fonts_written)
    end

    FileUtils.rm_rf(dir)

    fetching = params[:fetch_remote_media] == "1"
    remote = MediaImporter.queue_for_import(import.id, fetch: fetching)

    import.update!(
      status: :completed, completed_at: Time.current,
      stats: {
        "posts" => result.posts, "pages" => result.pages,
        "assets" => result.assets.uniq.size, "skipped" => result.skipped,
        "warnings" => result.warnings, "skipped_files" => result.skipped_files.first(500),
        "remote_media" => remote.values.sum, "remote_fetching" => fetching,
        "missing_media" => result.missing_media.first(500), "notes" => result.notes,
        "imported_layouts" => imported_layouts, "imported_theme" => imported_theme,
        "imported_fonts" => fonts_written&.copied.to_a,
        "imported_fonts_config" => (fonts_written&.config_file if fonts_written&.config_file == FilesImporter::FontWriter::IMPORTED_CONFIG)
      }.merge(Import.address_stats(result.links_rewritten, result.old_addresses))
    )
    LinkCheck.request("import")

    notice = summary(result) + nav_note +
             helpers.missing_media_notice(result.missing_media) +
             helpers.remote_media_notice(remote, fetching: fetching)
    redirect_to admin_file_import_path(import), notice: notice
  end

  # Delete an import, its DRAFT content, and any *.imported.md layout files
  # it created; published content is kept for manual removal.
  def destroy
    import = Import.where(source_type: "files").find(params[:id])
    deleted = import.delete_draft_content!
    removed_layouts = delete_imported_layouts(import)
    removed_theme = delete_imported_theme(import)
    removed_fonts = delete_imported_fonts(import)
    kept = import.ref_published_count
    extras = []
    extras << helpers.pluralize(removed_layouts, "imported layout") if removed_layouts.positive?
    extras << "starter theme" if removed_theme
    extras << helpers.pluralize(removed_fonts, "font file") if removed_fonts.positive?
    extras_note = extras.any? ? " and #{extras.join(' and ')}" : ""

    if kept.zero?
      import.destroy
      notice = "Deleted import ##{import.id} (#{helpers.pluralize(deleted, 'draft')}#{extras_note})."
    else
      import.update!(status: :rolled_back)
      notice = "Deleted #{helpers.pluralize(deleted, 'draft')}#{extras_note}. " \
               "Kept #{helpers.pluralize(kept, 'published item')} — delete those manually from Posts/Pages."
    end
    redirect_to admin_file_imports_path, notice: notice
  end

  private

  def fonts_note(written)
    parts = []
    if written.copied.any? || written.reused.any?
      files = " Copied #{helpers.pluralize(written.copied.size, 'font file')}"
      files += " (#{written.reused.size} already there)" if written.reused.any?
      files += case written.config_file
      when FilesImporter::FontWriter::IMPORTED_CONFIG then " and saved their settings as fonts.imported.yml."
      when nil then "."
      else written.backup_file ? " and replaced fonts.yml (the previous file is fonts.replaced.yml)." : " and added them to fonts.yml."
      end
      parts << files
    end
    parts << " Added #{helpers.pluralize(written.links_added.size, 'hosted font')} to Custom Code." if written.links_added.any?
    parts.join
  end

  # The font files an import copied in, unless fonts.yml uses them now, and
  # the fonts.imported.yml it saved. fonts.yml and Custom Code are left alone:
  # they may have been edited since.
  def delete_imported_fonts(import)
    config = import.stats&.dig("imported_fonts_config")
    if config == FilesImporter::FontWriter::IMPORTED_CONFIG
      path = File.join(SiteConfig::SITE_PATH, config)
      File.delete(path) if File.exist?(path)
    end

    in_use = File.exist?(SiteConfig::FONTS_FILE) ? File.read(SiteConfig::FONTS_FILE) : ""
    dir = FilesImporter::FontWriter.fonts_dir
    listed = File.directory?(dir) ? Dir.children(dir) : []
    Array(import.stats&.dig("imported_fonts")).count do |name|
      file = listed.find { |f| f == name }
      next false unless file && !in_use.include?(file)

      File.delete(File.join(dir, file))
      true
    end
  end

  def delete_imported_theme(import)
    filename = import.stats&.dig("imported_theme")
    return false if filename.blank? || filename.include?("/") || !filename.end_with?(".css")

    active = SiteConfig.get("theme.active").to_s
    return false if filename.delete_suffix(".css") == active

    path = File.join(RoeSitePaths::SITE_PATH, "theme", filename)
    return false unless File.exist?(path)

    File.delete(path)
    true
  end

  def delete_imported_layouts(import)
    Array(import.stats&.dig("imported_layouts")).count do |filename|
      path = LayoutFiles.extra_path(filename)
      next false unless path && File.exist?(path)

      File.delete(path)
      true
    end
  end

  def render_review(dir, empty_alert:)
    runner = FilesImporter::Runner.new(root: dir)
    docs = runner.documents
    @profile = runner.profile
    if docs.empty?
      FileUtils.rm_rf(dir)
      return redirect_to admin_file_imports_path, alert: empty_alert
    end

    # One choice per pattern (FilesImporter::Review); episodes and pages that
    # only list other pages are skipped by default.
    @review = FilesImporter::Review.new(docs, content_dir: @profile&.content_dir)
    @frame = runner.frame
    @posts  = docs.select { |d| d.kind == :post }
    @pages  = docs.select { |d| d.kind == :page }
    @nav    = FilesImporter::NavExtractor.extract(dir)
    @footer = FilesImporter::FooterExtractor.extract(dir)
    @theme  = FilesImporter::ThemeExtractor.extract(dir)
    @fonts  = FilesImporter::FontExtractor.extract(dir, theme: @theme)
    @fonts_in_use = FilesImporter::FontWriter.config_in_use?
    # Media in files skipped by default isn't counted; the notice after the
    # import gives the real numbers.
    defaults = @review.overrides({}, {})
    @nav_defaults = defaults
    @remote_media = MediaImporter.count_by_type(
      docs.reject { |d| defaults[d.source_path] == "skip" }.flat_map { |d| MediaImporter.external_media(d.custom, d.body) }
    )
    render :preview
  end

  def summary(result)
    parts = []
    parts << "#{helpers.pluralize(result.posts, 'post')}" if result.posts.positive?
    parts << "#{helpers.pluralize(result.pages, 'page')}" if result.pages.positive?
    note = "Imported #{parts.presence&.join(' and ') || 'nothing'} as drafts."
    note += " Copied #{helpers.pluralize(result.assets.uniq.size, 'media file')}." if result.assets.any?
    note += " Skipped #{result.skipped} already imported." if result.skipped.positive?
    note += " #{result.warnings.size} failed — see logs." if result.warnings.any?
    note
  end

  # A new upload's folder (its token), clearing out uploads older than
  # KEEP_FOR that were never imported.
  def new_upload_dir
    Dir.glob(IMPORTS_ROOT.join("*").to_s).each do |old|
      next unless File.basename(old).match?(TOKEN_RE) && File.mtime(old) < KEEP_FOR.ago

      FileUtils.rm_rf(old)
    end
    token = SecureRandom.hex(8)
    FileUtils.mkdir_p(IMPORTS_ROOT.join(token))
    token
  end

  def safe_dir(token)
    return nil unless token.to_s.match?(TOKEN_RE)
    dir = IMPORTS_ROOT.join(token)
    Dir.exist?(dir) ? dir : nil
  end

  # Extract into dest, guarding against zip-slip (entries escaping the dir).
  def extract_zip(upload, dest)
    root = File.expand_path(dest.to_s)
    Zip::File.open_buffer(upload.read) do |zip|
      zip.each do |entry|
        next if entry.directory?
        target = File.expand_path(File.join(root, entry.name))
        raise "unsafe entry path: #{entry.name}" unless target.start_with?(root + File::SEPARATOR)
        FileUtils.mkdir_p(File.dirname(target))
        File.binwrite(target, entry.get_input_stream.read)
      end
    end
  end
end
