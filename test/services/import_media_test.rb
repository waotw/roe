require "test_helper"
require "tmpdir"

# The media step File and Feed imports share: bundled files copied (HTML
# included, missing ones listed), remote ones counted and, when chosen,
# handed to the Media importer for this import only.
class ImportMediaTest < ActiveSupport::TestCase
  include ActiveJob::TestHelper

  setup { @created = [] }
  teardown { @created.each { |f| FileUtils.rm_f(f) } }

  def make_post(name, meta, body)
    slug = ContentWriter.new.write(kind: :post, filename: name, metadata: meta.merge("title" => name, "status" => "draft"), body: body)
    @created << File.join(RoeSitePaths::SITE_POSTS_PATH, "#{slug}.md")
  end

  test "bundled files behind HTML src and poster are copied; missing ones are listed" do
    Dir.mktmpdir do |root|
      Dir.mktmpdir do |media|
        FileUtils.mkdir_p(File.join(root, "images"))
        File.write(File.join(root, "images/pic.png"), "PNG")
        File.write(File.join(root, "images/still.jpg"), "JPG")
        copier = FilesImporter::MediaCopier.new(root: root, media_root: media)

        body, copied = copier.rewrite(<<~MD, "post.md")
          <img src="images/pic.png" alt="">
          <video src="https://cdn.example.com/v.mp4" poster="/images/still.jpg"></video>
          <a href="/about.html">About</a> ![gone](images/gone.jpg) [Song](song.mp3)
        MD

        assert_includes body, %(<img src="/media/images/pic.png")
        assert_includes body, %(poster="/media/images/still.jpg")
        assert_includes body, %(src="https://cdn.example.com/v.mp4"), "remote files are left for the Media importer"
        assert_includes body, %(href="/about.html"), "links to pages aren't media"
        assert_equal %w[/media/images/pic.png /media/images/still.jpg], copied.sort
        assert_equal %w[images/gone.jpg song.mp3], copier.missing.to_a.sort
      end
    end
  end

  test "media inside nested metadata is copied too" do
    Dir.mktmpdir do |root|
      Dir.mktmpdir do |media|
        File.write(File.join(root, "a.jpg"), "JPG")
        copier = FilesImporter::MediaCopier.new(root: root, media_root: media)

        meta, = copier.rewrite_metadata({ "slides" => [ { "image" => "a.jpg", "caption" => "Hi" } ] }, "post.md")

        assert_equal [ { "image" => "/media/images/a.jpg", "caption" => "Hi" } ], meta["slides"]
      end
    end
  end

  test "an import's remote media is counted, and fetched only for that import when chosen" do
    make_post("im-ours", { "import_ref" => 4242, "image" => "https://cdn.example.com/a.jpg" },
              %(![x](https://cdn.example.com/b.png) [MP3](https://cdn.example.com/ep.mp3) <video poster="https://cdn.example.com/p.jpg"></video>))
    make_post("im-other", { "image" => "https://cdn.example.com/other.jpg" }, "")

    assert_equal({ images: 3, audio: 1 }, MediaImporter.queue_for_import(4242, fetch: false))
    assert_no_enqueued_jobs(only: MediaImportJob)

    assert_enqueued_with(job: MediaImportJob, args: [ %w[images audio], "4242" ]) do
      MediaImporter.queue_for_import("4242", fetch: true)
    end
  ensure
    MediaImportJob.clear_status
  end

  test "a YouTube embed isn't fetched, and an audio embed counts as audio" do
    found = MediaImporter.external_media({}, "![Talk](https://www.youtube.com/embed/B8A7dGTX8a0?si=x) ![Ep](https://cdn.example.com/ep.mp3)")

    assert_equal [ [ "https://cdn.example.com/ep.mp3", :audio, :body ] ], found
  end

  test "the fetcher leaves a link that answers with a web page" do
    Dir.mktmpdir do |media|
      fetcher = MediaImporter::Fetcher.new(media_root: media)
      fetcher.stubs(:download).returns([ "<html></html>", "text/html; charset=utf-8" ])

      assert_nil fetcher.fetch("https://example.com/player?id=4", :images)
      assert_empty Dir.glob(File.join(media, "**", "*.*"))
    end
  end

  test "a feed's preview counts artwork, episode audio and media in the text" do
    items = [
      { title: "Ep", enclosure_url: "https://cdn.example.com/ep1.mp3", enclosure_type: "audio/mpeg",
        image_url: "https://cdn.example.com/art.jpg", content_html: %(<img src="https://cdn.example.com/in.png">) },
      { title: "Note", content_html: "<p>Text only</p>", image_url: "https://cdn.example.com/art.jpg" }
    ]

    assert_equal({ images: 2, audio: 1 }, FeedImporter.remote_media(items))
  end

  test "the notices name what was found and point to Media Imports" do
    helper = Object.new.extend(ActionView::Helpers::TextHelper, ImportMediaHelper)

    assert_equal "12 images and 1 audio file", helper.media_count_phrase({ audio: 1, images: 12 })
    assert_match(/Downloading 13 external media files in the background/, helper.remote_media_notice({ images: 12, audio: 1 }, fetching: true))
    assert_match(/1 external media file is still hosted elsewhere — download it/, helper.remote_media_notice({ images: 1 }, fetching: false))
    assert_equal "", helper.remote_media_notice({}, fetching: true)
  end
end
