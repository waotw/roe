require "test_helper"

class StaticSiteSyncPushResumeTest < ActiveSupport::TestCase
  class FailingMidPushPusher < StaticSiteSync::Pushers::Base
    def initialize(fail_on:, **kwargs)
      super(**kwargs)
      @fail_on = fail_on
    end

    def push!(diff)
      walk(
        diff,
        upload: ->(rel) {
          raise StaticSiteSync::Pusher::TransferError, "boom on #{rel}" if rel == @fail_on
        },
        delete: ->(_rel) { }
      )
    end
  end

  test "records partial progress when a push fails mid-way so retry resumes from the failed file" do
    Dir.mktmpdir do |dir|
      File.write(File.join(dir, "a.html"), "A")
      File.write(File.join(dir, "b.html"), "B")
      File.write(File.join(dir, "c.html"), "C")

      manifest = StaticSiteSync::PushManifest.new(root: dir)
      config = StaticSiteSyncConfig.current
      config.update!(protocol: :roe_hosting, host: "https://example.go-roe.net", password: "secret")

      pusher = FailingMidPushPusher.new(fail_on: "b.html", config: config, root: dir)
      StaticSiteSync::Pusher.stubs(:for).returns(pusher)
      StaticSiteSync::PushManifest.stubs(:new).returns(manifest)

      StaticSiteSyncPushJob.perform_now

      # a.html succeeded before b.html failed, so a.html is recorded in the manifest
      # and the next diff only contains b.html and c.html.
      remaining = manifest.diff
      assert_equal %w[b.html c.html], remaining.added
      assert_empty remaining.modified
    end
  end
end
