# The report after an import (admin/shared/_import_report).
module ImportReportHelper
  # Link problems in the items an import brought in, from the latest link
  # check; nil while that check predates the import (it's still running).
  # A link to another draft from the same import isn't one: everything an
  # import brings in is a draft, and those links work once both are out.
  def import_link_problems(import)
    latest = LinkCheck.latest
    finished = import.completed_at || import.updated_at
    return nil if latest.nil? || finished.nil?

    checked_at = Time.zone.parse(latest["checked_at"].to_s)
    return nil if checked_at.nil? || checked_at < finished

    records = import.ref_content(Post).to_a + import.ref_content(Page).to_a
    ids = records.map { |r| [ r.class.name, r.id ] }.to_set
    own = records.map(&:public_url).to_set
    Array(latest["problems"]).select do |p|
      ids.include?([ p["item_type"], p["item_id"] ]) && !(p["type"] == "draft_link" && own.include?(p["target"]))
    end
  rescue ArgumentError, TypeError
    nil
  end
end
