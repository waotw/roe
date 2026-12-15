require "pathname"

# Shared scaffolding for protocol-specific pushers. Each subclass owns
# its own connection lifecycle and file-transfer primitives but shares
# the orchestration shape — walk the diff, upload-then-delete, report
# progress per item.
#
# Errors normalise into Pusher::ConnectionError / Pusher::TransferError
# so the push job and controller never need to know about Net::SFTP vs
# Net::FTP exception classes.
module StaticSiteSync
  module Pushers
    class Base
      attr_reader :completed_uploads, :completed_deletes

      def initialize(config:, root: RoeSitePaths::STATIC_SITE_PATH, progress_proc: nil)
        @config            = config
        @root              = Pathname.new(root)
        @progress_proc     = progress_proc
        @completed_uploads = []
        @completed_deletes = []
      end

      # Subclass responsibilities:
      #   test_connection — open, verify the remote path, close.
      #   push!(diff)     — apply the diff, return { uploaded:, deleted: }.
      def test_connection; raise NotImplementedError; end
      def push!(_diff);   raise NotImplementedError; end

      protected

      def report(completed, total)
        @progress_proc&.call(completed: completed, total: total)
      end

      # Message for a DNS / name-resolution failure (a SocketError out of
      # getaddrinfo). Usually transient right after a nameserver change, so
      # point the user at propagation rather than their credentials.
      def unresolved_host_message
        "Couldn't find #{@config.host}. If you recently changed DNS or nameservers, it may still be propagating. This can take up to a few hours."
      end

      # Walk the diff once, calling the supplied per-item blocks. Keeps
      # the upload/delete loop identical across protocols — subclasses
      # only supply the actual transfer primitive.
      def walk(diff, upload:, delete:)
        @completed_uploads = []
        @completed_deletes = []
        total = diff.count
        done  = 0

        diff.upload_paths.each do |rel|
          upload.call(rel)
          @completed_uploads << rel
          done += 1
          report(done, total)
        end

        diff.deleted.each do |rel|
          delete.call(rel)
          @completed_deletes << rel
          done += 1
          report(done, total)
        end

        { uploaded: @completed_uploads, deleted: @completed_deletes }
      end
    end
  end
end
