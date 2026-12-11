class Member < ApplicationRecord
  # Enums (integer-backed for SQLite performance)
  enum :tier, { free: 0, paid: 1 }, prefix: true
  # `deleted` is the member asking to be forgotten. The row stays so delivery
  # records and payments keep a valid owner; everything identifying them is
  # cleared. See #anonymize!.
  # `pending` is a paid-only sign-up (members.yml free_signup: false) waiting
  # for Stripe to confirm the payment. It can't sign in; the checkout webhook
  # makes it active and paid. A closed Stripe page leaves it pending.
  enum :status, { active: 0, cancelled: 1, deleted: 2, pending: 3 }, prefix: true
  enum :newsletter_status, { subscribed: 0, unsubscribed: 1, bounced: 2 }, prefix: true

  belongs_to :import, optional: true

  # Recovery codes for a password reset when the site runs with email off.
  # Mirrors the admin User#recovery_codes. See MemberRecoveryCode.
  has_many :member_recovery_codes, dependent: :destroy

  RECOVERY_CODE_COUNT = 8

  # No dependent: — a donation is a payment record and outlives the account.
  has_many :donations
  has_many :newsletter_sends, dependent: :destroy
  has_many :newsletters_received, through: :newsletter_sends, source: :post

  # Password authentication (only for paid tier)
  has_secure_password validations: false

  # Single-use magic link (24 hours). Bound to `access_token` so signing in
  # (which rotates `access_token`) or an admin reset immediately invalidates
  # every previously issued sign-in link.
  generates_token_for :sign_in, expires_in: 24.hours do
    access_token
  end

  # Admin-generated single-use sign-in link (valid 7 days — e.g. helping a
  # member or granting access when email is off). Bound to `access_token` so
  # using it or resetting sign-in invalidates it too.
  generates_token_for :admin_sign_in, expires_in: 7.days do
    access_token
  end

  # Dedicated newsletter unsubscribe token (no expiry). Purpose-scoped so it
  # can never be swapped into /signin/:token to sign a member in.
  generates_token_for :unsubscribe

  # Validations
  validates :email, presence: true,
                    uniqueness: { case_sensitive: false },
                    format: { with: URI::MailTo::EMAIL_REGEXP }
  validates :pending_email, uniqueness: { case_sensitive: false }, allow_nil: true
  validate :pending_email_not_taken
  validates :name, presence: true
  validates :tier, presence: true
  validates :status, presence: true

  # Password required for paid tier
  # validates :password, presence: true, if: -> { tier_paid? && password_digest.blank? }

  PLANS = %w[free monthly annual lifetime].freeze
  RECURRING_PLANS = %w[monthly annual].freeze
  ACTIVE_SUBSCRIPTION_STATUSES = %w[active trialing].freeze

  # Scopes
  scope :active, -> { where(status: :active) }
  scope :cancelled, -> { where(status: :cancelled) }
  scope :free_tier, -> { where(tier: :free) }
  scope :paid_tier, -> { where(tier: :paid) }
  scope :lifetime_plan, -> { paid_tier.where(plan: "lifetime") }
  scope :recurring_plan, -> { paid_tier.where(plan: RECURRING_PLANS) }
  scope :monthly_plan, -> { paid_tier.where(plan: "monthly") }
  scope :annual_plan, -> { paid_tier.where(plan: "annual") }
  scope :newsletter_subscribed, -> { where(newsletter_status: :subscribed) }
  scope :newsletter_unsubscribed, -> { where(newsletter_status: :unsubscribed) }
  scope :newsletter_active, -> { active.newsletter_subscribed }

  # Durable Substack-origin filter. Used by the resend filters in
  # PostsController so a Substack-imported newsletter is never re-sent to
  # members who originally received it via Substack — even if the Import
  # record gets deleted and the import_id FK is nilled.
  scope :not_substack_imported, -> {
    where("json_extract(metadata, '$.substack_imported') IS NULL OR json_extract(metadata, '$.substack_imported') = 0")
  }

  # The inverse: members that came from an import (Substack today). Used by the
  # Members admin to filter the imported set — e.g. to bulk-remove free imports.
  scope :imported, -> {
    where("json_extract(metadata, '$.substack_imported') = 1 OR json_extract(metadata, '$.substack_imported') = true")
  }

  # Members an admin can send a password invite to: imported or admin-created,
  # and still live. These didn't self-sign-up, so they have no credentials yet —
  # unlike a direct signup, which set its own and needs no invite. Used to gate
  # the bulk Invite action (send sign-in details before email is turned off).
  scope :invitable, -> {
    where(status: :active).where(
      "json_extract(metadata, '$.substack_imported') = 1 OR " \
      "json_extract(metadata, '$.substack_imported') = true OR " \
      "json_extract(metadata, '$.admin_created') = 1 OR " \
      "json_extract(metadata, '$.admin_created') = true"
    )
  }

  # Scope for newsletter recipients based on content audience
  scope :for_newsletter, ->(audience) {
    case audience
    when "lifetime"
      active.lifetime_plan
    when "paid", "only_paid"
      active.paid_tier
    else
      active  # Everyone gets newsletters for public posts
    end
  }

  # Callbacks
  before_create :set_subscribed_at
  before_create :generate_memorable_token
  before_create :ensure_media_token

  def regenerate_token!
    update!(access_token: SecureRandom.urlsafe_base64(32))
  end

  def generate_sign_in_token
    generate_token_for(:sign_in)
  end

  def generate_admin_sign_in_token
    generate_token_for(:admin_sign_in)
  end

  def self.find_by_sign_in_token(token)
    return nil if token.blank?

    find_by_token_for(:sign_in, token) || find_by_token_for(:admin_sign_in, token)
  end

  # Accepts the dedicated signed :unsubscribe token, with a read-only legacy
  # fallback to the old raw access_token so unsubscribe links in newsletters
  # sent before this change keep working (to unsubscribe only — never sign-in).
  def self.find_by_unsubscribe_token(token)
    return nil if token.blank?

    find_by_token_for(:unsubscribe, token) || find_by(access_token: token)
  end

  # Placeholder identity for a deleted account. `.invalid` is reserved by
  # RFC 2606 precisely so it can never resolve — no mail can escape to it —
  # and the id keeps it unique, since a constant would collide on the second
  # deletion against the unique index on email.
  ANONYMIZED_DOMAIN = "deleted.invalid"
  ANONYMIZED_NAME   = "Deleted account"

  def self.anonymized_email_for(id) = "deleted-#{id}@#{ANONYMIZED_DOMAIN}"

  def anonymized? = status_deleted?

  # Origin predicates. imported? = came from an import (Substack today);
  # admin_created? = an admin added it by hand. Either means the member didn't
  # self-sign-up, so it has no credentials yet and can be sent a password invite
  # (while it's still live). A direct signup is neither and needs no invite.
  def imported? = !!metadata&.dig("substack_imported")
  def admin_created? = !!metadata&.dig("admin_created")
  def invitable? = status_active? && (imported? || admin_created?)

  # :member, :admin, or nil for accounts deleted before this was recorded —
  # the admin panel falls back to neutral wording rather than guessing.
  def deleted_by
    return nil unless anonymized?

    metadata["deleted_by"].presence&.to_sym
  end

  def deleted_by_admin? = deleted_by == :admin

  # What this member has behind them that the site needs to keep — in the
  # owner's words, for the admin to show before they delete anyone.
  #
  # Deleting a member does one of two things depending on this list, and "it
  # depends" is no use to someone holding the button. A cancelled membership
  # reads like there's nothing left, when there may well be a payment from
  # last year underneath it.
  # A membership payment, by any of the three marks one leaves behind. Asked
  # the same way by #retained_records and #retained_record_kinds so they can't
  # disagree about whether there was one.
  def membership_payment?
    paid_at? || paid_amount_cents.to_i.positive? || stripe_payment_intent_id.present?
  end

  def retained_records
    records = []

    if membership_payment?
      records << [ "a", format_money(paid_amount_cents, paid_currency), "payment",
                   paid_at && "from #{paid_at.strftime('%B %Y')}" ].compact.join(" ")
    end

    donations.count.then { |n| records << "#{n} #{'donation'.pluralize(n)}" if n.positive? }
    newsletter_sends.count.then { |n| records << "#{n} #{'newsletter'.pluralize(n)}" if n.positive? }

    records
  end

  # The same question as #retained_records, answered in kinds rather than
  # figures: :payments, :deliveries, or both.
  #
  # The confirmation dialog wants "Payment and delivery history will be kept",
  # not "a $25.00 payment from December 2025 ... them" — the amounts are on the
  # page behind the dialog, and quoting one payment forces prose that reads
  # wrong for a single record. Derived from the same checks so the two can't
  # end up disagreeing about what's there.
  def retained_record_kinds
    kinds = []
    kinds << :payments   if membership_payment? || donations.any?
    kinds << :deliveries if newsletter_sends.any?
    kinds
  end

  # A sentence naming what survives, or nil when nothing does — that's the
  # erasable case, which reads entirely differently and is the caller's to
  # handle.
  def retained_records_summary
    kinds = retained_record_kinds
    return nil if kinds.empty?

    subject = case kinds
    when [ :payments, :deliveries ] then "Payment and delivery history"
    when [ :payments ]              then "Payment history"
    else                                 "Delivery history"
    end

    "#{subject} will be kept without any user identifiable information."
  end

  # Whether this member can be removed outright rather than anonymised.
  #
  # A spam signup or a typo'd address has nothing behind it, and leaving a
  # permanent "Deleted account" row for one is just litter in the members
  # list. Anything with money or mail behind it is a different case: those
  # records are the site's own accounts, and they have to survive the person.
  #
  # Derived from the list rather than repeating its conditions — the two would
  # drift, and the page would then explain one outcome while doing the other.
  def erasable? = retained_records.empty?

  # Erase the person, keep the record.
  #
  # Not a destroy: newsletter_sends is `dependent: :destroy`, so deleting the
  # row would take every delivery record with it, and donations point here
  # with no such rule and would be left dangling. Anonymising in place keeps
  # both valid and keeps the money countable.
  #
  # Tokens are regenerated rather than nulled — access_token is NOT NULL and
  # both are unique-indexed — which also has the effect of killing their magic
  # links and private feed URLs at once.
  #
  # Kept on purpose: paid_at, paid_amount_cents, refunded_*, subscribed_at,
  # tier and stripe_payment_intent_id. The last is how a later refund still
  # finds this row (see WebhooksController#handle_charge_refunded); it names a
  # transaction, not a person. stripe_customer_id names the person, so it goes.
  #
  # Stripe and Postmark keep their own copies of the address. Roe doesn't
  # reach into either: deleting a Stripe customer is irreversible and would
  # damage the payment history this is trying to preserve.
  # `by` records who asked: :member (they deleted their own account) or
  # :admin (the site owner deleted it from the admin). The admin panel says
  # which, and "this person deleted their own account" is plainly wrong when
  # it was the owner who did it.
  #
  # Kept in metadata rather than a new column: metadata is cleared here anyway
  # to drop anything stashed in it, and who performed the deletion isn't
  # personal data. No migration, and it survives with the record.
  def anonymize!(by: :member)
    transaction do
      donations.find_each do |donation|
        donation.update_columns(email: self.class.anonymized_email_for(id))
      end

      # Metadata is wiped to drop anything personal stashed in it, but a few
      # non-identifying origin facts are kept so the record stays filterable
      # after deletion: who deleted it, and whether it came from an import (a
      # boolean about provenance, not a person — the admin wants to purge
      # imported tombstones specifically).
      kept_metadata = { "deleted_by" => by.to_s }
      if metadata["substack_imported"]
        kept_metadata["substack_imported"] = true
        kept_metadata["substack_imported_at"] = metadata["substack_imported_at"]
      end

      update!(
        email: self.class.anonymized_email_for(id),
        name: ANONYMIZED_NAME,
        pending_email: nil,
        password_digest: nil,
        email_confirmation_token: nil,
        email_confirmation_sent_at: nil,
        stripe_customer_id: nil,
        metadata: kept_metadata,
        access_token: self.class.generate_password,
        media_token: self.class.generate_media_token,
        newsletter_status: :unsubscribed,
        status: :deleted,
        cancelled_at: cancelled_at || Time.current
      )
    end
  end

  # A read-only credential for protected media and private feeds.
  #
  # Deliberately NOT access_token: that one signs a member in
  # (Members::SessionsController#signin_with_token), so putting it in a URL
  # would mean every protected image on a page carries a working credential for
  # the account — and those URLs leak through history, Referer headers, shared
  # links and podcast-app logs. This grants reading files and nothing else.
  #
  # Verified against the database on every request rather than being a signed
  # token, so cancelling or downgrading revokes on the next request.
  def regenerate_media_token!
    update!(media_token: self.class.generate_media_token)
  end

  def self.generate_media_token
    SecureRandom.uuid
  end

  # Whether this member may read protected files right now.
  def may_read_protected_media?
    active? && paid?
  end

  def ensure_media_token
    self.media_token ||= self.class.generate_media_token
  end

  def generate_unsubscribe_token
    generate_token_for(:unsubscribe)
  end

  # Instance methods
  def lifetime?
    tier_paid? && (plan == "lifetime" || (plan == "free" && stripe_subscription_id.blank?))
  end

  def recurring?
    RECURRING_PLANS.include?(plan)
  end

  def subscription_active?
    return false unless recurring?
    return true if ACTIVE_SUBSCRIPTION_STATUSES.include?(subscription_status)
    return true if cancel_at_period_end? && current_period_end&.future?

    false
  end

  def paid?
    return false unless tier_paid?
    return true unless recurring?

    subscription_active?
  end

  def active_paid?
    active? && paid?
  end

  def active_lifetime?
    active? && lifetime?
  end

  def free?
    !paid?
  end

  def active?
    status_active?
  end

  def cancelled?
    status_cancelled?
  end

  def plan_label
    case plan
    when "monthly"  then "Monthly"
    when "annual"   then "Annual"
    when "lifetime" then "Lifetime"
    else
      tier_paid? ? "Lifetime" : "Free"
    end
  end

  def can_access?(content)
    case content.audience
    when "everyone"
      true
    when "lifetime"
      active_lifetime?
    else
      active_paid?
    end
  end

  def cancel!
    update!(
      status: :cancelled,
      cancelled_at: Time.current
    )
  end

  def reactivate!
    update!(
      status: :active,
      cancelled_at: nil
    )
  end

  def upgrade_to_paid!(password:, plan: "lifetime")
    transaction do
      update!(
        tier: :paid,
        plan: plan,
        password: password,
        password_confirmation: password
      )
    end
  end

  # Wipe + regenerate this member's recovery codes, returning the plaintext set
  # (dash-formatted) for one-time display. Plaintext is never stored — only the
  # bcrypt digest of each normalized code. Mirrors User#generate_recovery_codes!.
  def generate_recovery_codes!
    plaintexts = Array.new(RECOVERY_CODE_COUNT) { RecoveryCode.generate_plaintext }
    transaction do
      member_recovery_codes.destroy_all
      plaintexts.each do |display|
        normalized = RecoveryCode.normalize_plaintext(display)
        member_recovery_codes.create!(code_digest: BCrypt::Password.create(normalized))
      end
    end
    plaintexts
  end

  # Find the MemberRecoveryCode whose digest matches the supplied plaintext
  # (with or without dashes), consumed or not. nil on a miss. Caller checks
  # #consumed? to tell a spent code from an invalid one. Mirrors
  # User#find_recovery_code.
  def find_recovery_code(plaintext)
    normalized = RecoveryCode.normalize_plaintext(plaintext)
    return nil if normalized.empty?
    member_recovery_codes.find do |rc|
      begin
        BCrypt::Password.new(rc.code_digest) == normalized
      rescue BCrypt::Errors::InvalidHash
        false
      end
    end
  end

  # Generate a readable password for manual upgrades
  def self.generate_password
    # Expanded word list for memorable passwords
    words = %w[
      adventure akihabara amber anchor anime april army atlas
      autumn ballad beacon bear bento birch blade blossom blue
      bonsai breeze bushido california cascade castle cedar cherry
      chibi chorus cloud coast compass crystal dango diaries
      dragon dobermann dorama dozo eagle emerald explore express
      falcon fiction fire five forest fountain four futon garden
      geisha golden granite haiku hanami harbor harmony hibiki
      hikikomori hinoki horizon house ikigai inari island izakaya
      jade journey kabuki kaizen kakigori kamikaze karaoke
      kawaii killbill kiki kintsugi koi komorebi lake lens
      lighthouse lion maboroshi machete maple marble master
      matsuri meadow melody memories manga marine mirror miso
      moon mountain nagomi netsuke ninja nodachi oak ocean
      once origami otaku paper pearl petal phoenix pine
      pokemon porco prism pulpfiction quartz quest ramen
      reservoirdogs reservoir rhythm river ronin ruby sake
      sakura samurai sapphire sensei shore shuriken silver
      slate sonnet spirit spring star stream summer sumimasen
      sumo sunset sushi taiko takoyaki tanuki tatami
      tempura thunder tiger time tofu topaz
      torii train true trueromance tsunami umami
      velvet voyage wabisabi wakaresaseya wasabi wind winter
      wolf yakuza yukata zen
    ]

    # 3 random words + 2 digits (e.g., "crystal-river-sunset-42")
    "#{words.sample}-#{words.sample}-#{words.sample}-#{rand(10..99)}"
  end

  # Upgrade to paid tier with Stripe payment or subscription. The amount snapshot
  # and subscription fields are optional for back-compat — older callers (and any
  # test stubs) may omit them.
  def upgrade_to_paid_with_stripe!(
    customer_id:,
    payment_intent_id: nil,
    password:,
    amount_cents: nil,
    currency: nil,
    plan: "lifetime",
    subscription_id: nil,
    subscription_status: nil,
    current_period_end: nil,
    cancel_at_period_end: false
  )
    attrs = {
      tier: :paid,
      plan: plan,
      # A paid-only sign-up waits as pending until this payment; paying
      # makes it a real member. Any other status is left as it was.
      status: status_pending? ? :active : status,
      stripe_customer_id: customer_id,
      stripe_payment_intent_id: payment_intent_id,
      paid_at: Time.current,
      paid_amount_cents: amount_cents,
      paid_currency: currency,
      stripe_subscription_id: subscription_id,
      subscription_status: subscription_status,
      current_period_end: current_period_end,
      cancel_at_period_end: cancel_at_period_end
    }
    if password.present?
      attrs[:password] = password
      attrs[:password_confirmation] = password
    end

    transaction { update!(attrs) }
  end

  # Sync recurring subscription state from a Stripe webhook event.
  # Lifetime members are never downgraded by a stale subscription event.
  def sync_subscription!(status:, plan: nil, current_period_end: nil, cancel_at_period_end: false, subscription_id: nil)
    return if lifetime?

    new_plan = plan.presence || (self.plan.in?(RECURRING_PLANS) ? self.plan : "monthly")
    still_paid = ACTIVE_SUBSCRIPTION_STATUSES.include?(status.to_s) ||
                 (cancel_at_period_end && current_period_end&.future?)

    attrs = {
      subscription_status: status.to_s,
      current_period_end: current_period_end,
      cancel_at_period_end: !!cancel_at_period_end,
      tier: still_paid ? :paid : :free,
      plan: still_paid ? new_plan : "free"
    }
    attrs[:stripe_subscription_id] = subscription_id if subscription_id.present?
    update!(attrs)
  end

  # Called when customer.subscription.deleted fires after a subscription ends.
  # Never downgrades a lifetime member (e.g. when Roe itself cancels their old
  # recurring subscription during a Lifetime upgrade).
  def cancel_subscription_locally!
    if lifetime?
      update!(stripe_subscription_id: nil, subscription_status: nil, current_period_end: nil, cancel_at_period_end: false)
    else
      update!(
        tier: :free,
        plan: "free",
        stripe_subscription_id: nil,
        subscription_status: "canceled",
        current_period_end: nil,
        cancel_at_period_end: false
      )
    end
  end

  # Check if member has a Stripe customer
  def stripe_customer?
    stripe_customer_id.present?
  end

  # Get Stripe customer (if exists)
  def stripe_customer
    return nil unless stripe_customer?

    @stripe_customer ||= Stripe::Customer.retrieve(stripe_customer_id, StripeConfig.request_options)
  rescue Stripe::InvalidRequestError
    nil
  end

  # The hosted Stripe receipt for this member's payment, fetched live. The URL
  # lives on the Charge, not the PaymentIntent, so we expand latest_charge in
  # one call. Not stored: it always reflects the current charge (refunds etc.)
  # and keeps no Stripe data in Roe. Any Stripe hiccup returns nil so the
  # account page degrades to "Receipt emailed by Stripe" rather than 500-ing.
  def stripe_receipt_url
    return nil if stripe_payment_intent_id.blank?

    pi = Stripe::PaymentIntent.retrieve(
      { id: stripe_payment_intent_id, expand: [ "latest_charge" ] },
      StripeConfig.request_options
    )
    pi.latest_charge&.receipt_url
  rescue Stripe::StripeError => e
    Rails.logger.warn "[Member##{id}] receipt lookup failed: #{e.class} #{e.message}"
    nil
  end

  def generate_email_confirmation_token!
    update!(
      email_confirmation_token: self.class.generate_password,
      email_confirmation_sent_at: Time.current
    )
  end

  def confirm_email!(token)
    return false unless email_confirmation_token == token
    return false if email_confirmation_expired?

    transaction do
      update!(
        email: pending_email,
        pending_email: nil,
        email_confirmation_token: nil,
        email_confirmation_sent_at: nil
      )
    end

    true
  end

  def email_confirmation_expired?
    return false unless email_confirmation_sent_at
    email_confirmation_sent_at < 24.hours.ago
  end

  def unsubscribe_from_newsletter!
    update!(newsletter_status: "unsubscribed")
  end

  # NEWSLETTER

  def newsletter_subscribed?
    newsletter_status_subscribed?
  end

  def newsletter_unsubscribed?
    newsletter_status_unsubscribed?
  end

  def unsubscribe_from_newsletter!
    update!(newsletter_status: :unsubscribed)
  end

  def resubscribe_to_newsletter!
    update!(newsletter_status: :subscribed)
  end

  private

  def format_money(cents, currency) = MemberPayments.money(cents, currency)

  def generate_memorable_token
    self.access_token ||= SecureRandom.urlsafe_base64(32)
  end

  def set_subscribed_at
    self.subscribed_at ||= Time.current
  end

  def pending_email_not_taken
    return if pending_email.blank?

    if Member.where.not(id: id).exists?(email: pending_email)
      errors.add(:pending_email, "is already taken")
    end
  end
end
