require "test_helper"
require "tmpdir"

class FilesImporterRunnerTest < ActiveSupport::TestCase
  def build_tree(root)
    FileUtils.mkdir_p(File.join(root, "_posts"))
    FileUtils.mkdir_p(File.join(root, "pages"))
    FileUtils.mkdir_p(File.join(root, "images"))
    File.write(File.join(root, "images/pic.png"), "PNGDATA")
    File.write(File.join(root, "images/cover.jpg"), "JPGDATA")
    File.write(File.join(root, "images/orphan.gif"), "GIFDATA") # referenced by nothing
    File.write(File.join(root, "_posts/2024-01-05-hello.md"), <<~MD)
      ---
      title: Hello
      image: /images/cover.jpg
      tags: [ruby]
      summary: A summary
      weird: keep me
      ---
      # Hello

      ![pic](../images/pic.png)
    MD
    File.write(File.join(root, "pages/about.md"), "---\ntitle: About\n---\nAbout us.\n")
    File.write(File.join(root, "index.html"),
               "<html><head><title>Home</title></head><body><main><p>Welcome</p></main></body></html>")
  end

  test "imports posts + pages, preserves filenames, copies media, and dedupes" do
    Dir.mktmpdir do |root|
      build_tree(root)
      Dir.mktmpdir do |posts|
        Dir.mktmpdir do |pages|
          Dir.mktmpdir do |media|
            runner = FilesImporter::Runner.new(
              root: root, posts_dir: posts, pages_dir: pages, media_root: media
            )
            r = runner.import

            assert_equal 1, r.posts, "the _posts file"
            assert_equal 2, r.pages, "pages/about.md + top-level index.html"

            assert File.exist?(File.join(posts, "2024-01-05-hello.md")), "filename preserved exactly"
            assert File.exist?(File.join(media, "images", "pic.png")), "bundled body media copied"
            assert File.exist?(File.join(media, "images", "cover.jpg")), "bundled frontmatter media copied"
            assert_not File.exist?(File.join(media, "images", "orphan.gif")), "unreferenced media left out by default"

            body = File.read(File.join(posts, "2024-01-05-hello.md"))
            assert_includes body, "](/media/images/pic.png)", "body media link rewritten"
            assert_includes body, %(image: "/media/images/cover.jpg"), "frontmatter media link rewritten"
            assert_includes body, "tags:", "tags mapped"
            assert_includes body, "excerpt:", "summary → excerpt"
            assert_includes body, "weird:", "unmapped frontmatter passed through"
            assert_includes body, "source_file:", "dedup key stored"
            assert_equal %w[/media/images/cover.jpg /media/images/pic.png], r.assets.sort

            r2 = runner.import
            assert_equal 0, r2.posts
            assert_equal 0, r2.pages
            assert_equal 3, r2.skipped, "everything already imported"
          end
        end
      end
    end
  end

  test "media_mode :all also copies unreferenced bundled media" do
    Dir.mktmpdir do |root|
      build_tree(root)
      Dir.mktmpdir do |posts|
        Dir.mktmpdir do |pages|
          Dir.mktmpdir do |media|
            FilesImporter::Runner.new(
              root: root, posts_dir: posts, pages_dir: pages, media_root: media, media_mode: :all
            ).import
            assert File.exist?(File.join(media, "images", "orphan.gif")), "unreferenced file swept in"
            assert File.exist?(File.join(media, "images", "cover.jpg")), "referenced file still copied"
          end
        end
      end
    end
  end

  test "descends into a single wrapper folder so root-absolute media resolves" do
    Dir.mktmpdir do |root|
      # A ZIP made from a folder: everything nested under a wrapper dir, plus a
      # __MACOSX sibling like real Mac zips.
      wrapper = File.join(root, "The Briefcase")
      FileUtils.mkdir_p(File.join(wrapper, "images"))
      FileUtils.mkdir_p(File.join(root, "__MACOSX"))
      File.write(File.join(wrapper, "images/ben_patterns.jpg"), "JPG")
      File.write(File.join(wrapper, "about.html"),
                 %(<html><body><main><p><img src="/images/ben_patterns.jpg" alt="Ben" /></p></main></body></html>))

      Dir.mktmpdir do |posts|
        Dir.mktmpdir do |pages|
          Dir.mktmpdir do |media|
            r = FilesImporter::Runner.new(root: root, posts_dir: posts, pages_dir: pages, media_root: media).import
            assert_equal [ "/media/images/ben_patterns.jpg" ], r.assets, "wrapper media resolved + copied"
            assert File.exist?(File.join(pages, "about.md")), "top-level file classifies as a page"
          end
        end
      end
    end
  end

  test "overrides force a classification and can skip files" do
    Dir.mktmpdir do |root|
      File.write(File.join(root, "ambiguous.md"), "just text with no signals")
      FileUtils.mkdir_p(File.join(root, "misc"))
      File.write(File.join(root, "misc/note.md"), "more text")

      Dir.mktmpdir do |posts|
        Dir.mktmpdir do |pages|
          Dir.mktmpdir do |media|
            runner = FilesImporter::Runner.new(
              root: root, posts_dir: posts, pages_dir: pages, media_root: media,
              overrides: { "ambiguous.md" => "page", "misc/note.md" => "skip" }
            )
            r = runner.import

            assert_equal 0, r.posts
            assert_equal 1, r.pages, "ambiguous.md forced to page"
            assert File.exist?(File.join(pages, "ambiguous.md"))
            assert_not File.exist?(File.join(posts, "note.md")), "note.md skipped"
          end
        end
      end
    end
  end

  test "the site name every <title> shares comes off titles taken from <title>" do
    Dir.mktmpdir do |root|
      %w[About Contact Links].each do |name|
        File.write(File.join(root, "#{name.downcase}.html"), "<html><head><title>The Briefcase: #{name}</title></head><body><p>#{name} text.</p></body></html>")
      end
      File.write(File.join(root, "index.html"), "<html><head><title>The Briefcase</title></head><body><p>Home.</p></body></html>")

      titles = FilesImporter::Runner.new(root: root).documents.to_h { |d| [ d.source_path, d.title ] }

      assert_equal({ "about.html" => "About", "contact.html" => "Contact", "index.html" => "The Briefcase", "links.html" => "Links" }, titles)
    end
  end

  test "parse errors during import are reported in warnings" do
    Dir.mktmpdir do |root|
      File.write(File.join(root, "good.md"), "---\ntitle: Good\n---\nHello.")
      File.write(File.join(root, "bad.md"), "---\ntitle: Bad\n---\nBroken.")

      Dir.mktmpdir do |posts|
        Dir.mktmpdir do |pages|
          Dir.mktmpdir do |media|
            runner = FilesImporter::Runner.new(root: root, posts_dir: posts, pages_dir: pages, media_root: media)
            parser = runner.instance_variable_get(:@parser)
            original_parse = parser.method(:parse)
            parser.define_singleton_method(:parse) do |abs, rel|
              raise "boom" if rel == "bad.md"
              original_parse.call(abs, rel)
            end

            result = runner.import

            assert_equal 1, result.pages
            assert_equal 1, result.warnings.size
            assert_includes result.warnings.first, "bad.md: RuntimeError boom"
          end
        end
      end
    end
  end
end
