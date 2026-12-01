require "test_helper"

# Jekyll and Hugo sites: what's content, and the address each page had,
# worked out the way the tool did.
class FilesImporterProfileTest < ActiveSupport::TestCase
  def site(files)
    root = Dir.mktmpdir
    files.each do |path, content|
      FileUtils.mkdir_p(File.dirname(File.join(root, path)))
      File.write(File.join(root, path), content)
    end
    root
  end

  def docs_for(root) = FilesImporter::Runner.new(root: root).documents.index_by(&:source_path)

  test "Jekyll: posts, collections and pages keep the addresses Jekyll gave them" do
    root = site(
      "_config.yml" => "permalink: pretty\ncollections:\n  posts:\n    permalink: /news/:year/:month/:day/:title/\n  docs:\n    output: true\n    permalink: /:collection/:path/\n",
      "_posts/2013-09-06-big-news.md" => "---\ntitle: Big news\ndate: \"2013-09-06 23:30:00 -0500\"\n---\nx",
      "_posts/2014-3-3-Hello-World.md" => "---\ntitle: Hello\n---\nx",
      "_docs/install/macos.md" => "---\ntitle: macOS\n---\nx",
      "about.md" => "---\ntitle: About\n---\nx",
      "pages/news.html" => "---\ntitle: News\npermalink: /news/\n---\n<h1>News</h1><p>x</p>",
      "_site/about/index.html" => "<p>built copy</p>",
      "_layouts/post.html" => "{{ content }}",
      "README.md" => "# Repo readme"
    )
    docs = docs_for(root)

    assert_equal [ "/news/2013/09/06/big-news/" ], docs["_posts/2013-09-06-big-news.md"].old_paths, "the date as written, not moved by time zone"
    assert_equal [ "/news/2014/03/03/Hello-World/" ], docs["_posts/2014-3-3-Hello-World.md"].old_paths
    assert_equal [ "/docs/install/macos/" ], docs["_docs/install/macos.md"].old_paths
    assert_nil docs["_docs/install/macos.md"].old_site_status, "a collection isn't hidden"
    assert_equal "page", docs["_docs/install/macos.md"].type_hint
    assert_equal [ "/about/" ], docs["about.md"].old_paths
    assert_equal [ "/news/" ], docs["pages/news.html"].old_paths
    assert_equal "News", docs["pages/news.html"].title
    assert_not_includes docs["pages/news.html"].body, "permalink:"
    assert_empty docs.keys.grep(%r{\A_site/|\A_layouts/|\AREADME})
  ensure
    FileUtils.rm_rf(root)
  end

  test "Jekyll's default addresses end in .html and use categories" do
    root = site("_config.yml" => "title: x\n", "_posts/2020-01-02-post.md" => "---\ntitle: P\ncategories: [Release]\n---\nx")

    assert_equal [ "/release/2020/01/02/post.html" ], docs_for(root)["_posts/2020-01-02-post.md"].old_paths
  ensure
    FileUtils.rm_rf(root)
  end

  test "Hugo: only content/ is content; addresses by section, lowercased" do
    root = site(
      "hugo.toml" => "title = 'x'\n[permalinks]\n  posts = '/:year/:month/:slug/'\n",
      "content/about.md" => "---\ntitle: About\n---\nx",
      "content/functions/strings/Contains.md" => "---\ntitle: Contains\n---\nx",
      "content/functions/_index.md" => "---\ntitle: Functions\n---\nx",
      "content/posts/2021/first.md" => "---\ntitle: First Post\ndate: 2021-04-05\nslug: first\n---\nx",
      "content/guide/index.md" => "---\ntitle: Guide\n---\nx",
      "content/templates/base.md" => "---\ntitle: Base templates\n---\nx",
      "content/glossary/_index.md" => "---\ntitle: Glossary\ncascade:\n  build:\n    render: never\n---\nx",
      "content/glossary/term.md" => "---\ntitle: term\n---\nx",
      "layouts/_default/single.html" => "{{ .Content }}",
      "public/about/index.html" => "<p>built</p>"
    )
    runner = FilesImporter::Runner.new(root: root)
    docs = runner.documents.index_by(&:source_path)

    assert_equal "Hugo", runner.profile.label
    assert_equal [ "/about/" ], docs["content/about.md"].old_paths
    assert_equal [ "/functions/strings/contains/" ], docs["content/functions/strings/Contains.md"].old_paths
    assert docs["content/functions/_index.md"].list_page
    assert_equal [ "/2021/04/first/" ], docs["content/posts/2021/first.md"].old_paths
    assert_equal [ "/guide/" ], docs["content/guide/index.md"].old_paths
    assert_not docs["content/templates/base.md"].template_like, "a section named templates is content"
    assert_equal "hidden", docs["content/glossary/term.md"].old_site_status
    assert_empty docs.keys.grep(%r{\Alayouts/|\Apublic/})

    review = FilesImporter::Review.new(runner.documents, content_dir: runner.profile.content_dir)
    assert_includes review.groups.map(&:label), "In functions/: pages"
  ensure
    FileUtils.rm_rf(root)
  end

  test "a site from no known tool has no profile" do
    root = site("notes/a.md" => "# A\n\nx")

    assert_nil FilesImporter::Runner.new(root: root).profile
  ensure
    FileUtils.rm_rf(root)
  end

  test "audio in code isn't audio, and one page with audio isn't a podcast" do
    parser = FilesImporter::Parser.new
    assert_not parser.parse_markdown("Use it like:\n\n```\n{{< audio src=/a.mp3 >}}\n```\n\nand `b.mp3`.", "docs/a.md").episode_like
    assert parser.parse_markdown("![](episode.mp3)", "a.md").episode_like

    root = site("places/bar.md" => "# Bar\n\n![](song.mp3)", "places/park.md" => "# Park\n\nx")
    groups = FilesImporter::Review.new(FilesImporter::Runner.new(root: root).documents).groups
    assert_not groups.any? { |g| g.key == "episodes" }
  ensure
    FileUtils.rm_rf(root)
  end

  test "Hugo reads permalinks from YAML config and TOML with comments" do
    yaml_root = site(
      "hugo.yaml" => "title: x\npermalinks:\n  posts: /:year/:month/:slug/\n",
      "content/posts/first.md" => "---\ntitle: First\ndate: 2022-05-06\nslug: first\n---\nx"
    )
    assert_equal [ "/2022/05/first/" ], docs_for(yaml_root)["content/posts/first.md"].old_paths

    toml_root = site(
      "hugo.toml" => "title = 'x'\n[permalinks]\n  # blog posts\n  posts = '/:year/:slug/'\n\n  notes = '/n/:slug/'\n",
      "content/notes/hello.md" => "---\ntitle: Hello\nslug: hello\n---\nx"
    )
    assert_equal [ "/n/hello/" ], docs_for(toml_root)["content/notes/hello.md"].old_paths
  ensure
    FileUtils.rm_rf(yaml_root) if yaml_root
    FileUtils.rm_rf(toml_root) if toml_root
  end
end
