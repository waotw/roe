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
    assert_includes css, "color-scheme: light dark;", "the old site had a dark mode, so the theme keeps one"
  ensure
    File.delete(path) if path && File.exist?(path)
  end

  test "a site with no dark mode gets a light-only starter theme, so a dark-mode computer still sees its colours" do
    theme = FilesImporter::ThemeExtractor::Theme.new(
      tokens: { "--color-link" => "#323131" }, dark_tokens: {}, sources: [ "style.css" ], font_links: []
    )
    filename = FilesImporter::ThemeWriter.write(theme, name: "light-blog", activate: false)
    path = File.join(RoeSitePaths::SITE_PATH, "theme", filename)
    css = File.read(path)

    assert_includes css, "color-scheme: light;"
    assert_not_includes css, "prefers-color-scheme: dark"
    assert_not_includes css, "--color-bg: #121212;", "Roe's dark background is gone"
    assert_includes css, "/* ==== DARK MODE ==== */"
    assert_includes css, "/* ==== BASE ==== */"
    assert_equal css.count("{"), css.count("}"), "only whole blocks removed"
    assert_includes css, ".post mark {", "rules outside the dark blocks are kept"
  ensure
    File.delete(path) if path && File.exist?(path)
  end

  test "finds the site's accent, logo colour and post-link look, and the starter theme carries them" do
    Dir.mktmpdir do |dir|
      File.write(File.join(dir, "style.css"), <<~CSS)
        body { color: #323131; }
        a { color: #323131; }
        a:hover { background-color: #a8e7ff; color: #fff; }
        .logo a { color: #a8e7ff; text-decoration: none; }
        .content a { color: #323131; text-decoration: none; box-shadow: inset 0 -8px 0 #a8e7ff; }
        .content a:hover { background-color: #a8e7ff; color: #fff; }
        .content blockquote { border-left: 2px solid #a8e7ff; }
        .meta { color: #bfbfbf; border-bottom: 1px solid #efefef; }
        footer a { border-bottom: 1px solid #a8e7ff; }
        .note { color: #c0392b; }
      CSS
      File.write(File.join(dir, "mediaelementplayer.css"), ".mejs a { color: #c0392b } .mejs b { color: #c0392b } .mejs i { color: #c0392b } .mejs u { color: #c0392b }")

      theme = FilesImporter::ThemeExtractor.extract(dir)
      t = theme.tokens
      assert_equal "#a8e7ff", t["--color-accent"], "the colour used most that isn't grey; player CSS doesn't count"
      assert_equal "#a8e7ff", t["--color-highlight-text"]
      assert_equal "#a8e7ff", t["--color-logo"]
      assert_equal "#323131", t["--color-visited"], "Roe colours links with the visited colour, so it follows the link colour"
      assert_equal [ "#a8e7ff", "8px", "highlight" ], t.values_at("--color-link-underline", "--link-underline-size", "--link-underline-style")
      assert_equal [ "#a8e7ff", "#fff" ], t.values_at("--color-hover-bg", "--color-hover"),
        "white hover text stands when the hover has a background"
      assert_equal "#a8e7ff", t["--color-blockquote-border"]

      css = FilesImporter::ThemeWriter.new(theme, name: "x", activate: false).send(:build_css, "x-imported")
      root = css[/:root\s*\{.*?\n\}/m]
      assert_includes root, "--color-link-underline: #a8e7ff;"
      assert_includes root, "--color-logo: #a8e7ff;"
      assert_includes root, "--color-hover: #fff;"
      assert_equal 1, root.scan("--color-hover-bg:").size, "declared once, whichever copy of default.css"
      assert_includes root, "--color-hover-bg: #a8e7ff;"
      assert_includes css, "background-color: var(--color-hover-bg);"
      assert_not_includes root, "--link-underline-style", "the style picks the rule, it isn't a variable"
      global = css[css.index("/* ==== POST/PAGE GLOBAL ==== */")...css.index("/* ==== POST/PAGE SINGLE ==== */")]
      assert_includes global, "box-shadow: inset 0 calc(-1 * var(--link-underline-size)) 0 var(--color-link-underline);"
      assert_includes global, "border-left-color: var(--color-blockquote-border);"
      assert global.index("border-left-color: var(--color-blockquote-border)") > global.index(".content blockquote {"),
        "after the rule it adjusts"
    end
  end

  test "the palette lists the site's colours most used first, and the reviewer's choices replace what was detected" do
    Dir.mktmpdir do |dir|
      File.write(File.join(dir, "style.css"), <<~CSS)
        body { color: #333; background: #FFF; }
        a { color: #c0392b; }
        .logo a { color: #a8e7ff; }
        .content a { box-shadow: inset 0 -8px 0 #a8e7ff; }
        .content blockquote { border-left: 2px solid #a8e7ff; }
        .box { border: 1px solid rgba(0, 0, 0, 0.1); }
      CSS
      theme = FilesImporter::ThemeExtractor.extract(dir)

      assert_equal "#a8e7ff", theme.palette.first[:color]
      assert_equal 3, theme.palette.first[:uses]
      assert_equal [ ".logo a", ".content a", ".content blockquote" ], theme.palette.first[:where]
      assert_includes theme.palette.map { |e| e[:color] }, "#ffffff", "#FFF and #fff are one colour"
      assert_includes theme.palette.map { |e| e[:color] }, "rgba(0, 0, 0, 0.1)"

      chosen = theme.with_colors(
        "--color-link" => "#a8e7ff", "--color-logo" => "", "--color-link-underline" => "",
        "--color-accent" => "red;} body{display:none", "--font-body" => "Comic Sans"
      ).tokens
      assert_equal "#a8e7ff", chosen["--color-link"]
      assert_nil chosen["--color-logo"], "blank is Roe's default"
      assert_nil chosen["--link-underline-style"], "no underline colour, no underline rule"
      assert_equal theme.tokens["--color-accent"], chosen["--color-accent"], "a value that isn't a colour is ignored"
      assert_nil chosen["--font-body"], "only colours"
      assert_equal "#a8e7ff", theme.tokens["--color-logo"], "the detected theme is left as it was"
    end
  end

  test "every colour variable in Roe's default theme can be chosen, plus the starter theme's own" do
    vars = FilesImporter::ThemeWriter.color_variables
    assert_equal "#ffffff", vars["--color-bg"]
    assert_equal "var(--color-text)", vars["--color-hover"]
    assert vars.key?("--color-link-underline")
    assert_nil vars["--color-accent"]
  end

  test "a dark accent isn't used as the highlight behind text" do
    Dir.mktmpdir do |dir|
      File.write(File.join(dir, "style.css"), <<~CSS)
        body { color: #111; background: #fff; }
        a { color: #0c3f59; text-decoration-color: #0c3f59; }
        h1 { color: #0c3f59; }
        .tag { border: 1px solid #0c3f59; }
      CSS
      t = FilesImporter::ThemeExtractor.extract(dir).tokens
      assert_equal "#0c3f59", t["--color-accent"]
      assert_nil t["--color-highlight-text"]
      assert_equal "line", t["--link-underline-style"]
    end
  end
end
