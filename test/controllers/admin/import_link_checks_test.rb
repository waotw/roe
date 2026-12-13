require "test_helper"

class Admin::ImportLinkChecksTest < ActionDispatch::IntegrationTest
  setup do
    sign_in_as(User.take)
    @import = Import.create!(source_type: "files", status: :completed, phase: 1, completed_at: 1.minute.ago)
  end

  teardown { @import.destroy }

  test "the report says it's checking links and asks again until the check has run" do
    LinkCheck.stubs(:latest).returns({ "checked_at" => 1.hour.ago.iso8601, "problems" => [] })

    get admin_file_import_path(@import)
    assert_select "[data-test=report-link-check][data-controller=import-link-check]" \
                  "[data-import-link-check-url-value='#{admin_import_link_check_path(@import)}']"
    assert_select "[data-test=link-check-pending]", "Checking links"

    get admin_import_link_check_path(@import)
    assert_response :no_content
  end

  test "once the check has run, the part comes back finished" do
    LinkCheck.stubs(:latest).returns({ "checked_at" => Time.current.iso8601, "problems" => [] })

    get admin_import_link_check_path(@import)
    assert_response :success
    assert_select "[data-test=report-link-check]", /All links look good/
    assert_select "[data-controller=import-link-check]", 0, "nothing left to wait for"
  end
end
