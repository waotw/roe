require "digest"

# Fragment cache for public-facing rendered content layouts (Markdown +
# Roe-anji cards, collections, galleries, product grids, wikilinks).
#
# Safety first: any write to a Post, Page, Product, Documentation, Medium,
# SiteConfig, or site/ file (via ContentWatcher) bumps the shared version token,
# so a page containing a Collection, Card, or Gallery referencing other items
# never serves stale output. Dynamic per-user or form-bearing pages bypass the
# cache completely (signed-in admins/members, previews, flashes, or pages with
# ```form / ```button blocks that embed per-session CSRF tokens).
class PublicRenderCache
  VERSION_CACHE_KEY = "public_render_cache:version".freeze
  KEY_PREFIX        = "public_render/v1".freeze

  @mutex = Mutex.new
  @seq   = 0

  def self.version
    return Current.public_cache_version if Current.public_cache_version.present?

    Current.public_cache_version = Rails.cache.fetch(VERSION_CACHE_KEY) { next_token }
  end

  def self.bump!
    token = next_token
    Rails.cache.write(VERSION_CACHE_KEY, token)
    Current.public_cache_version = token
  end

  def self.cacheable?(record, preview:, authenticated:, member:, flash_present:, page_context:)
    return false if preview || authenticated || member.present? || flash_present || page_context.present?
    return false if record.nil?
    return false if record.content.to_s.match?(/```(?:form|button)\b/)

    true
  end

  def self.key_for(record, query_string: nil)
    parts = [
      KEY_PREFIX,
      record.cache_key_with_version,
      version,
      file_stamp,
      Digest::SHA256.hexdigest(query_string.to_s)[0, 12]
    ]
    parts.join(":")
  end

  def self.file_stamp
    paths = [
      SiteConfig::SITE_FILE,
      SiteConfig::CONTENT_FILE
    ]
    layout_dir = File.join(RoeSitePaths::SITE_PATH, "layout", "content")
    paths.concat(Dir.glob(File.join(layout_dir, "*.txt"))) if Dir.exist?(layout_dir)

    paths.filter_map do |path|
      next unless File.exist?(path)
      stat = File.stat(path)
      "#{File.basename(path)}:#{stat.mtime.to_i}:#{stat.size}"
    end.join(",")
  end

  def self.next_token
    @mutex.synchronize do
      @seq += 1
      "#{Process.pid}-#{(Time.now.to_f * 1000).to_i}-#{@seq}"
    end
  end
  private_class_method :next_token
end
