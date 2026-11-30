require "test_helper"

# A class per tag on the wrapper, so a theme can style everything with a tag.
class TagClassesTest < ActionDispatch::IntegrationTest
  setup { @files = [] }

  teardown do
    @files.each { |file| FileUtils.rm_f(file) }
    Post.where(file_path: @files.map { |f| RoeSitePaths.normalize(f) }).destroy_all
    Page.where(file_path: @files.map { |f| RoeSitePaths.normalize(f) }).destroy_all
  end

  def write(rel, yaml)
    path = File.join(RoeSitePaths::SITE_PATH, rel)
    FileUtils.mkdir_p(File.dirname(path))
    File.write(path, "---\n#{yaml}---\nBody.\n")
    @files << path
    ContentSync.sync_file(path)
  end

  test "a post's tags become tag- classes next to its post type" do
    write("posts/tc-entry.md", "title: Entry\nurl_name: tc-entry\nstatus: published\ntags: [Apocalypedia, Sound Journal, Café]\n")
    get "/posts/tc-entry"

    assert_select "article.post.post-article.tag-apocalypedia.tag-sound-journal.tag-cafe"
  end

  test "a page's tags too, written as a comma list" do
    write("pages/tc-page.md", "title: Page\nurl_name: tc-page\nstatus: published\ntags: \"gallery, menu\"\n")
    get "/tc-page"

    assert_select "article.page.page-tc-page.tag-gallery.tag-menu"
    assert_select "article.gallery", count: 0
  end

  test "tags that leave nothing usable give no class, and repeats collapse" do
    page = Page.new(metadata: { "tags" => [ "!!!", "Dictionary", "dictionary", "" ] })
    assert_equal [ "tag-dictionary" ], page.tag_classes
  end
end
