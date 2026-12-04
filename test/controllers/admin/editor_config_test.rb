# frozen_string_literal: true

require "test_helper"

# The writing-editor settings moved from content.yml's `editor:` block to their
# own editor.yml (Settings → Editor). The old block is never moved or removed:
# a live site still on the release before reads it, so it stays as a fallback
# and editor.yml wins once saved.
class Admin::EditorConfigTest < ActionDispatch::IntegrationTest
  setup do
    sign_in_as(User.take)
    @content_before = File.exist?(SiteConfig::CONTENT_FILE) ? File.read(SiteConfig::CONTENT_FILE) : nil
    @editor_before  = File.exist?(SiteConfig::EDITOR_FILE) ? File.read(SiteConfig::EDITOR_FILE) : nil
    File.delete(SiteConfig::EDITOR_FILE) if @editor_before
    write_content("soft_line_breaks: false\neditor:\n  mode: \"live\"\n  remember_position: \"scroll\"\n")
  end

  teardown do
    restore(SiteConfig::CONTENT_FILE, @content_before)
    restore(SiteConfig::EDITOR_FILE, @editor_before)
    SiteConfig.sync_from_file("content")
  end

  test "editor settings fall back to content.yml's editor block, and editor.yml wins" do
    assert_equal "live", SiteConfig.editor("mode")
    assert_equal "scroll", SiteConfig.editor("remember_position")
    assert SiteConfig.word_count?, "unset means on"

    File.write(SiteConfig::EDITOR_FILE, "mode: \"source\"\nword_count: false\n")
    assert_equal "source", SiteConfig.editor("mode")
    assert_equal "scroll", SiteConfig.editor("remember_position"), "a key editor.yml lacks still comes from content.yml"
    assert_not SiteConfig.word_count?
  end

  test "the Editor page shows the settings in force, and the Content page no longer has them" do
    get admin_edit_editor_config_path
    assert_response :success
    %w[mode remember_position word_count].each { |f| assert_includes response.body, %(data-config-field="#{f}") }
    assert_match(/value="live" selected/, response.body, "content.yml's value, before editor.yml exists")

    get admin_edit_content_config_path
    assert_response :success
    assert_not_includes response.body, 'data-config-field="editor.mode"'
  end

  test "saving the Editor page writes editor.yml and leaves content.yml alone" do
    patch admin_update_editor_config_path, params: { content: "mode: \"source\"\nremember_position: \"off\"\nword_count: false\n" }
    assert_redirected_to admin_edit_editor_config_path

    assert_equal({ "mode" => "source", "remember_position" => "off", "word_count" => false }, YAML.safe_load(File.read(SiteConfig::EDITOR_FILE)))
    assert_equal "live", YAML.safe_load(File.read(SiteConfig::CONTENT_FILE)).dig("editor", "mode")
  end

  test "saving the Content page keeps content.yml's editor block for older live sites" do
    patch admin_content_config_path, params: { content: "soft_line_breaks: true\n" }

    saved = YAML.safe_load(File.read(SiteConfig::CONTENT_FILE))
    assert_equal true, saved["soft_line_breaks"]
    assert_equal({ "mode" => "live", "remember_position" => "scroll" }, saved["editor"])
  end

  test "the editor shows the word count unless it's turned off" do
    path = File.join(RoeSitePaths::SITE_PATH, "posts", "word-count-test.md")
    File.write(path, "---\ntitle: \"Word Count\"\nstatus: draft\nurl_name: word-count-test\n---\nBody.\n")
    post = Post.create!(file_path: path, content: "Body.",
      metadata: { "title" => "Word Count", "status" => "draft", "url_name" => "word-count-test" })

    get edit_admin_post_path(post)
    page = Nokogiri::HTML(response.body)
    assert page.at_css('.editor-tabs [data-test="word-count"][data-controller="word-count"]')
    assert_equal "live", page.at_css('[data-controller~="markdown-editor"]')["data-markdown-editor-mode-value"]

    File.write(SiteConfig::EDITOR_FILE, "word_count: false\n")
    get edit_admin_post_path(post)
    assert_nil Nokogiri::HTML(response.body).at_css('[data-test="word-count"]')
  ensure
    File.delete(path) if path && File.exist?(path)
  end

  private

  def write_content(yaml)
    File.write(SiteConfig::CONTENT_FILE, yaml)
    SiteConfig.sync_from_file("content")
  end

  def restore(path, before)
    if before
      File.write(path, before)
    elsif File.exist?(path)
      File.delete(path)
    end
  end
end
