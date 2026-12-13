require "test_helper"

class Admin::NamedSidebarsTest < ActionDispatch::IntegrationTest
  include SessionTestHelper

  setup do
    @user = User.first || User.create!(email_address: "admin@example.com", password: "password123")
    sign_in_as(@user)

    @layout_dir = LayoutFiles.dir
    FileUtils.mkdir_p(@layout_dir)
    @sidebar_path = Sidebar.path
    @had_sidebar = File.exist?(@sidebar_path)
    @original_sidebar = File.read(@sidebar_path) if @had_sidebar

    File.write(@sidebar_path, "---\nposition: right\nmobile: top\n---\n\n[RSS Feed](/feed.xml)\n")
    @created_files = []
  end

  teardown do
    @created_files.each { |p| FileUtils.rm_f(p) }
    if @had_sidebar
      File.write(@sidebar_path, @original_sidebar)
    else
      FileUtils.rm_f(@sidebar_path)
    end
  end

  test "duplicate_sidebar copies sidebar.md into sidebar-<name>.md and opens editor" do
    post admin_duplicate_layout_sidebar_path, params: { name: "podcast" }
    assert_redirected_to admin_edit_named_sidebar_path(name: "podcast")

    podcast_path = Sidebar.named_path("podcast")
    @created_files << podcast_path
    assert File.exist?(podcast_path)
    assert_includes File.read(podcast_path), "[RSS Feed](/feed.xml)"

    assert_includes Sidebar.names, "podcast"
    assert_not_includes LayoutFiles.extra_files, "sidebar-podcast.md"

    get admin_layouts_path
    assert_response :success
    assert_includes response.body, "Sidebar: podcast"
    assert_includes response.body, "sidebar-podcast.md"
  end

  test "edit, update, and destroy named sidebar" do
    podcast_path = Sidebar.named_path("podcast")
    @created_files << podcast_path
    File.write(podcast_path, "[iTunes](https://example.com) | [Feed](/podcast.xml)\n")

    get admin_edit_named_sidebar_path(name: "podcast")
    assert_response :success
    assert_includes response.body, "sidebar: podcast"

    patch admin_named_sidebar_path(name: "podcast"), params: { content: "[Apple](https://example.com)\n" }
    assert_redirected_to admin_edit_named_sidebar_path(name: "podcast")
    assert_equal "[Apple](https://example.com)\n", File.read(podcast_path)

    delete admin_destroy_named_sidebar_path(name: "podcast")
    assert_redirected_to admin_layouts_path
    assert_not File.exist?(podcast_path)
  end

  test "duplicate icon opens with rename=1 and saving with a new sidebar_name renames the file" do
    post admin_duplicate_layout_sidebar_path
    assert_redirected_to admin_edit_named_sidebar_path(name: "copy", rename: 1)

    copy_path = Sidebar.named_path("copy")
    podcast_path = Sidebar.named_path("podcast")
    @created_files << copy_path << podcast_path
    assert File.exist?(copy_path)

    patch admin_named_sidebar_path(name: "copy"), params: {
      sidebar_name: "podcast",
      content: "[iTunes](/itunes) | [Feed](/podcast.xml)\n"
    }
    assert_redirected_to admin_edit_named_sidebar_path(name: "podcast")
    assert_not File.exist?(copy_path)
    assert File.exist?(podcast_path)
    assert_equal "[iTunes](/itunes) | [Feed](/podcast.xml)\n", File.read(podcast_path)
  end

  test "menu collection order renders multiple inline links in a single list item" do
    md = <<~MD
      ```collection
      collection: nav
      template: menu
      style: vertical
      order: [iTunes](/itunes) | [Feed](/the-briefcase-feed), [Archive](/archive)
      ```
    MD
    html = LayoutMarkdown.render(md)
    assert_match(%r{<li class="collection-menu-item">\s*<a href="/itunes">iTunes</a> \| <a href="/the-briefcase-feed">Feed</a>\s*</li>}, html)
    assert_includes html, %(<li class="collection-menu-item"><a href="/archive">Archive</a></li>)
  end

  test "named sidebar inherits frontmatter from sidebar.md and ContentMetadataSchema offers sidebar field" do
    podcast_path = Sidebar.named_path("podcast")
    @created_files << podcast_path
    File.write(podcast_path, "[iTunes](https://example.com) | [Feed](/podcast.xml)\n")

    fm = Sidebar.frontmatter("podcast")
    assert_equal "right", fm["position"]
    assert_equal "top", fm["mobile"]

    fields = ContentMetadataSchema.sidebar_field("page")
    assert_equal :select, fields.dig("sidebar", :type)
    assert_includes fields.dig("sidebar", :options), "podcast"
  end

  test "LayoutHelper renders named sidebar when page sets sidebar: podcast" do
    podcast_path = Sidebar.named_path("podcast")
    @created_files << podcast_path
    File.write(podcast_path, "[iTunes](https://example.com) | [Feed](/podcast.xml)\n")

    helper_host = Class.new do
      include LayoutHelper
      attr_accessor :page, :post, :doc, :product, :static_generation

      def initialize(page)
        @page = page
      end
    end

    page = Page.new(metadata: { "title" => "Podcast", "url_name" => "podcast", "sidebar" => "podcast" })
    view = helper_host.new(page)
    assert view.show_sidebar?
    assert_equal "right", view.sidebar_position
    html = view.render_sidebar
    assert_includes html, "iTunes"
    assert_not_includes html, "RSS Feed"

    hidden_page = Page.new(metadata: { "title" => "Landing", "url_name" => "landing", "sidebar" => "none" })
    assert_not helper_host.new(hidden_page).show_sidebar?
  end
end
