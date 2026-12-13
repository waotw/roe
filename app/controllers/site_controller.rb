class SiteController < ApplicationController
  skip_before_action :require_authentication
  layout "site"

  before_action :setup_theme_preview

  private

  # Check if user can view draft/unlisted content
  def check_draft_access!(item)
    return if item.published? || item.unlisted?
    return if authenticated? # Admins can see drafts

    raise ActiveRecord::RecordNotFound
  end

  # Check if user can access paid / lifetime content
  def check_paid_access!(item)
    return unless helpers.members_enabled?
    # Resolved, not the raw field — an episode inherits its show's audience.
    return unless HasAudience::RESTRICTED_AUDIENCES.include?(item.audience)

    # Admins can see all paid/lifetime content
    return if authenticated?

    # Check member access (handles both paid and lifetime-only)
    return if current_member&.can_access?(item)

    # Check if content has a paid_content form (acts as paywall)
    has_paywall_form = item.content.include?("for: paid_content")

    if has_paywall_form
      # Let the page load - content will be truncated at the form
      nil
    else
      # No form = redirect to upgrade page
      upgrade_page = Page.find_by("file_path LIKE ?", "%upgrade.md")
      upgrade_path = upgrade_page ? "/#{upgrade_page.url_name}" : "/upgrade"

      alert_msg = item.audience == "lifetime" ?
        "This content is exclusive to lifetime members" :
        "This content requires a paid membership"
      redirect_to upgrade_path, alert: alert_msg
    end
  end
end
