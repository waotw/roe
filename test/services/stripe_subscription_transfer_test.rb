require "test_helper"

class StripeSubscriptionTransferTest < ActiveSupport::TestCase
  setup do
    @stripe_config = StripeConfig.current
    @stripe_config.update!(
      mode: :test,
      secret_key_test: "rk_test_#{'x' * 24}",
      verified_at: Time.current,
      product_id_test: "prod_roe_123",
      price_id_test: "price_life_123",
      monthly_price_id_test: "price_mo_123",
      annual_price_id_test: "price_yr_123"
    )
  end

  def build_fake_sub(id:, email:, customer_id:, status: "active", interval: "month", amount: 700,
                     period_end: 20.days.from_now.to_i, cancel_at_end: false, fee_pct: 10.0, roe_cms: false, pm: "pm_visa_1")
    inv_settings = Struct.new(:default_payment_method).new(pm)
    customer = Struct.new(:id, :email, :invoice_settings, :default_source).new(customer_id, email, inv_settings, nil)
    recurring = Struct.new(:interval).new(interval)
    price = Struct.new(:unit_amount, :currency, :recurring).new(amount, "usd", recurring)
    item = Struct.new(:price, :current_period_end).new(price, period_end)
    items = Struct.new(:data).new([ item ])
    meta = roe_cms ? { "roe_cms" => "true" } : {}

    Struct.new(
      :id, :customer, :status, :items, :current_period_end, :cancel_at_period_end,
      :application_fee_percent, :default_payment_method, :metadata
    ).new(id, customer, status, items, period_end, cancel_at_end, fee_pct, pm, meta)
  end

  test "audit buckets ready, canceling, past_due, lifetime, and unmatched_paid cleanly and estimates savings" do
    m_ready     = Member.create!(email: "ready@example.com", name: "Ready", tier: :free, plan: "free", status: :active)
    m_canceling = Member.create!(email: "cancel@example.com", name: "Cancel", tier: :free, plan: "free", status: :active)
    m_past_due  = Member.create!(email: "past@example.com", name: "Past", tier: :free, plan: "free", status: :active)
    m_lifetime  = Member.create!(email: "life@example.com", name: "Life", tier: :paid, plan: "lifetime", status: :active)
    m_iap       = Member.create!(email: "apple@example.com", name: "Apple", tier: :paid, plan: "monthly", status: :active)

    subs = [
      build_fake_sub(id: "sub_ready", email: m_ready.email, customer_id: "cus_ready", amount: 1000, interval: "month", fee_pct: 10.0),
      build_fake_sub(id: "sub_cancel", email: m_canceling.email, customer_id: "cus_cancel", cancel_at_end: true),
      build_fake_sub(id: "sub_past", email: m_past_due.email, customer_id: "cus_past", status: "past_due"),
      build_fake_sub(id: "sub_life", email: m_lifetime.email, customer_id: "cus_life")
    ]
    fake_list = Object.new
    fake_list.define_singleton_method(:auto_paging_each) { |&blk| subs.each(&blk) }

    orig_list = Stripe::Subscription.method(:list)
    Stripe::Subscription.define_singleton_method(:list) { |_params, _opts = {}| fake_list }

    report = StripeSubscriptionTransfer.new(@stripe_config).audit
    assert_nil report.error
    assert_equal [ "sub_ready" ], report.ready_to_migrate.map(&:subscription_id)
    assert_equal [ "sub_cancel" ], report.canceling.map(&:subscription_id)
    assert_equal [ "sub_past" ], report.past_due.map(&:subscription_id)
    assert_equal [ "sub_life" ], report.lifetime.map(&:subscription_id)
    assert_equal [ m_iap.email ], report.unmatched_paid.map(&:email)
    # 10% of ($10 * 12) = $12.00 = 1200 cents
    assert_equal 1200, report.estimated_annual_fee_savings_cents
  ensure
    Stripe::Subscription.define_singleton_method(:list, orig_list) if orig_list
  end

  test "Mode A link_only! links subscriptions without calling Stripe mutating APIs" do
    member = Member.create!(email: "link@example.com", name: "Link", tier: :free, plan: "free", status: :active)
    sub = build_fake_sub(id: "sub_link_1", email: member.email, customer_id: "cus_link_1", interval: "year", amount: 7000)

    fake_list = Object.new
    fake_list.define_singleton_method(:auto_paging_each) { |&blk| blk.call(sub) }

    orig_list = Stripe::Subscription.method(:list)
    Stripe::Subscription.define_singleton_method(:list) { |_params, _opts = {}| fake_list }

    result = StripeSubscriptionTransfer.new(@stripe_config).link_only!
    assert_empty result[:errors]
    assert_equal 1, result[:linked].size

    member.reload
    assert member.paid?
    assert_equal "annual", member.plan
    assert_equal "cus_link_1", member.stripe_customer_id
    assert_equal "sub_link_1", member.stripe_subscription_id
  ensure
    Stripe::Subscription.define_singleton_method(:list, orig_list) if orig_list
  end

  test "Mode B migrate_off_substack! creates grandfathered Roe sub with trial_end and idempotency key then cancels old sub" do
    member = Member.create!(email: "mig@example.com", name: "Mig", tier: :free, plan: "free", status: :active)
    period_end = 18.days.from_now.to_i
    sub = build_fake_sub(id: "sub_substack_1", email: member.email, customer_id: "cus_mig_1", amount: 700, interval: "month", period_end: period_end)

    fake_list = Object.new
    fake_list.define_singleton_method(:auto_paging_each) { |&blk| blk.call(sub) }

    created_sub_params = nil
    created_sub_opts = nil
    canceled_ids = []
    created_prices = []

    orig_list         = Stripe::Subscription.method(:list)
    orig_create       = Stripe::Subscription.method(:create)
    orig_cancel       = Stripe::Subscription.method(:cancel)
    orig_price_list   = Stripe::Price.method(:list)
    orig_price_create = Stripe::Price.method(:create)

    Stripe::Subscription.define_singleton_method(:list) { |_p, _o = {}| fake_list }
    Stripe::Price.define_singleton_method(:list) { |_p, _o = {}| Struct.new(:data).new([]) }
    Stripe::Price.define_singleton_method(:create) do |params, _o = {}|
      created_prices << params
      Struct.new(:id).new("price_grandfathered_700")
    end
    Stripe::Subscription.define_singleton_method(:create) do |params, opts = {}|
      created_sub_params = params
      created_sub_opts = opts
      Struct.new(:id, :status).new("sub_roe_new_1", "trialing")
    end
    Stripe::Subscription.define_singleton_method(:cancel) do |id, _params = {}, _opts = {}|
      canceled_ids << id
      Struct.new(:id, :status).new(id, "canceled")
    end

    result = StripeSubscriptionTransfer.new(@stripe_config).migrate_off_substack!(limit: 1)
    assert_empty result[:errors]
    assert_equal 1, result[:migrated].size
    assert_equal 700, created_prices.first[:unit_amount]
    assert_equal period_end, created_sub_params[:trial_end]
    assert_equal "none", created_sub_params[:proration_behavior]
    assert_equal "roe-migrate-sub_substack_1", created_sub_opts[:idempotency_key]
    assert_equal [ "sub_substack_1" ], canceled_ids

    member.reload
    assert member.paid?
    assert_equal "sub_roe_new_1", member.stripe_subscription_id
    assert_equal "trialing", member.subscription_status
    assert_equal "sub_substack_1", member.metadata["migrated_from_subscription"]
  ensure
    Stripe::Subscription.define_singleton_method(:list, orig_list) if orig_list
    Stripe::Subscription.define_singleton_method(:create, orig_create) if orig_create
    Stripe::Subscription.define_singleton_method(:cancel, orig_cancel) if orig_cancel
    Stripe::Price.define_singleton_method(:list, orig_price_list) if orig_price_list
    Stripe::Price.define_singleton_method(:create, orig_price_create) if orig_price_create
  end
end
