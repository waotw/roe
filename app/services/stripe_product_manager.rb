class StripeProductManager
  attr_reader :stripe_config, :errors

  def initialize
    @stripe_config = StripeConfig.current
    @errors = []
  end

  # Create or update product and prices (lifetime, monthly, annual) based on config.
  # Any blank or 0 price is cleared so that tier is hidden from checkout.
  def sync_from_config(payments_config)
    return false unless validate_config(payments_config)
    return false unless stripe_config.connected?

    lifetime_cents = parse_optional_price(payments_config["price"])
    monthly_cents  = parse_optional_price(payments_config["monthly_price"])
    annual_cents   = parse_optional_price(payments_config["annual_price"])
    return false if @errors.any?

    if lifetime_cents.nil? && monthly_cents.nil? && annual_cents.nil?
      @errors << "At least one price (monthly, annual, or lifetime) must be set"
      return false
    end

    # Ensure product exists
    product = ensure_product_exists!
    return false unless product

    # Create new prices (Stripe best practice: create new, don't update)
    lifetime_price = lifetime_cents ? create_price!(product.id, lifetime_cents) : nil
    monthly_price  = monthly_cents  ? create_price!(product.id, monthly_cents, interval: "month") : nil
    annual_price   = annual_cents   ? create_price!(product.id, annual_cents, interval: "year") : nil

    # Update StripeConfig with IDs for the CURRENT mode (test IDs are invalid
    # for a live key and vice-versa).
    stripe_config.store_product_and_prices!(
      product_id: product.id,
      lifetime_price_id: lifetime_price&.id,
      monthly_price_id: monthly_price&.id,
      annual_price_id: annual_price&.id
    )

    # Best-effort: configure Stripe Customer Portal so monthly <-> annual plan
    # switching and self-serve billing work immediately without manual setup.
    StripePortalSetup.new(stripe_config.reload).ensure_configuration if monthly_price || annual_price

    true
  rescue Stripe::StripeError => e
    @errors << "Stripe API error: #{e.message}"
    Rails.logger.error "StripeProductManager error: #{e.message}"
    false
  end

  private

  def validate_config(config)
    unless config["enabled"] == true || config["enabled"] == "true"
      @errors << "Payments not enabled"
      return false
    end

    if config["price"].blank? && config["monthly_price"].blank? && config["annual_price"].blank?
      @errors << "Price not set"
      return false
    end

    true
  end

  def parse_optional_price(price_string)
    return nil if price_string.blank?

    cents = (Float(price_string) * 100).round
    return nil if cents <= 0

    cents
  rescue ArgumentError
    @errors << "Invalid price format"
    nil
  end

  def ensure_product_exists!
    # If we already have a product_id for this mode, retrieve it
    if stripe_config.current_product_id.present?
      begin
        return Stripe::Product.retrieve(stripe_config.current_product_id, request_options)
      rescue Stripe::InvalidRequestError
        # Product was deleted, create a new one
        Rails.logger.warn "Stripe product not found, creating new one"
      end
    end

    # Create new product
    site_title = SiteConfig.get("title") || "My Site"

    Stripe::Product.create(
      {
        name: "Paid Membership",
        description: "Access to paid content on #{site_title}",
        metadata: {
          roe_cms: true,
          site: site_title
        }
      },
      request_options
    )
  end

  def create_price!(product_id, amount_cents, interval: nil)
    params = {
      product: product_id,
      unit_amount: amount_cents,
      currency: stripe_config.default_currency,
      metadata: {
        roe_cms: true,
        plan: interval ? (interval == "year" ? "annual" : "monthly") : "lifetime"
      }
    }
    params[:recurring] = { interval: interval } if interval.present?

    Stripe::Price.create(params, request_options)
  end

  def request_options
    { api_key: stripe_config.current_secret_key }
  end
end
