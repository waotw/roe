class FallbackMailer < ApplicationMailer
  class MissingSenderError < StandardError; end

  default from: -> {
    SiteConfig.get("author_email").presence ||
      raise(MissingSenderError, "Set author_email in Settings → General before sending member email.")
  }

  def generic(to:, subject:, html_content:)
    mail(
      to: to,
      subject: subject
    ) do |format|
      format.html { render html: html_content.html_safe }
    end
  end
end
