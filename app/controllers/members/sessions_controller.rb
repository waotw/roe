module Members
  class SessionsController < BaseController
    include RateLimited

    skip_before_action :set_current_member, only: [ :new, :create, :signin_with_token ]
    before_action :redirect_if_signed_in, only: [ :new, :create ]

    # Counted per address, not per IP. Flooding one person's inbox is abuse of
    # that address; an IP limit here would punish everyone behind a shared
    # connection — an office, a campus, a whole mobile network — for something
    # one of them did.
    #
    # And hitting it doesn't refuse the sign-in. It stops sending another email
    # and says one is already on its way, which is true and is what someone
    # clicking twice needed to hear. Nobody is turned away.
    limit_requests :magic_link, only: :create, with: -> { link_already_sent }

    # Token guessing. Nothing narrower than the IP to key on here, and a guess
    # is cheap, so the allowance is high enough that a person following links
    # from their own inbox will never see it.
    limit_requests :token, only: :signin_with_token, with: -> {
      redirect_to root_path, alert: "Too many sign-in attempts. Try again shortly."
    }

    def new
      # Render sign in form
    end

    def create
      # Password mode (email off): no magic link to send — authenticate the
      # email + password here and sign in directly.
      return create_with_password if SiteFeature.member_passwords_enabled?

      member = Member.find_by(email: params[:member][:email])

      # A paid-only sign-up whose payment never came through. "No account
      # found" would be wrong, and they can't sign in until they've paid.
      return redirect_pending_payment if member&.status_pending?

      if member&.active?
        member.regenerate_token!

        # Send magic link email immediately (no .deliver_now needed)
        result = MemberMailer.magic_link(member)

        # Nothing was sent — almost always a site with members turned on and no
        # email configured. Say so rather than sending someone to watch an inbox
        # for a link that was never going to arrive. Deliberately vague: what's
        # broken is the site owner's to fix, and the visitor can't act on it.
        if result.is_a?(Hash) && result[:success] == false
          # Redirect rather than render: the sign-in form is a Page, and a site
          # that hasn't got one would blow up on the template instead of showing
          # the message.
          redirect_to "/sign-in", alert: "We couldn't send the sign-in email. Please contact the site owner and let them know."
        else
          redirect_to_check_email
        end
      else
        flash.now[:alert] = "No account found with that email"
        @page = SystemPages.find("signin")
        render "pages/show", status: :unprocessable_entity
      end
    end

    # Email-off sign-in: match the password against the member's digest. A
    # single generic error for both "no such member" and "wrong password" so
    # the form never reveals which emails have accounts.
    def create_with_password
      member = Member.find_by(email: params.dig(:member, :email).to_s.strip.downcase)
      password = params.dig(:member, :password).to_s

      if member&.active? && member.password_digest.present? && member.authenticate(password)
        session[:member_id] = member.id
        session[:member_seen_at] = Time.current.to_i
        # Back to the members-only page that sent them to sign in, if any.
        redirect_to_stored_location_or root_path, notice: "Signed in successfully"
      elsif member&.status_pending? && member.password_digest.present? && member.authenticate(password)
        # Only after the password matches, so the form still never reveals
        # which emails have accounts.
        redirect_pending_payment
      else
        flash.now[:alert] = "Incorrect email or password"
        @page = SystemPages.find("signin")
        render "pages/show", status: :unprocessable_entity
      end
    end

    def destroy
      session.delete(:member_id)
      redirect_to root_path, notice: "Signed out successfully"
    end

    # Send them to sign up, which is how they finish: signing up again with
    # the same email picks up the pending account and goes to payment. Falls
    # back to the sign-in page on a site without a sign-up page. A redirect,
    # not a render, like the failed-send message above: a missing page would
    # otherwise blow up on the template.
    def redirect_pending_payment
      signup = SystemPages.find("signup")
      redirect_to signup ? signup.public_url : SystemPages.path("signin", fallback: "/sign-in"),
                  alert: "This account isn't active, the payment hasn't gone through yet. " \
                         "Sign up again with the same email to finish."
    end

    # Same destination as a successful send — from the reader's side nothing has
    # gone wrong, and a link really is waiting for them.
    def link_already_sent
      redirect_to_check_email(notice: "We've already sent a sign-in link — check your email, including spam.")
    end

    def redirect_to_check_email(notice: nil)
      page = SystemPages.find("check-email")
      if page
        redirect_to page.public_url, notice: notice
      else
        redirect_to root_path, notice: notice || "Check your email for a sign-in link!"
      end
    end

    def signin_with_token
      member = Member.find_by_sign_in_token(params[:token])

      if member&.active?
        # Rotate access_token immediately so this signed link can only be used
        # once (and any older outstanding sign-in links for this member stop
        # working too).
        member.regenerate_token!
        session[:member_id] = member.id
        session[:member_seen_at] = Time.current.to_i
        # Back to the members-only page that sent them to sign in, if any.
        redirect_to_stored_location_or root_path, notice: "Signed in successfully"
      else
        redirect_to signin_path, alert: "Invalid or expired link"
      end
    end

    private

    def redirect_if_signed_in
      redirect_to account_path if member_signed_in?
    end
  end
end
