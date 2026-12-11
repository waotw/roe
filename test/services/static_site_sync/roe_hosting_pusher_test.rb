require "test_helper"

class StaticSiteSyncRoeHostingPusherTest < ActiveSupport::TestCase
  setup do
    @config = StaticSiteSyncConfig.current
    @config.update!(
      protocol: :roe_hosting,
      host: "https://the-briefcase.go-roe.net",
      password: "roe_host_#{'a' * 24}",
      auth_mode: :password,
      verify_tls: true
    )
  end

  test "StaticSiteSyncConfig treats roe_hosting as configured with host + password and async" do
    assert @config.protocol_roe_hosting?
    assert @config.configured?
    assert @config.push_async?
    assert_equal "https://the-briefcase.go-roe.net", @config.connection_summary

    @config.password = nil
    assert_not @config.configured?
  end

  test "Pusher.for dispatches roe_hosting to Pushers::RoeHosting" do
    pusher = StaticSiteSync::Pusher.for(config: @config)
    assert_instance_of StaticSiteSync::Pushers::RoeHosting, pusher
  end

  test "test_connection calls /_roe/ping with Bearer token and raises ConnectionError on 401" do
    requests = []
    fake_http = Object.new
    fake_http.define_singleton_method(:request) do |req|
      requests << req
      Struct.new(:code, :body, :message).new("200", '{"ok":true}', "OK")
    end

    pusher = StaticSiteSync::Pushers::RoeHosting.new(config: @config)
    pusher.define_singleton_method(:with_http) { |_uri, &blk| blk.call(fake_http) }

    assert_equal true, pusher.test_connection
    assert_equal "/_roe/ping", requests.first.path
    assert_equal "Bearer #{@config.password}", requests.first["Authorization"]

    # 401 raises ConnectionError
    fake_401 = Object.new
    fake_401.define_singleton_method(:request) { |_req| Struct.new(:code, :body, :message).new("401", '{"error":"Unauthorized"}', "Unauthorized") }
    pusher.define_singleton_method(:with_http) { |_uri, &blk| blk.call(fake_401) }

    err = assert_raises(StaticSiteSync::Pusher::ConnectionError) { pusher.test_connection }
    assert_match(/unauthorized/i, err.message)
  end

  test "push! uploads changed files and deletes removed files via /_roe/files/*" do
    Dir.mktmpdir do |dir|
      File.write(File.join(dir, "index.html"), "<h1>Hello</h1>")
      FileUtils.mkdir_p(File.join(dir, "media"))
      File.binwrite(File.join(dir, "media", "ep 1.mp3"), "audio-bytes")

      requests = []
      fake_http = Object.new
      fake_http.define_singleton_method(:request) do |req|
        requests << { method: req.method, path: req.path, content_type: req["Content-Type"], auth: req["Authorization"], body: req.body }
        Struct.new(:code, :body, :message).new("200", '{"ok":true}', "OK")
      end

      diff = Struct.new(:upload_paths, :deleted, :count).new([ "index.html", "media/ep 1.mp3" ], [ "old.html" ], 3)
      progress_events = []
      pusher = StaticSiteSync::Pushers::RoeHosting.new(
        config: @config,
        root: dir,
        progress_proc: ->(completed:, total:) { progress_events << [ completed, total ] }
      )
      pusher.define_singleton_method(:with_http) { |_uri, &blk| blk.call(fake_http) }

      result = pusher.push!(diff)
      assert_equal [ "index.html", "media/ep 1.mp3" ], result[:uploaded]
      assert_equal [ "old.html" ], result[:deleted]
      assert_equal [ [ 1, 3 ], [ 2, 3 ], [ 3, 3 ] ], progress_events

      assert_equal "PUT", requests[0][:method]
      assert_equal "/_roe/files/index.html", requests[0][:path]
      assert_equal "text/html; charset=utf-8", requests[0][:content_type]
      assert_equal "<h1>Hello</h1>", requests[0][:body]

      assert_equal "PUT", requests[1][:method]
      assert_equal "/_roe/files/media/ep%201.mp3", requests[1][:path]
      assert_equal "audio/mpeg", requests[1][:content_type]

      assert_equal "DELETE", requests[2][:method]
      assert_equal "/_roe/files/old.html", requests[2][:path]
    end
  end
end
