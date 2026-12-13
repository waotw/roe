class Admin::MediumController < Admin::BaseController
  PAGE_SIZE = 100

  # Uploading, deleting, or renaming media changes the browse-page backlinks.
  after_action :invalidate_media_usage_index, only: %i[create destroy bulk_destroy rename]

  def picker
    @media_type = params[:media_type] || "images"
    # Who opened the picker. "gallery" means the gallery builder did, and the
    # selection goes back to it instead of being written into the document —
    # so the label says that rather than "Insert Selected".
    @picker_for = params[:for].presence
    @media = Medium.originals_only
                   .where(media_type: @media_type)
                   .order(created_at: :desc)
    render layout: false
  end

  def browse
    base = Medium.originals_only

    # Files used by both paid and free content. They resolve to free (public
    # wins), so they sit inside the free set rather than beside it — the
    # browse page marks them so you can find the ones that are readable when
    # you meant them not to be.
    @mixed_media_ids = Medium.mixed_audience_ids.to_set

    # Reverse index of everything that references each media file — posts,
    # pages, documentation, products, and config files — keyed by path.
    @media_usages = MediaUsageIndex.fetch

    # Only surface the Global tab when there's actually global (config-
    # referenced) media to show — same "show if it exists" rule as the
    # type tabs.
    @has_global_media = @media_usages.values.any? { |list| list.any? { |u| u[:global] } }

    # Get distinct media types that exist
    @existing_types = base.distinct.pluck(:media_type).compact
    @has_lifetime_media = base.lifetime.exists?

    @server_paginated = base.count > PAGE_SIZE && params[:all] != "1"

    if @server_paginated
      filtered = apply_browse_filters(base)
      @total_count = filtered.size
      @total_pages = [ (@total_count.to_f / PAGE_SIZE).ceil, 1 ].max
      @page = params[:page].to_i.clamp(1, @total_pages)
      @media = filtered.slice((@page - 1) * PAGE_SIZE, PAGE_SIZE) || []
    else
      @media = base.order(created_at: :desc).to_a
      @total_count = @media.size
    end

    # Videos whose web versions finished (or failed) since the notice was
    # last dismissed.
    @video_notices = VideoVariantGenerator.notice_media.map { |m| VideoVariantGenerator.status_for(m) }

    # Count for the OPTIMIZE VIDEOS button — shown only when ffmpeg is here
    # and something needs it.
    @videos_to_optimize = VideoVariantGenerator.available? ? VideoVariantGenerator.needing_optimization.size : 0

    render layout: "admin"
  end

  # Uploads run one file per request from the browse page (see the
  # media-upload Stimulus controller), which keeps the user on the page and
  # surfaces per-file results. Each single-file upload is fast (write + async
  # variant queue), so there's no batch job / progress page anymore. The HTML
  # branch is a synchronous no-JS fallback.
  def create
    files = params[:files]
    uploaded_files = if files.is_a?(Array)
      files.reject(&:blank?)
    elsif files.present?
      [ files ]
    elsif params[:file].present?
      [ params[:file] ]
    else
      []
    end

    if uploaded_files.empty?
      respond_to do |format|
        format.json { render json: { success: false, error: "No files selected" }, status: :unprocessable_entity }
        format.html { redirect_to browse_admin_medium_index_path, alert: "No files selected" }
      end
      return
    end

    respond_to do |format|
      # JS path: one file per request → return the rendered card (or a clear error).
      format.json do
        @conversion_notice = nil
        begin
          medium = process_single_upload(uploaded_files.first)
          ImageVariantGenerator.queue_baseline!(medium.file_path) if medium.image?
          render json: {
            success: true,
            media_id: medium.id,
            filename: File.basename(medium.file_path),
            path: medium.file_path,
            message: @conversion_notice,
            # Tells the browse page to open the video progress window. Reload
            # first: queue! (run from Medium's after_create) sets the status
            # with update_all, which the in-memory record doesn't see — read
            # stale, a just-queued video looked like "nothing happening".
            video_optimizing: medium.video? && VideoVariantGenerator.status_for(medium.reload)[:state] == "optimizing",
            card_html: render_to_string(partial: "admin/medium/media_card", formats: [ :html ], locals: { media: medium, usages: [] })
          }
        rescue => e
          render json: { success: false, error: e.message, filename: uploaded_files.first&.original_filename }, status: :unprocessable_entity
        end
      end

      # No-JS fallback: process each synchronously, redirect with a summary.
      format.html do
        notices, errors = [], []
        uploaded_files.first(50).each do |file|
          @conversion_notice = nil
          begin
            medium = process_single_upload(file)
            ImageVariantGenerator.queue_baseline!(medium.file_path) if medium.image?
            notices << (@conversion_notice || "#{File.basename(medium.file_path)} uploaded")
          rescue => e
            errors << "#{file.original_filename}: #{e.message}"
          end
        end
        flash[:notice] = notices.join(" · ") if notices.any?
        flash[:alert]  = errors.join(" · ") if errors.any?
        redirect_to browse_admin_medium_index_path
      end
    end
  end

  def clear_failed_jobs
    if Rails.env.development?
      SolidQueue::FailedExecution
        .joins("INNER JOIN solid_queue_jobs ON solid_queue_jobs.id = solid_queue_failed_executions.job_id")
        .where("solid_queue_jobs.class_name = ?", "GenerateImageVariantsJob")
        .destroy_all
    end

    redirect_to browse_admin_medium_index_path, notice: "Cleared failed jobs"
  end

  def queue_missing_variants
    # Only queue missing variants in development
    # Production generates variants on upload
    unless Rails.env.development?
      redirect_to browse_admin_medium_index_path, notice: "Variant queueing only available in development"
      return
    end

    queued = 0

    Medium.images.originals_only.find_each do |medium|
      path = File.join(RoeSitePaths::SITE_PATH, medium.file_path.sub(%r{^/}, ""))

      next unless File.exist?(path)
      next if ImageVariantGenerator.variants_exist?(path)

      queued += 1 if ImageVariantGenerator.queue!(medium.file_path)
    end

    redirect_to browse_admin_medium_index_path, notice: "Queued #{queued} #{'image'.pluralize(queued)} for optimization"
  end

  # Reclaim disk by reducing the variant cache to what's needed: unused
  # images drop to their baseline, orphaned variants are removed, in-use
  # images keep their full set. Safe — anything pruned regenerates on
  # demand. Runs against the current environment's filesystem, so on prod
  # it prunes prod.
  def prune_variants
    deleted = ImageVariantGenerator.prune_all! + VideoVariantGenerator.prune_orphans!
    redirect_to browse_admin_medium_index_path,
                notice: "Pruned #{deleted} variant #{'file'.pluralize(deleted)}. Unused images reduced to baseline; in-use kept (rebuilds on demand)."
  end

  def regenerate_variants
    medium = Medium.find(params[:id])

    unless medium.image?
      redirect_to browse_admin_medium_index_path, alert: "Only images can have variants generated"
      return
    end

    path = File.join(RoeSitePaths::SITE_PATH, medium.file_path.sub(%r{^/}, ""))

    unless File.exist?(path)
      redirect_to browse_admin_medium_index_path, alert: "Image file not found on disk"
      return
    end

    # Explicit user-initiated regenerate — bypass dedup so we definitely
    # enqueue fresh, even if a prior job's flag is still warm in the cache.
    ImageVariantGenerator.queue!(medium.file_path, force: true)

    redirect_to browse_admin_medium_index_path, notice: "Queued variant generation for #{File.basename(medium.file_path)}"
  end

  def destroy
    media = Medium.find(params[:id])
    full_path = File.join(RoeSitePaths::SITE_PATH, media.file_path.to_s.sub(%r{^/}, ""))

    # Delete file from filesystem
    File.delete(full_path) if File.exist?(full_path)

    # Delete database record (variants deleted via before_destroy callback)
    media.destroy

    redirect_to browse_admin_medium_index_path(type: params[:type]), notice: "File deleted"
  end

  def bulk_destroy
    media_ids = params[:media_ids] || []

    if media_ids.empty?
      redirect_to browse_admin_medium_index_path, alert: "No files selected"
      return
    end

    deleted_count = 0
    errors = []

    media_ids.each do |id|
      media = Medium.find_by(id: id)
      next unless media

      begin
        full_path = File.join(RoeSitePaths::SITE_PATH, media.file_path.to_s.sub(%r{^/}, ""))
        File.delete(full_path) if File.exist?(full_path)
        media.destroy
        deleted_count += 1
      rescue => e
        errors << "Failed to delete #{File.basename(media.file_path)}: #{e.message}"
      end
    end

    if errors.any?
      redirect_to browse_admin_medium_index_path,
                  alert: "Deleted #{deleted_count} files. Errors: #{errors.join(', ')}"
    else
      redirect_to browse_admin_medium_index_path,
                  notice: "Deleted #{deleted_count} #{'file'.pluralize(deleted_count)}"
    end
  end

  def rename
    @medium = Medium.find(params[:id])
    new_filename = sanitize_media_filename(params[:new_filename])

    if new_filename.blank?
      flash[:error] = "Filename cannot be empty"
      redirect_to browse_admin_medium_index_path and return
    end

    old_file_path = @medium.file_path                       # e.g. "/media/images/foo.jpg"
    relative_path = old_file_path.delete_prefix("/")
    old_path = File.join(RoeSitePaths::SITE_PATH, relative_path)
    extension = File.extname(old_path)
    media_type = determine_media_type(extension.delete_prefix("."))

    # Keep the file in its current directory (File.join, not the String's
    # non-existent #dirname). Derive the new web path from the old one's
    # directory so it works regardless of folder.
    new_path = File.join(File.dirname(old_path), "#{new_filename}#{extension}")
    new_file_path = File.join(File.dirname(old_file_path), "#{new_filename}#{extension}")

    if File.exist?(new_path) && new_path != old_path
      flash[:error] = "A file with that name already exists"
      redirect_to browse_admin_medium_index_path and return
    end

    begin
      File.rename(old_path, new_path)
      # Images carry responsive variants (variants/<base>-<size>.<ext> plus
      # .webp siblings) that must move with the original or they orphan.
      rename_image_variants(old_path, new_path) if media_type == "images"
      # A video's web versions, poster and manifest move too, so the poster
      # chosen for it (and the versions it took minutes to make) stay.
      VideoVariantGenerator.rename_variants!(old_path, new_path) if media_type == "video"
      @medium.update(file_path: new_file_path)

      # A rename would otherwise break every link to the old path, so rewrite
      # references across content and config to point at the new name.
      rewritten = MediaReferenceRewriter.rewrite(old_file_path, new_file_path)
      MediaUsageIndex.invalidate!

      notice = "Renamed to #{new_filename}#{extension}"
      notice += ". Updated #{rewritten} #{'reference'.pluralize(rewritten)}." if rewritten.positive?
      flash[:notice] = notice
    rescue => e
      flash[:error] = "Failed to rename: #{e.message}"
    end

    redirect_to browse_admin_medium_index_path(type: media_type)
  end

  # Rename an image's generated variant files to match the new base name.
  def rename_image_variants(old_path, new_path)
    ImageVariantGenerator::VARIANTS.each_key do |variant|
      old_variant = ImageVariantGenerator.variant_path_for(old_path, variant)
      new_variant = ImageVariantGenerator.variant_path_for(new_path, variant)
      rename_if_present(old_variant, new_variant)
      # WebP sibling emitted alongside each variant.
      rename_if_present(
        old_variant.sub(File.extname(old_variant), ".webp"),
        new_variant.sub(File.extname(new_variant), ".webp")
      )
    end
  end

  def rename_if_present(from, to)
    File.rename(from, to) if File.exist?(from)
  end
  private :rename_image_variants, :rename_if_present

  def duration
    media_path = params[:path]

    unless media_path.present?
      render json: { error: "Missing path parameter" }, status: :bad_request
      return
    end

    # A YouTube link: there's no file to read, so ask YouTube.
    if (embed = VideoEmbed.for(media_path))
      seconds = embed.duration_seconds
      if seconds
        render json: { duration: MediaDurationExtractor.format_duration(seconds) }
      else
        render json: { error: "Couldn't get the length from #{embed.provider_name}" }, status: :unprocessable_entity
      end
      return
    end

    # A file of ours: only under site/media, like the exists check below.
    unless media_path.start_with?("/media/") && !media_path.include?("..")
      render json: { error: "Not a media file" }, status: :not_found
      return
    end

    file_path = File.join(RoeSitePaths::SITE_PATH, media_path.delete_prefix("/")).to_s
    # On live, a video original kept on the writing computer: its web
    # version is the same length.
    file_path = VideoVariantGenerator.stand_in_file_for(media_path) || file_path unless File.exist?(file_path)

    unless File.exist?(file_path)
      render json: { error: "File not found" }, status: :not_found
      return
    end

    duration = MediaDurationExtractor.extract(file_path)

    if duration
      render json: { duration: duration }
    else
      render json: { error: "Could not extract duration" }, status: :unprocessable_entity
    end
  end

  # Used by the metadata editor and publish modal to warn when a media
  # path in a post's metadata doesn't resolve to a real file on disk.
  # Only validates /media/* paths (external URLs are treated as present).
  def exists
    media_path = params[:path].to_s.strip

    if media_path.empty?
      render json: { exists: true, checked: false }
      return
    end

    unless media_path.start_with?("/media/")
      render json: { exists: true, checked: false }
      return
    end

    file_path = File.join(RoeSitePaths::SITE_PATH, media_path.delete_prefix("/")).to_s
    # On live, a video whose original the live-video setting keeps on the
    # writing computer is there: it plays from its web versions.
    exists = File.exist?(file_path) || VideoVariantGenerator.stand_in_file_for(media_path).present?
    render json: { exists: exists, checked: true, path: media_path }
  end

  # Re-render a single media card so the browse page can live-update a card
  # whose image variants are still processing (the media-upload controller
  # polls this until `pending` is false, then stops).
  def card
    medium = Medium.find(params[:id])
    usages = MediaUsageIndex.fetch[medium.file_path] || []
    # "Pending" tracks the cheap baseline preview, not the whole ladder —
    # so the grid's poll stops as soon as the thumbnail is servable
    # (the rest of the variants build on-demand at render). For a video it
    # means its web versions are still being made.
    pending = if medium.video?
      VideoVariantGenerator.status_for(medium)[:state] == "optimizing"
    else
      medium.image? && ImageVariantGenerator.available? && !medium.baseline_ready?
    end
    # The grid card waits only for its own small preview; the rest of the
    # baseline can finish without the card polling for it.
    # A preview that's still missing gets queued now. Nothing else goes back
    # for one that was never made — animated GIFs added before their thumb
    # counted as their preview never got a job, and stayed pending (and
    # polled) for good. queue! skips anything queued in the last few hours,
    # so polling this can't flood the queue.
    ImageVariantGenerator.queue_baseline!(medium.file_path) if pending && medium.image?
    card_pending = medium.video? ? pending : (medium.image? && helpers.media_grid_preview(medium.file_path).first == :placeholder)
    render json: {
      pending: !!card_pending,
      card_html: render_to_string(partial: "admin/medium/media_card", formats: [ :html ], locals: { media: medium, usages: usages })
    }
  end

  # "Used in" for the grid's cards that are on screen: { id => html }. The
  # browse page leaves it out of the first load, so a large library isn't
  # thousands of link lists before anything shows (media_lazy_controller).
  USAGES_BATCH_LIMIT = 100

  def usages
    ids = Array(params[:ids]).first(USAGES_BATCH_LIMIT).map(&:to_i)
    index = MediaUsageIndex.fetch
    html = Medium.where(id: ids).to_h do |medium|
      [ medium.id, render_to_string(partial: "admin/medium/media_usages", formats: [ :html ],
                                    locals: { usages: index[medium.file_path] || [] }) ]
    end
    render json: html
  end

  # Progress of a video's web versions, polled by the upload modal and by
  # the media card while it's optimizing. With ?thumbnail=1 it also returns
  # the thumbnail HTML at the requested height, for the editor's media
  # picker to swap in.
  def video_status
    medium = Medium.find(params[:id])
    return head :not_found unless medium.video?

    status = VideoVariantGenerator.status_for(medium)
    if params[:thumbnail].present?
      height = params[:height] == "h-24" ? "h-24" : "h-32"
      status = status.merge(thumbnail_html: render_to_string(partial: "admin/medium/video_thumbnail", formats: [ :html ],
                                                             locals: { media: medium, height: height, status: status }))
    end
    render json: status
  end

  # The video window (DETAILS on a video card): its poster and where the
  # poster came from, what the video is, and the two ways to choose
  # another poster. HTML for the video-details controller to show.
  def details
    medium = Medium.find(params[:id])
    return head :not_found unless medium.video?

    source = VideoVariantGenerator.normalize_path(medium.file_path)
    manifest = VideoVariantGenerator.on_disk(VideoVariantGenerator.current_manifest(source), source)
    status = VideoVariantGenerator.status_for(medium)
    probe = MediaProbe.call(source) if File.file?(source)
    smallest = VideoVariantGenerator.available_renditions(source).first
    images = Medium.images.originals_only.order(created_at: :desc).select do |image|
      VideoVariantGenerator::POSTER_IMAGE_EXTENSIONS.include?(File.extname(image.file_path).downcase)
    end

    render partial: "admin/medium/video_details", formats: [ :html ], locals: {
      medium: medium, manifest: manifest, status: status, probe: probe,
      play_path: smallest ? smallest["path"] : medium.file_path,
      choice: VideoVariantGenerator.poster_choice(manifest),
      usages: MediaUsageIndex.fetch[medium.file_path] || [],
      images: images,
      can_choose: VideoVariantGenerator.available?
    }
  end

  # A small still for the video window's JUMP TO strip.
  def frame
    medium = Medium.find(params[:id])
    return head :not_found unless medium.video?

    send_file VideoVariantGenerator.frame_preview(medium.file_path, params[:at]),
              type: "image/jpeg", disposition: "inline"
  rescue VideoVariantGenerator::Error
    head :unprocessable_entity
  end

  # USE THIS FRAME (at: seconds) or USE THIS IMAGE (image: /media/...).
  # Saves at once; the answer carries the new poster for the window and the
  # page to show.
  def poster
    medium = Medium.find(params[:id])
    return head :not_found unless medium.video?

    manifest =
      if params[:image].present?
        VideoVariantGenerator.choose_poster_image!(medium.file_path, params[:image])
      else
        VideoVariantGenerator.choose_poster_frame!(medium.file_path, params.require(:at))
      end
    path = VideoVariantGenerator.variant_path_for(VideoVariantGenerator.normalize_path(medium.file_path), VideoVariantGenerator::POSTER)
    render json: {
      poster: "#{manifest['poster']}?v=#{File.mtime(path).to_i}",
      caption: helpers.video_poster_caption(VideoVariantGenerator.poster_choice(manifest))
    }
  rescue VideoVariantGenerator::Error, ActionController::ParameterMissing => e
    render json: { error: e.message }, status: :unprocessable_entity
  end

  # The Media Browser's "videos are ready" notice stays until this.
  def dismiss_video_notices
    VideoVariantGenerator.dismiss_notices!
    redirect_to browse_admin_medium_index_path
  end

  # Just the notice, for the Media Browser to swap in when a video finishes
  # while it's open. Empty when there's nothing to say.
  def video_notices
    notices = VideoVariantGenerator.notice_media.map { |m| VideoVariantGenerator.status_for(m) }
    render partial: "admin/medium/video_notices", formats: [ :html ], locals: { notices: notices }
  end

  # OPTIMIZE VIDEOS: make web versions for every video that doesn't have
  # them yet (added before ffmpeg was installed, brought in by Site Sync)
  # or that failed last time. Runs in the background, one at a time.
  def optimize_videos
    unless VideoVariantGenerator.available?
      return redirect_to browse_admin_medium_index_path, alert: "ffmpeg isn't installed. Install it from Tools → Images & Video."
    end

    count = VideoVariantGenerator.optimize_all!
    notice = if count.zero?
      "Every video is already optimized."
    else
      "Optimizing #{count} #{'video'.pluralize(count)} in the background. You'll see a notice here when they're done."
    end
    redirect_to browse_admin_medium_index_path, notice: notice
  end

  private

  # Formats that aren't web-friendly but that we can transcode to WebP on the
  # way in (so the stored original is web-ready). Requires libvips; if it's not
  # available we reject with a clear message instead of storing something the
  # browser can't render.
  CONVERT_TO_WEBP = %w[tiff tif heic heif].freeze

  def process_single_upload(uploaded_file)
    original_ext = File.extname(uploaded_file.original_filename).delete_prefix(".").downcase
    convert = CONVERT_TO_WEBP.include?(original_ext)

    if convert
      unless ImageVariantGenerator.available?
        raise "#{original_ext.upcase} images aren't well supported on the web. Please upload a JPG, PNG, WebP, or GIF instead."
      end
      media_type = "images"
      extension_with_dot = ".webp"
    else
      media_type = determine_media_type(original_ext)
      extension_with_dot = File.extname(uploaded_file.original_filename)
    end

    folder_path = Pathname.new(File.join(RoeSitePaths::SITE_PATH, "media/#{media_type}"))
    FileUtils.mkdir_p(folder_path)

    base_name = File.basename(uploaded_file.original_filename, File.extname(uploaded_file.original_filename))
    sanitized_base = sanitize_media_filename(base_name)
    filename = "#{sanitized_base}#{extension_with_dot}"

    # Check for duplicates — a record or a file already there.
    counter = 1
    while Medium.exists?(file_path: "/media/#{media_type}/#{filename}") || folder_path.join(filename).exist?
      filename = "#{sanitized_base}-#{counter}#{extension_with_dot}"
      counter += 1
    end

    file_path = folder_path.join(filename)

    # Written under a hidden working name first and renamed into place once
    # complete. The file watcher (ContentWatcher) creates a Medium for any
    # new file it sees in site/media; a large upload takes long enough to
    # write that it used to see the half-written file and create the record
    # first, so this upload's own create! then failed on the unique
    # file_path. The working name doesn't match the watcher's extension
    # pattern, and a rename is a single step.
    working_path = folder_path.join(".#{filename}.uploading")

    if convert
      begin
        require "image_processing/vips"
        ImageProcessing::Vips
          .source(uploaded_file.tempfile.path)
          .convert("webp")
          .saver(quality: ImageVariantGenerator::WEBP_QUALITY)
          .call(destination: working_path.to_s)
      rescue => e
        FileUtils.rm_f(working_path)
        Rails.logger.error "[Upload] #{original_ext} → webp failed: #{e.class} #{e.message}"
        raise "#{original_ext.upcase} images aren't well supported on the web, and this one couldn't be converted. Please upload a JPG, PNG, WebP, or GIF instead."
      end
      @conversion_notice = "Converted #{base_name}.#{original_ext} → #{filename} for better web support."
    else
      # Copied in chunks rather than read whole: a video upload can be over
      # a gigabyte, and reading it into memory first doubled the work and
      # the memory use.
      begin
        IO.copy_stream(uploaded_file.tempfile.path, working_path.to_s)
      rescue
        FileUtils.rm_f(working_path)
        raise
      end
    end
    File.rename(working_path, file_path)

    # Create database record. If the watcher still got there first (it
    # watches for the rename), use its record rather than failing.
    relative_path = "/media/#{media_type}/#{filename}"
    Medium.create_or_find_by!(file_path: relative_path) do |medium|
      medium.media_type = media_type
      medium.uploaded_at = Time.current
    end
  end

  def determine_media_type(extension)
    media_type = Medium.media_type_for_extension(extension)
    return media_type if media_type

    # Fail loudly rather than silently misclassifying. Previously this
    # returned "images" so a .pdf upload would land at /media/images/
    # with media_type: "images" — wrong data quietly persisted to the
    # database. Anything outside the known extensions is rejected.
    raise "Unsupported file type: .#{extension}"
  end

  def sanitize_media_filename(filename)
    basename = File.basename(filename, ".*")

    # Convert to lowercase, replace spaces/special chars with hyphens
    basename.downcase
            .gsub(/[^a-z0-9\-_]/, "-")
            .gsub(/-+/, "-")
            .strip
            .gsub(/^-|-$/, "")
  end

  def apply_browse_filters(scope)
    type = params[:type].to_s
    case type
    when "images", "audio", "video"
      scope = scope.where(media_type: type)
    when "global"
      global_paths = @media_usages.select { |_path, list| list.any? { |u| u[:global] } }.keys
      scope = scope.where(file_path: global_paths)
    when "unused"
      used_paths = @media_usages.select { |_path, list| list.any? }.keys
      scope = scope.where.not(file_path: used_paths) if used_paths.any?
    end

    paid     = params[:paid] == "1"
    lifetime = params[:lifetime] == "1"
    free     = params[:free] == "1"
    selected_audiences = []
    selected_audiences << "paid"     if paid
    selected_audiences << "lifetime" if lifetime
    selected_audiences << "free"     if free

    if selected_audiences.size == 1
      scope = scope.where(audience: selected_audiences.first)
    elsif selected_audiences.size > 1
      shared_ids = selected_audiences.map { |a| Medium.referenced_by_audience_ids(a) }.reduce(:&)
      scope = scope.where(id: shared_ids || [])
    end

    q = params[:q].to_s.strip.downcase
    if q.present?
      pattern = "%#{ActiveRecord::Base.sanitize_sql_like(q)}%"
      scope = scope.where("LOWER(file_path) LIKE ?", pattern)
    end

    items = case params[:sort].to_s
    when "date-asc"
      scope.order(created_at: :asc).to_a
    else
      scope.order(created_at: :desc).to_a
    end

    # Match client-side search strictly against the basename so typing "images"
    # doesn't match every "/media/images/..." path.
    if q.present?
      items.select! { |m| File.basename(m.file_path).downcase.include?(q) }
    end

    case params[:sort].to_s
    when "name-asc"
      items.sort_by! { |m| File.basename(m.file_path).downcase }
    when "name-desc"
      items.sort_by! { |m| File.basename(m.file_path).downcase }.reverse!
    when "size-desc"
      items.sort_by! { |m| -media_disk_size(m) }
    when "size-asc"
      items.sort_by! { |m| media_disk_size(m) }
    end

    items
  end

  def media_disk_size(medium)
    File.size?(File.join(RoeSitePaths::SITE_PATH, medium.file_path.delete_prefix("/"))) ||
      (medium.media_type == "video" && VideoVariantGenerator.stand_in_size_for(medium.file_path)) ||
      0
  end
end
