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
        dir_stamp(File.join(RoeSitePaths::SITE_PATH, "media")),
        dir_stamp(File.join(RoeSitePaths::SITE_PATH, "system", "assets"))
      ].join(":")
    }

    if stale?(etag: payload, public: false)
      render json: payload
    end
  end

  private

  def dir_stamp(dir)
    return "0:0:0" unless Dir.exist?(dir)

    count = 0
    newest = 0.0
    total_bytes = 0
    mtime_sum = 0
    Dir.glob(File.join(dir, "**", "*")).each do |path|
      next unless File.file?(path)

      stat = File.stat(path)
      count += 1
      mtime = stat.mtime.to_f
      newest = mtime if mtime > newest
      total_bytes += stat.size
      mtime_sum += stat.mtime.to_i
    end
    "#{count}:#{newest.round(3)}:#{total_bytes}:#{mtime_sum}"
  rescue SystemCallError
    "0:0:0"
  end
end
