# frozen_string_literal: true

module Admin
  class StripeTransfersController < Admin::BaseController
    def show
      @stripe_config = StripeConfig.current
      @audit = StripeSubscriptionTransfer.new(@stripe_config).audit
    end

    def link
      result = StripeSubscriptionTransfer.new.link_only!
      if result[:errors].any?
        redirect_to admin_stripe_transfer_path,
                    alert: "Linked #{result[:linked].size} subscription(s), with #{result[:errors].size} error(s): #{result[:errors].first(3).join('; ')}"
      else
        redirect_to admin_stripe_transfer_path,
                    notice: "Linked #{result[:linked].size} Stripe subscription(s) to Roe members (nothing changed in Stripe)."
      end
    end

    def migrate
      limit = params[:limit].presence&.to_i
      result = StripeSubscriptionTransfer.new.migrate_off_substack!(limit: limit)
      msg = "Migrated #{result[:migrated].size} subscription(s) onto Roe (zero double-charge; renewal dates preserved)."
      msg += " Linked #{result[:linked_only].size} canceling subscription(s)." if result[:linked_only].any?

      if result[:errors].any?
        redirect_to admin_stripe_transfer_path,
                    alert: "#{msg} Errors (#{result[:errors].size}): #{result[:errors].first(3).join('; ')}"
      else
        redirect_to admin_stripe_transfer_path, notice: msg
      end
    end
  end
end
