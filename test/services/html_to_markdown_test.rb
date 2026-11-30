require "test_helper"

# The general HTML-to-Markdown rules every importer shares.
class HtmlToMarkdownTest < ActiveSupport::TestCase
  def convert(html)
    HtmlToMarkdown.new.convert(html)
  end

  test "the HTML's indentation doesn't become code blocks" do
    html = <<~HTML
      <div class="post">
          <h1 class="title">
            Ep: 09 -
            The Journal
          </h1>
          <div class="content">
              <p>
                I kept an audio journal.
              </p>
          </div>
      </div>
    HTML

    assert_equal "# Ep: 09 - The Journal\n\nI kept an audio journal.", convert(html)
  end

  test "boxes stay apart even when one ends in a bare link" do
    html = %(<div><p>One</p><a href="/one">show notes</a></div>\n<div><h1>Two</h1></div>)

    assert_equal "One\n\n[show notes](/one)\n\n# Two", convert(html)
  end

  test "spaces between inline elements and inside emphasis are kept" do
    assert_equal "a *b* **c** d", convert("<p>a<em> b</em> <strong>c </strong>d</p>")
  end

  test "audio and video become embeds Roe plays; an unknown file becomes a link" do
    html = <<~HTML
      <audio controls src="http://example.com/ep-1.mp3">Your browser does not support audio.</audio>
      <video title="Clip"><source src="/media/clip.mp4" type="video/mp4"></video>
      <audio src="https://example.com/stream?id=4"></audio>
    HTML

    assert_equal "![](http://example.com/ep-1.mp3)\n\n![Clip](/media/clip.mp4)\n\n[Audio](https://example.com/stream?id=4)", convert(html)
  end

  test "a YouTube embed becomes a video Roe plays; other embeds become links" do
    html = %(<iframe title="Talk" src="//www.youtube.com/embed/B8A7dGTX8a0?rel=0"></iframe><iframe src="https://player.vimeo.com/video/4"></iframe>)

    assert_equal "![Talk](https://www.youtube.com/embed/B8A7dGTX8a0?rel=0)\n\n[player.vimeo.com](https://player.vimeo.com/video/4)", convert(html)
  end

  test "Substack's markup gets Substack's converter, anything else the general one" do
    assert_instance_of SubstackImporter::Converter, HtmlToMarkdown.for(%(<div class="captioned-image-container"></div>))
    assert_instance_of HtmlToMarkdown, HtmlToMarkdown.for("<p>Hello</p>")
  end

  test "general HTML keeps elements Substack's converter would drop" do
    html = %(<div class="comment-count"><p>Kept</p></div>)

    assert_equal "Kept", convert(html)
    assert_equal "", SubstackImporter::Converter.new.convert(html)
  end

  test "figure without an image keeps its video or blockquote alongside the caption" do
    video_fig = %(<figure><video src="/media/demo.mp4"></video><figcaption>Walkthrough</figcaption></figure>)
    quote_fig = %(<figure><blockquote><p>Keep it simple.</p></blockquote><figcaption>— Ben</figcaption></figure>)

    assert_equal "![](/media/demo.mp4)\n\nWalkthrough", convert(video_fig)
    assert_equal "> Keep it simple.\n\n— Ben", convert(quote_fig)
  end

  test "media paths with spaces still become embeds" do
    html = %(<audio src="/media/ep 1.mp3" title="Ep 1"></audio>)

    assert_equal "![Ep 1](/media/ep 1.mp3)", convert(html)
  end

  test "del becomes strikethrough" do
    assert_equal "~~old~~ new", convert("<p><del>old</del> new</p>")
  end
end
