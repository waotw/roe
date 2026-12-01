require "test_helper"
require "tmpdir"

# Old and new addresses across an import: links between imported items, and
# each item's redirect_from: list.
class ImportAddressesTest < ActiveSupport::TestCase
  Item = ImportAddresses::Item

  def items
    @items ||= [
      Item.new(key: :breakup, old_paths: [ "/articles/the-breakup.html" ], base_path: "/articles/the-breakup.html", new_url: "/posts/the-breakup"),
      Item.new(key: :contact, old_paths: [ "/contact.html" ], base_path: "/contact.html", new_url: "/contact"),
      Item.new(key: :closer, old_paths: [ "https://www.oldsite.com/articles/Closer: a video.html" ], base_path: "/articles/Closer: a video.html", new_url: "/posts/closer"),
      Item.new(key: :folder, old_paths: [ "/notes/index.html" ], base_path: "/notes/index.html", new_url: "/notes")
    ]
  end

  def addresses = ImportAddresses.new(items, hosts: [ "oldsite.com" ])

  test "links to other imported items, in any form a static host serves, get their new address" do
    body = <<~MD
      [a](/articles/the-breakup.html) [b](../contact.html#form) [c](/articles/the-breakup/)
      [d](https://oldsite.com/articles/Closer:%20a%20video.html) [e](/notes/) <a href="/contact">f</a>
      [kept](https://elsewhere.com/contact.html) [kept](/media/audio/x.mp3) ![img](/contact.html) [kept](mailto:a@b.c)
    MD

    rewritten, count = addresses.rewrite_links(body, items.first)

    assert_equal 6, count
    assert_includes rewritten, "[a](/posts/the-breakup) [b](/contact#form) [c](/posts/the-breakup)"
    assert_includes rewritten, "[d](/posts/closer) [e](/notes) <a href=\"/contact\">f</a>"
    assert_includes rewritten, "[kept](https://elsewhere.com/contact.html)"
    assert_includes rewritten, "![img](/contact.html)", "images aren't links to items"
  end

  test "an item's old address is kept unless it's exactly its new one" do
    assert_equal [ "/articles/the-breakup.html" ], addresses.redirect_from(items[0])
    assert_equal [ "/contact.html" ], addresses.redirect_from(items[1]), "/contact.html isn't /contact"
    assert_equal [ "/articles/Closer: a video.html" ], addresses.redirect_from(items[2]), "full URL on the old site keeps its path"
    assert_equal [], addresses.redirect_from(items[3]), "/notes/ is already its new address"
  end

  test "a full URL on another site is never an old address" do
    item = Item.new(key: :x, old_paths: [ "https://elsewhere.com/x" ], base_path: "/x", new_url: "/posts/x")

    assert_equal [], ImportAddresses.new([ item ], hosts: [ "oldsite.com" ]).redirect_from(item)
  end

  test "rewritten links percent-encode spaces in the target address" do
    spaced = Item.new(key: :s, old_paths: [ "/old.html" ], base_path: "/old.html", new_url: "/posts/My Post")
    rewritten, count = ImportAddresses.new([ spaced ]).rewrite_links("See [post](/old.html#top).", spaced)

    assert_equal 1, count
    assert_equal "See [post](/posts/My%20Post#top).", rewritten
  end

  test "import_link_problems returns nil when checked_at is missing or blank" do
    helper = Object.new.extend(ImportReportHelper)
    import = Import.new(completed_at: Time.current)
    LinkCheck.stubs(:latest).returns({ "checked_at" => nil, "problems" => [] })

    assert_nil helper.import_link_problems(import)
  end

  test "an old address leads to an item whose address has spaces" do
    path = File.join(RoeSitePaths::SITE_POSTS_PATH, "rf Spaced Name.md")
    File.write(path, "---\ntitle: Spaced\nurl_name: rf Spaced Name\nstatus: published\nredirect_from: [\"/articles/Spaced Name.html\"]\n---\nBody.\n")
    ContentSync.sync_file(path)
    RedirectFrom.reset!

    assert_equal "/posts/rf%20Spaced%20Name", RedirectFrom.target_for("/articles/Spaced%20Name.html")
  ensure
    FileUtils.rm_f(path)
    Post.where(file_path: RoeSitePaths.normalize(path)).destroy_all
    RedirectFrom.reset!
  end

  test "a request for an encoded old address finds an item's decoded one" do
    assert_equal RedirectFrom.normalize_path("/articles/Closer: a video.html"), RedirectFrom.normalize_path("/articles/Closer:%20a%20video.html")
    assert_equal "/c++", RedirectFrom.normalize_path("/c++"), "a + in a path is not a space"
  end

  test "a Files import links its items and keeps their old addresses" do
    Dir.mktmpdir do |root|
      FileUtils.mkdir_p(File.join(root, "articles"))
      File.write(File.join(root, "articles/one.html"), %(<html><head><title>One</title></head><body><h1>One</h1><p>See <a href="/about.html">about</a>.</p></body></html>))
      File.write(File.join(root, "about.html"), %(<html><head><title>About</title></head><body><p>Back to <a href="articles/one.html">one</a>.</p></body></html>))
      File.write(File.join(root, "note.md"), "---\ntitle: Note\naliases: [/old-note/]\n---\nSee [one](articles/one.html).\n")

      Dir.mktmpdir do |posts|
        Dir.mktmpdir do |pages|
          Dir.mktmpdir do |media|
            ActiveRecord::Base.transaction do
              result = FilesImporter::Runner.new(root: root, posts_dir: posts, pages_dir: pages, media_root: media,
                                                 overrides: { "note.md" => "page" }).import

              assert_equal 3, result.links_rewritten
              one = File.read(File.join(posts, "one.md"))
              assert_includes one, "[about](/about)"
              assert_includes one, %(redirect_from: ["/articles/one.html"])
              assert_includes File.read(File.join(pages, "about.md")), %(redirect_from: ["/about.html"])
              assert_includes File.read(File.join(pages, "note.md")), %(redirect_from: ["/old-note/"]), "aliases: from the source"
              raise ActiveRecord::Rollback
            end
          end
        end
      end
    end
  end

  test "left off, old addresses aren't written but links are still updated" do
    Dir.mktmpdir do |root|
      File.write(File.join(root, "a.html"), %(<html><body><p><a href="/b.html">b</a></p></body></html>))
      File.write(File.join(root, "b.html"), %(<html><body><p>B</p></body></html>))
      Dir.mktmpdir do |posts|
        Dir.mktmpdir do |pages|
          ActiveRecord::Base.transaction do
            result = FilesImporter::Runner.new(root: root, posts_dir: posts, pages_dir: pages, media_root: pages, keep_old_addresses: false).import

            assert_equal 1, result.links_rewritten
            assert_empty result.old_addresses
            assert_not_includes File.read(File.join(pages, "a.md")), "redirect_from"
            raise ActiveRecord::Rollback
          end
        end
      end
    end
  end

  test "a feed import keeps item links on the feed's own site as old addresses" do
    feed = {
      channel: { link: "https://www.oldsite.com/" },
      items: [
        { title: "First", link: "https://oldsite.com/2019/05/first/", guid: "fi-1", content_html: %(<p>Next: <a href="https://oldsite.com/2019/06/second/">second</a></p>) },
        { title: "Second", link: "https://oldsite.com/2019/06/second/", guid: "fi-2", content_html: "<p>Hi</p>" },
        { title: "Elsewhere", link: "https://news.example.com/story", guid: "fi-3", content_html: "<p>A link post</p>" }
      ]
    }
    Dir.mktmpdir do |posts|
      ActiveRecord::Base.transaction do
        result = FeedImporter.new(feed: feed, kind: :articles, posts_dir: posts).import

        assert_equal 1, result.links_rewritten
        first = File.read(File.join(posts, "first.md"))
        assert_includes first, "[second](/posts/second)"
        assert_includes first, %(redirect_from: ["/2019/05/first/"])
        assert_not_includes File.read(File.join(posts, "elsewhere.md")), "redirect_from", "a link to another site isn't its old address"
        raise ActiveRecord::Rollback
      end
    end
  end
end
