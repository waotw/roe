class MemberMailer
  class << self
    def magic_link(member)
      site_name = SiteConfig.get("title") || "the site"
      signin_url = Rails.application.routes.url_helpers.token_signin_url(
        member.generate_sign_in_token,
        host: site_url
      )

      html_body = EmailRenderer.render("magic_link", {
        member_name: member.name || "there",
        member_email: member.email,
        magic_link: signin_url,
        site_name: site_name
      })

      # Printed in development so the link is usable from the terminal when
      # there's no browser to open — a remote box, or a preview turned off.
      Rails.logger.info "🔑 Magic link for #{member.email}: #{signin_url}" if Rails.env.development?

      send_email(
        to: member.email,
        to_name: member.name || member.email,
        subject: "Sign in to #{site_name}",
        html_content: html_body
      )
    end

    def email_confirmation(member)
      return skipped_result if email_off?

      site_name = SiteConfig.get("title") || "the site"
      confirmation_url = Rails.application.routes.url_helpers.confirm_email_url(
        token: member.email_confirmation_token,
        host: site_url
      )

      html_body = EmailRenderer.render("email_confirmation", {
        member_name: member.name || "there",
        member_email: member.pending_email,
        confirmation_url: confirmation_url,
        site_name: site_name
      })

      send_email(
        to: member.pending_email,
        to_name: member.name || member.email,
        subject: "Confirm your email address",
        html_content: html_body
      )
    end

    def welcome(member)
      return skipped_result if email_off?
      return skipped_result("template disabled") if template_disabled?("welcome")

      site_name = SiteConfig.get("title") || "the site"

      html_body = EmailRenderer.render("welcome", {
        member_name: member.name || "there",
        member_email: member.email,
        site_name: site_name
      })

      send_email(
        to: member.email,
        to_name: member.name || member.email,
        subject: "Welcome to #{site_name}!",
        html_content: html_body
      )
    end

    def upgrade_success(member, password)
      return skipped_result if email_off?
      return skipped_result("template disabled") if template_disabled?("upgrade_success")

      site_name = SiteConfig.get("title") || "the site"
      account_url = Rails.application.routes.url_helpers.account_url(host: site_url)

      html_body = EmailRenderer.render("upgrade_success", {
        member_name: member.name || "there",
        member_email: member.email,
        password: password,
        site_name: site_name,
        account_url: account_url
      })

      send_email(
        to: member.email,
        to_name: member.name || member.email,
        subject: "Your #{site_name} membership is active!",
        html_content: html_body
      )
    end

    # A password invite for a member who hasn't signed in yet — imported or
    # admin-created. The copy is first-access ("you have an account, here's
    # your password"), not a migration notice, so it suits members who never
    # used email sign-in. Temp password the member resets after signing in;
    # its own editable template (emails/invite.md).
    def invite(member, temp_password)
      site_name = SiteConfig.get("title") || "the site"
      signin_url = Rails.application.routes.url_helpers.signin_url(host: site_url)

      html_body = EmailRenderer.render("invite", {
        member_name: member.name || "there",
        member_email: member.email,
        temp_password: temp_password,
        signin_url: signin_url,
        site_name: site_name
      })

      send_email(
        to: member.email,
        to_name: member.name || member.email,
        subject: "Your account on #{site_name}",
        html_content: html_body
      )
    end

    def email_changed(member, old_email)
      return skipped_result if email_off?
      return skipped_result("template disabled") if template_disabled?("email_changed")

      site_name = SiteConfig.get("title") || "the site"

      html_body = EmailRenderer.render("email_changed", {
        member_name: member.name || "there",
        new_email: member.email,
        old_email: old_email,
        site_name: site_name
      })

      # Send to BOTH old and new email for security
      [ old_email, member.email ].each do |email|
        send_email(
          to: email,
          to_name: member.name || email,
          subject: "Your #{site_name} email has been changed",
          html_content: html_body
        )
      end
    end

    def membership_cancelled(member)
      return skipped_result if email_off?
      return skipped_result("template disabled") if template_disabled?("membership_cancelled")

      site_name = SiteConfig.get("title") || "the site"

      html_body = EmailRenderer.render("membership_cancelled", {
        member_name: member.name || "there",
        member_email: member.email,
        site_name: site_name
      })

      send_email(
        to: member.email,
        to_name: member.name || member.email,
        subject: "Your #{site_name} membership has been cancelled",
        html_content: html_body
      )
    end

    def payment_failed(member)
      return skipped_result if email_off?
      return skipped_result("template disabled") if template_disabled?("payment_failed")

      site_name = SiteConfig.get("title") || "the site"
      update_payment_url = Rails.application.routes.url_helpers.account_url(host: site_url)

      html_body = EmailRenderer.render("payment_failed", {
        member_name: member.name || "there",
        member_email: member.email,
        update_payment_url: update_payment_url,
        site_name: site_name
      })

      send_email(
        to: member.email,
        to_name: member.name || member.email,
        subject: "Payment failed for your #{site_name} membership",
        html_content: html_body
      )
    end

    def account_deletion(member)
      return skipped_result if email_off?
      return skipped_result("template disabled") if template_disabled?("account_deletion")

      site_name = SiteConfig.get("title") || "the site"

      html_body = EmailRenderer.render("account_deletion", {
        member_name: member.name || "there",
        member_email: member.email,
        site_name: site_name
      })

      send_email(
        to: member.email,
        to_name: member.name || member.email,
        subject: "Your #{site_name} account has been deleted",
        html_content: html_body
      )
    end

    private

    # The 7 non-login notifications (welcome, receipts, cancellation, etc.) are
    # courtesy mail, not a login path. With email off the site has no mailer, so
    # they must become clean no-ops rather than falling through to the fallback,
    # which reports success and delivers nothing. magic_link and invite are NOT
    # guarded — they're deliberate sends an operator triggers while email still
    # works. Returns a skipped result so callers that inspect :success don't
    # mistake a no-op for a real send.
    def email_off?
      !SiteFeature.email_feature_enabled?
    end

    def template_disabled?(template_name)
      !EmailRenderer.enabled?(template_name)
    end

    def skipped_result(reason = "email feature disabled")
      { success: false, skipped: true, reason: reason }
    end

    def send_email(to:, to_name:, subject:, html_content:)
      Rails.logger.info "🔍 Attempting to send email to #{to}"
      Rails.logger.info "📧 Subject: #{subject}"

      postmark_config = PostmarkConfig.current
      postmark_configured = PostmarkConfig.exists? && PostmarkConfig.current.connected?

      if postmark_configured
        result = PostmarkService.send_transactional_email(
          to_email: to,
          to_name: to_name,
          subject: subject,
          html_content: html_content,
          tag: "member-email"
        )

        Rails.logger.info "📬 Result: #{result.inspect}"

        if result[:success]
          Rails.logger.info "✉️  Sent '#{subject}' to #{to} (Message ID: #{result[:message_id]})"
          # A send got through, so the account isn't approval-restricted anymore
          # (or never was). Drop any stale pending-approval flag.
          postmark_config.clear_account_pending_approval!
        else
          Rails.logger.error "❌ Failed to send email to #{to}: #{result[:error]}"

          # A rejected From address isn't a transient failure — every send will
          # fail the same way until the address is verified with Postmark. Record
          # it so the settings pages can say so, rather than leaving the only
          # trace in a log the person who tried can't read.
          if result[:error_code].to_i == PostmarkConfig::SENDER_NOT_VERIFIED
            postmark_config.record_sender_rejection!(result[:error])
          end

          # Account pending approval (412): Postmark only allows same-domain
          # recipients until it approves the account, so a member on an outside
          # domain gets an opaque failure. Record it so the operator sees the
          # real reason on the Postmark settings page instead of the member
          # hitting a dead end. See PostmarkConfig#account_pending_approval?.
          if result[:error_code].to_i == PostmarkConfig::ACCOUNT_PENDING_APPROVAL
            postmark_config.record_account_pending_approval!(result[:error])
          end
        end

        # Postmark took it, but a sandbox server records without delivering and
        # a live one delivers somewhere you aren't. letter_opener is already the
        # development delivery method — it just never fired here, because it
        # sits on the fallback path a configured Postmark skips. Hand it a copy
        # so the mail opens locally with a working link, while the real request
        # still goes to Postmark and shows up in Activity.
        preview_locally(to: to, subject: subject, html_content: html_content)

        result
      else
        # Postmark not configured — fall back to Rails ActionMailer.
        Rails.logger.info "📬 Postmark not configured, falling back to ActionMailer"
        deliver_via_fallback(to: to, subject: subject, html_content: html_content)
      end
    end

    # ActionMailer is a real delivery path in development, where letter_opener
    # catches the mail and the sign-in link is right there. In production it's
    # SMTP against settings nobody filled in — localhost:25, which isn't there —
    # and Rails raises delivery errors by default. That exception had nothing
    # catching it, so a members site with no Postmark token answered sign-in
    # with a 500.
    #
    # Now it degrades instead: the page still works, the log says what's wrong,
    # and the result says the mail didn't go rather than claiming it did.
    def deliver_via_fallback(to:, subject:, html_content:)
      FallbackMailer.generic(to: to, subject: subject, html_content: html_content).deliver_now
      { success: true, fallback: true }
    rescue FallbackMailer::MissingSenderError => e
      Rails.logger.error "❌ #{e.message} ('#{subject}' to #{to} was not sent.)"
      { success: false, fallback: true, error: e.message }
    rescue StandardError => e
      Rails.logger.error "❌ No email delivery configured — '#{subject}' to #{to} was not sent " \
                         "(#{e.class}: #{e.message}). Add a Postmark token in Settings → Email."
      { success: false, fallback: true, error: "Email delivery isn't configured" }
    end

    # Development only, and never allowed to affect the send. ROE_EMAIL_PREVIEW=0
    # turns it off for anyone who'd rather not have a browser tab per email.
    def preview_locally(to:, subject:, html_content:)
      return unless Rails.env.development?
      return if ENV["ROE_EMAIL_PREVIEW"] == "0"

      FallbackMailer.generic(to: to, subject: subject, html_content: html_content).deliver_now
    rescue StandardError => e
      Rails.logger.debug "[MemberMailer] local preview skipped: #{e.class} #{e.message}"
    end

    def site_url
      SiteConfig.site_url
    end
  end
end
