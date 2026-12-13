require "test_helper"

class SubscriptionsTest < ActionDispatch::IntegrationTest
  setup do
    @stripe_config = StripeConfig.current
    @stripe_config.update!(
      mode: :test,
      secret_key_test: "rk_test_#{'x' * 24}",
      verified_at: Time.current,
      product_id_test: "prod_test_123",
      price_id_test: "price_life_123",
      monthly_price_id_test: "price_mo_123",
      annual_price_id_test: "price_yr_123"
    )
  end

  test "Member plan helpers and audience: lifetime access gating" do
    free_member = Member.create!(email: "free@example.com", name: "Free", tier: :free, plan: "free", status: :active)
    monthly_member = Member.create!(
      email: "mo@example.com", name: "Monthly", tier: :paid, plan: "monthly",
      status: :active, stripe_subscription_id: "sub_mo_1", subscription_status: "active",
      current_period_end: 20.days.from_now
    )
    grace_member = Member.create!(
      email: "grace@example.com", name: "Grace", tier: :paid, plan: "monthly",
      status: :active, stripe_subscription_id: "sub_grace_1", subscription_status: "canceled",
      cancel_at_period_end: true, current_period_end: 5.days.from_now
    )
    expired_member = Member.create!(
      email: "exp@example.com", name: "Expired", tier: :paid, plan: "monthly",
      status: :active, stripe_subscription_id: "sub_exp_1", subscription_status: "canceled",
      cancel_at_period_end: true, current_period_end: 2.days.ago
    )
    lifetime_member = Member.create!(email: "life@example.com", name: "Lifetime", tier: :paid, plan: "lifetime", status: :active)

    public_post   = Post.new(metadata: { "audience" => "everyone" })
    paid_post     = Post.new(metadata: { "audience" => "paid" })
    lifetime_post = Post.new(metadata: { "audience" => "lifetime" })

    assert free_member.can_access?(public_post)
    assert_not free_member.can_access?(paid_post)
    assert_not free_member.can_access?(lifetime_post)

    assert monthly_member.paid?
    assert monthly_member.recurring?
    assert_not monthly_member.lifetime?
    assert monthly_member.can_access?(paid_post)
    assert_not monthly_member.can_access?(lifetime_post)

    assert grace_member.paid?
    assert_not expired_member.paid?

    assert lifetime_member.paid?
    assert lifetime_member.lifetime?
    assert lifetime_member.can_access?(paid_post)
    assert lifetime_member.can_access?(lifetime_post)

    # Newsletter audience scoping
    assert_includes Member.for_newsletter("lifetime"), lifetime_member
    assert_not_includes Member.for_newsletter("lifetime"), monthly_member
    assert_includes Member.for_newsletter("paid"), monthly_member
    assert_includes Member.for_newsletter("paid"), lifetime_member
  end

  test "StripeProductManager syncs monthly, annual, and lifetime prices cleanly" do
    created_prices = []
    fake_product = Struct.new(:id).new("prod_test_123")

    orig_prod_ret = Stripe::Product.method(:retrieve)
    orig_price_create = Stripe::Price.method(:create)

    Stripe::Product.define_singleton_method(:retrieve) { |_id, _opts = {}| fake_product }
    Stripe::Price.define_singleton_method(:create) do |params, _opts = {}|
      created_prices << params
      plan = params.dig(:metadata, :plan)
      Struct.new(:id).new("price_new_#{plan}")
    end

    manager = StripeProductManager.new
    ok = manager.sync_from_config({
      "enabled" => true,
      "price" => "149.00",
      "monthly_price" => "5.00",
      "annual_price" => "50.00"
    })
    assert ok, manager.errors.join(", ")

    @stripe_config.reload
    assert_equal "price_new_lifetime", @stripe_config.price_id_test
    assert_equal "price_new_monthly", @stripe_config.monthly_price_id_test
    assert_equal "price_new_annual", @stripe_config.annual_price_id_test
    assert_equal %w[monthly annual lifetime], @stripe_config.available_plans

    # Verify recurring intervals
    mo = created_prices.find { |p| p.dig(:metadata, :plan) == "monthly" }
    yr = created_prices.find { |p| p.dig(:metadata, :plan) == "annual" }
    lf = created_prices.find { |p| p.dig(:metadata, :plan) == "lifetime" }
    assert_equal({ interval: "month" }, mo[:recurring])
    assert_equal({ interval: "year" }, yr[:recurring])
    assert_nil lf[:recurring]
  ensure
    Stripe::Product.define_singleton_method(:retrieve, orig_prod_ret) if orig_prod_ret
    Stripe::Price.define_singleton_method(:create, orig_price_create) if orig_price_create
  end

  test "Webhook subscription lifecycle: monthly checkout, update to annual, upgrade to lifetime cancels old sub, deleted event respects lifetime" do
    member = Member.create!(email: "sub@example.com", name: "Sub User", tier: :free, plan: "free", status: :active)

    # Clear webhook signing secret so unverified JSON payload works in test
    @stripe_config.update!(webhook_signing_secret_test: nil)
    orig_sub_retrieve = Stripe::Subscription.method(:retrieve)
    orig_sub_cancel   = Stripe::Subscription.method(:cancel)
    cancelled_subs = []

    period_end_ts = 30.days.from_now.to_i
    Stripe::Subscription.define_singleton_method(:retrieve) do |id, _opts = {}|
      Struct.new(:id, :status, :current_period_end, :cancel_at_period_end).new(id, "active", period_end_ts, false)
    end
    Stripe::Subscription.define_singleton_method(:cancel) do |id, _params = {}, _opts = {}|
      cancelled_subs << id
      Struct.new(:id, :status).new(id, "canceled")
    end

    # 1. Monthly subscription checkout completed
    post "/webhooks/stripe",
      params: {
        type: "checkout.session.completed",
        data: {
          object: {
            mode: "subscription",
            customer: "cus_sub_1",
            subscription: "sub_mo_100",
            amount_total: 500,
            currency: "usd",
            metadata: { member_id: member.id.to_s, plan: "monthly" }
          }
        }
      }.to_json,
      headers: { "CONTENT_TYPE" => "application/json" }
    assert_response :ok

    member.reload
    assert member.paid?
    assert_equal "monthly", member.plan
    assert_equal "sub_mo_100", member.stripe_subscription_id
    assert_equal "active", member.subscription_status

    # 2. Subscription updated (switched to annual + cancel_at_period_end)
    post "/webhooks/stripe",
      params: {
        type: "customer.subscription.updated",
        data: {
          object: {
            id: "sub_mo_100",
            customer: "cus_sub_1",
            status: "active",
            current_period_end: 365.days.from_now.to_i,
            cancel_at_period_end: true,
            items: { data: [ { price: { recurring: { interval: "year" } } } ] }
          }
        }
      }.to_json,
      headers: { "CONTENT_TYPE" => "application/json" }
    assert_response :ok

    member.reload
    assert_equal "annual", member.plan
    assert member.cancel_at_period_end?

    # 3. Member upgrades to Lifetime — old recurring sub is auto-cancelled!
    post "/webhooks/stripe",
      params: {
        type: "checkout.session.completed",
        data: {
          object: {
            mode: "payment",
            customer: "cus_sub_1",
            payment_intent: "pi_life_999",
            amount_total: 14900,
            currency: "usd",
            metadata: { member_id: member.id.to_s, plan: "lifetime" }
          }
        }
      }.to_json,
      headers: { "CONTENT_TYPE" => "application/json" }
    assert_response :ok

    member.reload
    assert member.lifetime?
    assert_equal [ "sub_mo_100" ], cancelled_subs

    # 4. Subsequent customer.subscription.deleted for the old sub does NOT downgrade lifetime!
    post "/webhooks/stripe",
      params: {
        type: "customer.subscription.deleted",
        data: { object: { id: "sub_mo_100", customer: "cus_sub_1", status: "canceled" } }
      }.to_json,
      headers: { "CONTENT_TYPE" => "application/json" }
    assert_response :ok

    member.reload
    assert member.lifetime?
    assert member.paid?
  ensure
    Stripe::Subscription.define_singleton_method(:retrieve, orig_sub_retrieve) if orig_sub_retrieve
    Stripe::Subscription.define_singleton_method(:cancel, orig_sub_cancel) if orig_sub_cancel
  end
end
