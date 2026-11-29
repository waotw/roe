module SiteSync
  # Combines the two sides' redirects.yml after a sync.
  #
  # The file is tracked like any other (a rule changed on either side shows
  # as a change to sync) but never pushed, pulled or flagged as a conflict
  # (Ledger::MERGED_PATHS): this merge carries it instead.
  #
  # Rules are added on both sides: renames write one wherever the rename
  # happens, and ADD REDIRECT on the 404 list writes one on live, where
  # visitors are. Copied as a whole file, a rule added on each side made
  # redirects.yml a conflict, and keeping one side lost the other's rule. So
  # its rules are merged, the way SiteSync::TagMerge merges the tag list.
  #
  # Against the rules both sides agreed at the last sync (.redirects-synced.json,
  # kept by the writing computer and never copied), rule by rule (by the old
  # address):
  #   - the same on both sides          → kept
  #   - changed on one side only        → that side's version
  #   - changed differently on both     → this computer's version
  #   - on one side, not before         → added there, kept
  #   - on one side, there before       → deleted on the other side, dropped
  # With no record yet (the first sync with this), every rule on either side
  # is kept, this computer's version first. Afterwards chains are flattened
  # (A → B on one side and B → C on the other becomes A → C) and a rule
  # pointing at itself is dropped. Order is kept, this computer's rules first:
  # the first matching rule wins, so a wildcard stays below the rules it was
  # written below.
  #
  # Runs only on the side that calls the peer. A live site on an older Roe
  # has no redirects endpoint; the merge is skipped until live is deployed.
  class RedirectMerge
    BASE_FILENAME = ".redirects-synced.json"
    MAX_HOPS = 10

    def self.run! = new.run!

    # Each side and the base: { "/from" => { "to" => "/to", "status" => 301 } }.
    def self.merge(local, peer, base)
      local = clean(local)
      peer = clean(peer)
      base = base.nil? ? nil : clean(base)

      merged = {}
      (local.keys | peer.keys).each do |from|
        mine, theirs = local[from], peer[from]
        rule =
          if base.nil? then mine || theirs
          elsif mine && theirs then (mine == base[from] ? theirs : mine)
          elsif base.key?(from) then nil
          else mine || theirs
          end
        merged[from] = rule if rule
      end
      flatten(merged)
    end

    # Rules in one shape: string targets become { "to", "status" }, blanks go.
    def self.clean(rules)
      return {} unless rules.is_a?(Hash)

      rules.each_with_object({}) do |(from, value), out|
        to, status = value.is_a?(Hash) ? [ value["to"], value["status"] ] : [ value, nil ]
        next if from.to_s.strip.empty? || to.to_s.strip.empty?

        out[from.to_s] = { "to" => to.to_s, "status" => (status || 301).to_i }
      end
    end

    def self.flatten(rules)
      rules.each_with_object({}) do |(from, rule), out|
        to = rule["to"]
        seen = [ from ]
        MAX_HOPS.times do
          following = rules[to] || rules[to.chomp("/")]
          break unless following && !from.end_with?("/*") && !seen.include?(to)

          seen << to
          to = following["to"]
        end
        next if to.chomp("/") == from.chomp("/")

        out[from] = rule.merge("to" => to)
      end
    end

    def run!
      return false unless Exchange.can_call_peer?

      peer = fetch
      return false if peer.nil?

      merged = self.class.merge(RedirectManager.rules, peer, base)
      # Both sides write the same rules the same way, so the two files end
      # byte for byte the same (the sync then reads them as agreed). Each
      # write is skipped when the file already holds exactly that.
      RedirectManager.replace!(merged)
      return false unless send_to_peer(merged)

      save_base(merged)
      true
    rescue => e
      Rails.logger.warn "[SiteSync::RedirectMerge] skipped: #{e.class} #{e.message}"
      false
    end

    def base
      path = base_path
      return nil unless File.exist?(path)

      JSON.parse(File.read(path))["redirects"]
    rescue JSON::ParserError
      nil
    end

    private

    def fetch
      response = call({})
      return nil unless response.is_a?(Net::HTTPSuccess)

      JSON.parse(response.body)["redirects"]
    end

    def send_to_peer(rules)
      call({ set: rules }).is_a?(Net::HTTPSuccess)
    end

    def call(body)
      uri = URI.parse(File.join(Exchange.peer_url, "/api/site_sync/redirects"))
      Exchange.post_to_peer(uri, body.to_json)
    end

    def save_base(rules)
      File.write(base_path, JSON.generate({ redirects: rules }))
    end

    def base_path = File.join(RoeSitePaths::SITE_PATH, BASE_FILENAME)
  end
end
