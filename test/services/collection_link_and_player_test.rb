require "test_helper"

class CollectionLinkAndPlayerTest < ActiveSupport::TestCase
  setup do
    Post.delete_all
    @article = Post.create!(
      file_path: "posts/regular-essay.md",
      metadata: {
        "title" => "Regular Essay",
        "url_name" => "regular-essay",
        "status" => "published",
        "date" => "2026-06-01",
        "excerpt" => "Short essay excerpt."
      },
      content: "Body of essay."
    )
    @link_post = Post.create!(
      file_path: "posts/cool-link.md",
      metadata: {
        "title" => "Cool External Link",
        "url_name" => "cool-link",
        "post_type" => "link",
        "link" => "https://example.org/interesting",
        "status" => "published",
        "date" => "2026-06-05",
        "excerpt" => "Why this link is worth reading."
      },
      content: ""
    )
    @video_post = Post.create!(
      file_path: "posts/demo-video.md",
      metadata: {
        "title" => "Demo Video",
        "url_name" => "demo-video",
        "post_type" => "video",
        "video" => "https://www.youtube.com/watch?v=dQw4w9WgXcQ",
        "status" => "published",
        "date" => "2026-06-03",
        "excerpt" => "Watch the demo."
      },
      content: ""
    )
    @audio_post = Post.create!(
      file_path: "posts/episode-one.md",
      metadata: {
        "title" => "Episode One",
        "url_name" => "episode-one",
        "post_type" => "audio",
        "audio" => "/media/audio/ep1.mp3",
        "status" => "published",
        "date" => "2026-06-02",
        "excerpt" => "Listen to episode one."
      },
      content: ""
    )
    @host_page = Page.new(
      file_path: "pages/home.md",
      metadata: { "title" => "Home", "url_name" => "home", "status" => "published" },
      content: ""
    )
  end

  teardown do
    Post.delete_all
  end

  def render_collection_block(yaml_body)
    @host_page.content = "```collection\n#{yaml_body}\n```\n"
    @host_page.to_html
  end

  test "link post links directly to external URL, gets link classes, sorts by date, and hides its date by default" do
    html = render_collection_block("source: posts\ntemplate: list\norder: date")

    # External URL used instead of /posts/cool-link
    assert_includes html, 'href="https://example.org/interesting"'
    assert_not_includes html, 'href="/posts/cool-link"'

    # Link post appears first (newest date: June 5)
    assert_operator html.index("Cool External Link"), :<, html.index("/posts/demo-video")

    # Semantic classes on the link item
    assert_includes html, "collection-item-link"
    assert_includes html, "post-type-link"

    # Regular posts still show dates, link post hides its date
    assert_includes html, "June 01, 2026"
    assert_not_includes html, "June 05, 2026"
  end

  test "show_link_dates: true displays dates on link posts" do
    html = render_collection_block("source: posts\ntemplate: list\nshow_link_dates: true")

    assert_includes html, "June 05, 2026"
  end

  test "post_type: -link excludes link posts while keeping articles and media posts, with no dev warning" do
    @host_page.define_singleton_method(:show_block_warnings?) { true }
    html = render_collection_block("source: posts\npost_type: -link\ntemplate: list")

    assert_not_includes html, "Unknown post_type"
    assert_not_includes html, "Cool External Link"
    assert_includes html, "Regular Essay"
    assert_includes html, "/posts/demo-video"
    assert_includes html, "/posts/episode-one"
  end

  test "show_excerpt works on list collections and defaults off" do
    default_html = render_collection_block("source: posts\ntemplate: list")
    assert_not_includes default_html, "Short essay excerpt."

    with_excerpt = render_collection_block("source: posts\ntemplate: list\nshow_excerpt: true")
    assert_includes with_excerpt, "Short essay excerpt."
    assert_includes with_excerpt, "Why this link is worth reading."
  end

  test "show_player: true renders bare inline audio and video players on list collections" do
    without_player = render_collection_block("source: posts\ntemplate: list")
    assert_not_includes without_player, "item-player"

    with_player = render_collection_block("source: posts\ntemplate: list\nshow_player: true")
    assert_includes with_player, "item-player"
    assert_includes with_player, "card-player-bare"
    assert_includes with_player, "youtube-nocookie.com/embed/dQw4w9WgXcQ"
    assert_includes with_player, 'loading="lazy"'
    assert_includes with_player, "/media/audio/ep1.mp3"
    # Bare player omits title bar, artwork, and prev/next controls
    assert_not_includes with_player, "player-now"
    assert_not_includes with_player, "player-prev"
    assert_not_includes with_player, "player-next"
    assert_not_includes with_player, "player-figure"
  end

  test "read_more adds a permalink below excerpts and skips bodyless link posts" do
    html = render_collection_block("source: posts\ntemplate: list\nshow_excerpt: true\nread_more: show notes »")

    assert_match(%r{<p class="item-read-more"><a href="/posts/episode-one">show notes[[:space:]]»</a></p>}, html)
    assert_match(%r{<p class="item-read-more"><a href="/posts/regular-essay">show notes[[:space:]]»</a></p>}, html)
    assert_not_includes html, 'href="/posts/cool-link"'
  end

  test "show_content renders full body inline when a post has no excerpt, while excerpted posts show excerpt + read_more" do
    full_post = Post.create!(
      file_path: "posts/full-essay.md",
      metadata: {
        "title" => "Full Essay",
        "url_name" => "full-essay",
        "status" => "published",
        "date" => "2026-06-04"
      },
      content: "Full inline **body** paragraph."
    )

    html = render_collection_block("source: posts\ntemplate: list\nshow_excerpt: true\nshow_content: true\nread_more: show notes »")

    # No excerpt → full body rendered inline, no read_more link
    assert_includes html, '<div class="item-content">'
    assert_includes html, "Full inline <strong>body</strong> paragraph."
    assert_not_includes html, '<p class="item-read-more"><a href="/posts/full-essay">'

    # Has excerpt → excerpt + read_more link, not full body
    assert_includes html, "Short essay excerpt."
    assert_match(%r{<p class="item-read-more"><a href="/posts/regular-essay">show notes[[:space:]]»</a></p>}, html)
    assert_not_includes html, "Body of essay."
  ensure
    full_post&.destroy
  end

  test "default list layout renders date above player and excerpt" do
    html = render_collection_block("source: posts\ntemplate: list\nshow_player: true\nshow_excerpt: true")

    ep_start = html.index("/posts/episode-one")
    ep_html = html[ep_start, html.index("/posts/regular-essay") - ep_start]
    assert_operator ep_html.index("June 02, 2026"), :<, ep_html.index("item-player")
    assert_operator ep_html.index("item-player"), :<, ep_html.index("Listen to episode one.")
  end

  test "inline [part] layout lines control order, turn parts on, and group inline meta cleanly" do
    @article.update!(metadata: @article.metadata.merge("author" => "Ben"))
    @link_post.update!(metadata: @link_post.metadata.merge("author" => "Ben"))

    html = render_collection_block(<<~YAML.strip)
      source: posts
      read_more: show notes »

      [author] · [date]
      [title]
      [player]
      [excerpt]
      [content]
      [read_more]
    YAML

    # Regular essay: author · date appears BEFORE title
    essay_chunk = html[html.index("Regular Essay") - 250, 500]
    assert_includes essay_chunk, '<span class="item-author">Ben</span> · <span class="item-date">June 01, 2026</span>'
    assert_operator essay_chunk.index("Ben"), :<, essay_chunk.index("Regular Essay")

    # Link post has no date by default → orphaned " · " separator is dropped
    link_chunk = html[0, html.index("Cool External Link")]
    assert_includes link_chunk, '<span class="item-author">Ben</span>'
    assert_not_includes link_chunk, "Ben</span> ·"

    # Inline [player] and [excerpt] turned on without show_player/show_excerpt flags
    assert_includes html, "item-player"
    assert_includes html, "card-player-bare"
    assert_includes html, "Listen to episode one."
    assert_match(%r{<p class="item-read-more"><a href="/posts/episode-one">show notes[[:space:]]»</a></p>}, html)
  end

  test "inline [part] layout works on links template too" do
    html = render_collection_block("source: posts\ntemplate: links\n\n[title]\n[excerpt]")

    assert_includes html, "Short essay excerpt."
    assert_not_includes html, "June 01, 2026"
  end

  test "[number] - [title] links only the title and drops the separator on unnumbered posts" do
    @audio_post.update!(metadata: @audio_post.metadata.merge("episode_number" => "09"))

    html = render_collection_block("source: posts\nshow_icons: false\n\n[number] - [title]")

    assert_match(%r{<h3 class="item-title">\s*<span class="item-number">09</span> - <a href="/posts/episode-one">Episode One</a>\s*</h3>}, html)
    assert_includes html, '<h3 class="item-title"><a href="/posts/regular-essay">Regular Essay</a></h3>'
    assert_not_includes html, "title-media-icon"
  end

  test "show_icons: false hides audio and video icons on titles while default keeps them" do
    default_html = render_collection_block("source: posts\ntemplate: list")
    assert_includes default_html, "title-media-icon"

    no_icons_html = render_collection_block("source: posts\ntemplate: list\nshow_icons: false")
    assert_not_includes no_icons_html, "title-media-icon"
  end

  test "conditional wrapper [EP: [episode]] renders prefix only on episodes and [track] only on tracks" do
    @audio_post.update!(metadata: @audio_post.metadata.merge("episode_number" => "09"))
    track_post = Post.create!(
      file_path: "posts/track-one.md",
      metadata: {
        "title" => "Opening Track",
        "url_name" => "opening-track",
        "post_type" => "music",
        "track_number" => "01",
        "audio" => "/media/audio/t1.mp3",
        "status" => "published",
        "date" => "2026-06-04"
      },
      content: ""
    )

    html = render_collection_block("source: posts\nshow_icons: false\n\n[EP: [episode]] [Track [track]] [title] [date]")

    assert_match(%r{<h3 class="item-title">\s*EP: <span class="item-number">09</span> <a href="/posts/episode-one">Episode One</a> <span class="item-date">June 02, 2026</span>\s*</h3>}, html)
    assert_match(%r{<h3 class="item-title">\s*Track <span class="item-number">01</span> <a href="/posts/opening-track">Opening Track</a> <span class="item-date">June 04, 2026</span>\s*</h3>}, html)
    assert_match(%r{<h3 class="item-title">\s*<a href="/posts/regular-essay">Regular Essay</a> <span class="item-date">June 01, 2026</span>\s*</h3>}, html)
    assert_not_includes html, "EP: <a"
  ensure
    track_post&.destroy
  end

  test "date_format overrides date display in collections for both presets and human tokens" do
    preset_html = render_collection_block("source: posts\ntemplate: list\ndate_format: short_uk")
    assert_includes preset_html, "1 Jun 2026"
    assert_includes preset_html, "2 Jun 2026"

    token_html = render_collection_block("source: posts\ndate_format: DD MMM YYYY\n\n[title] [date]")
    assert_includes token_html, "01 Jun 2026"
    assert_includes token_html, "02 Jun 2026"

    compact_html = render_collection_block("source: posts\ntemplate: compact\ndate_format: iso")
    assert_includes compact_html, "2026-06-01"
  end
end
