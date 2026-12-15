module Api
  module SiteSync
    # Inbound endpoint for cross-environment state exchange. Auth
    # (bearer token via Authorization header) is handled by
    # Api::SiteSync::BaseController.
    class ExchangeController < BaseController
      # Upper bound on the number of paths a single download request may
      # name — a sanity cap so a malformed/hostile body can't ask us to
      # stat+pack an unbounded list.
      MAX_DOWNLOAD_PATHS = 50_000

      # POST /api/site_sync/exchange
      # Body:    { fingerprint, recorded_fingerprint, env, version }
      # Returns: { fingerprint, recorded_fingerprint, env, version }
      def create
        payload = JSON.parse(request.body.read)
        render json: ::SiteSync::Exchange.handle_inbound(payload)
      rescue JSON::ParserError => e
        render json: { error: "invalid json: #{e.message}" }, status: :bad_request
      rescue => e
        # Mirrors the rescue pattern in refresh_ledger / file_states /
        # manifest below. Without this, any failure in handle_inbound
        # (Ledger walk error, cache write blip, etc.) returns Rails'
        # default opaque 500 — the dev-side caller sees `HTTP 500` with
        # no message and no way to debug short of `fly ssh` into logs.
        Rails.logger.error "[Api::SiteSync::ExchangeController] exchange FAILED: #{e.class} #{e.message}\n#{e.backtrace.first(10).join("\n")}"
        render json: { error: "#{e.class}: #{e.message}" }, status: :internal_server_error
      end

      # Permitted loosely on purpose: a manifest is an arbitrary map of relative
      # path => {size, mtime}, so there are no field names to whitelist. Only
      # the keys are used, and only to intersect with our own paths.
      def peer_manifest_param
        raw = params[:manifest]
        return nil unless raw.respond_to?(:to_unsafe_h) || raw.is_a?(Hash)

        (raw.respond_to?(:to_unsafe_h) ? raw.to_unsafe_h : raw).to_h
      end

      # POST /api/site_sync/refresh_ledger
      #
      # Called by the peer right after it pushes content to us, so
      # our ledger reflects the new /site state instead of the pre-
      # push one. Without this, our drift detection would scream
      # "everything changed!" right after a successful push (because
      # rsync updated mtimes on every transferred file but our
      # ledger still has the old mtimes).
      #
      # The caller sends its own manifest, which is what makes the write safe:
      # recording our full local state would put every file the caller doesn't
      # have into our baseline, and next sync their absence over there reads as
      # a deletion over here. A caller too old to send one gets no baseline
      # write — stale drift is visible and recoverable, a wrong baseline isn't.
      #
      # Returns the resulting fingerprint so the caller can sanity-check.
      def refresh_ledger
        Rails.logger.info "[Api::SiteSync::ExchangeController] refresh_ledger called from peer"
        ::SiteSync::Ledger.write_confirmed!(peer_manifest_param, context: "refresh_ledger")
        ::SiteSync::Checker.clear_cache
        Rails.cache.delete("site_sync:current_fingerprint")
        fp = ::SiteSync::Ledger.fingerprint_for(::RoeSitePaths::SITE_PATH)
        Rails.logger.info "[Api::SiteSync::ExchangeController] refresh_ledger wrote ledger; current fingerprint=#{fp}"
        render json: { ok: true, fingerprint: fp }
      rescue => e
        Rails.logger.error "[Api::SiteSync::ExchangeController] refresh_ledger FAILED: #{e.class} #{e.message}\n#{e.backtrace.first(5).join("\n")}"
        render json: { ok: false, error: "#{e.class}: #{e.message}" }, status: :internal_server_error
      end

      # POST /api/site_sync/rewind_ledger
      #
      # Body:    { files: { "posts/foo.md": {size, mtime}, "media/gone.jpg": null } }
      #
      # Called by the peer after a REWIND. The peer put its own record of
      # these paths back to the version the rewound side now holds
      # (SiteSync::Rewind#rewind_baseline!); this records the same here, so
      # this side's own report agrees with the peer's about which side has
      # the change. null removes the path. Only the paths given change.
      def rewind_ledger
        payload = JSON.parse(request.body.read)
        entries = payload["files"]
        return render(json: { ok: false, error: "files must be an object" }, status: :bad_request) unless entries.is_a?(Hash)

        ::SiteSync::Ledger.rewind_entries!(entries)
        ::SiteSync::Checker.clear_cache
        Rails.cache.delete("site_sync:current_fingerprint")
        render json: { ok: true, count: entries.size }
      rescue ArgumentError, JSON::ParserError => e
        render json: { ok: false, error: e.message }, status: :bad_request
      end

      # POST /api/site_sync/file_states
      #
      # Body:    { paths: [ "posts/foo.md", "media/img.jpg", ... ] }
      # Returns: { files: { "posts/foo.md": {size, mtime}, "media/img.jpg": null, ... } }
      #
      # nil for a path means "file doesn't exist on this side." Caller
      # uses this to compare per-file state across sides — typically
      # for post-failure reassessment to figure out which specific
      # files made it through and which didn't.
      def file_states
        payload = JSON.parse(request.body.read)
        paths = Array(payload["paths"]).first(2000) # cap to keep payload sane

        result = paths.each_with_object({}) do |path, h|
          # Defensive: refuse paths that try to escape /site
          if path.to_s.include?("..") || path.to_s.start_with?("/")
            h[path] = nil
            next
          end

          full = File.join(::RoeSitePaths::SITE_PATH, path)
          h[path] = if File.exist?(full)
            stat = File.stat(full)
            { "size" => stat.size, "mtime" => stat.mtime.to_i }
          end
        end

        render json: { files: result }
      rescue JSON::ParserError => e
        render json: { error: "invalid json: #{e.message}" }, status: :bad_request
      rescue => e
        Rails.logger.error "[Api::SiteSync::ExchangeController] file_states FAILED: #{e.class} #{e.message}"
        render json: { error: "#{e.class}: #{e.message}" }, status: :internal_server_error
      end

      # POST /api/site_sync/file_hashes
      #
      # Body:    { paths: [ "posts/foo.md", ... ] }
      # Returns: { hashes: { "posts/foo.md": "<sha256>", ... } }
      #
      # Content hashes for the reconciler to confirm real conflicts — an
      # edit/edit pair whose bytes actually match (mtime skew) isn't a
      # conflict. Excluded/traversal paths are filtered, same as download.
      def file_hashes
        payload = JSON.parse(request.body.read)
        paths = Array(payload["paths"]).first(MAX_DOWNLOAD_PATHS).select do |p|
          p.is_a?(String) && !p.include?("..") && !p.start_with?("/") &&
            !::SiteSync::Ledger.excluded?(p)
        end

        render json: { hashes: ::SiteSync::Reconciler.hashes_for(paths) }
      rescue JSON::ParserError => e
        render json: { error: "invalid json: #{e.message}" }, status: :bad_request
      rescue => e
        Rails.logger.error "[Api::SiteSync::ExchangeController] file_hashes FAILED: #{e.class} #{e.message}"
        render json: { error: "#{e.class}: #{e.message}" }, status: :internal_server_error
      end

      # POST /api/site_sync/reconcile_content
      #
      # Called by the peer right after it pushes content to us, so our
      # Post/Page/Product/Medium tables reconcile against the new on-
      # disk state. Without this, the FS gets the new files but rows
      # for now-gone files linger (orphan records) and rows for new
      # files don't exist (admin doesn't see them) until the next app
      # restart kicks ContentSync.sync_all via the boot initializer.
      #
      # ContentSync handles both directions — orphan removal via
      # handle_orphaned_* and new-record creation via the per-type
      # sync_* loops. Safe to call repeatedly.
      def reconcile_content
        Rails.logger.info "[Api::SiteSync::ExchangeController] reconcile_content called from peer"
        payments_before = current_payments_snapshot
        ContentSync.sync_all
        sync_stripe_prices_after_reconcile(payments_before)
        render json: { ok: true }
      rescue => e
        Rails.logger.error "[Api::SiteSync::ExchangeController] reconcile_content FAILED: #{e.class} #{e.message}\n#{e.backtrace.first(5).join("\n")}"
        render json: { ok: false, error: "#{e.class}: #{e.message}" }, status: :internal_server_error
      end

      # POST /api/site_sync/tags
      #
      # This side's tag list (tags.yml), for SiteSync::TagMerge on the writing
      # computer. With `set`, replaces the list first — the combined list the
      # writing computer worked out. Returns: { tags: [...] }
      def tags
        ::TagList.replace!(::TagList.clean(params[:set])) if params.key?(:set)
        render json: { tags: ::TagList.names }
      rescue => e
        Rails.logger.error "[Api::SiteSync::ExchangeController] tags FAILED: #{e.class} #{e.message}"
        render json: { ok: false, error: "#{e.class}: #{e.message}" }, status: :internal_server_error
      end

      # POST /api/site_sync/redirects
      #
      # This side's redirect rules (redirects.yml), for SiteSync::RedirectMerge
      # on the writing computer. With `set`, replaces them first — the merged
      # rules the writing computer worked out. Returns: { redirects: {...} }
      def redirects
        if params.key?(:set)
          rules = params[:set].respond_to?(:to_unsafe_h) ? params[:set].to_unsafe_h : {}
          ::RedirectManager.replace!(::SiteSync::RedirectMerge.clean(rules))
        end
        render json: { redirects: ::SiteSync::RedirectMerge.clean(::RedirectManager.rules) }
      rescue => e
        Rails.logger.error "[Api::SiteSync::ExchangeController] redirects FAILED: #{e.class} #{e.message}"
        render json: { ok: false, error: "#{e.class}: #{e.message}" }, status: :internal_server_error
      end

      # GET /api/site_sync/manifest
      #
      # Returns the full file manifest for the site directory.
      # Used for accurate cross-site comparison during sync operations.
      # Returns: { files: { "path/to/file": {size, mtime}, ... }, fingerprint: "..." }
      def manifest
        current = ::SiteSync::Ledger.current
        fingerprint = ::SiteSync::Ledger.fingerprint_of(current)

        render json: {
          files: current,
          fingerprint: fingerprint,
          file_count: current.count,
          # This Roe keeps a video alive from its web versions when the
          # original is kept on the writing computer (SiteSync::LiveVideo).
          # Until the writing computer hears this, it sends every original.
          keeps_videos_without_originals: true
        }
      rescue => e
        Rails.logger.error "[Api::SiteSync::ExchangeController] manifest FAILED: #{e.class} #{e.message}"
        render json: { error: "#{e.class}: #{e.message}" }, status: :internal_server_error
      end

      # POST /api/site_sync/download
      #
      # Body:    { paths: [ "posts/foo.md", "media/img.jpg", ... ] }
      # Returns: application/gzip — a tar of the requested files.
      #
      # Requested paths are filtered before packing: anything with `..`,
      # an absolute path, or a Ledger-excluded prefix (system/secrets/,
      # db/, …) is dropped. So this endpoint can never be used to
      # exfiltrate a production key or read outside /site — it only ever
      # serves syncable content. Used by the peer's HttpTransport pull
      # and hardlink backup.
      def download
        payload = JSON.parse(request.body.read)
        paths = Array(payload["paths"]).first(MAX_DOWNLOAD_PATHS).select do |p|
          p.is_a?(String) && !p.include?("..") && !p.start_with?("/") &&
            !::SiteSync::Ledger.excluded?(p)
        end

        tar = ::SiteSync::TarArchive.pack(root: ::RoeSitePaths::SITE_PATH, paths: paths)
        send_data tar, type: "application/gzip", disposition: "attachment",
                       filename: "site-sync.tar.gz"
      rescue JSON::ParserError => e
        render json: { error: "invalid json: #{e.message}" }, status: :bad_request
      rescue => e
        Rails.logger.error "[Api::SiteSync::ExchangeController] download FAILED: #{e.class} #{e.message}"
        render json: { error: "#{e.class}: #{e.message}" }, status: :internal_server_error
      end

      # POST /api/site_sync/upload   (multipart/form-data)
      #
      # Parts:
      #   archive  — gzip'd tar of changed files (SiteSync::TarArchive)
      #   manifest — JSON { "path" => {size, mtime} } for mtime restore
      #   deleted  — JSON [ "path", ... ] to remove from /site
      #
      # Unpacks the archive into /site (TarArchive refuses excluded or
      # traversal entries — a hostile archive can't write system/secrets/
      # or escape the root), restores each file's mtime from the manifest,
      # then applies the deletions (SiteWriter, equally guarded). The
      # peer's HttpTransport push calls refresh_ledger + reconcile_content
      # afterwards, so we don't do that bookkeeping here.
      # POST /api/site_sync/database
      #
      # Build a fresh encrypted DR bundle of THIS host's primary DB (database
      # + master.key + credentials) and stream the ciphertext. This is the ONE
      # endpoint that emits database bytes, and it can only ever emit
      # ciphertext — the plaintext DB never crosses this channel. 200 + blob
      # when a backup passphrase is set; 204 (no body) when none is, so the
      # caller skips cleanly. Built in a tempdir and returned as bytes, so it
      # never depends on a writable path outside /site on the container.
      def database
        blob = ::SiteSync::BackupManager.build_encrypted_db_bundle
        return head(:no_content) if blob.nil?

        send_data blob,
                  type:        "application/octet-stream",
                  disposition: "attachment",
                  filename:    "database.enc"
      rescue => e
        Rails.logger.error "[Api::SiteSync::ExchangeController] database FAILED: #{e.class} #{e.message}"
        render json: { error: "#{e.class}: #{e.message}" }, status: :internal_server_error
      end

      def upload
        archive = params[:archive]
        unless archive.respond_to?(:read)
          return render json: { error: "missing archive part" }, status: :bad_request
        end

        manifest = parse_json_param(params[:manifest], default: {})
        deleted  = parse_json_param(params[:deleted],  default: [])

        written = ::SiteSync::TarArchive.unpack(archive.read, dest: ::RoeSitePaths::SITE_PATH)
        ::SiteSync::SiteWriter.restore_mtimes(root: ::RoeSitePaths::SITE_PATH, manifest: manifest)
        removed = ::SiteSync::SiteWriter.delete_paths(root: ::RoeSitePaths::SITE_PATH, paths: deleted)

        render json: { ok: true, written: written.size, deleted: removed.size }
      rescue ::SiteSync::TarArchive::UnsafeEntry => e
        Rails.logger.warn "[Api::SiteSync::ExchangeController] upload rejected unsafe archive: #{e.message}"
        render json: { ok: false, error: "unsafe archive: #{e.message}" }, status: :unprocessable_entity
      rescue => e
        Rails.logger.error "[Api::SiteSync::ExchangeController] upload FAILED: #{e.class} #{e.message}\n#{e.backtrace.first(5).join("\n")}"
        render json: { ok: false, error: "#{e.class}: #{e.message}" }, status: :internal_server_error
      end

      private

      # Multipart non-file parts arrive as strings. Parse leniently:
      # blank → default, malformed → default (never 500 the whole upload
      # over a bad metadata blob; the archive itself is the source of
      # truth for what to write).
      def parse_json_param(value, default:)
        return default if value.blank?
        JSON.parse(value)
      rescue JSON::ParserError
        default
      end

      def current_payments_snapshot
        payments = ::SiteConfig.feature("members", "payments")
        return {} unless payments.is_a?(Hash)

        payments.slice("enabled", "price", "monthly_price", "annual_price")
      rescue StandardError
        {}
      end

      # When members.yml changes on local and arrives via Site Sync, keep the
      # live server's Stripe Prices & Customer Portal in sync automatically so
      # the site owner never has to click Save on live Settings → Members.
      def sync_stripe_prices_after_reconcile(payments_before)
        stripe = ::StripeConfig.current
        return unless stripe.connected?

        payments_after = current_payments_snapshot
        enabled = ActiveModel::Type::Boolean.new.cast(payments_after["enabled"])
        return unless enabled

        missing_price =
          (payments_after["price"].present? && stripe.current_lifetime_price_id.blank?) ||
          (payments_after["monthly_price"].present? && stripe.current_monthly_price_id.blank?) ||
          (payments_after["annual_price"].present? && stripe.current_annual_price_id.blank?)

        return unless payments_after != payments_before || missing_price

        full_payments = ::SiteConfig.feature("members", "payments")
        ::StripeProductManager.new.sync_from_config(full_payments)
      rescue StandardError => e
        Rails.logger.warn "[Api::SiteSync::ExchangeController] Stripe price sync after reconcile failed: #{e.class} #{e.message}"
      end
    end
  end
end
