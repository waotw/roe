class ApplicationController < ActionController::Base
  include Authentication
  include MemberAuthentication

  # Only allow modern browsers supporting webp images, web push, badges, import maps, CSS nesting, and CSS :has.
  allow_browser versions: :modern

  layout "site"

  # Know whether an admin is signed in on every page, public ones included,
  # so a broken block's warning shows for them and nobody else
  # (HasMarkdownExtensions#show_block_warnings?).
  before_action :resume_session

  # Render 404 for RecordNotFound
  rescue_from ActiveRecord::RecordNotFound, with: :render_not_found

  # Redirect after a non-GET request with 303 See Other, not Rails' default 302.
  #
  # A 302 preserves the request method for everything except POST. So a PATCH
  # that gets refused and redirected is re-issued as a PATCH to wherever it was
  # sent — and if that route is also non-GET, it redirects again. A guard on
  # Admin::MembersController did exactly this: refusing a PATCH to a deleted
  # member redirected to the member page, which routes to #update, which the
  # same guard refused. The client got ERR_TOO_MANY_REDIRECTS instead of the
  # reason it was refused.
  #
  # It stayed hidden because Rails forms send POST with a _method field, and
  # 302 does downgrade POST to GET. Only a real PATCH or DELETE — fetch, curl,
  # an API client — loops.
  #
  # 303 says "the answer is elsewhere, go and GET it", which is what every one
  # of these redirects means. Turbo requires it after a non-GET too.
  #
  # Here rather than at 144 call sites across 29 controllers: one rule, no
  # chance of missing one, and it covers code not written yet. An explicit
  # status: on any individual redirect still wins.
  def redirect_to(options = {}, response_options = {})
    if !request.get? && !request.head? && !response_options.key?(:status)
      response_options[:status] = :see_other
    end

    super
  end

  private

  def setup_theme_preview
    if authenticated? && params[:preview_theme].present?
      @preview_mode = true
      @preview_id = "theme-#{params[:preview_theme]}"
    end
  end

  # The site's 404 page, in the site's theme: the page marked
  # `page_type: not_found` when there is one (SystemPages), else Roe's own
  # (errors/not_found). Still a 404, so search engines drop the address.
  # The admin, and anything not asking for a web page (an image, a feed, a
  # script), get a plain 404 instead.
  def render_not_found
    return render_plain_not_found if request.path.start_with?("/admin")

    # An item that lists this address in its redirect_from: (RedirectFrom).
    # Checked here, at the 404, so a live item at the address always wins.
    if (request.get? || request.head?) && (target = RedirectFrom.target_for(request.path, request.query_string))
      return redirect_to target, status: :moved_permanently
    end

    return render_plain_not_found if !request.format.html? || file_address?

    # Visits only: a HEAD is a check, not someone arriving at the page.
    NotFoundHit.record!(request.path, referrer: request.referer, user_agent: request.user_agent) if request.request_method == "GET"
    @page = not_found_page
    @page_heading = "Page not found" unless @page
    render "errors/not_found", layout: "site", status: :not_found, formats: [ :html ]
  rescue StandardError => e
    # A 404 must never become a 500: fall back to the plain one.
    Rails.logger.error("[404] #{e.class}: #{e.message}")
    self.response_body = nil
    render_plain_not_found
  end

  # `/wp-content/old.jpg`, `/favicon.ico`: a file, even when the browser's
  # Accept header reads as a web page. No need to draw a whole page for it.
  def file_address?
    ext = File.extname(request.path).downcase
    ext.present? && !%w[.html .htm].include?(ext)
  end

  def render_plain_not_found
    if request.format.html?
      render html: "<h1 style='font-family:sans-serif;padding:2rem'>404 &mdash; Page not found</h1>".html_safe,
             status: :not_found, layout: false
    else
      head :not_found
    end
  end

  def not_found_page
    page = SystemPages.find("not_found")
    page if page && (page.published? || page.unlisted?)
  end
end
