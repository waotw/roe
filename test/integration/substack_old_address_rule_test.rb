require "test_helper"

# A Substack import's page says it added the /p/* redirect.
class SubstackOldAddressRuleTest < ActionDispatch::IntegrationTest
  test "the import page shows the redirect it added" do
    sign_in_as(User.take)
    import = Import.create!(source_type: "substack", phase: 2, status: :completed, stats: { "old_address_rule" => "/p/* → /posts" })

    get admin_import_path(import)

    assert_response :success
    assert_select "[data-test=old-address-rule]", /\/p\/\* → \/posts/
  ensure
    import&.destroy
  end
end
