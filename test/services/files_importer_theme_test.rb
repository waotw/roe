require "test_helper"
require "tmpdir"

class FilesImporterThemeTest < ActiveSupport::TestCase
  test "extracts colors, fonts, sizes, and widths from plain CSS without variables" do
    Dir.mktmpdir do |dir|
      File.write(File.join(dir, "style.css"), <<~CSS)
        body {
          background-color: #faf8f5;
          color: #222222;
          font-family: Georgia, serif;
          font-size: 18px;
        }
        h1 {
          color: #111111;
          font-family: "Helvetica Neue", sans-serif;
          font-size: 36px;
        }
        a { color: #c0392b; }
        a:hover { color: #96281b; }
        code { background: #f0ece4; color: #333333; font-family: "JetBrains Mono", monospace; }
        hr { border-top: 1px solid #d8d3c8; }
        main { max-width: 720px; }
        aside.sidebar { width: 220px; }
      CSS

      theme = FilesImporter::ThemeExtractor.extract(dir)
      assert theme
      assert_equal "#faf8f5", theme.tokens["--color-bg"]
      assert_equal "#222222", theme.tokens["--color-text"]
      assert_equal "#111111", theme.tokens["--color-heading"]
      assert_equal "#c0392b", theme.tokens["--color-link"]
      assert_equal "#96281b", theme.tokens["--color-hover"]
      assert_equal "#f0ece4", theme.tokens["--color-code-bg"]
      assert_equal "#d8d3c8", theme.tokens["--color-border"]
      assert_equal "Georgia, serif", theme.tokens["--font-body"]
      assert_equal '"Helvetica Neue", sans-serif', theme.tokens["--font-heading"]
      assert_equal '"JetBrains Mono", monospace', theme.tokens["--font-mono"]
      assert_equal "18px", theme.tokens["--text-base"]
      assert_equal "36px", theme.tokens["--text-4xl"]
      assert_equal "720px", theme.tokens["--container-width"]
      assert_equal [ "style.css" ], theme.sources
    end
  end

  test "resolves :root custom properties and extracts dark-mode overrides" do
    Dir.mktmpdir do |dir|
      File.write(File.join(dir, "main.css"), <<~CSS)
        :root {
          --bg: #ffffff;
          --fg: #1a1a1a;
          --accent: #0055cc;
        }
        body { background: var(--bg); color: var(--fg); }
        a { color: var(--accent); }

        @media (prefers-color-scheme: dark) {
          :root {
            --bg: #101418;
            --fg: #e8edf2;
            --accent: #66b2ff;
          }
          body { background: var(--bg); color: var(--fg); }
          a { color: var(--accent); }
        }
      CSS

      theme = FilesImporter::ThemeExtractor.extract(dir)
      assert theme
      assert_equal "#ffffff", theme.tokens["--color-bg"]
      assert_equal "#0055cc", theme.tokens["--color-link"]
      assert_equal "#101418", theme.dark_tokens["--color-bg"]
      assert_equal "#e8edf2", theme.dark_tokens["--color-text"]
      assert_equal "#66b2ff", theme.dark_tokens["--color-link"]
    end
  end

  test "extracts tokens from inline HTML style blocks and detects Google Fonts" do
    Dir.mktmpdir do |dir|
      File.write(File.join(dir, "index.html"), <<~HTML)
        <html>
          <head>
            <link rel="stylesheet" href="https://fonts.googleapis.com/css2?family=Newsreader">
            <style>
              body { background: #fffdf9; color: #2b2b2b; font-family: 'Newsreader', serif; }
              a { color: #b5451b; }
            </style>
          </head>
          <body><h1>Hello</h1></body>
        </html>
      HTML

      theme = FilesImporter::ThemeExtractor.extract(dir)
      assert theme
      assert_equal "#fffdf9", theme.tokens["--color-bg"]
      assert_equal "#b5451b", theme.tokens["--color-link"]
      assert_equal [ "https://fonts.googleapis.com/css2?family=Newsreader" ], theme.font_links
    end
  end

  test "returns nil when no usable CSS tokens exist" do
    Dir.mktmpdir do |dir|
      File.write(File.join(dir, "post.md"), "# Just markdown\n")
      assert_nil FilesImporter::ThemeExtractor.extract(dir)
    end
  end

  test "ThemeWriter generates a custom theme outside the updater with tokens applied" do
    theme = FilesImporter::ThemeExtractor::Theme.new(
      tokens: {
        "--color-bg" => "#faf8f5",
        "--color-link" => "#c0392b",
        "--font-body" => "Georgia, serif",
        "--container-width" => "720px"
      },
      dark_tokens: { "--color-bg" => "#101418" },
      sources: [ "style.css" ],
      font_links: []
    )

    filename = FilesImporter::ThemeWriter.write(theme, name: "my-blog", activate: false)
    assert_equal "my-blog-imported.css", filename

    path = File.join(RoeSitePaths::SITE_PATH, "theme", filename)
    assert File.exist?(path)
    css = File.read(path)
    assert_includes css, "Roe Theme: My Blog Imported"
    assert_not_includes css, "Bundled with:"
    assert_includes css, "--color-bg: #faf8f5;"
    assert_includes css, "--color-link: #c0392b;"
    assert_includes css, "--font-body: Georgia, serif;"
    assert_includes css, "--container-width: 720px;"
    assert_includes css, "--color-bg: #101418;"
  ensure
    File.delete(path) if path && File.exist?(path)
  end
end
