class WebhooksController < ApplicationController
  skip_before_action :verify_authenticity_token
  skip_before_action :require_authentication

  def stripe
    payload = request.body.read
    sig_header = request.env["HTTP_STRIPE_SIGNATURE"]
    signing_secrets = StripeConfig.current.webhook_signing_secrets

    event = if signing_secrets.any?
              # Verified path. Stripe::Webhook.construct_event raises
              # SignatureVerificationError on tampered or forged payloads.
              # More than one secret only locally: `roe stripe` forwards
              # events signed by the Stripe CLI (see StripeConfig).
              construct_verified_event(payload, sig_header, signing_secrets)
    else
              # Unverified fallback for fresh installs or local development
              # where the writer hasn't pasted in the signing secret yet.
              # Logged loudly so it's not silently insecure forever.
              Rails.logger.warn "[Webhook] No signing secret configured for #{StripeConfig.current.mode} mode — accepting unverified payload. Add it in admin → Stripe Configuration."
              Stripe::Event.construct_from(JSON.parse(payload))
    end

    case event.type
    when "checkout.session.completed"
      session = event.data.object
      # Branch on metadata.purpose. Member upgrade flow predates donations
      # and doesn't set the purpose key — treat that as the default for
      # back-compat with existing live webhooks. Use bracket access so
      # absent keys return nil instead of raising NoMethodError.
      if session.metadata&.[]("purpose") == "donation"
        handle_donation_completed(session)
      else
        handle_checkout_completed(session)
      end
    when "customer.subscription.updated"
      handle_subscription_updated(event.data.object)
    when "customer.subscription.deleted"
      handle_subscription_deleted(event.data.object)
    when "invoice.paid"
      handle_invoice_paid(event.data.object)
    when "charge.refunded"
      handle_charge_refunded(event.data.object)
    when "charge.dispute.created"
      handle_dispute_created(event.data.object)
    when "charge.dispute.closed"
      handle_dispute_closed(event.data.object)
    when "charge.failed", "invoice.payment_failed"
      handle_payment_failed(event.data.object)
    end

    head :ok
  rescue Stripe::SignatureVerificationError => e
    Rails.logger.error "[Webhook] Signature verification failed: #{e.message}"
    head :bad_request
  rescue JSON::ParserError, Stripe::StripeError => e
    Rails.logger.error "Webhook error: #{e.message}"
    head :bad_request
  end

  private

  # The first secret that verifies wins; if none does, the last failure is
  # raised so the caller logs it and answers 400 as before.
  def construct_verified_event(payload, sig_header, secrets)
    secrets.each_with_index do |secret, i|
      return Stripe::Webhook.construct_event(payload, sig_header, secret)
    rescue Stripe::SignatureVerificationError
      raise if i == secrets.size - 1
    end
  end

  def handle_checkout_completed(session)
    member_id = session.metadata&.[]("member_id")

    unless member_id.present?
      Rails.logger.error "Webhook: No member_id in checkout session metadata"
      return
    end

    member = Member.find_by(id: member_id)

    unless member
      Rails.logger.error "Webhook: Member #{member_id} not found"
      return
    end

    selected_plan = session.metadata&.[]("plan").presence ||
                    (session.respond_to?(:mode) && session.mode == "subscription" ? "monthly" : "lifetime")

    # Skip if already lifetime, or already paid on a non-lifetime checkout
    # (allows recurring -> lifetime upgrades while keeping webhooks idempotent).
    if member.lifetime? || (member.paid? && selected_plan != "lifetime")
      Rails.logger.info "Webhook: Member #{member.email} already paid (#{member.plan}), skipping"
      return
    end

    # If a recurring subscriber is upgrading to Lifetime, cancel their old
    # recurring subscription so they are never billed again.
    old_subscription_id = member.stripe_subscription_id
    if selected_plan == "lifetime" && old_subscription_id.present?
      begin
        Stripe::Subscription.cancel(old_subscription_id, {}, StripeConfig.request_options)
        Rails.logger.info "✓ Cancelled previous subscription #{old_subscription_id} for #{member.email} on lifetime upgrade"
      rescue Stripe::StripeError => e
        Rails.logger.error "Webhook: Failed to cancel prior subscription #{old_subscription_id}: #{e.message}"
      end
    end

    # Generate password (only if they don't already have one)
    password = member.password_digest.present? ? nil : Member.generate_password

    subscription_id = session.respond_to?(:subscription) ? session.subscription.presence : nil
    subscription_status = nil
    period_end = nil
    cancel_at_end = false

    if subscription_id.present?
      subscription_status = "active"
      begin
        sub = Stripe::Subscription.retrieve(subscription_id, StripeConfig.request_options)
        subscription_status = sub.status if sub.respond_to?(:status) && sub.status.present?
        period_end = Time.at(sub.current_period_end) if sub.respond_to?(:current_period_end) && sub.current_period_end
        cancel_at_end = !!sub.cancel_at_period_end if sub.respond_to?(:cancel_at_period_end)
      rescue Stripe::StripeError => e
        Rails.logger.warn "Webhook: Could not retrieve subscription #{subscription_id} details: #{e.message}"
      end
    end

    # Upgrade member — also snapshots the amount paid so the dashboard
    # can report total membership revenue without round-tripping to Stripe.
    member.upgrade_to_paid_with_stripe!(
      customer_id: session.customer,
      payment_intent_id: (session.respond_to?(:payment_intent) ? session.payment_intent : nil),
      password: password,
      amount_cents: session.amount_total,
      currency: session.currency,
      plan: selected_plan,
      subscription_id: subscription_id,
      subscription_status: subscription_status,
      current_period_end: period_end,
      cancel_at_period_end: cancel_at_end
    )

    # Store password temporarily for success page (expires in 1 hour)
    Rails.cache.write("member_#{member.id}_password", password, expires_in: 1.hour) if password.present?

    begin
      MemberMailer.upgrade_success(member, password)
    rescue StandardError => e
      Rails.logger.error "Failed to send upgrade_success email to #{member.email}: #{e.message}"
    end

    Rails.logger.info "✓ Member #{member.email} upgraded to #{selected_plan}"
  rescue => e
    Rails.logger.error "Webhook error handling checkout: #{e.message}"
    Rails.logger.error e.backtrace.join("\n")
    # Don't re-raise - we already logged it and Stripe will retry anyway
  end

  def handle_subscription_updated(sub)
    member = find_member_for_subscription(sub)
    return unless member

    plan = plan_from_subscription(sub)
    period_end = sub.respond_to?(:current_period_end) && sub.current_period_end ? Time.at(sub.current_period_end) : nil
    cancel_at_end = sub.respond_to?(:cancel_at_period_end) ? !!sub.cancel_at_period_end : false

    member.sync_subscription!(
      status: sub.status,
      plan: plan,
      current_period_end: period_end,
      cancel_at_period_end: cancel_at_end,
      subscription_id: sub.id
    )
    Rails.logger.info "✓ Synced subscription #{sub.id} for #{member.email}: status=#{sub.status} plan=#{member.plan}"
  rescue StandardError => e
    Rails.logger.error "Webhook error handling subscription.updated: #{e.message}"
  end

  def handle_subscription_deleted(sub)
    member = find_member_for_subscription(sub)
    return unless member

    member.cancel_subscription_locally!
    Rails.logger.info "✓ Subscription #{sub.id} ended for #{member.email} (plan now #{member.plan})"
  rescue StandardError => e
    Rails.logger.error "Webhook error handling subscription.deleted: #{e.message}"
  end

  def handle_invoice_paid(invoice)
    member = find_member_for_invoice(invoice)
    return unless member
    return if member.lifetime?

    sub_id = invoice.respond_to?(:subscription) ? invoice.subscription : nil
    period_end = invoice_period_end(invoice)

    member.sync_subscription!(
      status: "active",
      current_period_end: period_end || member.current_period_end,
      cancel_at_period_end: member.cancel_at_period_end?,
      subscription_id: sub_id
    )
    Rails.logger.info "✓ Invoice paid for #{member.email}: subscription active"
  rescue StandardError => e
    Rails.logger.error "Webhook error handling invoice.paid: #{e.message}"
  end

  def handle_payment_failed(event_object)
    member = find_member_for_invoice(event_object)
    return unless member

    if member.recurring? && !member.lifetime?
      member.update!(subscription_status: "past_due")
    end

    MemberMailer.payment_failed(member)
  rescue StandardError => e
    Rails.logger.error "Webhook error handling payment_failed: #{e.message}"
  end

  def find_member_for_subscription(sub)
    sub_id = sub.respond_to?(:id) ? sub.id : nil
    customer_id = sub.respond_to?(:customer) ? sub.customer : nil
    member_id = sub.respond_to?(:metadata) ? sub.metadata&.[]("member_id") : nil

    (sub_id.present? && Member.find_by(stripe_subscription_id: sub_id)) ||
      (customer_id.present? && Member.find_by(stripe_customer_id: customer_id)) ||
      (member_id.present? && Member.find_by(id: member_id))
  end

  def find_member_for_invoice(obj)
    sub_id = obj.respond_to?(:subscription) ? obj.subscription : nil
    customer_id = obj.respond_to?(:customer) ? obj.customer : nil

    (sub_id.present? && Member.find_by(stripe_subscription_id: sub_id)) ||
      (customer_id.present? && Member.find_by(stripe_customer_id: customer_id))
  end

  def plan_from_subscription(sub)
    item = sub.respond_to?(:items) ? sub.items&.data&.first : nil
    interval = item&.price&.recurring&.interval if item&.respond_to?(:price)
    case interval
    when "year"  then "annual"
    when "month" then "monthly"
    else sub.respond_to?(:metadata) ? sub.metadata&.[]("plan") : nil
    end
  end

  def invoice_period_end(invoice)
    line = invoice.respond_to?(:lines) ? invoice.lines&.data&.first : nil
    ts = line&.period&.end if line&.respond_to?(:period)
    ts ? Time.at(ts) : nil
  end

  def handle_donation_completed(session)
    # Idempotent: if Stripe re-delivers this webhook we don't double-record.
    if Donation.exists?(stripe_session_id: session.id)
      Rails.logger.info "Webhook: Donation for session #{session.id} already recorded"
      return
    end

    email = session.customer_details&.email || session.customer_email
    # `session.metadata.member_id` raises NoMethodError when the key is
    # absent (anonymous donations don't set it). Bracket access returns
    # nil for missing keys.
    member_id = session.metadata&.[]("member_id").presence

    Donation.create!(
      amount_cents: session.amount_total,
      currency: session.currency,
      email: email,
      stripe_session_id: session.id,
      stripe_payment_intent_id: session.payment_intent,
      member_id: member_id
    )

    Rails.logger.info "✓ Donation recorded: #{email} — #{session.amount_total} #{session.currency}"
  rescue => e
    Rails.logger.error "Webhook error handling donation: #{e.message}"
    Rails.logger.error e.backtrace.join("\n")
  end

  # Stripe fires charge.refunded once per refund event. The charge's
  # amount_refunded field is *cumulative* (all refunds on this charge),
  # so we just overwrite our snapshot each time. Idempotent.
  def handle_charge_refunded(charge)
    pi = charge.payment_intent
    Rails.logger.info "[Webhook] charge.refunded received — charge=#{charge.id} payment_intent=#{pi.inspect} amount_refunded=#{charge.amount_refunded}"

    if pi.blank?
      Rails.logger.warn "[Webhook] charge.refunded without payment_intent — ignoring (charge #{charge.id})"
      return
    end

    refund_attrs = {
      refunded_at: Time.current,
      refunded_amount_cents: charge.amount_refunded,
      refunded_currency: charge.currency
    }

    if (donation = Donation.find_by(stripe_payment_intent_id: pi))
      donation.update!(refund_attrs)
      Rails.logger.info "✓ Donation refunded: #{donation.email} — #{charge.amount_refunded} #{charge.currency}"
    elsif (member = Member.find_by(stripe_payment_intent_id: pi))
      # Auto-downgrade refunded paid members to free. They no longer
      # have a valid claim to paid content. Admin can manually re-grant
      # if the refund was an error.
      member.update!(refund_attrs.merge(tier: :free))
      Rails.logger.info "✓ Member refunded and downgraded to free: #{member.email} — #{charge.amount_refunded} #{charge.currency}"
    else
      Rails.logger.info "[Webhook] charge.refunded for unknown payment_intent #{pi} — ignoring (no Donation or Member matched)"
    end
  rescue => e
    Rails.logger.error "Webhook error handling refund: #{e.message}"
    Rails.logger.error e.backtrace.join("\n")
  end

  def handle_dispute_created(dispute)
    record = Dispute.find_or_initialize_by(stripe_dispute_id: dispute.id)
    record.assign_attributes(
      stripe_charge_id: dispute.charge,
      amount_cents: dispute.amount,
      currency: dispute.currency,
      status: :open
    )
    record.save!
    Rails.logger.info "⚠ Dispute opened: #{dispute.id} — #{dispute.amount} #{dispute.currency}"
  rescue => e
    Rails.logger.error "Webhook error handling dispute.created: #{e.message}"
  end

  def handle_dispute_closed(dispute)
    record = Dispute.find_by(stripe_dispute_id: dispute.id)
    if record
      record.update!(status: :closed)
      Rails.logger.info "✓ Dispute closed: #{dispute.id}"
    else
      # We never saw the create event (could happen if Roe was offline
      # when it fired). Record it as already-closed so it doesn't show
      # up in the open-disputes count.
      Dispute.create!(
        stripe_dispute_id: dispute.id,
        stripe_charge_id: dispute.charge,
        amount_cents: dispute.amount,
        currency: dispute.currency,
        status: :closed
      )
      Rails.logger.info "✓ Dispute closed (created retroactively): #{dispute.id}"
    end
  rescue => e
    Rails.logger.error "Webhook error handling dispute.closed: #{e.message}"
  end
end
