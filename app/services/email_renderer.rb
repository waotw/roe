class EmailRenderer
  FRONTMATTER_RE = /\A---\r?\n(.*?)\r?\n---\r?\n?/m

  def self.template_path(template_name)
    File.join(RoeSitePaths::SITE_PATH, "emails", "#{template_name}.md")
  end

  def self.parse_template(raw)
    text = raw.to_s
    match = text.match(FRONTMATTER_RE)
    return [ {}, text ] unless match

    metadata = YAML.safe_load(match[1], permitted_classes: [ Date, Time ])
    metadata = {} unless metadata.is_a?(Hash)
    [ metadata, text[match[0].length..] ]
  rescue Psych::SyntaxError
    [ {}, text ]
  end

  # Templates default to enabled when omitted (no frontmatter needed).
  # Set `enabled: false` in the template's frontmatter to turn it off.
  def self.enabled?(template_name)
    path = template_path(template_name)
    return true unless File.exist?(path)

    metadata, = parse_template(File.read(path))
    metadata["enabled"] != false
  end

  def self.set_enabled(template_name, enabled)
    path = template_path(template_name)
    return false unless File.exist?(path)

    metadata, body = parse_template(File.read(path))
    if enabled
      metadata.delete("enabled")
    else
      metadata["enabled"] = false
    end

    updated = if metadata.empty?
      body
    else
      "#{metadata.to_yaml}---\n#{body}"
    end
    File.write(path, updated)
    true
  end

  def self.render(template_name, variables = {})
    path = template_path(template_name)

    unless File.exist?(path)
      raise "Email template not found: #{template_name}"
    end

    _, content = parse_template(File.read(path))
    content = content.dup

    # Replace @variables with actual values
    variables.each do |key, value|
      content.gsub!("@#{key}", value.to_s)
    end

    # Convert markdown to HTML
    html = Kramdown::Document.new(content).to_html

    # Wrap in basic email styling
    wrap_in_email_layout(html)
  end

  def self.render_content(content)
    _, body = parse_template(content)

    # Convert markdown to HTML
    html = Kramdown::Document.new(body).to_html

    # Wrap in basic email styling
    wrap_in_email_layout(html)
  end

  private

  def self.wrap_in_email_layout(html)
    styles = email_styles

    <<~HTML
      <!DOCTYPE html>
      <html>
      <head>
        <meta charset="utf-8">
        <style>
          body {
            font-family: #{styles[:font_body]};
            line-height: 1.6;
            color: #{styles[:color_text]};
            max-width: 600px;
            margin: 0 auto;
            padding: 20px;
          }
          a { color: #{styles[:color_primary]}; text-decoration: none; }
          a:hover { text-decoration: underline; }
          h1 {
            font-family: #{styles[:font_heading]};
            font-size: 24px;
            margin-bottom: 20px;
          }
          hr { border: none; border-top: 1px solid #e5e7eb; margin: 30px 0; }
        </style>
      </head>
      <body>
        #{html}
      </body>
      </html>
    HTML
  end

  def self.email_styles
    # Roe's theme system stores the active theme's files flat under
    # /site/theme/ (egg.css, checkout.js, optional email.yml). The
    # earlier `Rails.root.join('themes', theme_name)` form pointed at a
    # path that never existed under either the current/ or versioned
    # layout, so this always silently fell through to defaults.
    email_yml = File.join(RoeSitePaths::SITE_PATH, "theme", "email.yml")

    if File.exist?(email_yml)
      SiteFile.read_yaml(email_yml).symbolize_keys
    else
      default_email_styles
    end
  end

  def self.default_email_styles
    {
      font_body: "-apple-system, BlinkMacSystemFont, 'Segoe UI', sans-serif",
      font_heading: "Georgia, serif",
      color_primary: "#2563eb",
      color_text: "#333"
    }
  end
end
