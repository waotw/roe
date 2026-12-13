require "cgi"

# An address visitors asked for that didn't exist: the 404 list in the admin
# (Admin::NotFoundHitsController), where each one can become a redirect.
#
# Recorded only when the visitor got the site's 404 page (render_not_found):
# never for files, feeds or the admin. Probes for software the site doesn't
# run (/wp-login.php, /.env, …) and scanners are left out entirely, not
# hidden. Broader automated noise (dotfiles, framework debug routes, cloud
# credential probes) is recorded so it can be inspected via the "Noise, spam,
# bots" toggle on Admin → 404s, hidden by default, and evicted first at LIMIT.
# Search engines asking for an old address are kept: that's how an owner learns
# an old page is still in search results.
#
# Kept to LIMIT rows: past that, noise goes first, then the least-asked-for,
# longest-unseen.
class NotFoundHit < ApplicationRecord
  LIMIT = 1000
  PATH_MAX = 500
  REFERRER_MAX = 300

  # Paths no visitor to this site would follow: probes for other software.
  PROBE = %r{
    \.(?:php\d?|aspx?|jsp|cgi|pl|env|ini|sql|bak|old|swp|log|git)(?:/|\z) |
    /(?:wp-|wordpress/|xmlrpc|cgi-bin/|phpmyadmin|pma/|\.git|\.env|\.aws|\.ssh|\.svn|\.hg|\.vscode|\.idea|vendor/phpunit|actuator/|autodiscover/|owa/|boaform/|hnap1)
  }xi

  # Broader automated bot/scanner probes: recorded so an owner can inspect
  # them if curious, but hidden from the main 404 list and dashboard count.
  NOISE = %r{
    (?:/|\A)\.[^/] |
    \A/_ |
    \A/(?:
      cgi-bin | wordpress | phpinfo | livewire | telescope | horizon | umbraco |
      mini-profiler-resources | opcache-status | php-opcache-status |
      server-status | nginx[-_]status | loki | graphql | api-docs |
      requestlogs | service-discovery | debug-kit | configprops | healthz |
      metrics | monitoring | mcp | sse | parseable-env-secret |
      svs-path-check-nonexistent | two-factor-challenge | onboarding |
      aws | s3 | bedrock | proc/self |
      latest/meta-data | root | ~ | pools/default | v2/keys |
      storage/(?:sessions|framework) | internal/(?:config|secrets) |
      api | debug | actions/debug | web/debug | frontend/web/debug |
      json/reply | server/info | model/info | config/credentials |
      auth/(?:login|register) | email/verify | password/reset | forgot-password |
      CVS | error_log | authorized_keys | id_rsa | DEADJOE |
      Gemfile | Dockerfile | Makefile | Procfile | Rakefile | Guardfile |
      Vagrantfile | Pipfile | Cakefile | Jakefile | Rexfile
    )(?:/|\z) |
    \A/(?:aws|bedrock)[-_] |
    \A/(?:backup|backups|config|configs|credentials|secrets|env)\z |
    /livewire/update\z
  }xi

  # User agents of scanners and scripts, not people or search engines.
  SCANNER = /curl|wget|python-requests|python-urllib|aiohttp|go-http-client|okhttp|libwww|zgrab|masscan|nmap|nikto|sqlmap|nuclei|httpx|censys|expanse|scanner/i

  scope :listed, -> { where(ignored_at: nil) }

  # What the 404 list shows: not ignored, not redirected, and (by default)
  # without automated bot/scanner noise. A redirected address is kept (not
  # deleted) so the list can say its 404s were dealt with; it can't 404 again
  # while the rule is there, and shows up again if the rule is taken out of
  # redirects.yml.
  def self.waiting(include_noise: false)
    redirected = redirected_paths
    hits = listed.order(hits: :desc, last_seen_at: :desc).reject { |hit| redirected.include?(hit.path) }
    include_noise ? hits : hits.reject(&:noise?)
  end

  # How many unredirected, unignored hits look like automated bot/scanner noise.
  def self.noise_count
    redirected = redirected_paths
    listed.pluck(:path).count { |path| !redirected.include?(path) && noise?(path) }
  end

  def self.noise?(path)
    raw = path.to_s
    decoded = begin
      CGI.unescape(raw)
    rescue StandardError
      raw
    end
    raw.match?(PROBE) || decoded.match?(PROBE) || raw.match?(NOISE) || decoded.match?(NOISE)
  end

  def noise?
    self.class.noise?(path)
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
    rows = order(hits: :desc, last_seen_at: :desc).pluck(:id, :path)
    real_ids, noise_ids = rows.partition { |(_, path)| !noise?(path) }.map { |group| group.map(&:first) }
    keep_ids = (real_ids + noise_ids).first(LIMIT)
    where.not(id: keep_ids).delete_all
  end
end
