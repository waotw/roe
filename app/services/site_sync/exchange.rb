require "net/http"
require "json"
require "stringio"

module SiteSync
  # Cross-environment state exchange. The communication is
  # asymmetric because dev (laptop, NAT, intermittent) can't host
  # an endpoint prod can call. So:
  #
  #   - Dev INITIATES the exchange. It POSTs its local state to
  #     prod and reads prod's state from the response.
  #   - Prod RECEIVES exchanges. Whenever dev calls in, prod stores
  #     dev's state in its cache, returns its own.
  #
  # Both sides cache the peer's last-known state under the same
  # cache key (`site_sync:peer_state`). Each side only ever has
  # one peer (the other env), so a single key suffices.
  #
  # Configuration lives in the singleton `SyncConfig` model (one row
  # in the primary DB). Editable via the admin Site Sync page:
  #
  #   token     — random shared secret, must match both sides
  #   peer_url  — only used on dev (prod doesn't initiate)
  #
  # On prod the peer_url is unused; we gate outbound calls by
  # Rails.env so an accidentally-set value doesn't make prod try to
  # phone home to itself.
  class Exchange
    PEER_STATE_CACHE_KEY     = "site_sync:peer_state".freeze
    PEER_STATE_TTL           = 1.day            # stop trusting peer state after this
    LAST_EXCHANGE_CACHE_KEY  = "site_sync:last_exchange".freeze
    LAST_EXCHANGE_TTL        = 1.day
    REFRESH_STALE_AFTER      = 60.seconds       # threshold for opportunistic refresh
    PEER_REACHABLE_WINDOW    = 2.hours          # peer counts as "reachable" if we
    # heard from them within this window
    HTTP_TIMEOUT_SECONDS     = 5

    # Read timeout for bulk file transfers (download/upload of a gzip'd
    # tar). Much larger than the 5s/30s used for state pings — a batch
    # transfer of changed media can take a while, and we'd rather wait
    # than fail a legitimate sync.
    TRANSFER_TIMEOUT_SECONDS = 300

    # Large files go up in pieces this size (upload_large_file).
    CHUNK_BYTES = 8 * 1024 * 1024

    class ChunkedUploadError < StandardError; end

    # Cap for the per-category drift file list we ship in the
    # exchange payload. A pathological case (e.g. a fresh push that
    # touched every file) could otherwise produce a multi-MB JSON
    # body. The full counts are still sent; only the path arrays
    # get truncated.
    DRIFT_LIST_CAP        = 500

    class << self
      # State payload describing THIS environment, used both as the
      # body of outbound exchange calls and as the response to
      # inbound ones. `version` is just a timestamp, included so the
      # peer can tell when this snapshot was taken. `drift` is the
      # file-level diff against this side's last-recorded baseline,
      # so the peer's UI can show which files changed instead of
      # just a count.
      def local_state
        current_files = SiteSync::Ledger.current
        recorded      = SiteSync::Ledger.recorded
        recorded_files = recorded&.dig("files") || {}

        state = {
          fingerprint:          SiteSync::Ledger.fingerprint_of(current_files),
          # Recompute recorded_fingerprint from the recorded manifest
          # rather than reading the stored value. Ledgers written
          # before fingerprint_of was made canonical (sorted) have
          # stale fingerprints baked in; recomputing here means old
          # ledgers self-heal on first exchange without anyone needing
          # to click "Mark Synced." Always-fresh, always-canonical.
          recorded_fingerprint: recorded ? SiteSync::Ledger.fingerprint_of(recorded_files) : nil,
          env:                  Rails.env.to_s,
          version:              Time.now.utc.iso8601,
          # Non-secret hints about this side so the peer can render accurate
          # restart/recovery instructions (navigate to <folder>, then
          # "cd <rails_subdir> && kamal app boot" / "… && fly deploy" from where
          # the deploy config lives). Stored plaintext on the peer.
          env_info: {
            folder_name:   File.basename(RoeSitePaths::ROE_ROOT),
            deploy_target: SiteSync.deploy_target&.to_s,
            # Rails-app dir relative to the Roe folder ("current" for the
            # versioned layout; nil when the app IS the Roe folder).
            rails_subdir:  (RoeSitePaths::RAILS_APP_ROOT == RoeSitePaths::ROE_ROOT ? nil : File.basename(RoeSitePaths::RAILS_APP_ROOT)),
            # Whether this side encrypts and ships its database each sync.
            # The fact only, so the other side's Site Backups page can show
            # the real state of the live site instead of its own (empty)
            # passphrase. See SyncConfig#peer_backup_encryption for why
            # this is a string.
            backup_encryption: (SyncConfig.current.backup_passphrase_set? ? "on" : "off")
          }
        }

        if recorded
          diff = SiteSync::Ledger.diff(current_files, recorded_files, report: true)
          state[:drift] = build_drift_payload(diff)
        end

        state
      end

      # Inbound: peer just sent us their state. Cache it and return
      # ours so they can update their own peer cache from the
      # response. Single round trip carries info both ways.
      def handle_inbound(payload)
        save_peer_state(payload)
        # If their fingerprint matches ours, both sides actually
        # have the same content — even if our ledger says otherwise.
        # Refresh our ledger to reflect reality. This is what makes
        # the system self-correct after a `notifying_peer` failure
        # or any other case where bookkeeping drifted from truth.
        self_heal_ledger_if_in_sync_with(payload)
        local_state
      end

      # Outbound: send our state to the peer, store theirs. Returns
      # the peer's state on success, nil on failure (network error,
      # auth failure, malformed response, etc.). Failures are logged
      # but never raised — exchange is best-effort.
      def call_peer
        return nil unless can_call_peer?

        uri = URI.parse(File.join(peer_url, "/api/site_sync/exchange"))

        http = Net::HTTP.new(uri.host, uri.port)
        http.use_ssl      = (uri.scheme == "https")
        http.read_timeout = HTTP_TIMEOUT_SECONDS
        http.open_timeout = HTTP_TIMEOUT_SECONDS

        request = Net::HTTP::Post.new(uri.request_uri)
        request["Content-Type"]  = "application/json"
        request["Authorization"] = "Bearer #{token}"
        request.body             = local_state.to_json

        response = http.request(request)

        unless response.is_a?(Net::HTTPSuccess)
          Rails.logger.warn "[SiteSync::Exchange] peer responded #{response.code}: #{response.body}"
          # Track the specific error type
          error_type = case response.code.to_i
          when 401 then :auth_error
          when 404 then :not_found
          when 500..599 then :server_error
          else :request_error
          end
          # Pull the peer's error message out of the JSON body when one
          # was sent (controllers in this app render
          # { "error": "ClassName: message" } on rescue). Trim because
          # raw bodies can be HTML pages from Rails' default error
          # handler — first line is enough for the UI hint.
          error_message = begin
            JSON.parse(response.body).then { |h| h["error"] || h["message"] }
          rescue
            response.body.to_s.lines.first&.strip&.first(500)
          end
          save_exchange_result(
            success:       false,
            error_type:    error_type,
            http_code:     response.code,
            error_message: error_message
          )
          return nil
        end

        parsed = JSON.parse(response.body)
        save_peer_state(parsed)
        save_exchange_result(success: true)
        # Symmetric self-heal on dev's side: if peer's fingerprint
        # matches ours, our ledger should reflect that we're in
        # sync (in case our local ledger update failed earlier).
        self_heal_ledger_if_in_sync_with(parsed)
        parsed
      rescue => e
        Rails.logger.warn "[SiteSync::Exchange] peer call failed: #{e.class} #{e.message}"
        save_exchange_result(success: false, error_type: :network_error, error_message: e.message)
        nil
      end

      # Track the result of the last exchange attempt for UI feedback
      def save_exchange_result(success:, error_type: nil, http_code: nil, error_message: nil)
        Rails.cache.write(
          LAST_EXCHANGE_CACHE_KEY,
          {
            success: success,
            error_type: error_type,
            http_code: http_code,
            error_message: error_message,
            attempted_at: Time.current
          },
          expires_in: LAST_EXCHANGE_TTL
        )
      end

      # Get the last exchange attempt result
      def last_exchange_result
        Rails.cache.read(LAST_EXCHANGE_CACHE_KEY)
      end

      # Clear the last exchange result (e.g., after config changes)
      def clear_exchange_result
        Rails.cache.delete(LAST_EXCHANGE_CACHE_KEY)
      end

      # Tell the peer to run ContentSync.sync_all so its Post/Page/
      # Product/Medium tables reconcile against the new on-disk state
      # after a push. Without this, the peer's admin keeps showing rows
      # for files that just got deleted on disk (orphans) and doesn't
      # show rows for files that just landed — ContentSync only runs
      # at boot via config/initializers/content_management.rb.
      #
      # Push-only. Pull side calls ContentSync.sync_all locally and
      # in-process (no API hop needed for our own DB).
      #
      # Best-effort: returns true on success, false on any failure.
      # Failures are logged but don't bubble out so a partial-success
      # sync still completes cleanly from the user's perspective.
      def reconcile_peer_content!
        unless can_call_peer?
          Rails.logger.warn "[SiteSync::Exchange] reconcile_peer_content skipped — can_call_peer? is false"
          return false
        end

        uri = URI.parse(File.join(peer_url, "/api/site_sync/reconcile_content"))
        Rails.logger.info "[SiteSync::Exchange] reconcile_peer_content → POST #{uri}"

        # ContentSync.sync_all walks the whole site, so the peer may
        # need a few seconds (especially with many media files). Use
        # a longer read timeout for this specific call than the default
        # 30s in post_to_peer — but cap it so a wedged peer doesn't
        # block the calling job forever.
        with_retries(label: "reconcile_peer_content", max_retries: 2) do
          response = post_to_peer(uri, "{}", read_timeout: 120)
          if response.nil?
            raise "no response (network error)"
          elsif response.is_a?(Net::HTTPSuccess)
            Rails.logger.info "[SiteSync::Exchange] reconcile_peer_content OK"
            return true
          elsif response.code.to_i.between?(500, 599)
            raise "HTTP #{response.code}: #{response.body}"
          else
            Rails.logger.warn "[SiteSync::Exchange] reconcile_peer_content FAILED: HTTP #{response.code} from #{uri} — body: #{response.body}"
            return false
          end
        end
      rescue => e
        Rails.logger.warn "[SiteSync::Exchange] reconcile_peer_content ERROR after retries: #{e.class} #{e.message}"
        false
      end

      # Tell the peer to walk its own /site and rewrite its ledger
      # to match. Called after a push so the peer's drift detection
      # doesn't claim "everything changed" from the rsync touching
      # mtimes on every transferred file. Returns true on success,
      # false on any failure (best-effort — failures are logged but
      # don't fail the calling job).
      #
      # This is push-only — pull doesn't need it because the local
      # job already updates the local ledger, and the peer's /site
      # didn't change.
      def refresh_peer_ledger!
        unless can_call_peer?
          Rails.logger.warn "[SiteSync::Exchange] refresh_peer_ledger skipped — can_call_peer? is false (peer_url present? #{peer_url.present?}, token present? #{token.present?}, env: #{Rails.env})"
          return false
        end

        uri = URI.parse(File.join(peer_url, "/api/site_sync/refresh_ledger"))
        Rails.logger.info "[SiteSync::Exchange] refresh_peer_ledger → POST #{uri}"

        # 1 attempt + 2 retries on transient failures (network blip,
        # 502/503 from the peer, etc.). Auth/4xx failures aren't
        # retried — they won't fix themselves. Retries use brief
        # exponential backoff (1s, then 2s) so we don't compound a
        # struggling peer.
        # Send our manifest with it. The peer is about to rewrite its baseline,
        # and without knowing what we hold it can only record its own full
        # state — which puts every file we don't have into its baseline, to be
        # read as our deletion next sync. Ours is the confirmation it needs.
        body = { manifest: SiteSync::Ledger.new.current_manifest }.to_json

        with_retries(label: "refresh_peer_ledger", max_retries: 2) do
          response = post_to_peer(uri, body)
          if response.nil?
            raise "no response (network error)"
          elsif response.is_a?(Net::HTTPSuccess)
            Rails.logger.info "[SiteSync::Exchange] refresh_peer_ledger OK — peer reports fingerprint #{(JSON.parse(response.body) rescue {})['fingerprint']}"
            return true
          elsif response.code.to_i.between?(500, 599)
            # Server error — transient enough to retry
            raise "HTTP #{response.code}: #{response.body}"
          else
            # 4xx (auth, bad request, etc.) — don't retry, return failure
            Rails.logger.warn "[SiteSync::Exchange] refresh_peer_ledger FAILED: HTTP #{response.code} from #{uri} — body: #{response.body}"
            return false
          end
        end
      rescue => e
        Rails.logger.warn "[SiteSync::Exchange] refresh_peer_ledger ERROR after retries: #{e.class} #{e.message}"
        false
      end

      # After a REWIND: the peer records the same baseline entries this side
      # just did (Ledger.rewind_entries!). A peer on a Roe without the
      # endpoint answers with an HTML 404; then nothing changes there and the
      # Site Sync page still places the files by this side's record
      # (PeerAgreement). Returns true when the peer took the entries.
      def rewind_peer_ledger!(entries)
        return false unless can_call_peer?

        uri = URI.parse(File.join(peer_url, "/api/site_sync/rewind_ledger"))
        with_retries(label: "rewind_peer_ledger", max_retries: 2) do
          response = post_to_peer(uri, { files: entries }.to_json)
          if response.nil?
            raise "no response (network error)"
          elsif response.is_a?(Net::HTTPSuccess)
            return true
          elsif missing_endpoint?(response)
            Rails.logger.info "[SiteSync::Exchange] rewind_peer_ledger: live runs an older Roe without this endpoint — its record wasn't rewound"
            return false
          elsif response.code.to_i.between?(500, 599)
            raise "HTTP #{response.code}: #{response.body}"
          else
            Rails.logger.warn "[SiteSync::Exchange] rewind_peer_ledger FAILED: HTTP #{response.code} — #{response.body}"
            return false
          end
        end
      rescue => e
        Rails.logger.warn "[SiteSync::Exchange] rewind_peer_ledger ERROR after retries: #{e.class} #{e.message}"
        false
      end

      # Ask the peer for per-file state (size + mtime) of a specific
      # set of paths. Returns a hash of `{ "path" => {size, mtime} or nil }`.
      # Used by post-failure reassessment to figure out which specific
      # files made it through a partial sync.
      #
      # Returns {} on any failure (network, auth, etc.) — caller falls
      # back to coarser fingerprint comparison.
      def fetch_peer_file_states(paths)
        return {} unless can_call_peer?
        paths = Array(paths).reject(&:blank?).uniq
        return {} if paths.empty?

        uri = URI.parse(File.join(peer_url, "/api/site_sync/file_states"))
        response = post_to_peer(uri, { paths: paths }.to_json)
        return {} unless response.is_a?(Net::HTTPSuccess)

        JSON.parse(response.body)["files"] || {}
      rescue => e
        Rails.logger.warn "[SiteSync::Exchange] fetch_peer_file_states failed: #{e.class} #{e.message}"
        {}
      end

      # Ask the peer for the SHA256 of a specific set of paths. Returns a
      # hash of `{ "path" => "<sha256>" }` (missing files omitted). Used by
      # the reconciler to confirm real conflicts — an edit/edit pair whose
      # content actually matches (mtime skew) isn't one. Returns {} on any
      # failure, so the caller treats candidates as real conflicts (safe).
      def fetch_peer_file_hashes(paths)
        return {} unless can_call_peer?
        paths = Array(paths).reject(&:blank?).uniq
        return {} if paths.empty?

        uri = URI.parse(File.join(peer_url, "/api/site_sync/file_hashes"))
        response = post_to_peer(uri, { paths: paths }.to_json)
        return {} unless response.is_a?(Net::HTTPSuccess)

        JSON.parse(response.body)["hashes"] || {}
      rescue => e
        Rails.logger.warn "[SiteSync::Exchange] fetch_peer_file_hashes failed: #{e.class} #{e.message}"
        {}
      end

      # Fetch the complete file manifest from the peer. Returns a hash
      # of `{ "path" => {size, mtime}, ... }` suitable for diffing against
      # the local manifest. Used for accurate cross-site comparison.
      #
      # Returns nil on failure (network, auth, etc.) — caller should
      # fall back to recorded ledger comparison.
      def fetch_peer_manifest
        return nil unless can_call_peer?

        uri = URI.parse(File.join(peer_url, "/api/site_sync/manifest"))
        response = get_from_peer(uri)
        return nil unless response.is_a?(Net::HTTPSuccess)

        data = JSON.parse(response.body)
        # First, so the filter below works from live's current answer.
        SiteSync::LiveVideo.record_peer_ready!(data["keeps_videos_without_originals"])
        # Live reports every file it has; a video original this computer
        # keeps (LiveVideo) is dropped here so nothing downstream — the status
        # check, the reconciler, the baseline write — counts it as a
        # difference. The purge on the next push removes live's copy.
        SiteSync::Ledger.comparable_peer_manifest({
          "files" => data["files"] || {},
          "fingerprint" => data["fingerprint"],
          "file_count" => data["file_count"]
        })
      rescue => e
        Rails.logger.warn "[SiteSync::Exchange] fetch_peer_manifest failed: #{e.class} #{e.message}"
        nil
      end

      # Download a set of /site files from the peer as a gzip'd tar.
      # POSTs the requested relative paths; the peer packs them (dropping
      # anything excluded/unsafe) and streams the tar back. Returns the
      # raw tar bytes, or nil on any failure. Used by HttpTransport's pull
      # and hardlink backup. Callers must not pass an empty list — an
      # empty set means "nothing to fetch," which the transport handles
      # before calling here.
      def download_files(paths)
        return nil unless can_call_peer?
        paths = Array(paths).reject(&:blank?).uniq
        return nil if paths.empty?

        uri = URI.parse(File.join(peer_url, "/api/site_sync/download"))
        response = post_to_peer(uri, { paths: paths }.to_json, read_timeout: TRANSFER_TIMEOUT_SECONDS)
        return nil unless response.is_a?(Net::HTTPSuccess)

        response.body
      rescue => e
        Rails.logger.warn "[SiteSync::Exchange] download_files failed: #{e.class} #{e.message}"
        nil
      end

      # Pull a fresh encrypted DB blob from the peer (the live site). The
      # peer stages a current encrypted copy and streams the ciphertext.
      # Returns the blob bytes, or nil when there's nothing to pull — the
      # peer has no backup passphrase set (HTTP 204) or is unreachable.
      # One-directional by design: we only ever pull the DB, never push it.
      def pull_peer_database
        return nil unless can_call_peer?

        uri = URI.parse(File.join(peer_url, "/api/site_sync/database"))
        response = post_to_peer(uri, "{}", read_timeout: TRANSFER_TIMEOUT_SECONDS)
        return nil if response.nil?

        if response.is_a?(Net::HTTPNoContent)
          Rails.logger.info "[SiteSync::Exchange] peer has no backup passphrase set; skipping DB backup"
          return nil
        end
        return nil unless response.is_a?(Net::HTTPSuccess)

        response.body
      rescue => e
        Rails.logger.warn "[SiteSync::Exchange] pull_peer_database failed: #{e.class} #{e.message}"
        nil
      end

      # Send one large file in pieces (Api::SiteSync::ChunkedUploadsController),
      # for files too big to go in a single upload request. Resumes where a
      # previous attempt stopped. on_bytes, when given, is called with the
      # bytes sent so far. Raises ChunkedUploadError with a plain-words
      # message on failure; returns true.
      def upload_large_file(rel, root: RoeSitePaths::SITE_PATH, on_bytes: nil)
        raise ChunkedUploadError, "Site Sync isn't set up to reach the live site." unless can_call_peer?

        full = File.join(root, rel)
        size = File.size(full)
        mtime = File.mtime(full).to_i
        sha = Digest::SHA256.file(full).hexdigest
        id = Digest::SHA256.hexdigest([ rel, size, mtime, sha ].join("\0"))[0, 32]

        base = URI.parse(peer_url)
        http = Net::HTTP.new(base.host, base.port)
        http.use_ssl       = (base.scheme == "https")
        http.open_timeout  = HTTP_TIMEOUT_SECONDS
        http.read_timeout  = 120
        http.write_timeout = 120

        http.start do |conn|
          offset = 0
          File.open(full, "rb") do |file|
            while offset < size
              file.seek(offset)
              piece = file.read(CHUNK_BYTES)
              response = with_chunk_retries(rel) do
                post_chunk(conn, base, id: id, offset: offset, size: size, bytes: piece)
              end

              case response
              when Net::HTTPSuccess, Net::HTTPConflict
                # 409: the peer already has a different amount (an earlier
                # run got further, or a retry crossed a reply) — carry on
                # from whatever it reports.
                offset = JSON.parse(response.body).fetch("received").to_i
              when Net::HTTPNotFound
                raise ChunkedUploadError, "The live site can't receive large files yet — deploy this version of Roe to it, then sync again."
              else
                raise ChunkedUploadError, "The live site refused part of #{rel} (HTTP #{response.code} #{response.message})."
              end
              on_bytes&.call(offset)
            end
          end

          finish = Net::HTTP::Post.new(URI.join(base, "/api/site_sync/upload_finish").request_uri)
          finish["Authorization"] = "Bearer #{token}"
          finish["Content-Type"]  = "application/json"
          finish.body = { upload_id: id, path: rel, size: size, sha256: sha, mtime: mtime }.to_json
          response = conn.request(finish)
          unless response.is_a?(Net::HTTPSuccess)
            raise ChunkedUploadError, "The live site couldn't put #{rel} together (HTTP #{response.code}: #{response.body.to_s[0, 200].squish})."
          end
        end
        true
      rescue JSON::ParserError, KeyError
        raise ChunkedUploadError, "The live site gave an unexpected answer while receiving #{rel}."
      rescue SocketError, Errno::ECONNREFUSED, Errno::ECONNRESET, Errno::EPIPE, Net::OpenTimeout, Net::ReadTimeout, Net::WriteTimeout, OpenSSL::SSL::SSLError => e
        raise ChunkedUploadError, "Lost the connection to the live site while sending #{rel} (#{e.class.name.demodulize}). Sync again to pick up where it stopped."
      end

      # Fetch one large file from the peer in pieces
      # (Api::SiteSync::ChunkedDownloadsController), for files too big for a
      # single download request — the peer builds that one in memory, and a
      # 1.2 GB video took it down. Writes the finished file to `dest` with
      # the peer's modified time.
      #
      # Pieces collect in `staging_dir`, named from the file's path, size,
      # modified time and checksum, so running again after a failure picks up
      # where it stopped; a file that changed on live in the meantime starts
      # over. Nothing is written to `dest` until the whole file is here and
      # its SHA-256 matches. on_bytes, when given, is called with the bytes
      # received so far. Raises ChunkedUploadError with a plain-words
      # message; returns { "size", "mtime" }.
      def download_large_file(rel, dest:, staging_dir:, on_bytes: nil)
        raise ChunkedUploadError, "Site Sync isn't set up to reach the live site." unless can_call_peer?

        base = URI.parse(peer_url)
        http = Net::HTTP.new(base.host, base.port)
        http.use_ssl       = (base.scheme == "https")
        http.open_timeout  = HTTP_TIMEOUT_SECONDS
        # The info call reads the whole file for its checksum: a minute or
        # so for a large video on a small server.
        http.read_timeout  = 300
        http.write_timeout = 120

        http.start do |conn|
          info = with_chunk_retries(rel) { post_json(conn, base, "/api/site_sync/download_info", path: rel) }
          unless info.is_a?(Net::HTTPSuccess)
            raise ChunkedUploadError, "The live site can't send large files yet — deploy this version of Roe to it, then sync again." if missing_endpoint?(info)
            raise ChunkedUploadError, "The live site couldn't send #{rel} (HTTP #{info.code}: #{info.body.to_s[0, 200].squish})."
          end

          meta  = JSON.parse(info.body)
          size  = meta.fetch("size").to_i
          mtime = meta.fetch("mtime").to_i
          sha   = meta.fetch("sha256").to_s
          id    = Digest::SHA256.hexdigest([ rel, size, mtime, sha ].join("\0"))[0, 32]

          FileUtils.mkdir_p(staging_dir)
          sweep_stale_downloads!(staging_dir)
          part = File.join(staging_dir, "#{id}.download")
          FileUtils.rm_f(part) if File.exist?(part) && File.size(part) > size

          File.open(part, "ab") do |file|
            offset = file.size
            on_bytes&.call(offset)
            while offset < size
              response = with_chunk_retries(rel) do
                post_json(conn, base, "/api/site_sync/download_chunk", path: rel, offset: offset, length: [ CHUNK_BYTES, size - offset ].min)
              end
              unless response.is_a?(Net::HTTPSuccess)
                raise ChunkedUploadError, "The live site refused part of #{rel} (HTTP #{response.code} #{response.message})."
              end

              bytes = response.body.to_s
              raise ChunkedUploadError, "The live site sent an empty piece of #{rel}. Sync again to pick up where it stopped." if bytes.empty?

              file.write(bytes)
              file.flush
              offset += bytes.bytesize
              on_bytes&.call(offset)
            end
          end

          unless File.size(part) == size && Digest::SHA256.file(part).hexdigest == sha
            FileUtils.rm_f(part) # corrupt, or the file changed on live: start again next time
            raise ChunkedUploadError, "#{rel} didn't arrive intact (it may have changed on the live site while downloading). Sync again to fetch it fresh."
          end

          FileUtils.mkdir_p(File.dirname(dest))
          FileUtils.mv(part, dest, force: true) # a rename when on the same disk
          File.utime(Time.at(mtime), Time.at(mtime), dest)
          { "size" => size, "mtime" => mtime }
        end
      rescue JSON::ParserError, KeyError
        raise ChunkedUploadError, "The live site gave an unexpected answer while sending #{rel}."
      rescue SocketError, Errno::ECONNREFUSED, Errno::ECONNRESET, Errno::EPIPE, Net::OpenTimeout, Net::ReadTimeout, Net::WriteTimeout, OpenSSL::SSL::SSLError => e
        raise ChunkedUploadError, "Lost the connection to the live site while fetching #{rel} (#{e.class.name.demodulize}). Sync again to pick up where it stopped."
      end

      def post_json(conn, base, path, payload)
        request = Net::HTTP::Post.new(URI.join(base, path).request_uri)
        request["Authorization"] = "Bearer #{token}"
        request["Content-Type"]  = "application/json"
        request.body = payload.to_json
        conn.request(request)
      end

      # Half-fetched files from a sync that was never run again, after the
      # same two days the live side gives half-sent uploads.
      def sweep_stale_downloads!(dir)
        Dir.glob(File.join(dir, "*.download")).each do |f|
          File.delete(f) if File.mtime(f) < 2.days.ago
        rescue SystemCallError
          nil
        end
      end

      # A live site on an older Roe has no such route: Rails answers 404
      # with a page, not the JSON our own "no such file" 404 carries.
      def missing_endpoint?(response)
        response.is_a?(Net::HTTPNotFound) && !response["Content-Type"].to_s.include?("json")
      end

      # One piece of a large file. Returns the HTTP response.
      def post_chunk(conn, base, id:, offset:, size:, bytes:)
        query = URI.encode_www_form(upload_id: id, offset: offset, size: size)
        request = Net::HTTP::Post.new("#{URI.join(base, '/api/site_sync/upload_chunk').request_uri}?#{query}")
        request["Authorization"]  = "Bearer #{token}"
        request["Content-Type"]   = "application/octet-stream"
        request.body = bytes
        conn.request(request)
      end

      # A piece that hits a network blip, or a 5xx from the proxy, is tried
      # again a few times before the whole upload is given up.
      def with_chunk_retries(rel, attempts: 4)
        tries = 0
        begin
          tries += 1
          response = yield
          raise Net::ReadTimeout if response.is_a?(Net::HTTPServerError) && tries < attempts

          response
        rescue Errno::ECONNRESET, Errno::EPIPE, Net::ReadTimeout, Net::WriteTimeout => e
          raise if tries >= attempts

          Rails.logger.warn "[SiteSync::Exchange] #{rel}: piece failed (#{e.class.name.demodulize}); retrying in #{tries}s"
          sleep tries
          retry
        end
      end

      # Upload a batch of changed /site files to the peer as a multipart
      # POST: the gzip'd tar (`archive`), a JSON per-file manifest
      # (`manifest`, so the peer can restore mtimes), and a JSON list of
      # paths to delete (`deleted`). The peer unpacks into its /site,
      # restores mtimes, and applies the deletions. Returns the parsed
      # response hash on success, nil on any failure. Used by
      # HttpTransport's push.
      def upload_files(archive_bytes:, manifest:, deleted:)
        return nil unless can_call_peer?

        uri  = URI.parse(File.join(peer_url, "/api/site_sync/upload"))
        http = Net::HTTP.new(uri.host, uri.port)
        http.use_ssl       = (uri.scheme == "https")
        http.read_timeout  = TRANSFER_TIMEOUT_SECONDS
        # Without this, write_timeout defaults to 60s — a large multipart body
        # on a normal uplink exceeds it and the socket dies mid-send, surfacing
        # as `Net::ReadTimeout with #<TCPSocket:(closed)>`. Match the read side.
        http.write_timeout = TRANSFER_TIMEOUT_SECONDS
        http.open_timeout  = HTTP_TIMEOUT_SECONDS

        request = Net::HTTP::Post.new(uri.request_uri)
        request["Authorization"] = "Bearer #{token}"
        request.set_form(
          [
            [ "manifest", manifest.to_json ],
            [ "deleted",  Array(deleted).to_json ],
            [ "archive",  StringIO.new(archive_bytes.to_s),
              { filename: "site-sync.tar.gz", content_type: "application/gzip" } ]
          ],
          "multipart/form-data"
        )

        response = http.request(request)
        unless response.is_a?(Net::HTTPSuccess)
          # Say what the peer (or the proxy in front of it) actually said —
          # a 413 from the proxy and a 500 from Roe need different fixes.
          Rails.logger.warn "[SiteSync::Exchange] upload_files: peer answered HTTP #{response.code} " \
                            "#{response.message} — #{response.body.to_s[0, 300].squish}"
          return nil
        end

        JSON.parse(response.body)
      rescue JSON::ParserError
        # 2xx but unparseable body — the transfer landed; treat as success.
        { "ok" => true }
      rescue => e
        Rails.logger.warn "[SiteSync::Exchange] upload_files failed: #{e.class} #{e.message}"
        nil
      end

      # Send a batch of imported members to the peer for publish. The
      # peer skips any member whose email already exists. Returns the
      # parsed response hash on success ({inserted, skipped, errors})
      # or nil on any failure (auth, network, peer error). Caller
      # should treat nil as "this batch didn't make it" and surface
      # the error rather than silently moving on.
      def publish_members(batch)
        return nil unless can_call_peer?

        uri = URI.parse(File.join(peer_url, "/api/site_sync/publish_members"))
        response = post_to_peer(uri, { members: batch }.to_json)
        return nil unless response.is_a?(Net::HTTPSuccess)

        JSON.parse(response.body)
      rescue => e
        Rails.logger.warn "[SiteSync::Exchange] publish_members failed: #{e.class} #{e.message}"
        nil
      end

      # Same shape as publish_members, but for newsletter_sends. The peer
      # resolves post_id via metadata (substack_post_id → url_name) and
      # member_id via email; per-record outcomes are returned in the
      # response so the job can show "247 inserted, 12 had no matching
      # post on live (probably need to re-run site sync)."
      def publish_newsletter_sends(batch)
        return nil unless can_call_peer?

        uri = URI.parse(File.join(peer_url, "/api/site_sync/publish_newsletter_sends"))
        response = post_to_peer(uri, { sends: batch }.to_json)
        return nil unless response.is_a?(Net::HTTPSuccess)

        JSON.parse(response.body)
      rescue => e
        Rails.logger.warn "[SiteSync::Exchange] publish_newsletter_sends failed: #{e.class} #{e.message}"
        nil
      end

      # Tiny HTTP helper — separated out so the retry loop above can
      # treat network errors and HTTP responses uniformly. Per-call
      # read_timeout lets endpoints that do real server-side work
      # (e.g. reconcile_content walking the whole /site) raise the
      # ceiling without globally bumping it for cheap pings.
      def post_to_peer(uri, body, read_timeout: 30)
        http = Net::HTTP.new(uri.host, uri.port)
        http.use_ssl      = (uri.scheme == "https")
        http.read_timeout = read_timeout
        http.open_timeout = HTTP_TIMEOUT_SECONDS

        request = Net::HTTP::Post.new(uri.request_uri)
        request["Content-Type"]  = "application/json"
        request["Authorization"] = "Bearer #{token}"
        request.body             = body

        http.request(request)
      rescue => e
        Rails.logger.warn "[SiteSync::Exchange] HTTP error to #{uri}: #{e.class} #{e.message}"
        nil
      end

      # HTTP GET helper for fetching data from peer (used by manifest fetch).
      def get_from_peer(uri)
        http = Net::HTTP.new(uri.host, uri.port)
        http.use_ssl      = (uri.scheme == "https")
        http.read_timeout = 30
        http.open_timeout = HTTP_TIMEOUT_SECONDS

        request = Net::HTTP::Get.new(uri.request_uri)
        request["Authorization"] = "Bearer #{token}"

        http.request(request)
      rescue => e
        Rails.logger.warn "[SiteSync::Exchange] HTTP GET error to #{uri}: #{e.class} #{e.message}"
        nil
      end

      # Generic retry-with-backoff. Yields once + up to `max_retries`
      # additional times on failure. Backoff sleeps 1s, 2s, 4s, ...
      # (linear-ish growth). Used for network-y operations that
      # commonly hit transient errors; logs each attempt so we can
      # trace what happened.
      def with_retries(label:, max_retries: 2)
        attempts = 0
        begin
          attempts += 1
          yield
        rescue => e
          if attempts <= max_retries
            backoff = attempts # 1, 2, ...
            Rails.logger.warn "[SiteSync::Exchange] #{label}: attempt #{attempts} failed (#{e.message}); retrying in #{backoff}s"
            sleep backoff
            retry
          else
            raise
          end
        end
      end

      # Cached peer state from the most recent exchange (inbound or
      # outbound). Returns nil if we've never spoken to the peer or
      # the cache entry has expired.
      def peer_state
        Rails.cache.read(PEER_STATE_CACHE_KEY)
      end

      # Read peer state, but trigger a background refresh if it's
      # stale. The current request gets whatever's in cache (possibly
      # stale or nil); a Solid Queue job runs `call_peer` async so
      # the next render sees fresh data. Threading the HTTP call
      # into the request cycle directly would block the page render
      # — and would fail badly when the peer is unreachable.
      def refresh_if_stale
        state = peer_state
        SiteSyncExchangeJob.perform_later if peer_state_stale?(state) && can_call_peer?
        state
      end

      # Older than REFRESH_STALE_AFTER, or never heard: refresh_if_stale asks
      # again. The Site Sync page also uses it to know an answer is coming.
      def peer_state_stale?(state = peer_state)
        state.nil? || state[:received_at].to_i < REFRESH_STALE_AFTER.ago.to_i
      end

      # True if peer reports unsynced changes (their current
      # fingerprint differs from their recorded baseline). nil
      # `recorded_fingerprint` means no baseline established yet,
      # which we treat as "not drift" to match Checker's behavior.
      def peer_has_drift?
        state = peer_state
        return false unless state
        return false if state[:recorded_fingerprint].nil?
        state[:fingerprint] != state[:recorded_fingerprint]
      end

      # Human label for the peer's environment. Used in the banner
      # so it reads naturally regardless of which side we're on.
      def peer_label
        case peer_state&.dig(:env)
        when "production"  then "Live site"
        when "development" then "Local site"
        else                    peer_state&.dig(:env)&.to_s&.capitalize
        end
      end

      # When did we last hear from the peer? Used for the debug
      # panel; nil if no contact yet.
      def last_contact_at
        peer_state&.dig(:received_at)
      end

      # True if the cross-env exchange can be considered the source
      # of truth right now — i.e., we've heard from the peer recently
      # enough that its drift signal is meaningful. The admin UI uses
      # this to hide the local-drift fallback when the cross-env
      # panel is doing its job, and to show it when offline.
      def peer_reachable?
        contact = last_contact_at
        contact.present? && contact > PEER_REACHABLE_WINDOW.ago
      end

      def live_sync_enabled?
        val = ::SiteConfig.get("live_sync_enabled")
        val.nil? ? true : ActiveModel::Type::Boolean.new.cast(val) == true
      rescue StandardError
        true
      end

      def can_call_peer?
        live_sync_enabled? && peer_url.present? && token.present?
      end

      def peer_url
        # Production never initiates — gate by env so a stray
        # peer_url in the SyncConfig row doesn't make prod try to
        # phone something. (The form hides the field on prod, but
        # this is defense in depth.)
        return nil unless Rails.env.development?

        # Use explicitly set peer_url, or fall back to Site URL only once a
        # real deploy target (or prior sync ledger) exists — so fresh local
        # installs with only the default blank deploy.yml stub never treat
        # themselves as configured for Live Site Sync.
        explicit = SyncConfig.current.peer_url.presence
        return explicit if explicit
        return nil if !SiteSync.deploy_configured? && SiteSync::Ledger.recorded.nil?

        ::SiteConfig.site_url.presence
      rescue ActiveRecord::StatementInvalid
        # Table doesn't exist yet (migration pending). Treat as
        # unconfigured rather than crash the admin layout.
        nil
      end

      def token
        SyncConfig.current.token
      rescue ActiveRecord::StatementInvalid
        nil
      end

      private

      # If the peer reports the same fingerprint we have right now,
      # both sides have identical content — full stop. Make sure our
      # ledger reflects that. This is the safety net for cases where
      # a sync's content transfer succeeded but the bookkeeping
      # afterwards (notifying_peer, write_current!, etc.) failed.
      # The exchange itself heals the ledger, so the user doesn't
      # see lingering "drift" on a side that's actually in sync.
      #
      # Skips when fingerprints differ (real drift exists — don't
      # paper over it) or when our ledger already records this state.
      def self_heal_ledger_if_in_sync_with(payload)
        peer_fp = payload["fingerprint"] || payload[:fingerprint]
        return if peer_fp.blank?

        current_fp = SiteSync::Ledger.fingerprint_for(RoeSitePaths::SITE_PATH)
        return unless current_fp == peer_fp

        recorded = SiteSync::Ledger.recorded
        return if recorded && recorded["fingerprint"] == current_fp

        Rails.logger.info "[SiteSync::Exchange] self-heal: peer fingerprint matches ours, refreshing local ledger"
        # Equal fingerprints mean equal manifests, so confirming against the
        # peer is a formality here — but it goes through the same path as every
        # other baseline write rather than being a second, locally-argued rule.
        # If the fetch fails there's simply no write, which is what this method
        # already tolerates: it only ever cleared cosmetic drift.
        SiteSync::Ledger.write_confirmed!(fetch_peer_manifest&.dig("files"), context: "self-heal")
        SiteSync::Checker.clear_cache
        Rails.cache.delete("site_sync:current_fingerprint")
      rescue => e
        Rails.logger.warn "[SiteSync::Exchange] self-heal failed: #{e.class} #{e.message}"
      end

      # Symbolize keys defensively — JSON.parse returns string keys,
      # but `local_state` builds a symbol-keyed hash, so callers
      # can rely on either path producing the same shape.
      def save_peer_state(payload)
        normalized = {
          fingerprint:          payload["fingerprint"]          || payload[:fingerprint],
          recorded_fingerprint: payload["recorded_fingerprint"] || payload[:recorded_fingerprint],
          env:                  payload["env"]                  || payload[:env],
          version:              payload["version"]              || payload[:version],
          drift:                normalize_drift(payload["drift"] || payload[:drift]),
          received_at:          Time.current
        }
        Rails.cache.write(PEER_STATE_CACHE_KEY, normalized, expires_in: PEER_STATE_TTL)

        # Persist the peer's environment hints (plaintext), so recovery
        # instructions survive restarts and an encryption-broken boot.
        env_info = payload["env_info"] || payload[:env_info]
        SyncConfig.current.merge_peer_env!(env_info) if env_info.present?
      end

      # Outbound shape: capped path lists per category, plus full
      # counts so the receiving side can show "showing 500 of 6772."
      def build_drift_payload(diff)
        {
          counts: {
            modified: diff[:modified].size,
            added:    diff[:added].size,
            deleted:  diff[:deleted].size
          },
          modified:  diff[:modified].first(DRIFT_LIST_CAP),
          added:     diff[:added].first(DRIFT_LIST_CAP),
          deleted:   diff[:deleted].first(DRIFT_LIST_CAP),
          truncated: diff[:modified].size > DRIFT_LIST_CAP ||
                     diff[:added].size > DRIFT_LIST_CAP ||
                     diff[:deleted].size > DRIFT_LIST_CAP
        }
      end

      # Inbound shape: tolerant of missing fields (peer might be
      # running older code without drift info) and of either string
      # or symbol keys.
      def normalize_drift(drift)
        return nil unless drift
        counts = drift["counts"] || drift[:counts] || {}
        {
          counts: {
            modified: counts["modified"] || counts[:modified] || (drift["modified"] || drift[:modified] || []).size,
            added:    counts["added"]    || counts[:added]    || (drift["added"]    || drift[:added]    || []).size,
            deleted:  counts["deleted"]  || counts[:deleted]  || (drift["deleted"]  || drift[:deleted]  || []).size
          },
          modified:  drift["modified"]  || drift[:modified]  || [],
          added:     drift["added"]     || drift[:added]     || [],
          deleted:   drift["deleted"]   || drift[:deleted]   || [],
          truncated: drift["truncated"] || drift[:truncated] || false
        }
      end
    end
  end
end
