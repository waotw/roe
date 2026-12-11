class CheckoutController < ApplicationController
  skip_before_action :require_authentication
  before_action :require_checkout_member, only: [ :create ]

  def create
    member = checkout_member

    # Get Stripe config
    stripe_config = StripeConfig.current
    unless stripe_config.connected? && stripe_config.any_price_configured?
      redirect_to root_path, alert: "There was an issue with the upgrade system. Please contact the site owner."
      return
    end

    # Resolve requested plan (monthly, annual, lifetime). Default to lifetime
    # if configured (back-compat with single-button forms), else first available.
    selected_plan = resolve_plan(params[:plan], stripe_config)
    price_id = stripe_config.price_id_for_plan(selected_plan)
    unless price_id.present?
      redirect_to root_path, alert: "That membership plan isn't available right now."
      return
    end

    # Lifetime members already have full access; recurring members can only
    # check out to upgrade to Lifetime (plan switches go through Billing Portal).
    if member.lifetime?
      redirect_to account_path, alert: "You already have a lifetime membership."
      return
    elsif member.paid? && selected_plan != "lifetime"
      redirect_to account_path, alert: "You already have an active membership. Use Manage Billing to change plans."
      return
    end

    recurring = selected_plan.in?(Member::RECURRING_PLANS)
    session_params = {
      mode: recurring ? "subscription" : "payment",
      line_items: [ {
        price: price_id,
        quantity: 1
      } ],
      allow_promotion_codes: true,
      success_url: checkout_payment_processing_url + "?session_id={CHECKOUT_SESSION_ID}",
      cancel_url: checkout_cancel_url,
      metadata: {
        member_id: member.id,
        plan: selected_plan
      }
    }

    if member.stripe_customer_id.present?
      session_params[:customer] = member.stripe_customer_id
    else
      session_params[:customer_email] = member.email
    end

    if recurring
      session_params[:subscription_data] = {
        metadata: {
          member_id: member.id,
          plan: selected_plan
        }
      }
    end

    session = Stripe::Checkout::Session.create(session_params, StripeConfig.request_options)

    redirect_to session.url, allow_other_host: true
  rescue Stripe::StripeError => e
    redirect_to root_path, alert: "Payment error: #{e.message}"
  end

  def payment_processing
    @session_id = params[:session_id]

    # Paid-only sign-up: the account waits, signed out, until the webhook
    # confirms the payment. Once it's active and paid, sign them in here.
    sign_in_confirmed_pending_member

    # If already paid, redirect to success page
    if current_member&.paid?
      redirect_to checkout_success_path
      return
    end
    # Load page for sidebar
    @page = SystemPages.find("checkout-success")
  end

  def success
    # Load the checkout success markdown page
    @page = SystemPages.find("checkout-success")
    if @page
      render "pages/show"
    else
      render plain: "Thank you for your purchase!", status: :ok
    end
  end

  def cancel
    # Load page for sidebar
    @page = SystemPages.find("checkout-cancel")
    # A paid-only sign-up that left Stripe without paying: say the account
    # waits on the payment, and Try Again picks it up.
    @pending_member = pending_member_from_session
  end

  private

  def resolve_plan(requested, stripe_config)
    plan = requested.to_s.strip.downcase
    return plan if %w[monthly annual lifetime].include?(plan)

    stripe_config.current_lifetime_price_id.present? ? "lifetime" : stripe_config.available_plans.first
  end

  # Who a checkout is for: the signed-in member upgrading, or a paid-only
  # sign-up that hasn't paid yet (signed out, so it's held in the session by
  # Members::RegistrationsController#create_and_checkout).
  def checkout_member
    current_member || pending_member_from_session
  end

  def require_checkout_member
    require_member unless checkout_member
  end

  def pending_member_from_session
    pending_id = session[:pending_member_id]
    return unless pending_id

    Member.status_pending.find_by(id: pending_id)
  end

  def sign_in_confirmed_pending_member
    pending_id = session[:pending_member_id]
    return unless pending_id

    member = Member.find_by(id: pending_id)
    return unless member&.status_active? && member.paid?

    session.delete(:pending_member_id)
    session[:member_id] = member.id
    Current.member = member
  end

  def require_member
    unless current_member
      redirect_to signin_path, alert: "Please sign in first"
    end
  end
end
