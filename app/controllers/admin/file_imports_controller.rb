require "zip"

# File Imports — upload a ZIP of markdown/HTML (a blog export, a static site,
# a pile of notes), review the page/post split, then import everything as
# drafts. The extracted ZIP is held in tmp between the review and the import;
# both steps run through FilesImporter::Runner.
class Admin::FileImportsController < Admin::BaseController
  IMPORTS_ROOT = Rails.root.join("tmp", "file_imports")
  TOKEN_RE     = /\A[a-f0-9]{16}\z/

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

    @token = SecureRandom.hex(8)
    dir = IMPORTS_ROOT.join(@token)
    FileUtils.mkdir_p(dir)

    begin
      extract_zip(upload, dir)
    rescue => e
      FileUtils.rm_rf(dir)
      return redirect_to admin_file_imports_path, alert: "Couldn't read that ZIP: #{e.message}"
    end

    docs = FilesImporter::Runner.new(root: dir).documents
    if docs.empty?
      FileUtils.rm_rf(dir)
      return redirect_to admin_file_imports_path, alert: "No markdown or HTML files found in that ZIP."
    end

    # Files that look like podcast episodes are surfaced separately with Skip
    # pre-selected — they belong in Feed Imports, not as articles/pages.
    @episodes  = docs.select(&:episode_like)
    others     = docs.reject(&:episode_like)
    @posts     = others.select { |d| d.kind == :post }
    @pages     = others.select { |d| d.kind == :page }
    @ambiguous = others.select { |d| d.kind == :ambiguous }
    @nav       = FilesImporter::NavExtractor.extract(dir)
    # Episode-like files are skipped by default, so their media isn't counted;
    # the notice after the import gives the real numbers.
    @remote_media = MediaImporter.count_by_type(
      others.flat_map { |d| MediaImporter.external_media(d.custom, d.body) }
    )
    render :preview
  end

  # Import with the reviewer's per-file choices for ambiguous files.
  def run
    dir = safe_dir(params[:token])
    unless dir
      return redirect_to admin_file_imports_path, alert: "That import expired — upload the ZIP again."
    end

    overrides = params[:kinds].is_a?(ActionController::Parameters) ? params[:kinds].to_unsafe_h : {}

    import = Import.create!(
      source_type: "files", phase: 1, status: :importing_posts,
      started_at: Time.current, configuration: { "source" => params[:source_name].presence || "ZIP upload" }
    )
    media_mode = (params[:media_mode] == "all" ? :all : :referenced)
    result = FilesImporter::Runner.new(
      root: dir, overrides: overrides, import_ref: import.id, media_mode: media_mode,
      keep_old_addresses: params[:keep_old_addresses] != "0"
    ).import

    # Optionally place the detected nav in the header or sidebar (before the
    # temp dir is cleaned up).
    nav_note = ""
    if %w[header sidebar].include?(params[:nav_target]) && (nav = FilesImporter::NavExtractor.extract(dir))
      FilesImporter::NavWriter.write(nav.links, target: params[:nav_target])
      nav_note = " Added #{helpers.pluralize(nav.links.size, 'nav link')} to the #{params[:nav_target]}."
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
        "missing_media" => result.missing_media.first(500)
      }.merge(Import.address_stats(result.links_rewritten, result.old_addresses))
    )
    LinkCheck.request("import")

    notice = summary(result) + nav_note +
             helpers.missing_media_notice(result.missing_media) +
             helpers.remote_media_notice(remote, fetching: fetching)
    redirect_to admin_file_import_path(import), notice: notice
  end

  # Delete an import and its DRAFT content; published content is kept for manual
  # removal (and the import stays listed until it's gone).
  def destroy
    import = Import.where(source_type: "files").find(params[:id])
    deleted = import.delete_draft_content!
    kept = import.ref_published_count

    if kept.zero?
      import.destroy
      notice = "Deleted import ##{import.id} and its #{helpers.pluralize(deleted, 'draft')}."
    else
      import.update!(status: :rolled_back)
      notice = "Deleted #{helpers.pluralize(deleted, 'draft')}. " \
               "Kept #{helpers.pluralize(kept, 'published item')} — delete those manually from Posts/Pages."
    end
    redirect_to admin_file_imports_path, notice: notice
  end

  private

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
