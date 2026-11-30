# An address visitors asked for that didn't exist: the 404 list in the admin
# (Admin::NotFoundHitsController), where each one can become a redirect.
#
# Recorded only when the visitor got the site's 404 page (render_not_found):
# never for files, feeds or the admin. Probes for software the site doesn't
# run (/wp-login.php, /.env, …) and scanners are left out entirely, not
# hidden. Search engines asking for an old address are kept: that's how an
# owner learns an old page is still in search results.
#
# Kept to LIMIT rows: past that, the least-asked-for, longest-unseen go first.
class NotFoundHit < ApplicationRecord
  LIMIT = 1000
  PATH_MAX = 500
  REFERRER_MAX = 300

  # Paths no visitor to this site would follow: probes for other software.
  PROBE = %r{
    \.(?:php\d?|aspx?|jsp|cgi|pl|env|ini|sql|bak|old|swp|log|git)(?:/|\z) |
    /(?:wp-|wordpress/|xmlrpc|cgi-bin/|phpmyadmin|pma/|\.git|\.env|\.aws|\.ssh|\.svn|\.hg|\.vscode|\.idea|vendor/phpunit|actuator/|autodiscover/|owa/|boaform/|hnap1)
  }xi

  # User agents of scanners and scripts, not people or search engines.
  SCANNER = /curl|wget|python-requests|python-urllib|aiohttp|go-http-client|okhttp|libwww|zgrab|masscan|nmap|nikto|sqlmap|nuclei|httpx|censys|expanse|scanner/i

  scope :listed, -> { where(ignored_at: nil) }

  # What the 404 list shows: not ignored, and not redirected. A redirected
  # address is kept (not deleted) so the list can say its 404s were dealt
  # with; it can't 404 again while the rule is there, and shows up again if
  # the rule is taken out of redirects.yml.
  def self.waiting
    redirected = redirected_paths
    listed.order(hits: :desc, last_seen_at: :desc).reject { |hit| redirected.include?(hit.path) }
  end

  # How many addresses on the list now have a redirect.
  def self.redirected_count
    redirected = redirected_paths
    listed.pluck(:path).count { |path| redirected.include?(path) }
  end

  # Rules in redirects.yml, and items' own old addresses (redirect_from:).
  def self.redirected_paths
    (RedirectManager.rules.keys.map { |from| from.to_s.chomp("/") } + RedirectFrom.paths).to_set
  end

  # The dashboard's count: addresses on the list visited in the last 30 days,
  # so ones nobody asks for any more don't keep it amber.
  def self.recent_count(since: 30.days.ago)
    waiting.count { |hit| hit.last_seen_at >= since }
  end

  def self.record!(path, referrer: nil, user_agent: nil)
    path = path.to_s.split("?", 2).first.to_s.chomp("/")
    path = "/" if path.empty?
    return if ignorable?(path, user_agent)

    now = Time.current
    referrer = clean_referrer(referrer)
    upsert(
      { path: path.first(PATH_MAX), hits: 1, referrer: referrer, first_seen_at: now, last_seen_at: now },
      unique_by: :path,
      on_duplicate: Arel.sql("hits = hits + 1, last_seen_at = excluded.last_seen_at, " \
                             "referrer = COALESCE(excluded.referrer, not_found_hits.referrer)")
    )
    trim! if count > LIMIT
  rescue StandardError => e
    # Recording is a nicety; the 404 page must not fail because of it.
    Rails.logger.warn("[NotFoundHit] #{e.class}: #{e.message}")
    nil
  end

  def self.ignorable?(path, user_agent)
    return true if user_agent.to_s.strip.empty? || user_agent.to_s.match?(SCANNER)

    path.match?(PROBE)
  end

  def self.clean_referrer(referrer)
    value = referrer.to_s.strip.split("?", 2).first.to_s
    value.presence&.first(REFERRER_MAX)
  end

  def self.trim!
    keep = order(hits: :desc, last_seen_at: :desc).limit(LIMIT).select(:id)
    where.not(id: keep).delete_all
  end
end
