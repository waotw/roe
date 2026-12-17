require "test_helper"

class ContentBlockTest < ActiveSupport::TestCase
  setup do
    @free_member      = Member.create!(name: "Free", email: "blk-free@example.com", tier: "free", status: "active")
    @recurring_member = Member.create!(name: "Rec", email: "blk-rec@example.com", tier: "paid", plan: "monthly", subscription_status: "active", status: "active")
    @lifetime_member  = Member.create!(name: "Life", email: "blk-life@example.com", tier: "paid", plan: "lifetime", status: "active")

    @markdown = <<~MD
      # Welcome

      ```block
      audience: guest

      Please sign in.
      ```

      ```block
      audience: free

      Upgrade your account.
      ```

      ```block
      audience: recurring

      Manage your recurring patronage.
      ```

      ```block
      audience: paid

      Shared paid perks.
      ```

      ```block
      audience: lifetime
      class: vault-callout

      ## Lifetime Vault
      ```
    MD
  end

  teardown do
    Current.reset
    Member.where(id: [ @free_member.id, @recurring_member.id, @lifetime_member.id ]).delete_all
  end

  def render_for(member: nil, static: false, admin: false)
    Current.reset
    Current.member = member
    Current.static_generation = static
    Current.user = User.new(email_address: "admin@example.com") if admin
    Page.new(content: @markdown, metadata: {}).to_html
  ensure
    Current.reset
  end

  test "guest sees only guest blocks" do
    html = render_for(member: nil)
    assert_includes html, "Please sign in."
    refute_includes html, "Upgrade your account."
    refute_includes html, "Manage your recurring patronage."
    refute_includes html, "Shared paid perks."
    refute_includes html, "Lifetime Vault"
  end

  test "free member sees only free blocks" do
    html = render_for(member: @free_member)
    refute_includes html, "Please sign in."
    assert_includes html, "Upgrade your account."
    refute_includes html, "Shared paid perks."
    refute_includes html, "Lifetime Vault"
  end

  test "recurring member sees recurring and paid blocks, not lifetime" do
    html = render_for(member: @recurring_member)
    assert_includes html, "Manage your recurring patronage."
    assert_includes html, "Shared paid perks."
    refute_includes html, "Lifetime Vault"
    refute_includes html, "Please sign in."
  end

  test "lifetime member sees paid and lifetime blocks, not recurring" do
    html = render_for(member: @lifetime_member)
    assert_includes html, "Shared paid perks."
    assert_includes html, "Lifetime Vault"
    assert_includes html, 'class="roe-block vault-callout"'
    refute_includes html, "Manage your recurring patronage."
    refute_includes html, "Please sign in."
  end

  test "static generation only renders guest blocks" do
    html = render_for(member: @lifetime_member, static: true)
    assert_includes html, "Please sign in."
    refute_includes html, "Shared paid perks."
    refute_includes html, "Lifetime Vault"
  end

  test "signed-in admin sees all blocks" do
    html = render_for(admin: true)
    assert_includes html, "Please sign in."
    assert_includes html, "Upgrade your account."
    assert_includes html, "Manage your recurring patronage."
    assert_includes html, "Shared paid perks."
    assert_includes html, "Lifetime Vault"
  end
end
