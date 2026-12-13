require "tmpdir"

class Admin::SiteSyncController < Admin::BaseController
  LAST_RESTORE_CACHE_KEY = "site_sync:last_restore".freeze
  LAST_RESTORE_TTL       = 7.days  # outlives the user's work session;
  # the panel itself only renders if
  # the restore was within the last
  # hour (see view).

  def nav_dot
    conclusion = Rails.env.development? ? SiteSync::Conclusion.current : nil
    render partial: "admin/site_sync/nav_dot", locals: { conclusion: conclusion }, layout: false
  end

  def nav_action
    action = Rails.env.development? ? build_nav_sync_action : nil
    render partial: "admin/site_sync/nav_action", locals: { action: action }, layout: false
  end

  def index
    @status             = SiteSync::Checker.status
    @local_backups      = SiteSync::BackupManager.list
    @live_db_backups    = SiteSync::DatabaseBackup.list
    @last_restore       = Rails.cache.read(LAST_RESTORE_CACHE_KEY)

    # If the backup the panel references has since been deleted
    # (manually or by retention pruning), hide the panel — its
    # message would point at a name that no longer exists. Also
    # clear the stale cache entry so it doesn't reappear.
    if @last_restore && @local_backups.none? { |b| b[:name] == @last_restore[:name] }
      Rails.cache.delete(LAST_RESTORE_CACHE_KEY)
      @last_restore = nil
    end

    # Peer state for the cross-env section. refresh_if_stale will
    # enqueue a background ping if the cached value is older than
    # the threshold; the current request just gets whatever's
    # already cached, so the page doesn't block on the HTTP call.
    @live_sync_enabled     = SiteSync::Exchange.live_sync_enabled?
    @peer_state            = SiteSync::Exchange.refresh_if_stale
    @peer_drift            = SiteSync::Exchange.peer_has_drift?
    @peer_call_configured  = SiteSync::Exchange.can_call_peer?
    @peer_url              = SiteSync::Exchange.peer_url
    @peer_reachable        = SiteSync::Exchange.peer_reachable?
    @deploy_target_label   = SiteSync.deploy_target_label
    @last_exchange_result  = SiteSync::Exchange.last_exchange_result

    # The one shared answer — same object the banner, the nav dot and the
    # imports publish panel use, so no two surfaces can disagree on the same
    # render. It walks the site once, compares against the cached peer
    # fingerprint, and falls back to PeerAgreement when they differ. Pass the
    # peer state already read above rather than reading the cache twice.
    @sync_conclusion   = SiteSync::Conclusion.current(peer_state: @peer_state)
    @in_sync_with_peer = @sync_conclusion.in_sync?
    @peer_agreement    = @sync_conclusion.agreement

    # First sync: no shared baseline has ever been written (.sync-state.json
    # absent), the peer is reachable, and the two sides aren't already
    # identical. Without a common ancestor, a normal reconcile would flag every
    # shared-path file as a conflict, so the UI offers a one-click mirror clone
    # instead of that flood.
    @site_sync_first_sync = @peer_call_configured && @peer_reachable &&
                            !@in_sync_with_peer && SiteSync::Ledger.recorded.nil?

    # When the local ledger was last written = the last successful sync.
    # Persists across cache expiry (unlike the transient transfer status),
    # so the always-on status line can show "last synced …".
    @last_synced_at = @sync_conclusion.last_synced_at
    @live_sync      = live_sync_overview

    # Live config for the form (token + peer_url). first_or_create!
    # auto-generates a token on first access, so the form always has
    # something to show.
    @sync_config = SyncConfig.current

    # Site URL from settings - used as default for Peer URL
    @site_url = SiteConfig.site_url

    # In-progress / recently-completed transfer status for the
    # push/pull buttons. nil when nothing has happened recently.
    @transfer_status = Rails.cache.read(SiteSyncTransferJob::STATUS_CACHE_KEY)

    # refresh_if_stale (above) asked live again in the background: the page
    # waits for the answer and redraws (site_sync_refresh_controller.js), so
    # nobody has to press REFRESH SYNC STATUS. Not while a transfer runs —
    # site_sync_controller.js reloads the page when that finishes.
    @peer_answer_coming = @peer_call_configured && SiteSync::Exchange.peer_state_stale?(@peer_state) &&
                          @transfer_status&.dig(:state).to_s != "running"

    # Static Site Sync section state — only computed when SSG is
    # enabled to keep the page render cheap for everyone else. Diff is
    # only computed when the user has actually configured the sync;
    # otherwise hashing the full static_site/ tree on every admin load
    # would be wasted work.
    if SiteConfig.current("site")&.static_generation_enabled
      @static_site_sync_config          = StaticSiteSyncConfig.current
      @static_site_sync_transfer_status = Rails.cache.read(StaticSiteSyncPushJob::STATUS_CACHE_KEY)
      manifest = StaticSiteSync::PushManifest.new
      @static_site_sync_manifest = manifest
      @static_site_sync_diff = manifest.diff if @static_site_sync_config.configured?
      @static_site_size_check = compute_static_site_size_check
    end
  end

  def create_backup
    path = SiteSync::BackupManager.create
    Rails.cache.delete("site_sync:current_fingerprint")
    flash[:notice] = "Backup created: #{File.basename(path)}"
  rescue SiteSync::BackupManager::BackupError => e
    flash[:alert] = e.message
  ensure
    redirect_to admin_site_sync_path
  end

  # Update peer URL + token from the form. Token is optional —
  # if blank, leaves the existing one untouched (so the user can
  # save a peer_url change without re-typing the token).
  def update_config
    config = SyncConfig.current
    config.peer_url = params[:peer_url].to_s.strip.presence
    config.token = params[:token] if params[:token].present?
    config.save!

    # Clear any cached exchange errors since config changed
    SiteSync::Exchange.clear_exchange_result

    flash[:notice] = "Sync configuration saved."
  rescue => e
    flash[:alert] = "Couldn't save sync config: #{e.message}"
  ensure
    redirect_to admin_site_sync_path
  end

  # Set or clear the backup passphrase that encrypts the live database
  # inside full-site backups. Stored (AR-encrypted) on this install's
  # SyncConfig. The passphrase lives where staging happens — production —
  # so the UI only shows the form there; this action just persists what
  # it's given. A blank value clears it (the DB then drops out of backups;
  # plaintext never ships either way).
  def update_backup_passphrase
    passphrase   = params[:backup_passphrase].to_s
    confirmation = params[:backup_passphrase_confirmation].to_s

    if passphrase.present? && passphrase != confirmation
      flash[:alert] = "Passphrases didn't match. Nothing was changed."
    else
      SyncConfig.current.update!(backup_passphrase: passphrase.presence)
      flash[:notice] =
        if passphrase.present?
          "Backup passphrase saved. Save it somewhere safe — it's the only way to open your encrypted database backups."
        else
          "Backup passphrase cleared. Backups will no longer include the database."
        end
    end
  rescue => e
    flash[:alert] = "Couldn't update backup passphrase: #{e.message}"
  ensure
    redirect_to admin_site_sync_path
  end

  # Stream a stored live-DB backup's raw .enc file — the full, self-contained
  # DR bundle. Ciphertext; it opens only with the backup passphrase. This is
  # the file you upload to the live site's RESTORE DATABASE to recover. Never
  # decrypts here.
  def download_backup_database
    path = SiteSync::DatabaseBackup.resolve(params[:name].to_s)
    if path.nil?
      flash[:alert] = "That backup no longer exists."
      return redirect_to admin_site_sync_path
    end

    send_file path,
              type:        "application/octet-stream",
              disposition: "attachment",
              filename:    File.basename(path)
  end

  # Decrypt a stored live-DB backup and stream the SQLite database back as a
  # download. Non-destructive: it never touches the live/dev DB — it unpacks
  # the DR bundle to a temp file, sends it, and the temp dir is cleaned up.
  # For inspecting production data locally or verifying a backup opens.
  def decrypt_backup_database
    name       = params[:name].to_s
    passphrase = params[:passphrase].to_s

    Dir.mktmpdir("roe-decrypt") do |dir|
      dest = File.join(dir, "production.sqlite3")
      SiteSync::BackupManager.restore_db(name, passphrase, dest: dest)
      send_data File.binread(dest),
                filename:    "#{name}-production.sqlite3",
                type:        "application/x-sqlite3",
                disposition: "attachment"
    end
  rescue SiteSync::BackupManager::BackupError => e
    flash[:alert] = e.message
    redirect_to admin_site_sync_path
  end

  # Worst-case DB restore for the LIVE site. Admin uploads an encrypted
  # backup blob + passphrase over HTTPS; we decrypt it and stage it to be
  # swapped in on the next boot (never overwrite the DB the running app
  # holds open). Production-only, and heavily confirmed in the UI.
  def restore_database
    unless Rails.env.production?
      flash[:alert] = "Database restore runs on the live site only. Locally, use “Decrypt database” to download a copy."
      return redirect_to admin_site_sync_path
    end
    unless params[:confirm_understood].present?
      flash[:alert] = "Please confirm you understand this overwrites the live database."
      return redirect_to admin_site_sync_path
    end

    upload = params[:database]
    unless upload.respond_to?(:read)
      flash[:alert] = "Choose an encrypted backup database file to upload."
      return redirect_to admin_site_sync_path
    end

    result = SiteSync::PendingRestore.stage_from_upload(upload, params[:passphrase].to_s)
    case result
    when :staged
      flash[:notice] = "Database restore staged. Restart the live app to apply it — the restored database loads on the next boot. Your current database is kept as a .pre-restore copy."
    when :wrong_passphrase
      flash[:alert] = "That passphrase can't open this backup (or the file is corrupt). Nothing was changed."
    when :not_a_blob
      flash[:alert] = "That file isn't an encrypted Roe database backup. Nothing was changed."
    else
      flash[:alert] = "Couldn't stage the restore. Nothing was changed."
    end
    # `restore_staged=1` pops the restart-instructions modal on the reload.
    redirect_to admin_site_sync_path(result == :staged ? { restore_staged: 1 } : {})
  rescue => e
    flash[:alert] = "Restore failed: #{e.message}"
    redirect_to admin_site_sync_path
  end

  # Stage the DR bundle's parked credentials to be installed + validated on the
  # next boot (offered when a restored DB's encrypted data can't be read here).
  # Production-only. The boot swap validates and auto-reverts if they don't work.
  def apply_backup_credentials
    unless Rails.env.production?
      flash[:alert] = "Applying backup credentials runs on the live site only."
      return redirect_to admin_site_sync_path
    end
    if ENV["FLY_APP_NAME"].present?
      flash[:alert] = "On Fly, encryption keys live in your Fly secrets, not the backup. From your local machine run: bin/rails roe:fly:sync_secrets APP=#{ENV['FLY_APP_NAME']}"
      return redirect_to admin_site_sync_path
    end
    unless SiteSync::PendingRestore.backup_credentials_available?
      flash[:alert] = "No backup credentials are available to apply."
      return redirect_to admin_site_sync_path
    end

    SiteSync::RestoreCheck.request_credentials_apply!
    flash[:notice] = "Backup credentials staged. Restart the live app to apply them — they're installed on the next boot, verified, and automatically reverted if they don't work."
    redirect_to admin_site_sync_path
  end

  # Dismiss the restore-recovery banner (clears the mismatch / apply-failed
  # flags). For when the admin has recovered another way or accepts the state.
  def dismiss_restore_recovery
    SiteSync::RestoreCheck.clear!
    flash[:notice] = "Recovery notice dismissed."
    redirect_to admin_site_sync_path
  end

  def regenerate_token
    # Local is source of truth for the shared token. Production receives it
    # from the deploy bootstrap (or a manual paste via update_config) — it
    # should never generate its own. The UI hides the button on production
    # but we reject here too so direct POSTs can't bypass that.
    if Rails.env.production?
      flash[:alert] = "Regenerate is local-only. Use Replace token here to paste a value from local."
    else
      begin
        SyncConfig.current.regenerate_token!
        flash[:notice] = "New token generated. Deploy to push it to the live site."
      rescue => e
        flash[:alert] = "Couldn't regenerate token: #{e.message}"
      end
    end
    redirect_to admin_site_sync_path
  end

  # Push local /site to live via fly-rsync, in the background. The
  # type-to-confirm gate is required because the underlying rsync
  # uses --delete: any file present on live but missing locally will
  # be removed. Live is snapshotted first so the operation is
  # reversible from the production-backup list.
  def push_to_live
    if transfer_in_progress?
      flash[:alert] = "Another sync is already running. Wait for it to finish."
      redirect_to admin_site_sync_path
      return
    end

    unless SiteSync::Exchange.can_call_peer?
      flash[:alert] = "Push requires a peer URL set on this side (dev only)."
      redirect_to admin_site_sync_path
      return
    end

    unless params[:confirm].to_s.strip == "LIVE"
      flash[:alert] = "Push aborted — the confirmation didn't match \"LIVE\"."
      redirect_to admin_site_sync_path
      return
    end

    seed_running_status(:push)
    SiteSyncTransferJob.perform_later(:push)
    flash[:notice] = "Pushing to live in the background. This usually takes a few minutes — refresh the page to check progress."
    redirect_to admin_site_sync_path
  end

  # Pull live's /site over local. Local is snapshotted first
  # (regular backups/local/ entry) so the pull is reversible
  # from the local backup list — no typed confirmation needed
  # since we can always restore.
  def pull_from_live
    if transfer_in_progress?
      flash[:alert] = "Another sync is already running. Wait for it to finish."
      redirect_to admin_site_sync_path
      return
    end

    unless SiteSync::Exchange.can_call_peer?
      flash[:alert] = "Pull requires a peer URL set on this side (dev only)."
      redirect_to admin_site_sync_path
      return
    end

    seed_running_status(:pull)
    SiteSyncTransferJob.perform_later(:pull)
    flash[:notice] = "Pulling from live in the background. Refresh the page to check progress."
    redirect_to admin_site_sync_path
  end

  # Bi-directional sync: reconcile with live and apply the safe changes
  # both ways in one pass. Conflicts stop it (nothing overwritten), so no
  # typed confirmation is needed — both sides are backed up first anyway.
  # What past syncs did, newest first: look at any file a sync moved (the
  # version it left, or what changed), and rewind the newest sync. Its own
  # page because the Site Sync screen is already dense, and because this is
  # something you go looking for after the fact rather than something you
  # watch.
  def history
    # Syncs since the version store began come from it; earlier ones from
    # the old log, restorable only from a snapshot.
    @version_events = SiteSync::Versions.events(limit: 100)
    @rewind_candidate = SiteSync::Rewind.candidate(@version_events)
    @latest_rewind = @version_events.first if @version_events.first&.dig(:kind) == "rewind"
    @events = SiteSync::History.recent
    if (oldest = @version_events.last)
      @events = @events.select { |e| e.at && e.at < oldest[:at] - 1.second }
    end
  end

  # One file a sync moved, opened in place: the version it left (FILE), what
  # changed (DIFF), or that version against the file now (CURRENT).
  def history_change
    @change = SiteSync::Versions.change(params[:id])
    raise ActiveRecord::RecordNotFound unless @change

    @view = %w[file diff current].include?(params[:view]) ? params[:view] : nil
    frame = params[:frame].to_s.match?(/\A[\w-]{1,64}\z/) ? params[:frame] : nil
    render partial: "change_panel", locals: { change: @change, view: @view, frame: frame, in_log: params[:in_log].present? }
  end

  # Every recorded version of one file, as a dated log.
  def history_file
    @path = params[:path].to_s
    @changes = SiteSync::Versions.history_of(@path)
    raise ActiveRecord::RecordNotFound if @changes.empty?

    @current_sha = current_sha(@path)
  end

  # The contents of one version a change recorded: `version=before|after`.
  # Images open in the page (the before/after preview); everything else
  # downloads, so nothing stored is ever run in the admin.
  def history_version
    change = SiteSync::Versions.change(params[:id])
    raise ActiveRecord::RecordNotFound unless change

    sha = params[:version] == "before" ? change[:before_sha] : change[:after_sha]
    abs = SiteSync::VersionPreview.source(sha, change[:path])
    raise ActiveRecord::RecordNotFound unless abs

    inline = params[:inline].present? && SiteSync::VersionPreview.image?(change[:path])
    send_file abs, filename: File.basename(change[:path]),
                   type: Rack::Mime.mime_type(File.extname(change[:path]), "application/octet-stream"),
                   disposition: inline ? "inline" : "attachment"
  end

  # A file the next sync will move, opened on the Site Sync page before the
  # sync: FILE, or DIFF of live now against local now. `side` is where it
  # changed. Live's copy is fetched for the look and never written to /site.
  def pending_change
    path = pending_path!
    side = params[:side] == "live" ? "live" : "local"
    action = %w[added changed deleted conflict].include?(params[:change]) ? params[:change] : "changed"
    frame = params[:frame].to_s.match?(/\A[\w-]{1,64}\z/) ? params[:frame] : "pending_panel"
    live_size = SiteSync::Exchange.fetch_peer_file_states([ path ]).dig(path, "size")

    SiteSync::PendingPreview.with_live_copy(path, size: live_size) do |live_abs|
      if action == "conflict"
        # A file changed on both sides (or changed on one, deleted on the
        # other): the two versions to choose between, side by side.
        view = %w[local live diff].include?(params[:view]) ? params[:view] : nil
        render partial: "conflict_panel", locals: { path: path, view: view, frame: frame, live_abs: live_abs }
      else
        view = %w[file diff].include?(params[:view]) ? params[:view] : nil
        render partial: "pending_panel",
               locals: { path: path, side: side, action: action, view: view, frame: frame, live_abs: live_abs }
      end
    end
  end

  # One side's copy of a pending file: `which=local|live`. Images open in
  # the page; everything else downloads.
  def pending_version
    path = pending_path!
    inline = params[:inline].present? && SiteSync::VersionPreview.image?(path)
    options = { filename: File.basename(path), disposition: inline ? "inline" : "attachment",
                type: Rack::Mime.mime_type(File.extname(path), "application/octet-stream") }

    if params[:which] == "live"
      live_size = SiteSync::Exchange.fetch_peer_file_states([ path ]).dig(path, "size")
      body = SiteSync::PendingPreview.with_live_copy(path, size: live_size) { |abs| abs && File.binread(abs) }
      raise ActiveRecord::RecordNotFound unless body

      send_data body, **options
    else
      abs = SiteSync::PendingPreview.local_copy(path)
      raise ActiveRecord::RecordNotFound unless abs

      send_file abs, **options
    end
  end

  # What rewinding a sync would do, before it's done. Needs live: the plan
  # says what changes there, and whether live has changed since.
  def rewind
    @event = SiteSync::Versions.event(params[:id])
    raise ActiveRecord::RecordNotFound unless @event

    @rewindable = SiteSync::Rewind.rewindable?(@event)
    return unless @rewindable

    peer = SiteSync::Exchange.fetch_peer_manifest
    @unreachable = peer.nil?
    @plan = SiteSync::Rewind.plan(@event, peer: peer["files"] || {}) if peer
  end

  def perform_rewind
    event = SiteSync::Versions.event(params[:id])
    raise ActiveRecord::RecordNotFound unless event

    if transfer_in_progress?
      flash[:alert] = "A sync is already running. Wait for it to finish."
      redirect_to admin_site_sync_history_path
      return
    end
    unless SiteSync::Rewind.rewindable?(event)
      flash[:alert] = "Only the newest sync can be rewound."
      redirect_to admin_site_sync_history_path
      return
    end

    Rails.cache.write(
      SiteSyncTransferJob::STATUS_CACHE_KEY,
      { state: :running, kind: :rewind, started_at: Time.current, event_at: event[:at] },
      expires_in: SiteSyncTransferJob::STATUS_TTL
    )
    SiteSyncRewindJob.perform_later(event[:id])
    flash[:notice] = "Rewinding the #{event[:at].in_time_zone.strftime('%B %-d, %-I:%M %p')} sync."
    redirect_to admin_site_sync_path
  end

  # Take specific files back out of the snapshot a sync took before it wrote.
  # Local only — the snapshot is of this machine, so it can't speak to what a
  # sync did on live.
  def restore_from_history
    result = SiteSync::HistoryRestore.call(
      snapshot_name: params[:snapshot],
      paths:         params[:paths]
    )

    flash[:notice] = "Restored #{result.restored.size} file#{'s' unless result.restored.size == 1} " \
                     "from #{result.snapshot}."
    if result.skipped.any?
      flash[:alert] = "Couldn't restore #{result.skipped.size}: they're missing from that " \
                      "restore point or not Site Sync's to write."
    end

    redirect_to admin_site_sync_history_path
  rescue SiteSync::HistoryRestore::Error => e
    flash[:alert] = e.message
    redirect_to admin_site_sync_history_path
  end

  def sync
    if transfer_in_progress?
      flash[:alert] = "A sync is already running. Wait for it to finish."
      redirect_to admin_site_sync_path
      return
    end

    unless SiteSync::Exchange.can_call_peer?
      flash[:alert] = "Sync requires a peer URL set on this side (dev only)."
      redirect_to admin_site_sync_path
      return
    end

    seed_running_status(:sync)
    SiteSyncTransferJob.perform_later(:sync)
    flash[:notice] = "Syncing with live in the background. Refresh the page to check progress."
    redirect_to admin_site_sync_path
  end

  # First-sync clone: mirror this side onto the peer, wholesale. There's no
  # shared ancestor on a first sync, so instead of a per-file conflict flood we
  # make the peer an exact copy of local — pushing everything and deleting the
  # peer's starter/seed content. Destructive on the peer, so it takes the same
  # typed "LIVE" confirmation as a push; the peer is snapshotted first.
  def clone_to_live
    if transfer_in_progress?
      flash[:alert] = "Another sync is already running. Wait for it to finish."
      redirect_to admin_site_sync_path
      return
    end

    unless SiteSync::Exchange.can_call_peer?
      flash[:alert] = "Clone requires a peer URL set on this side (dev only)."
      redirect_to admin_site_sync_path
      return
    end

    unless params[:confirm].to_s.strip == "LIVE"
      flash[:alert] = "Clone aborted — the confirmation didn't match \"LIVE\"."
      redirect_to admin_site_sync_path
      return
    end

    seed_running_status(:clone)
    SiteSyncTransferJob.perform_later(:clone)
    flash[:notice] = "Cloning local to live in the background — live will become an exact copy of local. Refresh the page to check progress."
    redirect_to admin_site_sync_path
  end

  # Apply the admin's choices for a sync that was blocked by conflicts.
  # Each conflict resolves to "local" (keep mine), "live" (keep theirs),
  # or — the default for a blank/`recent` choice — most-recent by mtime.
  # A top-level `resolve_all` overrides every conflict at once.
  def resolve_conflicts
    if transfer_in_progress?
      flash[:alert] = "Another sync is already running. Wait for it to finish."
      redirect_to admin_site_sync_path
      return
    end

    status = Rails.cache.read(SiteSyncTransferJob::STATUS_CACHE_KEY)
    conflicts = status && status[:state] == :conflicts ? Array(status[:conflicts]) : []
    if conflicts.empty?
      flash[:alert] = "No conflicts to resolve."
      redirect_to admin_site_sync_path
      return
    end

    choices     = params[:resolutions] || {}
    resolve_all = params[:resolve_all].to_s
    resolutions = conflicts.each_with_object({}) do |c, acc|
      path   = c["path"]
      choice = resolve_all.presence || choices[path].to_s
      acc[path] = case choice
      when "local" then "local"
      when "live"  then "live"
      else # "recent" or blank → most-recent by the newer hint (ties → local)
                        c["newer"] == "live" ? "live" : "local"
      end
    end

    seed_running_status(:resolve)
    SiteSyncConflictResolutionJob.perform_later(resolutions, conflicts, then_sync: true)
    flash[:notice] = "Applying #{resolutions.size} resolution(s), then syncing everything else."
    redirect_to admin_site_sync_path
  end

  # Clear a completed/failed status notice from the UI without
  # waiting for the cache TTL.
  def dismiss_transfer_status
    Rails.cache.delete(SiteSyncTransferJob::STATUS_CACHE_KEY)
    redirect_to admin_site_sync_path
  end

  # JSON status poll for the Stimulus controller on the Site Sync page.
  # Mirrors Admin::UpdatesController#deploy_status — the controller
  # polls every 2 s and updates the live "Currently…" line in place,
  # then reloads when the state leaves :running so the server-rendered
  # completed/failed/reassessment card takes over.
  #
  # `progress` is populated by SiteSyncTransferJob during rsync steps:
  # { completed: 5, total: 12 }. Absent for non-rsync steps, in which
  # case the UI just hides the progress line.
  # When live last answered, for a page waiting on a background exchange.
  def peer_status
    render json: { received_at: SiteSync::Exchange.last_contact_at&.to_i }
  end

  def transfer_status
    status = Rails.cache.read(SiteSyncTransferJob::STATUS_CACHE_KEY)
    if status.nil?
      render json: { state: nil }
      return
    end

    step_key   = status[:step]
    step_label = step_key.present? ? (SiteSyncTransferJob::STEPS[step_key.to_sym] || step_key.to_s) : nil
    render json: status.merge(step_label: step_label)
  end

  # Re-run a previously-failed transfer. Uses the kind from the
  # last status payload (push or pull). The new job will compute
  # a fresh diff — if some files made it through last time, that
  # diff will be smaller and the retry only does the remaining
  # work. If the previous failure was actually bookkeeping-only
  # (content matches), the new diff is empty and the job no-ops.
  def retry_transfer
    last = Rails.cache.read(SiteSyncTransferJob::STATUS_CACHE_KEY)
    kind = last && last[:kind]

    unless [ :push, :pull, :sync, :clone ].include?(kind)
      flash[:alert] = "Can't retry — no recent transfer status to retry from."
      redirect_to admin_site_sync_path
      return
    end

    if transfer_in_progress?
      flash[:alert] = "Another sync is already running. Wait for it to finish."
      redirect_to admin_site_sync_path
      return
    end

    seed_running_status(kind)
    SiteSyncTransferJob.perform_later(kind)
    flash[:notice] = "Retrying #{kind} in the background. The job will only re-do what's still pending."
    redirect_to admin_site_sync_path
  end

  # Force a synchronous exchange call. Useful for testing — without
  # this you'd have to wait for the hourly job (or 60s on-render
  # debounce) to see fresh peer state. Synchronous so the user gets
  # an immediate result, with a brief HTTP timeout to keep the
  # request from hanging if the peer is unreachable.
  def toggle_live_sync
    return redirect_to admin_site_sync_path if Rails.env.production?

    enabled = ActiveModel::Type::Boolean.new.cast(params[:enabled]) == true
    site_file = SiteConfig::SITE_FILE
    data = File.exist?(site_file) ? (SiteFile.read_yaml(site_file) || {}) : {}
    data["live_sync_enabled"] = enabled
    File.write(site_file, data.to_yaml.sub(/\A---\n/, ""))
    ContentSync.sync_file(site_file)

    msg = enabled ? "Live Site Sync enabled." : "Live Site Sync disabled — Roe will no longer check for a live server."
    redirect_to admin_site_sync_path, notice: msg
  end

  def refresh_exchange
    if !SiteSync::Exchange.can_call_peer?
      flash[:alert] = "This side doesn't initiate exchanges (no peer URL configured)."
    else
      result = SiteSync::Exchange.call_peer
      if result
        flash[:notice] = "Exchange complete — peer state refreshed."
      else
        flash[:alert] = "Exchange failed. Check Rails logs for details (likely token mismatch, wrong peer URL, or peer unreachable)."
      end
    end
  rescue => e
    flash[:alert] = "Exchange error: #{e.message}"
  ensure
    redirect_to admin_site_sync_path
  end

  def restore_backup
    result = SiteSync::BackupManager.restore(params[:name])
    SiteSync::Checker.clear_cache
    # Bust the fingerprint cache so the just-restored backup shows
    # as "currently active" immediately on the next render.
    Rails.cache.delete("site_sync:current_fingerprint")

    Rails.cache.write(
      LAST_RESTORE_CACHE_KEY,
      {
        name:        params[:name],
        file_count:  result[:file_count],
        restored_at: result[:restored_at]
      },
      expires_in: LAST_RESTORE_TTL
    )

    flash[:notice] = "Restored from #{params[:name]} (#{result[:file_count]} files)."
  rescue SiteSync::BackupManager::BackupError => e
    flash[:alert] = e.message
  ensure
    redirect_to admin_site_sync_path
  end

  private

  # The one answer to "is there anything to sync with live?" for this page.
  # The overview line at the top and the "Changes to sync" panel both read
  # it. They used to work it out separately: the top line looked only at
  # this side's record, so it said "in sync" while the panel listed files
  # that differed from live.
  #
  #   state:   :error | :pending | :checking | :in_sync
  #   local:   this side's changes since the last sync, or nil
  #   live:    live's changes since the last sync, or nil
  #   differs: files that differ although neither record shows a change
  #            (nil unless that's the case; [] when they couldn't be listed)
  #   count:   files to sync, as the panel lists them
  def live_sync_overview
    return { state: :disabled, count: 0 } unless @live_sync_enabled
    return { state: :not_deployed, count: 0 } unless @peer_call_configured
    return { state: :error, count: 0 } if @status[:state] == :error

    local = @status[:state] == :local_drift ? @status[:local] : nil
    live  = @peer_drift ? (@peer_state&.dig(:drift) || {}) : nil
    differs = nil
    if local.nil? && live.nil? && @sync_conclusion.out_of_sync?
      # Neither side's own record shows a change, yet the files differ. This
      # computer's record (the one a sync goes by) can usually say which side
      # changed — after a rewind, live's own record still matches live.
      agreement = @sync_conclusion.agreement
      live  = agreement&.on_live&.merge(truncated: false)
      local = agreement&.on_local
      differs = Array(agreement&.differing)
      differs = nil if differs.empty? && (live || local)
    end

    paths = [ local, live ].compact.flat_map { |c| Array(c[:modified]) + Array(c[:added]) + Array(c[:deleted]) }
    paths += Array(differs)
    count = helpers.collapsed_sync_count(paths.uniq)

    state =
      if local || live || differs then :pending
      elsif @sync_conclusion.undecided? then :checking
      else :in_sync
      end

    { state: state, local: local, live: live, differs: differs, count: count }
  end

  def transfer_in_progress?
    Rails.cache.read(SiteSyncTransferJob::STATUS_CACHE_KEY)&.dig(:state) == :running
  end

  def pending_path!
    path = params[:path].to_s
    raise ActiveRecord::RecordNotFound unless SiteSync::PendingPreview.trackable?(path)

    path
  end

  def current_sha(path)
    abs = File.join(RoeSitePaths::SITE_PATH, path)
    File.file?(abs) ? Digest::SHA256.file(abs).hexdigest : nil
  end

  # Write the running status synchronously before enqueueing so
  # the UI shows "running" on the immediate redirect, even if the
  # Solid Queue worker hasn't picked the job up yet.
  def seed_running_status(kind)
    Rails.cache.write(
      SiteSyncTransferJob::STATUS_CACHE_KEY,
      { state: :running, kind: kind, started_at: Time.current },
      expires_in: SiteSyncTransferJob::STATUS_TTL
    )
  end

  # Quick-action pill for the local admin nav bar. Prefers whichever sync flow
  # has pending changes; falls back to Live Sync when both are configured and
  # clean, or Static Push when only static hosting is configured.
  def build_nav_sync_action
    live_configured = SiteSync::Exchange.can_call_peer?
    static_config   = SiteConfig.current("site")&.static_generation_enabled ? StaticSiteSyncConfig.current : nil
    static_pushable = static_config&.configured? && !static_config.protocol_zip?

    return nil unless live_configured || static_pushable

    live_pending = false
    if live_configured
      conclusion = SiteSync::Conclusion.current
      live_pending = conclusion.configured && !conclusion.in_sync? && !conclusion.undecided?
    end

    static_count = 0
    static_pending = false
    if static_pushable
      manifest = StaticSiteSync::PushManifest.new
      diff = manifest.diff
      static_count = diff.count
      static_pending = manifest.empty? || static_count.positive?
    end

    if live_configured && (live_pending || !static_pending)
      {
        label: "Sync Live",
        path: admin_sync_site_path,
        pending: live_pending,
        title: live_pending ? "Sync local changes with your live site" : "Already in sync with live"
      }
    else
      label = static_count.positive? ? "Push Site (#{static_count})" : "Push Site"
      {
        label: label,
        path: admin_push_static_site_path,
        pending: static_pending,
        title: static_pending ? "Push changed static files to your host" : "Static site is up to date"
      }
    end
  end

  def compute_static_site_size_check
    root = Pathname.new(RoeSitePaths::STATIC_SITE_PATH)
    return nil unless root.exist?

    max_file_bytes = 100 * 1024 * 1024
    default_quota  = 5 * 1024 * 1024 * 1024
    total_bytes    = 0
    oversized      = []

    Dir.glob(root.join("**", "*")).each do |f|
      next unless File.file?(f)
      size = File.size(f)
      total_bytes += size
      oversized << { path: Pathname.new(f).relative_path_from(root).to_s, size: size } if size > max_file_bytes
    end

    {
      total_bytes: total_bytes,
      quota_bytes: default_quota,
      max_file_bytes: max_file_bytes,
      oversized: oversized,
      over_quota: total_bytes > default_quota,
      near_quota: total_bytes >= (default_quota * 0.85)
    }
  end
end
