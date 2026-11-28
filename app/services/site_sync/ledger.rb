module SiteSync
  # Tracks the "last known synced" state of /site by recording a manifest
  # of every tracked file (size + mtime) at .sync-state.json. Diffing the
  # current filesystem against the recorded manifest is how local drift
  # gets detected for the admin banner.
  #
  # Size + mtime is what rsync uses by default — so what we report as
  # "changed" matches what an actual rsync would push.
  class Ledger
    LEDGER_FILENAME = ".sync-state.json"

    # Top-level subdirs of /site we never include in the ledger or backups:
    #   - db/        managed by RoeUpdater::BackupManager (own backup system)
    #   - .git/      user's optional git repo for /site, not our concern
    #   - .sync-backups/ defensive — in case anyone parks site backups inside
    #   - .sync-uploads/ large files arriving in pieces over HTTP Site Sync
    #                   (Api::SiteSync::ChunkedUploadsController) — only the
    #                   finished file belongs in /site's manifest
    EXCLUDED_DIRS = %w[db .git .sync-backups .sync-uploads].freeze

    # Paths (nested) excluded as whole subtrees, matched as path
    # prefixes from /site's root:
    #   - system/secrets/   per-install encryption keys (master.key +
    #                       credentials.yml.enc). Kept out of SiteSync
    #                       so dev and prod each have their own keys
    #                       and an accidental sync can never overwrite
    #                       the production key with a dev one.
    #   - media/images/variants/  generated image renditions. They're a
    #                       rebuildable cache — each side generates them
    #                       on-demand from the originals — so syncing them
    #                       is pure noise: any variant lazily created on
    #                       one side reads as drift against the other.
    #                       BackupManager already excludes them for the
    #                       same reason.
    #   - system/global/tags.yml  the tag list. Each side keeps it from its
    #                       own content, so copying it would overwrite one
    #                       side's tags with the other's. SiteSync::TagMerge
    #                       combines the two after the content has moved.
    EXCLUDED_PATHS = %w[system/secrets media/images/variants system/global/tags.yml].freeze

    # Files merged after a sync instead of copied (SiteSync::TagMerge,
    # SiteSync::RedirectMerge), so a change on each side never becomes a
    # conflict. A sync never pushes, pulls or flags them: they're out of scope
    # for planning a transfer (out_of_scope?, and diff unless report:).
    #
    # redirects.yml is still tracked like any other file, so a rule changed on
    # either side shows as a change to sync (diff with report: true, and the
    # fingerprints). tags.yml isn't tracked at all (EXCLUDED_PATHS): each side
    # rewrites it from its own content, which would show as a change after
    # every edit. A baseline from before it was excluded may still list it.
    MERGED_PATHS = %w[system/global/tags.yml system/global/redirects.yml].freeze
    REPORTED_MERGED_PATHS = (MERGED_PATHS - EXCLUDED_PATHS).freeze

    # Roe's bundled documentation — 85 files a site may not want to carry.
    # Kept off the wire unless the site publishes them.
    ROE_DOCS_PATH = "documentation/roe/"

    # Filenames excluded wherever they appear in the tree:
    #   - .DS_Store       macOS noise that appears in every browsed dir
    #   - .sync-state.json the ledger itself; otherwise the ledger's mtime
    #                     bumps every time we write it and we'd flap drift
    #   - .last_deploy.yml tracks local deploy state, environment-specific
    #   - .tags-synced.json the tag list both sides agreed at the last sync
    #                     (SiteSync::TagMerge), kept by the writing computer
    #   - .redirects-synced.json  the same for redirects (SiteSync::RedirectMerge)
    EXCLUDED_FILES = %w[.DS_Store .sync-state.json .last_deploy.yml .tags-synced.json .redirects-synced.json].freeze

    class << self
      def current
        new.current_manifest
      end

      def recorded
        new.recorded_manifest
      end

      def write_current!
        new.write_current!
      end

      def write_manifest!(manifest)
        new.write_manifest!(manifest)
      end

      # Puts the given paths' baseline entries back after a REWIND: an
      # entry ({size, mtime}) records that version as agreed, nil removes the
      # path. Every other path is left as it is. Both sides run this with the
      # same entries (Rewind#rewind_baseline!, and live through
      # Api::SiteSync::ExchangeController#rewind_ledger), so their own reports
      # agree about which side holds the change.
      def rewind_entries!(entries)
        root = File.expand_path(RoeSitePaths::SITE_PATH)
        files = (recorded&.dig("files") || {}).dup
        entries.each do |path, entry|
          rel = TarArchive.safe_relative_path(path.to_s, root)
          raise ArgumentError, "not a file path: #{path.inspect}" if rel.empty?

          if entry.nil?
            files.delete(rel)
          else
            size = Integer(entry["size"] || entry[:size])
            mtime = Integer(entry["mtime"] || entry[:mtime])
            files[rel] = { "size" => size, "mtime" => mtime }
          end
        end
        write_manifest!(files)
      rescue TarArchive::UnsafeEntry, TypeError => e
        raise ArgumentError, e.message
      end

      # The only baseline write that's safe to make after a transfer.
      #
      # A deletion is inferred, never observed: "in the baseline, absent on the
      # peer" is a guess that the peer deleted it. So a file the peer has never
      # had must not enter the baseline — next sync its absence reads as a
      # deletion, and the file is destroyed on the only side that had it. That
      # is how 9 episodes and 23 audio files were lost on 2026-08-26, and it is
      # why every caller comes through here rather than write_current!.
      #
      # Absence isn't always deletion for another reason too: a side configured
      # not to track documentation/roe/ omits it from its manifest entirely.
      # Intersecting is what stops that scope difference being recorded as
      # agreement and then read as a delete.
      #
      # No peer manifest means no confirmation is possible, so the baseline is
      # left alone. Stale drift is visible and recoverable; a wrong baseline is
      # neither.
      def write_confirmed!(peer_manifest, context: "sync")
        if peer_manifest.blank?
          Rails.logger.warn "[SiteSync::Ledger] #{context}: no peer manifest — baseline left as-is " \
                            "rather than recording files the peer may not have"
          return nil
        end

        # fetch_peer_manifest returns {"files" => …, "fingerprint" => …}; this
        # wants the files map. Passing the envelope by mistake matches nothing
        # and would quietly record an empty baseline, so refuse it outright.
        if peer_manifest.key?("files") || peer_manifest.key?(:files)
          Rails.logger.error "[SiteSync::Ledger] #{context}: got the manifest envelope, not its files — " \
                             "baseline left as-is"
          return nil
        end

        local     = new.current_manifest
        previous  = recorded&.dig("files") || {}
        confirmed = confirmed_entries(local, peer_manifest, previous)
        dropped   = local.count { |path, _| !peer_manifest.key?(path) }
        unagreed  = local.count { |path, entry| peer_manifest.key?(path) && !same_state?(entry, peer_manifest[path]) }

        if dropped.positive?
          Rails.logger.info "[SiteSync::Ledger] #{context}: #{dropped} local file(s) not on the peer — " \
                            "left out of the baseline so they stay a push, not a deletion"
        end
        if unagreed.positive?
          Rails.logger.info "[SiteSync::Ledger] #{context}: #{unagreed} file(s) differ from the peer's copy — " \
                            "not recorded as agreed, so the next sync sees the difference"
        end

        write_manifest!(confirmed)
      end

      # The baseline entries a write may record, given both sides' files and
      # the baseline before it. A path both sides hold in the same state is
      # agreed and recorded as that state. A path both hold but in different
      # states isn't agreed — something changed on one side while the sync
      # ran (a setting saved, a video's web version remade) — so it keeps its
      # previous entry, or none. Recording either side's version there is
      # what made the next sync read the OTHER side as the one that changed,
      # and quietly overwrite the newer file with the older.
      def confirmed_entries(local, peer, previous)
        local.each_with_object({}) do |(path, entry), out|
          theirs = peer[path]
          next unless theirs

          if same_state?(entry, theirs)
            out[path] = entry
          elsif previous[path]
            out[path] = previous[path]
          end
        end
      end

      # Same size and modified time. Every transfer stamps the copy with the
      # source's modified time (SiteWriter.restore_mtimes, the chunked
      # endpoints), so a file both sides got from one sync matches exactly.
      def same_state?(a, b)
        a && b && a["size"].to_i == b["size"].to_i && a["mtime"].to_i == b["mtime"].to_i
      end

      # Compare two file-hashes, returning the file-level diff. Sorted
      # lists so the UI is stable across reloads.
      # report: true is for saying what changed (the banner, Site Sync's
      # lists): merged files that are tracked (REPORTED_MERGED_PATHS) are
      # included. Without it the result plans a transfer, which never copies
      # them; the merge after the sync carries them.
      def diff(current_files, recorded_files, report: false)
        recorded_files ||= {}
        kept = report ? REPORTED_MERGED_PATHS : []
        skip = ->(path) { out_of_scope?(path) && !kept.include?(path) }

        # A baseline written while Roe's docs were published still lists them
        # after the setting changes to local. current_manifest stops walking
        # them at the same moment, so the plain key subtraction below reads
        # every one as a deletion — 113 of them, on the drift banner, with no
        # reconciler involved.
        #
        # Dropped from both sides instead: out of scope is not deleted. Done
        # here rather than at each caller because diff is the shared primitive
        # — Checker's banner, and anything else asking what changed.
        current_files  = current_files.reject  { |path, _| skip.call(path) }
        recorded_files = recorded_files.reject { |path, _| skip.call(path) }

        added = current_files.keys - recorded_files.keys
        deleted = recorded_files.keys - current_files.keys
        common = current_files.keys & recorded_files.keys

        modified = common.select do |path|
          c = current_files[path]
          r = recorded_files[path]
          c["size"] != r["size"] || c["mtime"] != r["mtime"]
        end

        { modified: modified.sort, added: added.sort, deleted: deleted.sort }
      end

      # Stable, *canonical* hash over a manifest. Keys are sorted before
      # JSON-encoding so two filesystems holding the same content
      # produce the same hash — Dir.glob returns entries in
      # filesystem-dependent order (macOS APFS vs Linux ext4 inside a
      # container will differ), and an unsorted Hash#to_json embeds
      # that order. Without this sort, identical /site trees on dev
      # and live could fingerprint differently and the cross-env
      # exchange would falsely report drift.
      #
      # Sort applies to the top-level path map; the inner {size, mtime}
      # hashes always have a fixed key order (built that way in
      # current_manifest) so they don't need separate canonicalization.
      def fingerprint_of(manifest)
        sorted = manifest.sort.to_h
        Digest::SHA256.hexdigest(sorted.to_json)
      end

      # Convenience: compute the fingerprint of an arbitrary directory
      # by walking it like /site. Used to fingerprint backup snapshots
      # at create time (and to check the live /site state for active-
      # backup detection).
      def fingerprint_for(path)
        fingerprint_of(new(site_path: path).current_manifest)
      end

      # Whether a /site-relative path is excluded from tracking/transfer.
      # Public (and the single source of truth) so the tar unpacker can
      # refuse to write excluded paths — e.g. system/secrets/ — from an
      # untrusted uploaded archive.
      def excluded?(relative_path)
        parts = relative_path.split("/")
        return true if EXCLUDED_DIRS.include?(parts.first)
        return true if EXCLUDED_FILES.include?(parts.last)
        return true if roe_docs_excluded? && relative_path.start_with?(ROE_DOCS_PATH)
        return true if LiveVideo.held_back?(relative_path)

        EXCLUDED_PATHS.any? { |p| relative_path == p || relative_path.start_with?("#{p}/") }
      end

      # Kept on this computer by a setting, not protected: Roe's docs set to
      # `local`, and video files the live-video setting keeps here
      # (LiveVideo). Both are left out of every manifest, so a copy recorded
      # in an older baseline, or one live still has, must be dropped from the
      # comparison too — otherwise it reads as deleted. Out of scope is not
      # deleted.
      def out_of_scope?(relative_path)
        MERGED_PATHS.include?(relative_path) ||
          (roe_docs_excluded? && roe_docs_path?(relative_path)) || LiveVideo.held_back?(relative_path)
      end

      # Drop out-of-scope paths from a peer's manifest (as returned by
      # Exchange.fetch_peer_manifest), with its fingerprint recomputed to
      # match. Live reports everything it has — that's how this side knows
      # what to remove — but a held-back original it still holds isn't a
      # difference.
      def comparable_peer_manifest(peer)
        return peer if peer.nil?

        # Untracked merged files (tags.yml) an older live may still report.
        # redirects.yml stays: rules that differ should read as out of sync.
        untracked = MERGED_PATHS - REPORTED_MERGED_PATHS
        raw = peer["files"] || {}
        return peer if LiveVideo.held_back_paths.empty? && untracked.none? { |path| raw.key?(path) }

        files = raw.reject { |path, _| LiveVideo.held_back?(path) || untracked.include?(path) }
        peer.merge(
          "files" => files, "fingerprint" => fingerprint_of(files), "file_count" => files.size,
          # The ones live still has and can drop. A sync with nothing else to
          # send still removes these (SiteSyncTransferJob, `tidy:`), or a site
          # with no other changes would keep them on live indefinitely.
          "kept_here_on_peer" => LiveVideo.to_purge.select { |path| raw.key?(path) }
        )
      end

      # Read once and held for the walk rather than per file — excluded? is
      # called for every file under /site, and a config lookup each time would
      # be the slowest thing in building a manifest. current_manifest clears it
      # first, so a changed setting applies to the next sync, not the next boot.
      def roe_docs_excluded?
        return @roe_docs_excluded unless @roe_docs_excluded.nil?

        @roe_docs_excluded = !Documentation.roe_docs_published?
      rescue StandardError
        @roe_docs_excluded = false # a config read must never stop a sync
      end

      def reset_roe_docs_cache!
        @roe_docs_excluded = nil
      end

      # Is this path Roe's own bundled documentation?
      #
      # Separated from excluded? because the two exclusions mean different
      # things. Everything else excluded/ is protected — a peer must never be
      # able to delete backups or .git. Roe's docs are content that ships with
      # Roe: they are always on this computer, so removing them from live costs
      # nothing and can be undone by changing one setting back.
      def roe_docs_path?(relative_path)
        relative_path.to_s.start_with?(ROE_DOCS_PATH)
      end

      # Roe's docs to remove from live, when the setting says they belong here
      # only. Empty when they're published, so this is a no-op for anyone who
      # hasn't asked for it.
      #
      # Listed from our own copy rather than the peer's manifest, because a peer
      # set to `local` excludes them from its manifest and so can't report what
      # it still has. Sending the full list every push is cheap and idempotent:
      # the peer deletes what exists and reports the count, which is nothing
      # after the first time.
      def roe_docs_to_purge
        reset_roe_docs_cache!
        return [] unless roe_docs_excluded?

        root = File.join(RoeSitePaths::SITE_PATH, ROE_DOCS_PATH)
        return [] unless Dir.exist?(root)

        Dir.glob(File.join(root, "**", "*"))
           .select { |path| File.file?(path) }
           .map    { |path| path.sub("#{RoeSitePaths::SITE_PATH}/", "") }
           .sort
      end
    end

    def initialize(site_path: RoeSitePaths::SITE_PATH)
      @site_path = site_path
    end

    def ledger_path
      File.join(@site_path, LEDGER_FILENAME)
    end

    def current_manifest
      return {} unless Dir.exist?(@site_path)

      self.class.reset_roe_docs_cache!
      LiveVideo.reset_cache!

      manifest = {}
      prefix = @site_path.end_with?("/") ? @site_path : "#{@site_path}/"

      Dir.glob(File.join(@site_path, "**", "*"), File::FNM_DOTMATCH).each do |path|
        next if File.directory?(path)
        next if File.symlink?(path)

        relative = path.sub(/\A#{Regexp.escape(prefix)}/, "")
        next if excluded?(relative)

        # File can vanish between Dir.glob enumerating it and us
        # stat'ing it — common with rsync's atomic write (write to
        # .tmp, rename) or image-variant temp files like
        # `.foo.jpeg.aB3xZq`. Skip these gracefully rather than
        # crashing the whole drift check.
        begin
          stat = File.stat(path)
        rescue Errno::ENOENT
          next
        end

        manifest[relative] = {
          "size"  => stat.size,
          "mtime" => stat.mtime.to_i
        }
      end

      manifest
    end

    def recorded_manifest
      return nil unless File.exist?(ledger_path)
      JSON.parse(File.read(ledger_path))
    rescue JSON::ParserError => e
      Rails.logger.error "[SiteSync::Ledger] Corrupted ledger at #{ledger_path}: #{e.message}"
      nil
    end

    def write_current!
      write_manifest!(current_manifest)
    end

    # Lower-level write: persist a pre-computed manifest as the new
    # baseline. Used by callers that already have the manifest in
    # hand (e.g. SiteSync::Checker after computing drift) so we don't
    # walk /site twice in a row.
    def write_manifest!(manifest)
      data = {
        "version"     => Time.now.utc.iso8601,
        "fingerprint" => self.class.fingerprint_of(manifest),
        "env"         => Rails.env,
        "files"       => manifest
      }
      File.write(ledger_path, JSON.pretty_generate(data))
      data
    end

    private

    def excluded?(relative_path)
      self.class.excluded?(relative_path)
    end
  end
end
