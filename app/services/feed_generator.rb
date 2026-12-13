class FeedGenerator
  # Where PodcastConfigSeeder writes downloaded artwork, and what
  # /system/images/:filename serves.
  SYSTEM_IMAGE_DIR = File.join(RoeSitePaths::SITE_PATH, "system", "assets", "images").freeze

  attr_reader :posts, :format, :site_config, :podcast_config, :include_paid, :show_paid_teasers

  # media_token: a member's read credential, appended to enclosure URLs in a
  # private feed. Podcast apps fetch enclosures with no cookies, so a protected
  # file is only reachable if the URL carries its own proof. Nil for public
  # feeds, which never point at protected files anyway.
  def initialize(posts:, format: :rss, site_config: {}, podcast_config: nil, include_paid: false, show_paid_teasers: false, media_token: nil)
    @posts = posts
    @format = format.to_sym
    @site_config = default_site_config.merge(site_config)
    @podcast_config = podcast_config
    @include_paid = include_paid
    @show_paid_teasers = show_paid_teasers
    @media_token = media_token
  end

  def generate
    case format
    when :rss
      generate_rss
    when :atom
      generate_atom
    when :podcast
      generate_podcast_rss
    else
      raise ArgumentError, "Unsupported format: #{format}"
    end
  end

  def generate_rss
    require "rss"

    rss = RSS::Maker.make("2.0") do |maker|
      maker.channel.title = site_config[:title]
      maker.channel.link = site_config[:url]
      maker.channel.description = site_config[:description]
      maker.channel.updated = posts.first&.date&.to_time || Time.now
      maker.channel.managingEditor = site_config[:author] if site_config[:author].present?

      visible_posts.each do |post|
        maker.items.new_item do |item|
          item.title = post.title
          item.link = "#{site_config[:url]}/posts/#{post.url_name}"

          item.description = if post.excerpt.present?
            FieldText.plain(post.excerpt)
          else
            feed_description(post)
          end

          # The article itself. A reader shows this rather than the summary,
          # which is what makes a paid feed worth subscribing to.
          item.content_encoded = feed_item_content(post)

          item.pubDate = post.date.to_time if post.date
          item.author = post.author if post.author
          item.guid.content = "#{site_config[:url]}/posts/#{post.url_name}"
          item.guid.isPermaLink = true
        end
      end
    end

    rss.to_s
  end

  def generate_atom
    require "rss"

    feed = RSS::Maker.make("atom") do |maker|
      maker.channel.title = site_config[:title]
      maker.channel.link = site_config[:url]
      maker.channel.description = site_config[:description]
      maker.channel.updated = posts.first&.date&.to_time || Time.now
      maker.channel.author = site_config[:author]
      maker.channel.id = site_config[:url]

      visible_posts.each do |post|
        maker.items.new_item do |item|
          item.title = post.title
          item.link = "#{site_config[:url]}/posts/#{post.url_name}"

          item.description = if post.excerpt.present?
            FieldText.plain(post.excerpt)
          else
            feed_description(post)
          end

          # Atom's equivalent of content:encoded.
          item.content.content = feed_item_content(post)
          item.content.type = "html"

          item.updated = post.date.to_time if post.date
          item.author = post.author if post.author
          item.id = "#{site_config[:url]}/posts/#{post.url_name}"
        end
      end
    end

    feed.to_s
  end

  def filtered_episodes
    posts.select do |post|
      if HasAudience::RESTRICTED_AUDIENCES.include?(post.audience)
        # Include paid episodes when:
        #   - include_paid: rendering the private/full feed
        #   - show_paid_teasers: public feed where the site has opted to
        #     advertise paid episodes (title + excerpt + "subscribers only"
        #     blurb, no audio enclosure — handled in the item loop below)
        include_paid || show_paid_teasers
      else
        true
      end
    end
  end

  def generate_podcast_rss
    require "nokogiri"

    # A music release adds the Podcasting 2.0 namespace so apps that read it
    # can treat the feed as music rather than as a show. Only declared when
    # it's used — a podcast feed's XML is unchanged.
    music = podcast_config["medium"].to_s == "music"
    namespaces = {
      "version" => "2.0",
      "xmlns:itunes" => "http://www.itunes.com/dtds/podcast-1.0.dtd",
      "xmlns:content" => "http://purl.org/rss/1.0/modules/content/"
    }
    namespaces["xmlns:podcast"] = "https://podcastindex.org/namespace/1.0" if music

    builder = Nokogiri::XML::Builder.new(encoding: "UTF-8") do |xml|
      xml.rss(namespaces) do
        xml.channel do
          # Standard RSS elements
          xml.title podcast_config["title"]
          xml.link podcast_config["link"] || site_config[:url]
          xml.language podcast_config["language"] || "en"
          xml.copyright podcast_config["copyright"] || "© #{Time.now.year} #{podcast_config['author']}"
          xml.description podcast_config["description"]
          xml.lastBuildDate (posts.first&.date&.to_time || Time.now).rfc822

          # iTunes channel elements
          xml["itunes"].author podcast_config["author"]
          xml["itunes"].summary podcast_config["description"]
          xml["itunes"].explicit(truthy_flag?(podcast_config["explicit"]) ? "true" : "false")
          xml["itunes"].type(podcast_config["type"] || "episodic")

          # Music-only extras. Both are additive and in territory Apple and
          # Spotify ignore: <podcast:medium> is a foreign namespace, and plain
          # <category> is stock RSS 2.0 that podcast platforms don't read —
          # they use <itunes:category>, which is still "Music" above. The
          # genre would be rejected there, since Apple only accepts values
          # from its own fixed list.
          if music
            xml["podcast"].medium "music"
            xml.category podcast_config["genre"] if podcast_config["genre"].present?
          end

          # iTunes owner
          xml["itunes"].owner do
            xml["itunes"].name podcast_config["owner_name"] || podcast_config["author"]
            xml["itunes"].email podcast_config["email"]
          end

          # iTunes artwork — channel-level cover, always the original file.
          #
          # No variant. Apple wants a square JPEG or PNG between 1400 and 3000
          # pixels, and whoever set this artwork chose a file that meets that;
          # substituting a derived copy second-guesses them. Worse, variants
          # live under media/images/variants/, which Site Sync excludes and
          # ContentSync prunes — so a feed could advertise a URL that exists
          # when the feed renders and 404s when Apple fetches it days later.
          # Directories get their cover art from a URL they cache and re-check
          # rarely; a miss at the wrong moment is a show with no artwork.
          if podcast_config["artwork"].present?
            artwork_url = image_full_url(podcast_config["artwork"])
            xml["itunes"].image(href: artwork_url)
            xml.image do
              xml.url artwork_url
              xml.title podcast_config["title"]
              xml.link podcast_config["link"] || site_config[:url]
            end
          end

          # iTunes categories
          add_itunes_categories_xml(xml, podcast_config)

          # Episodes
          filtered_episodes.each do |post|
            is_paid = HasAudience::RESTRICTED_AUDIENCES.include?(post.audience)

            xml.item do
              xml.title post.title
              xml.link "#{site_config[:url]}/posts/#{post.url_name}"

              # For paid episodes in public feed (teasers): show excerpt only, no audio
              xml.description do
                if is_paid && show_paid_teasers
                  xml.cdata "<p><em>This episode is for paid subscribers only.</em></p>#{episode_summary(post)}"
                else
                  xml.cdata episode_content_html(post)
                end
              end

              xml.pubDate post.date.to_time.rfc822 if post.date

              # Immutable GUID
              xml.guid(post.metadata["guid"], isPermaLink: "false")

              # Audio enclosure — omit for paid episodes in public feed
              if post.metadata["audio"].present? && (!is_paid || include_paid)
                xml.enclosure(
                  url:    with_media_token(audio_full_url(post.metadata["audio"])),
                  length: audio_byte_length(post),
                  type:   audio_content_type(post)
                )
              end

              # iTunes episode elements
              xml["itunes"].title post.title
              xml["itunes"].author post.metadata["author"] || podcast_config["author"]

              # Summary: excerpt > subtitle > first sentence
              xml["itunes"].summary episode_summary(post)

              xml["itunes"].duration post.metadata["duration"] if post.metadata["duration"].present?
              xml["itunes"].explicit(truthy_flag?(post.metadata["explicit"]) ? "true" : "false")
              # Music has no episode_number — a track's place in the running
              # order is its track_number, which is the same idea. A podcast
              # episode never carries one, so the fallback can't misfire.
              # Apple Podcasts requires positive integers (e.g. 1, not "01"),
              # so parse leading-zero strings like "01" / "001" for the feed
              # while preserving the author's display string on the site.
              episode_number = post.metadata["episode_number"].presence || post.metadata["track_number"].presence
              episode_int = episode_number.to_s.strip.to_i
              xml["itunes"].episode episode_int if episode_number.present? && episode_int.positive?
              season_val = post.metadata["season"]
              season_int = season_val.to_s.strip.to_i
              xml["itunes"].season season_int if season_val.present? && season_int.positive?
              xml["itunes"].episodeType post.metadata["episode_type"] || "full"

              # Episode artwork (optional override). The original, same as the
              # channel art above — Apple applies the same size rules per
              # episode, and the same variant fragility applies.
              if post.metadata["image"].present?
                xml["itunes"].image(href: image_full_url(post.metadata["image"]))
              end
            end
          end
        end
      end
    end

    builder.to_xml
  end

  private

  def default_site_config
    {
      title: SiteConfig.get("title").presence || "My Site",
      description: SiteConfig.get("description").presence || "Latest posts and updates",
      url: SiteConfig.site_url.presence || "https://example.com",
      author: SiteConfig.get("author_name").presence || SiteConfig.get("author_email").presence || "Site Author"
    }
  end

  # Full rendered HTML for a feed item, cut at the paywall where one applies.
  #
  # Three cases:
  #   free post                    → everything
  #   paid post, token-gated feed  → everything (they've paid)
  #   paid post shown as a preview → up to the paywall gate, then a line saying
  #                                  where the rest is
  #
  # Without this, every RSS item carried a 200-character summary and nothing
  # else, so a paid feed gave subscribers the same list of links a free one did.
  # The item's content: the post's layout without the parts a reader shows
  # from the item's own fields (title, date, author) — see ContentLayout::Text.
  # Paid posts are still cut at the paywall; the cut is the body's alone.
  def feed_item_content(post)
    html = post.to_html(feed: true).to_s
    body =
      if post.audience != "paid" || include_paid
        gate_free_content(html)
      else
        preview_before_gate(html)
      end

    absolute_urls(ContentLayout::Text.new(post, mode: :feed, body_html: body).html)
  end

  # A feed reader shows an item away from the site, with nothing to resolve
  # `/posts/x` against (no page address, and these feeds set no xml:base), so
  # many readers left every internal link and image broken. Each href, src,
  # poster and srcset entry starting with a single `/` gets the site's
  # address. Full URLs, `//cdn…`, `#notes` and `mailto:` are left alone.
  def absolute_urls(html)
    base = site_config[:url].to_s.chomp("/")
    return html if base.empty? || html.blank?

    html.to_s
        .gsub(%r{\b(href|src|poster)=(["'])/(?!/)}) { "#{Regexp.last_match(1)}=#{Regexp.last_match(2)}#{base}/" }
        .gsub(/\bsrcset=(["'])([^"']*)\1/) do
          quote = Regexp.last_match(1)
          entries = Regexp.last_match(2).split(",").map { |entry| entry.strip.sub(%r{\A/(?!/)}, "#{base}/") }
          "srcset=#{quote}#{entries.join(', ')}#{quote}"
        end
  end

  # A free post can still carry a paywall block — the author may have written
  # one and then published to everyone. Drop the gate itself; keep the content.
  def gate_free_content(html)
    html.gsub(/<!-- PAID_CONTENT_GATE -->.*?<\/div>/m, "")
  end

  # Everything above the gate, plus a line pointing at the rest. When the post
  # has no gate there's nothing free to show, so the summary stands alone —
  # never the article.
  def preview_before_gate(html)
    free_part = html.include?("<!-- PAID_CONTENT_GATE -->") ? html.split("<!-- PAID_CONTENT_GATE -->").first : ""

    "#{free_part}<p><em>The rest of this is for paying members.</em></p>"
  end

  # Paid posts a public feed may advertise. Follows the same
  # `everyone.show_paid_content` setting collections use, so a site that would
  # rather not market to non-members turns it off in one place and every
  # surface agrees.
  def visible_posts
    return posts if include_paid || show_paid_teasers

    posts.reject { |post| post.respond_to?(:audience) && HasAudience::RESTRICTED_AUDIENCES.include?(post.audience) }
  end

  def feed_description(post)
    # Priority: subtitle > excerpt > first paragraph
    return FieldText.plain(post.subtitle) if post.subtitle.present?
    return FieldText.plain(post.excerpt) if post.excerpt.present?

    # Extract first paragraph from content
    clean_content = post.content
      .gsub(/```card\r?\n.*?```/m, "") # Remove card blocks
      .gsub(/```collection\r?\n.*?```/m, "") # Remove collection blocks

    # Convert to HTML
    html = Kramdown::Document.new(clean_content, input: "GFM").to_html

    # Extract first <p> tag content
    doc = Nokogiri::HTML.fragment(html)
    first_paragraph = doc.css("p").first&.text

    if first_paragraph.present?
      first_paragraph.squish.truncate(200)
    else
      # Fallback: strip all tags and truncate
      ActionController::Base.helpers.strip_tags(html).squish.truncate(200)
    end
  end

  def add_itunes_categories_xml(xml, config)
    # Primary category + its subcategories (if any).
    if config["category"].present?
      xml["itunes"].category(text: config["category"]) do
        normalize_subcategories(config["subcategory"]).first(2).each do |subcat|
          xml["itunes"].category(text: subcat)
        end
      end
    end

    # Secondary category. Two defensive checks: it must be present,
    # AND it must not be the same as the primary — otherwise we'd
    # emit two identical <itunes:category> tags, which is redundant
    # (and looks like a misconfiguration to anyone validating the feed).
    secondary = config["category_secondary"].to_s.strip
    if secondary.present? && secondary != config["category"].to_s.strip
      xml["itunes"].category(text: secondary) do
        normalize_subcategories(config["subcategory_secondary"]).first(2).each do |subcat|
          xml["itunes"].category(text: subcat)
        end
      end
    end
  end

  # Normalize a podcast.yml subcategory field into an Array of
  # non-blank strings. The field can arrive in two shapes:
  #
  #   - String (single value): "Personal Journals"
  #       Written by the podcast modal's format_yaml_field, which
  #       writes string values as plain strings.
  #   - Array (one or more values): ["Personal Journals", "Philosophy"]
  #       Written by the admin form's formToYaml (block style on
  #       disk; parsed back to Array by YAML.load), and how the
  #       iTunes spec models it conceptually.
  #
  # Without normalization here, single-string subcategories silently
  # drop out of the generated feed (the previous `is_a?(Array)` check
  # rejected them).
  def normalize_subcategories(raw)
    case raw
    when Array  then raw
    when String then raw.strip.empty? ? [] : [ raw.strip ]
    else             []
    end
  end

  def episode_description(post)
    # Priority: excerpt > subtitle > content snippet
    return FieldText.plain(post.excerpt) if post.excerpt.present?
    return FieldText.plain(post.subtitle) if post.subtitle.present?

    # Fallback: first paragraph or truncated content
    feed_description(post)
  end

  attr_reader :media_token

  # Appends the member's read token to a local /media/ URL. Remote URLs are
  # left alone — they aren't ours to authorize.
  def with_media_token(url)
    return url if media_token.blank?
    return url if url.to_s.match?(%r{\Ahttps?://}) && !url.to_s.include?("/media/")

    separator = url.include?("?") ? "&" : "?"
    "#{url}#{separator}token=#{CGI.escape(media_token)}"
  end

  def truthy_flag?(value)
    ActiveModel::Type::Boolean.new.cast(value) == true
  end

  def audio_full_url(audio_path)
    # An already-absolute URL (a referenced remote file, e.g. an episode
    # imported with remote audio) is the enclosure URL as-is. Prepending the
    # site URL would produce a broken https://mysite/https://host/… link — so
    # only local /media paths get the site URL prepended.
    return audio_path if audio_path.to_s.match?(%r{\Ahttps?://})

    clean_path = audio_path.start_with?("/") ? audio_path[1..-1] : audio_path
    "#{site_config[:url]}/#{clean_path}"
  end

  # Enclosure byte length. Prefer a stored `audio_bytes` (importers set this
  # from the source feed for remote audio Roe can't stat locally); otherwise
  # stat the local /media file; 0 when neither is available.
  def audio_byte_length(post)
    stored = post.metadata["audio_bytes"]
    return stored.to_i if stored.present?

    path = audio_file_path(post.metadata["audio"])
    File.exist?(path) ? File.size(path) : 0
  end

  # Enclosure MIME type. Prefer a stored `audio_type`; otherwise derive it from
  # the file extension.
  def audio_content_type(post)
    post.metadata["audio_type"].presence || audio_mime_type(post.metadata["audio"].to_s)
  end

  # An absolute URL for an image, always the original file.
  #
  # This used to take a `variant:` and point podcast art at the xl rendition.
  # The parameter is gone rather than merely unused: artwork has a spec the
  # site owner met deliberately, and variants live under
  # media/images/variants/ — excluded from Site Sync, pruned by ContentSync —
  # so a feed could advertise a URL that resolved at render time and 404'd when
  # Apple fetched it days later. Removing the capability is what stops it
  # coming back.
  def image_full_url(image_path)
    resolved = system_asset_web_path(image_path) || image_path
    clean_path = resolved.start_with?("/") ? resolved[1..-1] : resolved
    "#{site_config[:url]}/#{clean_path}"
  end

  # A bare filename means a system asset, not a file at the site root.
  #
  # PodcastConfigSeeder downloads channel artwork into system/assets/images/
  # and stores just the filename in podcast.yml — that's the contract. This
  # joined it straight onto the site URL, producing
  # https://site/the-briefcase-podcast-artwork.jpg, which 404s. Apple and
  # Overcast both fall back to no artwork without complaining, so a podcast
  # simply showed up blank.
  #
  # Anything containing a slash is already a path (music covers are written as
  # /media/images/…) and is left alone. A filename with no matching asset falls
  # through too, so a stale entry keeps its old behaviour rather than gaining a
  # confidently wrong URL.
  def system_asset_web_path(image_path)
    name = image_path.to_s.strip
    return nil if name.empty? || name.include?("/")
    return nil unless File.file?(File.join(SYSTEM_IMAGE_DIR, name))

    "/system/images/#{name}"
  end

  def audio_file_path(audio_path)
    # Convert /media/audio/file.mp3 to absolute file path
    File.join(RoeSitePaths::SITE_PATH, audio_path.delete_prefix("/"))
  end

  def audio_file_size(file_path)
    File.exist?(file_path) ? File.size(file_path) : 0
  end

  def audio_mime_type(file_path)
    ext = File.extname(file_path).downcase
    case ext
    when ".mp3" then "audio/mpeg"
    when ".m4a" then "audio/x-m4a"
    when ".mp4" then "audio/mp4"
    when ".wav" then "audio/wav"
    when ".ogg" then "audio/ogg"
    else "audio/mpeg" # default
    end
  end

  def episode_summary(post)
    # Get the source text
    source = if post.excerpt.present?
      post.excerpt
    elsif post.subtitle.present?
      post.subtitle
    else
      # Extract first sentence from content
      return extract_first_sentence(post.content)
    end

    # Convert excerpt/subtitle markdown to plain text
    convert_markdown_to_plain(source)
  end

  def convert_markdown_to_plain(text)
    # Convert markdown to HTML, then strip tags
    html = Kramdown::Document.new(text, input: "GFM").to_html
    ActionController::Base.helpers.strip_tags(html).squish.truncate(300)
  end

  def episode_content_html(post)
    # Convert full markdown content to HTML for show notes
    clean_content = post.content
      .gsub(/```card\r?\n.*?```/m, "")         # Remove card blocks
      .gsub(/```collection\r?\n.*?```/m, "")   # Remove collection blocks

    # Convert markdown to HTML, then place it in the episode's layout, as on
    # its page, less the player (the audio is the enclosure).
    # Links to the site's files ([[posts/x]], [x](/posts/x.md)) become the
    # items' addresses, as they do on the page (InternalLinks).
    links = {}
    body = Kramdown::Document.new(InternalLinks.protect(clean_content, links), input: "GFM").to_html
    body = InternalLinks.rewrite_file_hrefs(InternalLinks.restore(body, links))
    absolute_urls(ContentLayout::Text.new(post, mode: :podcast_feed, body_html: body).html)
  end

  def extract_first_sentence(content)
    # Clean content
    clean_content = content
      .gsub(/```card\r?\n.*?```/m, "")
      .gsub(/```collection\r?\n.*?```/m, "")

    # Convert to plain text
    html = Kramdown::Document.new(clean_content, input: "GFM").to_html
    text = ActionController::Base.helpers.strip_tags(html).squish

    # Extract first sentence
    match = text.match(/^[^.!?]+[.!?]/)
    match ? match[0].strip : text.truncate(200)
  end
end
