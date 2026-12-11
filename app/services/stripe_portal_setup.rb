# frozen_string_literal: true

# Auto-configures Stripe Customer Portal for Roe so members can update cards,
# view invoices, cancel at period end, and switch between Monthly and Annual
# plans (with proration + new billing cycle from upgrade date) without the site
# owner having to click through Stripe Dashboard settings by hand.
#
# Reuses an existing active Roe-tagged BillingPortal::Configuration via
# metadata["roe_cms"] == "true" — zero extra DB columns needed.
class StripePortalSetup
  def initialize(stripe_config = StripeConfig.current)
    @stripe_config = stripe_config
  end

  # Create or update Roe's active Customer Portal configuration. Returns the
  # configuration ID on success, or nil if Stripe is unconfigured / lacks permission.
  def ensure_configuration
    return nil unless @stripe_config.connected?

    product_id = @stripe_config.current_product_id
    recurring_prices = [
      @stripe_config.current_monthly_price_id,
      @stripe_config.current_annual_price_id
    ].compact_blank

    features = {
      customer_update: { enabled: true, allowed_updates: %w[email name] },
      invoice_history: { enabled: true },
      payment_method_update: { enabled: true },
      subscription_cancel: {
        enabled: true,
        mode: "at_period_end"
      }
    }

    if product_id.present? && recurring_prices.size >= 2
      features[:subscription_update] = {
        enabled: true,
        default_allowed_updates: [ "price" ],
        proration_behavior: "create_prorations",
        products: [ { product: product_id, prices: recurring_prices } ]
      }
    else
      features[:subscription_update] = { enabled: false }
    end

    site_title = (SiteConfig.get("title") if defined?(SiteConfig)).presence || "Member Billing"
    params = {
      business_profile: {
        headline: "Manage your #{site_title} membership"
      },
      features: features,
      metadata: { roe_cms: "true" }
    }

    existing = find_roe_configuration
    config = if existing
      Stripe::BillingPortal::Configuration.update(existing.id, params, request_options)
    else
      Stripe::BillingPortal::Configuration.create(params, request_options)
    end
    config.id
  rescue Stripe::StripeError => e
    Rails.logger.warn "[StripePortalSetup] Could not configure Customer Portal: #{e.message}"
    nil
  end

  def find_roe_configuration
    return nil unless @stripe_config.connected?

    list = Stripe::BillingPortal::Configuration.list({ active: true, limit: 20 }, request_options)
    list.data.find { |c| c.metadata&.[]("roe_cms") == "true" }
  rescue Stripe::StripeError
    nil
  end

  private

  def request_options
    { api_key: @stripe_config.current_secret_key }
  end
end
