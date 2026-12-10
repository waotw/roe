# Local-only live-reload fingerprint for signed-in admins.
# Polled by site.html.erb in development to hot-swap theme CSS or reload when
# site JS or media files change on disk. Markdown saves are intentionally left
# to the editor's live preview channel.
class Admin::LiveReloadController < Admin::BaseController
  def fingerprint
    return head :not_found unless Rails.env.development? || Rails.env.test?

    payload = {
      css: dir_stamp(File.join(RoeSitePaths::SITE_PATH, "theme")),
      assets: [
        dir_stamp(File.join(RoeSitePaths::SITE_PATH, "javascript")),
        dir_stamp(File.join(RoeSitePaths::SITE_PATH, "media"))
      ].join(":")
    }

    if stale?(etag: payload, public: false)
      render json: payload
    end
  end

  private

  def dir_stamp(dir)
    return "0:0" unless Dir.exist?(dir)

    count = 0
    newest = 0.0
    Dir.glob(File.join(dir, "**", "*")).each do |path|
      next unless File.file?(path)

      count += 1
      mtime = File.mtime(path).to_f
      newest = mtime if mtime > newest
    end
    "#{count}:#{newest.round(3)}"
  rescue SystemCallError
    "0:0"
  end
end
