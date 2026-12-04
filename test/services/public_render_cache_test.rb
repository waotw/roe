require "test_helper"

class PublicRenderCacheTest < ActionDispatch::IntegrationTest
  setup do
    @posts_dir = File.join(RoeSitePaths::SITE_PATH, "posts")
    @pages_dir = File.join(RoeSitePaths::SITE_PATH, "pages")
    FileUtils.mkdir_p(@posts_dir)
    FileUtils.mkdir_p(@pages_dir)
    Rails.cache.clear
  end

  teardown do
    FileUtils.rm_rf(Dir.glob(File.join(@posts_dir, "prc-*.md")))
    FileUtils.rm_rf(Dir.glob(File.join(@pages_dir, "prc-*.md")))
    Post.where("file_path LIKE ?", "%prc-%").delete_all
    Page.where("file_path LIKE ?", "%prc-%").delete_all
  end

  test "caches public page HTML and invalidates immediately when a Roe-anji collection post changes" do
    post_path = File.join(@posts_dir, "prc-first.md")
    File.write(post_path, "---\ntitle: Original Post Title\nstatus: published\ndate: 2026-12-01\n---\n\nHello.\n")
    post = Post.create!(
      file_path: post_path,
      content: "Hello.",
      metadata: { "title" => "Original Post Title", "status" => "published", "date" => "2026-12-01" }
    )

    page_path = File.join(@pages_dir, "prc-index.md")
    page_body = "```collection\ntype: posts\nlimit: 5\n```\n"
    File.write(page_path, "---\ntitle: Cache Test\nstatus: published\nurl_name: prc-index\n---\n\n#{page_body}")
    Page.create!(
      file_path: page_path,
      content: page_body,
      metadata: { "title" => "Cache Test", "status" => "published", "url_name" => "prc-index" }
    )

    get "/prc-index"
    assert_response :success
    assert_includes response.body, "Original Post Title"

    # Update the referenced post — PublicRenderCache.bump! must invalidate the page fragment
    post.update!(metadata: post.metadata.merge("title" => "Updated Post Title"))

    get "/prc-index"
    assert_response :success
    assert_includes response.body, "Updated Post Title"
    assert_not_includes response.body, "Original Post Title"
  end

  test "bypasses cache for pages containing form or button blocks" do
    page = Page.new(content: "```form\nfor: newsletter\n```", metadata: { "status" => "published" })
    assert_not PublicRenderCache.cacheable?(
      page,
      preview: false,
      authenticated: false,
      member: nil,
      flash_present: false,
      page_context: nil
    )
  end

  test "find_by_url_name finds a post by metadata url_name" do
    post_path = File.join(@posts_dir, "prc-lookup.md")
    post = Post.create!(
      file_path: post_path,
      content: "Body",
      metadata: { "title" => "Lookup", "status" => "published", "url_name" => "prc-custom-slug" }
    )

    assert_equal post.id, Post.find_by_url_name("prc-custom-slug")&.id
  end
end
