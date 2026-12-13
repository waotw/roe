require "test_helper"

class CollectionMembersFilterTest < ActiveSupport::TestCase
  def setup
    super

    @public_post = create(:post,
      metadata: {
        "title" => "Public Post",
        "status" => "published",
        "date" => "2024-01-01",
        "audience" => "everyone"
      }
    )

    @paid_post = create(:post,
      metadata: {
        "title" => "Paid Post",
        "status" => "published",
        "date" => "2024-01-02",
        "audience" => "paid"
      }
    )

    @no_audience_post = create(:post,
      metadata: {
        "title" => "No Audience Post",
        "status" => "published",
        "date" => "2024-01-03"
        # audience is nil
      }
    )
  end

  # ============================================================================
  # Members Feature Disabled
  # ============================================================================

  test "returns all posts when members feature is disabled" do
    SiteConfig.stubs(:feature_enabled?).with("members").returns(false)

    items = Post.published
    result = CollectionMembersFilter.filter(items)

    assert_includes result, @public_post
    assert_includes result, @paid_post
    assert_includes result, @no_audience_post
  end

  # ============================================================================
  # Members Feature Enabled - Show Paid Content
  # ============================================================================

  test "shows all posts when show_paid is true" do
    SiteConfig.stubs(:feature_enabled?).with("members").returns(true)
    SiteConfig.stubs(:feature).with("members", "everyone.show_paid_content").returns(true)

    items = Post.published
    result = CollectionMembersFilter.filter(items)

    assert_includes result, @public_post
    assert_includes result, @paid_post
    assert_includes result, @no_audience_post
  end

  test "shows all posts when show_paid config is overridden to true" do
    SiteConfig.stubs(:feature_enabled?).with("members").returns(true)
    SiteConfig.stubs(:feature).with("members", "everyone.show_paid_content").returns(false)

    items = Post.published
    result = CollectionMembersFilter.filter(items, show_paid: "true")

    assert_includes result, @public_post
    assert_includes result, @paid_post
    assert_includes result, @no_audience_post
  end

  # ============================================================================
  # Members Feature Enabled - Hide Paid Content
  # ============================================================================

  test "hides paid posts when show_paid is false" do
    SiteConfig.stubs(:feature_enabled?).with("members").returns(true)
    SiteConfig.stubs(:feature).with("members", "everyone.show_paid_content").returns(false)

    items = Post.published
    result = CollectionMembersFilter.filter(items)

    assert_includes result, @public_post
    assert_not_includes result, @paid_post
    assert_includes result, @no_audience_post
  end

  test "hides paid posts when show_paid config is not set" do
    SiteConfig.stubs(:feature_enabled?).with("members").returns(true)
    SiteConfig.stubs(:feature).with("members", "everyone.show_paid_content").returns(nil)

    items = Post.published
    result = CollectionMembersFilter.filter(items)

    assert_includes result, @public_post
    assert_not_includes result, @paid_post
    assert_includes result, @no_audience_post
  end

  test "shows paid posts to paid members regardless of settings" do
    SiteConfig.stubs(:feature_enabled?).with("members").returns(true)
    SiteConfig.stubs(:feature).with("members", "everyone.show_paid_content").returns(false)

    paid_member = create(:member, tier: :paid, status: :active)

    items = Post.published
    result = CollectionMembersFilter.filter(items, current_member: paid_member)

    # Paid member should see all posts including paid
    assert_includes result, @public_post
    assert_includes result, @paid_post
    assert_includes result, @no_audience_post
  end

  test "hides paid posts from free members" do
    SiteConfig.stubs(:feature_enabled?).with("members").returns(true)
    SiteConfig.stubs(:feature).with("members", "everyone.show_paid_content").returns(false)

    free_member = create(:member, tier: :free, status: :active)

    items = Post.published
    result = CollectionMembersFilter.filter(items, current_member: free_member)

    # Free member should not see paid posts
    assert_includes result, @public_post
    assert_not_includes result, @paid_post
    assert_includes result, @no_audience_post
  end

  # ============================================================================
  # Edge Cases
  # ============================================================================

  test "handles empty collection" do
    SiteConfig.stubs(:feature_enabled?).with("members").returns(true)
    SiteConfig.stubs(:feature).with("members", "everyone.show_paid_content").returns(false)

    empty_posts = Post.where(id: [])
    result = CollectionMembersFilter.filter(empty_posts)

    assert_empty result
  end

  test "handles array input (returns as-is)" do
    SiteConfig.stubs(:feature_enabled?).with("members").returns(true)
    SiteConfig.stubs(:feature).with("members", "everyone.show_paid_content").returns(false)

    posts_array = [ @public_post, @paid_post ]
    result = CollectionMembersFilter.filter(posts_array)

    # When input is an array, it returns as-is without filtering
    assert_includes result, @public_post
    assert_includes result, @paid_post
  end

  test "handles posts with nil audience" do
    SiteConfig.stubs(:feature_enabled?).with("members").returns(true)
    SiteConfig.stubs(:feature).with("members", "everyone.show_paid_content").returns(false)

    items = Post.published
    result = CollectionMembersFilter.filter(items)

    # Posts with nil audience should be shown
    assert_includes result, @no_audience_post
  end

  test "class method works the same as instance method" do
    SiteConfig.stubs(:feature_enabled?).with("members").returns(true)
    SiteConfig.stubs(:feature).with("members", "everyone.show_paid_content").returns(false)

    items = Post.published

    # Test class method
    class_result = CollectionMembersFilter.filter(items)

    # Test instance method
    instance_result = CollectionMembersFilter.new(items).filter

    assert_equal class_result.to_a, instance_result.to_a
  end

  test "filter preserves relation chainability" do
    SiteConfig.stubs(:feature_enabled?).with("members").returns(true)
    SiteConfig.stubs(:feature).with("members", "everyone.show_paid_content").returns(false)

    items = Post.published
    result = CollectionMembersFilter.filter(items)

    # Should be able to chain additional ActiveRecord methods
    assert_respond_to result, :order
    assert_respond_to result, :limit
  end

  test "does not modify original relation" do
    SiteConfig.stubs(:feature_enabled?).with("members").returns(true)
    SiteConfig.stubs(:feature).with("members", "everyone.show_paid_content").returns(false)

    original_count = Post.published.count

    items = Post.published
    CollectionMembersFilter.filter(items)

    # Original relation should not be modified
    assert_equal original_count, Post.published.count
  end

  test "show_paid: only and content types filter paid items accurately" do
    SiteConfig.stubs(:feature_enabled?).with("members").returns(true)
    SiteConfig.stubs(:feature).with("members", "everyone.show_paid_content").returns(false)

    free_art  = Post.create!(file_path: "/tmp/cmf-free-art.md", content: "x", metadata: { "title" => "Free", "status" => "published", "post_type" => "article", "audience" => "everyone" })
    paid_art  = Post.create!(file_path: "/tmp/cmf-paid-art.md", content: "x", metadata: { "title" => "Paid Art", "status" => "published", "post_type" => "article", "audience" => "paid" })
    paid_pod  = Post.create!(file_path: "/tmp/cmf-paid-pod.md", content: "x", metadata: { "title" => "Paid Pod", "status" => "published", "post_type" => "podcast", "audience" => "paid" })
    life_mus  = Post.create!(file_path: "/tmp/cmf-life-mus.md", content: "x", metadata: { "title" => "Life Mus", "status" => "published", "post_type" => "music", "audience" => "lifetime" })
    paid_page = Page.create!(file_path: "/tmp/cmf-paid-page.md", content: "x", metadata: { "title" => "Paid Page", "status" => "published", "audience" => "paid" })

    scope = Post.where(id: [ free_art.id, paid_art.id, paid_pod.id, life_mus.id ])
    assert_equal [ paid_art.id, paid_pod.id ].sort, CollectionMembersFilter.filter(scope, { show_paid: "only" }).pluck(:id).sort
    assert_equal [ paid_pod.id ], CollectionMembersFilter.filter(scope, { show_paid: "podcasts" }).pluck(:id)
    assert_empty CollectionMembersFilter.filter(scope, { show_paid: "pages" })
    assert_equal [ paid_page.id ], CollectionMembersFilter.filter(Page.where(id: [ paid_page.id ]), { show_paid: "pages" }).pluck(:id)
  ensure
    Post.where(id: [ free_art&.id, paid_art&.id, paid_pod&.id, life_mus&.id ].compact).delete_all
    Page.where(id: [ paid_page&.id ].compact).delete_all
  end

  test "show_lifetime: content types filter lifetime items for lifetime members only" do
    SiteConfig.stubs(:feature_enabled?).with("members").returns(true)
    SiteConfig.stubs(:feature).with("members", "everyone.show_paid_content").returns(false)

    life_mus  = Post.create!(file_path: "/tmp/cmf-l2-mus.md", content: "x", metadata: { "title" => "Life Mus", "status" => "published", "post_type" => "music", "audience" => "lifetime" })
    life_art  = Post.create!(file_path: "/tmp/cmf-l2-art.md", content: "x", metadata: { "title" => "Life Art", "status" => "published", "post_type" => "article", "audience" => "lifetime" })
    life_page = Page.create!(file_path: "/tmp/cmf-l2-page.md", content: "x", metadata: { "title" => "Life Page", "status" => "published", "audience" => "lifetime" })

    lifetime_member = Member.create!(name: "Life", email: "cmf-life@example.com", tier: "paid", plan: "lifetime", status: "active")
    paid_member     = Member.create!(name: "Paid", email: "cmf-paid@example.com", tier: "paid", plan: "monthly", status: "active")

    scope = Post.where(id: [ life_mus.id, life_art.id ])
    assert_equal [ life_mus.id ], CollectionMembersFilter.filter(scope, { show_lifetime: "music", current_member: lifetime_member }).pluck(:id)
    assert_empty CollectionMembersFilter.filter(scope, { show_lifetime: "music", current_member: paid_member })
    assert_equal [ life_page.id ], CollectionMembersFilter.filter(Page.where(id: [ life_page.id ]), { show_lifetime: "pages", current_member: lifetime_member }).pluck(:id)
  ensure
    Post.where(id: [ life_mus&.id, life_art&.id ].compact).delete_all
    Page.where(id: [ life_page&.id ].compact).delete_all
    Member.where(id: [ lifetime_member&.id, paid_member&.id ].compact).delete_all
  end
end
