require "test_helper"

# redirects.yml isn't copied by Site Sync; its rules are merged, so a rule
# added on live (ADD REDIRECT) and one added locally (a rename) both survive.
class SiteSync::RedirectMergeTest < ActiveSupport::TestCase
  setup do
    @saved_file = File.exist?(RedirectManager::CONFIG_PATH) ? File.read(RedirectManager::CONFIG_PATH) : nil
    @saved_base = File.exist?(base_path) ? File.read(base_path) : nil
    FileUtils.rm_f(base_path)
  end

  teardown do
    restore_peer
    @saved_file ? File.write(RedirectManager::CONFIG_PATH, @saved_file) : FileUtils.rm_f(RedirectManager::CONFIG_PATH)
    @saved_base ? File.write(base_path, @saved_base) : FileUtils.rm_f(base_path)
    SiteRedirectsMiddleware.reload!
  end

  def base_path = File.join(RoeSitePaths::SITE_PATH, SiteSync::RedirectMerge::BASE_FILENAME)
  def rule(to) = { "to" => to, "status" => 301 }

  def fake_peer(rules)
    @peer = rules.dup
    exchange = SiteSync::Exchange.singleton_class
    @saved = %i[can_call_peer? peer_url post_to_peer].to_h { |m| [ m, exchange.instance_method(m) ] }
    peer = self
    exchange.define_method(:can_call_peer?) { true }
    exchange.define_method(:peer_url) { "https://live.example" }
    exchange.define_method(:post_to_peer) { |_uri, body, **| peer.answer(JSON.parse(body)) }
  end

  def answer(body)
    @peer = body["set"] if body.key?("set")
    response = Net::HTTPOK.new("1.1", "200", "OK")
    json = { redirects: @peer }.to_json
    response.define_singleton_method(:body) { json }
    response
  end

  def restore_peer
    return unless @saved

    exchange = SiteSync::Exchange.singleton_class
    @saved.each { |m, impl| exchange.define_method(m, impl) }
    @saved = nil
  end

  # ── The rule ─────────────────────────────────────────────────────────────

  test "with no record of the last sync, every rule on either side is kept" do
    merged = SiteSync::RedirectMerge.merge({ "/a" => "/one" }, { "/b" => rule("/two") }, nil)
    assert_equal({ "/a" => rule("/one"), "/b" => rule("/two") }, merged)
  end

  test "added on one side is kept; deleted on one side stays deleted; a change on one side wins" do
    base  = { "/kept" => rule("/x"), "/gone-live" => rule("/x"), "/changed" => rule("/old") }
    local = { "/kept" => rule("/x"), "/gone-live" => rule("/x"), "/changed" => rule("/old"), "/new-local" => rule("/y") }
    peer  = { "/kept" => rule("/x"), "/changed" => rule("/new"), "/new-live" => rule("/z") }

    merged = SiteSync::RedirectMerge.merge(local, peer, base)

    assert_equal %w[/kept /changed /new-local /new-live], merged.keys
    assert_equal "/new", merged["/changed"]["to"]
  end

  test "changed differently on both sides keeps this computer's" do
    merged = SiteSync::RedirectMerge.merge({ "/a" => rule("/mine") }, { "/a" => rule("/theirs") }, { "/a" => rule("/old") })
    assert_equal "/mine", merged["/a"]["to"]
  end

  test "chains across the two sides are flattened, and a rule to itself is dropped" do
    merged = SiteSync::RedirectMerge.merge({ "/a" => rule("/b") }, { "/b" => rule("/c"), "/c" => rule("/c") }, nil)
    assert_equal({ "/a" => rule("/c"), "/b" => rule("/c") }, merged)
  end

  # ── A sync ───────────────────────────────────────────────────────────────

  test "a rule added on live and one added locally both end up on both sides, and are remembered" do
    RedirectManager.replace!({ "/renamed" => rule("/posts/new-name") })
    fake_peer({ "/old-page" => rule("/about") })

    assert SiteSync::RedirectMerge.run!

    expected = { "/renamed" => rule("/posts/new-name"), "/old-page" => rule("/about") }
    assert_equal expected, SiteSync::RedirectMerge.clean(RedirectManager.rules)
    assert_equal expected, @peer
    assert_equal expected, SiteSync::RedirectMerge.new.base
  end

  test "redirects.yml is reported as a change but never copied" do
    entry = { "size" => 10, "mtime" => 1 }
    changed = { "system/global/redirects.yml" => entry.merge("mtime" => 2) }
    baseline = { "system/global/redirects.yml" => entry }

    assert_equal [ "system/global/redirects.yml" ], SiteSync::Ledger.diff(changed, baseline, report: true)[:modified]
    assert_empty SiteSync::Ledger.diff(changed, baseline)[:modified], "a transfer never copies it"
    assert_includes SiteSync::Ledger::EXCLUDED_FILES, SiteSync::RedirectMerge::BASE_FILENAME
  end

  test "both sides end with the same bytes, so the sync reads the file as agreed" do
    File.write(RedirectManager::CONFIG_PATH, "redirects:\n  /a: /one\n")
    fake_peer({ "/a" => rule("/one") })

    assert SiteSync::RedirectMerge.run!
    assert_equal RedirectManager.new.send(:dump, { "redirects" => @peer }), File.read(RedirectManager::CONFIG_PATH)
  end
end
