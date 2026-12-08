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

  test "post_type: -link excludes link posts while keeping articles and media posts" do
    html = render_collection_block("source: posts\npost_type: -link\ntemplate: list")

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

  test "show_player: true renders inline audio and video players on list collections" do
    without_player = render_collection_block("source: posts\ntemplate: list")
    assert_not_includes without_player, "item-player"

    with_player = render_collection_block("source: posts\ntemplate: list\nshow_player: true")
    assert_includes with_player, "item-player"
    assert_includes with_player, "youtube-nocookie.com/embed/dQw4w9WgXcQ"
    assert_includes with_player, 'loading="lazy"'
    assert_includes with_player, "/media/audio/ep1.mp3"
  end
end
