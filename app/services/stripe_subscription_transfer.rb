# frozen_string_literal: true

# Transfers existing paid Stripe subscriptions (e.g. from Substack, which runs
# on the creator's own Stripe account with application_fee_percent: 10) into Roe
# with zero double-charging and zero card re-entry.
#
# Two modes:
#   - Mode A (`link_only!`): read-only on Stripe; links matching Member rows in
#     Roe to their existing Stripe customer + subscription so Roe serves paid
#     content immediately without touching billing.
#   - Mode B (`migrate_off_substack!`): for each active recurring subscription
#     not yet owned by Roe, creates a clean Roe subscription on a matching
#     (grandfathered) price with `trial_end: sub_old.current_period_end` and
#     idempotency key `"roe-migrate-#{sub_old.id}"`, cancels `sub_old` with
#     `prorate: false`, and updates the Roe Member row.
class StripeSubscriptionTransfer
  AuditResult = Struct.new(
    :ready_to_migrate,
    :already_linked,
    :canceling,
    :past_due,
    :lifetime,
    :unmatched_paid,
    :ambiguous_emails,
    :estimated_annual_fee_savings_cents,
    :currency,
    :error,
    keyword_init: true
  )

  MatchRow = Struct.new(
    :member,
    :customer_id,
    :subscription_id,
    :plan,
    :status,
    :unit_amount_cents,
    :currency,
    :interval,
    :current_period_end,
    :cancel_at_period_end,
    :application_fee_percent,
    :default_payment_method,
    :roe_owned,
    keyword_init: true
  )

  def initialize(stripe_config = StripeConfig.current)
    @stripe_config = stripe_config
  end

  # Read-only dry-run audit against the connected Stripe account.
  def audit
    unless @stripe_config.connected?
      return AuditResult.new(
        ready_to_migrate: [], already_linked: [], canceling: [], past_due: [],
        lifetime: [], unmatched_paid: [], ambiguous_emails: [],
        estimated_annual_fee_savings_cents: 0, currency: "usd",
        error: "Stripe is not connected."
      )
    end

    subs_by_email, ambiguous = fetch_stripe_subscriptions_by_email
    members_by_email = Member.where.not(status: :deleted).index_by { |m| m.email.to_s.strip.downcase }

    ready = []
    already_linked = []
    canceling = []
    past_due = []
    lifetime = []
    matched_member_ids = {}
    savings_cents = 0
    primary_currency = @stripe_config.default_currency || "usd"

    subs_by_email.each do |email, sub|
      member = members_by_email[email]
      next unless member

      matched_member_ids[member.id] = true
      row = build_match_row(member, sub)
      primary_currency = row.currency if row.currency.present?

      if member.lifetime?
        lifetime << row
      elsif row.status.in?(%w[past_due unpaid])
        past_due << row
      elsif row.status.in?(%w[active trialing])
        if row.cancel_at_period_end
          canceling << row
        elsif row.roe_owned && member.stripe_subscription_id == row.subscription_id
          already_linked << row
        else
          ready << row
          fee_pct = row.application_fee_percent.to_f
          fee_pct = 10.0 if fee_pct <= 0 && !row.roe_owned
          annual_amount = row.interval == "year" ? row.unit_amount_cents : row.unit_amount_cents * 12
          savings_cents += (annual_amount * (fee_pct / 100.0)).round if fee_pct > 0
        end
      end
    end

    # Paid or imported-paid members with no matching Stripe subscription
    # (e.g. Apple In-App Purchase subscribers or comped members).
    unmatched_paid = Member.where.not(status: :deleted)
                           .where(tier: :paid)
                           .reject { |m| matched_member_ids[m.id] || m.lifetime? }

    AuditResult.new(
      ready_to_migrate: ready,
      already_linked: already_linked,
      canceling: canceling,
      past_due: past_due,
      lifetime: lifetime,
      unmatched_paid: unmatched_paid,
      ambiguous_emails: ambiguous,
      estimated_annual_fee_savings_cents: savings_cents,
      currency: primary_currency,
      error: nil
    )
  rescue Stripe::StripeError => e
    AuditResult.new(
      ready_to_migrate: [], already_linked: [], canceling: [], past_due: [],
      lifetime: [], unmatched_paid: [], ambiguous_emails: [],
      estimated_annual_fee_savings_cents: 0, currency: "usd",
      error: "Stripe error: #{e.message}"
    )
  end

  # Mode A: Link matching Stripe subscriptions to Roe Members without
  # modifying anything in Stripe.
  def link_only!(member_ids: nil)
    report = audit
    return { linked: [], skipped: [], errors: [ report.error ] } if report.error

    candidates = report.ready_to_migrate + report.canceling
    candidates = candidates.select { |r| member_ids.include?(r.member.id) } if member_ids.present?

    linked = []
    skipped = []
    errors = []

    candidates.each do |row|
      member = row.member
      if member.lifetime?
        skipped << { email: member.email, reason: "lifetime member" }
        next
      end

      member.update!(
        tier: :paid,
        plan: row.plan,
        status: member.status_pending? ? :active : member.status,
        stripe_customer_id: row.customer_id,
        stripe_subscription_id: row.subscription_id,
        subscription_status: row.status,
        current_period_end: row.current_period_end,
        cancel_at_period_end: row.cancel_at_period_end,
        paid_at: member.paid_at || Time.current
      )
      linked << { email: member.email, subscription_id: row.subscription_id, plan: row.plan }
    rescue StandardError => e
      errors << "#{row.member.email}: #{e.message}"
    end

    { linked: linked, skipped: skipped, errors: errors }
  end

  # Mode B: Replace non-Roe recurring subscriptions with clean Roe subscriptions
  # using trial_end = sub_old.current_period_end (zero double-charge, preserves
  # grandfathered pricing, idempotency-keyed per sub_old.id).
  def migrate_off_substack!(member_ids: nil, limit: nil)
    report = audit
    return { migrated: [], linked_only: [], skipped: [], errors: [ report.error ] } if report.error

    product_id = ensure_roe_product_id!
    return { migrated: [], linked_only: [], skipped: [], errors: [ "Could not resolve Stripe product." ] } unless product_id

    candidates = report.ready_to_migrate
    candidates = candidates.select { |r| member_ids.include?(r.member.id) } if member_ids.present?
    candidates = candidates.first(limit.to_i) if limit.present? && limit.to_i > 0

    price_cache = {}
    migrated = []
    skipped = []
    errors = []

    candidates.each do |row|
      member = row.member
      if member.lifetime?
        skipped << { email: member.email, reason: "lifetime member" }
        next
      end
      if row.current_period_end.nil? || !row.current_period_end.future?
        skipped << { email: member.email, reason: "no future period end" }
        next
      end

      price_id = find_or_create_price!(
        product_id: product_id,
        unit_amount_cents: row.unit_amount_cents,
        currency: row.currency,
        interval: row.interval,
        cache: price_cache
      )

      create_params = {
        customer: row.customer_id,
        items: [ { price: price_id } ],
        trial_end: row.current_period_end.to_i,
        proration_behavior: "none",
        payment_settings: { save_default_payment_method: "on_subscription" },
        metadata: {
          roe_cms: "true",
          member_id: member.id.to_s,
          plan: row.plan,
          migrated_from: row.subscription_id
        }
      }
      create_params[:default_payment_method] = row.default_payment_method if row.default_payment_method.present?

      sub_new = Stripe::Subscription.create(
        create_params,
        request_options.merge(idempotency_key: "roe-migrate-#{row.subscription_id}")
      )

      # Only cancel the old Substack subscription AFTER the new Roe subscription succeeds.
      Stripe::Subscription.cancel(row.subscription_id, { prorate: false }, request_options)

      new_meta = (member.metadata || {}).merge(
        "migrated_from_subscription" => row.subscription_id,
        "migrated_at" => Time.current.iso8601
      )
      member.update!(
        tier: :paid,
        plan: row.plan,
        status: member.status_pending? ? :active : member.status,
        stripe_customer_id: row.customer_id,
        stripe_subscription_id: sub_new.id,
        subscription_status: sub_new.status || "trialing",
        current_period_end: row.current_period_end,
        cancel_at_period_end: false,
        paid_at: member.paid_at || Time.current,
        metadata: new_meta
      )

      migrated << {
        email: member.email,
        old_subscription_id: row.subscription_id,
        new_subscription_id: sub_new.id,
        plan: row.plan,
        next_charge_at: row.current_period_end
      }
    rescue Stripe::StripeError, StandardError => e
      errors << "#{row.member.email} (#{row.subscription_id}): #{e.message}"
    end

    # Also link canceling subscriptions (never recreate them).
    linked_only = []
    unless limit.present?
      report.canceling.each do |row|
        next if member_ids.present? && !member_ids.include?(row.member.id)
        next if row.member.lifetime?

        row.member.update!(
          tier: :paid,
          plan: row.plan,
          stripe_customer_id: row.customer_id,
          stripe_subscription_id: row.subscription_id,
          subscription_status: row.status,
          current_period_end: row.current_period_end,
          cancel_at_period_end: true
        )
        linked_only << { email: row.member.email, subscription_id: row.subscription_id }
      rescue StandardError => e
        errors << "#{row.member.email}: #{e.message}"
      end
    end

    { migrated: migrated, linked_only: linked_only, skipped: skipped, errors: errors }
  end

  private

  def fetch_stripe_subscriptions_by_email
    by_email = {}
    ambiguous = []

    list = Stripe::Subscription.list(
      { status: "all", limit: 100, expand: [ "data.customer" ] },
      request_options
    )
    list.auto_paging_each do |sub|
      next if %w[canceled incomplete incomplete_expired].include?(sub.status.to_s)

      customer = sub.customer
      email = customer.respond_to?(:email) ? customer.email.to_s.strip.downcase : ""
      next if email.blank?

      if by_email.key?(email)
        ambiguous << email unless ambiguous.include?(email)
        # Prefer active/trialing over past_due/unpaid
        existing_active = by_email[email].status.in?(%w[active trialing])
        new_active = sub.status.in?(%w[active trialing])
        by_email[email] = sub if new_active && !existing_active
      else
        by_email[email] = sub
      end
    end

    [ by_email, ambiguous ]
  end

  def build_match_row(member, sub)
    item = sub.respond_to?(:items) ? sub.items&.data&.first : nil
    price = item&.respond_to?(:price) ? item.price : nil
    interval = price&.respond_to?(:recurring) ? price.recurring&.interval.to_s : "month"
    plan = interval == "year" ? "annual" : "monthly"

    customer = sub.customer
    customer_id = customer.respond_to?(:id) ? customer.id : customer.to_s
    pm = (sub.respond_to?(:default_payment_method) && sub.default_payment_method.presence) ||
         (customer.respond_to?(:invoice_settings) && customer.invoice_settings&.default_payment_method.presence) ||
         (customer.respond_to?(:default_source) && customer.default_source.presence)
    pm = pm.id if pm.respond_to?(:id)

    period_end_ts = sub.respond_to?(:current_period_end) ? sub.current_period_end : nil
    period_end_ts ||= item.current_period_end if item&.respond_to?(:current_period_end)

    meta = sub.respond_to?(:metadata) ? sub.metadata : nil
    roe_owned = (meta&.[]("roe_cms").to_s == "true")

    MatchRow.new(
      member: member,
      customer_id: customer_id,
      subscription_id: sub.id,
      plan: plan,
      status: sub.status.to_s,
      unit_amount_cents: (price&.respond_to?(:unit_amount) ? price.unit_amount.to_i : 0),
      currency: (price&.respond_to?(:currency) ? price.currency.to_s : "usd"),
      interval: interval.presence || "month",
      current_period_end: period_end_ts ? Time.at(period_end_ts) : nil,
      cancel_at_period_end: sub.respond_to?(:cancel_at_period_end) ? !!sub.cancel_at_period_end : false,
      application_fee_percent: sub.respond_to?(:application_fee_percent) ? sub.application_fee_percent : nil,
      default_payment_method: pm,
      roe_owned: roe_owned
    )
  end

  def ensure_roe_product_id!
    return @stripe_config.current_product_id if @stripe_config.current_product_id.present?

    site_title = (SiteConfig.get("title") if defined?(SiteConfig)).presence || "My Site"
    product = Stripe::Product.create(
      {
        name: "Paid Membership",
        description: "Access to paid content on #{site_title}",
        metadata: { roe_cms: true, site: site_title }
      },
      request_options
    )
    if @stripe_config.mode_test?
      @stripe_config.update!(product_id_test: product.id)
    else
      @stripe_config.update!(product_id_live: product.id)
    end
    product.id
  end

  def find_or_create_price!(product_id:, unit_amount_cents:, currency:, interval:, cache:)
    key = [ product_id, unit_amount_cents, currency.downcase, interval ]
    return cache[key] if cache.key?(key)

    existing = Stripe::Price.list({ product: product_id, active: true, limit: 100 }, request_options).data.find do |p|
      p.unit_amount.to_i == unit_amount_cents &&
        p.currency.to_s.downcase == currency.downcase &&
        p.recurring&.interval.to_s == interval
    end

    if existing
      cache[key] = existing.id
    else
      created = Stripe::Price.create(
        {
          product: product_id,
          unit_amount: unit_amount_cents,
          currency: currency.downcase,
          recurring: { interval: interval },
          metadata: { roe_cms: true, grandfathered: true }
        },
        request_options
      )
      cache[key] = created.id
    end
  end

  def request_options
    { api_key: @stripe_config.current_secret_key }
  end
end
