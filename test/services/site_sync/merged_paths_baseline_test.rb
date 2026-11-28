require "test_helper"

# tags.yml and redirects.yml are merged after a sync, never copied. A baseline
# written before they joined that list still records them, and a live site on
# an older Roe still reports them; neither may read as a deletion or a pull.
class SiteSync::MergedPathsBaselineTest < ActiveSupport::TestCase
  ENTRY = { "size" => 10, "mtime" => 1 }.freeze

  test "a transfer never plans to delete a merged file" do
    diff = SiteSync::Ledger.diff({ "posts/a.md" => ENTRY }, { "posts/a.md" => ENTRY, "system/global/redirects.yml" => ENTRY })
    assert_empty diff[:deleted]
  end

  test "an older live still listing redirects.yml is neither a pull nor a conflict" do
    result = SiteSync::Reconciler.reconcile(
      baseline: { "system/global/redirects.yml" => ENTRY },
      local: {},
      peer: { "system/global/redirects.yml" => ENTRY.merge("mtime" => 2) }
    )
    paths = %i[push push_delete pull pull_delete].flat_map { |k| Array(result[k]) } + Array(result.conflicts).map(&:path)
    assert_not_includes paths, "system/global/redirects.yml"
  end

  test "an older live's tags.yml is left out of the comparison; redirects.yml stays in" do
    peer = { "files" => { "posts/a.md" => ENTRY, "system/global/tags.yml" => ENTRY, "system/global/redirects.yml" => ENTRY } }
    comparable = SiteSync::Ledger.comparable_peer_manifest(peer)

    assert_equal [ "posts/a.md", "system/global/redirects.yml" ], comparable["files"].keys.sort
  end

  test "an old baseline's tags.yml isn't a deletion, even when reporting" do
    diff = SiteSync::Ledger.diff({}, { "system/global/tags.yml" => ENTRY }, report: true)
    assert_empty diff[:deleted]
  end
end
