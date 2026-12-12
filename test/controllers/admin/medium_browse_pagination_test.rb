require "test_helper"

class Admin::MediumBrowsePaginationTest < ActionDispatch::IntegrationTest
  setup do
    @user = User.create!(email_address: "admin-media@example.com", password: "password123")
    sign_in_as(@user)
    Medium.delete_all
  end

  teardown do
    Medium.delete_all
  end

  test "stays client-side at or below PAGE_SIZE" do
    3.times do |i|
      Medium.create!(file_path: "/media/images/small-#{i}.jpg", media_type: "images")
    end

    get browse_admin_medium_index_path
    assert_response :success
    assert_includes response.body, 'data-media-filter-server-mode-value="false"'
    assert_not_includes response.body, "Next →"
  end

  test "paginates above PAGE_SIZE and filters across the full library" do
    # 104 images + 1 older audio needle that would sit on page 2 by default
    needle = Medium.create!(
      file_path: "/media/audio/needle-track.mp3",
      media_type: "audio",
      audience: "paid",
      created_at: 2.days.ago
    )
    104.times do |i|
      Medium.create!(
        file_path: "/media/images/photo-#{format('%03d', i)}.jpg",
        media_type: "images",
        audience: "free",
        created_at: i.minutes.ago
      )
    end

    # Page 1: 100 of 105
    get browse_admin_medium_index_path
    assert_response :success
    assert_includes response.body, 'data-media-filter-server-mode-value="true"'
    assert_includes response.body, "1–100"
    assert_includes response.body, "of 105 files"
    assert_includes response.body, "Next →"
    assert_not_includes response.body, "needle-track.mp3"

    # Page 2: remaining 5 including needle
    get browse_admin_medium_index_path(page: 2)
    assert_response :success
    assert_includes response.body, "101–105"
    assert_includes response.body, "← Previous"
    assert_includes response.body, "needle-track.mp3"

    # Search finds needle across the entire library regardless of page
    get browse_admin_medium_index_path(q: "needle")
    assert_response :success
    assert_includes response.body, "needle-track.mp3"
    assert_includes response.body, "of 1 files"

    # Type + paid filters query the full library
    get browse_admin_medium_index_path(type: "audio", paid: "1")
    assert_response :success
    assert_includes response.body, "needle-track.mp3"
    assert_includes response.body, "of 1 files"

    # Show all disables server pagination
    get browse_admin_medium_index_path(all: "1")
    assert_response :success
    assert_includes response.body, 'data-media-filter-server-mode-value="false"'
    assert_includes response.body, needle.file_path
  end

  test "hides lifetime checkbox when no lifetime media exists and shows it when present" do
    Medium.create!(file_path: "/media/images/free-pic.jpg", media_type: "images", audience: "free")

    get browse_admin_medium_index_path
    assert_response :success
    assert_not_includes response.body, "lifetimeToggle"

    Medium.create!(file_path: "/media/images/lifetime-pic.jpg", media_type: "images", audience: "lifetime")

    get browse_admin_medium_index_path
    assert_response :success
    assert_includes response.body, "lifetimeToggle"
  end
end
