# The rules in redirects.yml, written into the static build as small HTML
# files at the old addresses. A site Roe serves answers its redirects itself
# (SiteRedirectsMiddleware, a real 301); a static build pushed by SFTP/FTPS or
# downloaded as a zip has no Roe in front of it, so without these files every
# renamed or imported address would be a 404 there.
#
# Each file has a canonical link and an instant meta refresh to the new
# address, which search engines treat much like a 301, and works on any host:
# no _redirects, .htaccess or other host config.
#
# Where a file goes: an old address with no extension gets <address>/index.html,
# which every host serves for both /old and /old/ (Apache by adding the slash,
# Netlify, Cloudflare Pages and GitHub Pages directly). An old .html address
# (/contact.html) gets that exact file.
#
# Items' own old addresses (`redirect_from:`, RedirectFrom) are written the
# same way, after the rules.
#
# Left out, and listed in the build's output:
#   - prefix rules (/p/*): the addresses under them aren't known;
#   - addresses with a query (/?p=12) or a file extension (/feed.xml,
#     /photo.jpg): a static host can't answer those with an HTML file;
#   - anything under /store/ (the build removes that folder, see
#     StaticGenerator#remove_legacy_store_files), and Roe's own paths;
#   - an old address that is still a page in the build: the page wins.
module StaticRedirects
  # Marks a file as one of these, so a later build can remove it once its rule
  # is gone without touching anything else. Read from the start of the file.
  MARKER = '<meta name="roe-redirect"'.freeze
  MARKER_BYTES = 512
  SKIPPED_PREFIXES = (SiteRedirectsMiddleware::PROTECTED_PREFIXES + %w[/store]).freeze

  Result = Struct.new(:written, :skipped, :removed, keyword_init: true)

  module_function

  # output_dir: the static build's folder. site_url: "https://example.com".
  def write(output_dir, site_url)
    output_dir = Pathname.new(output_dir)
    rules = SiteRedirectsMiddleware.rules
    written = {}
    skipped = []

    consider = lambda do |from, to|
      reason = unwritable_reason(from)
      return skipped << [ from, reason ] if reason

      file = file_for(from)
      return if written.key?(file) # an earlier rule for the same address wins, as on Roe
      return skipped << [ from, "a page in the build is at this address" ] if page_at?(output_dir, from, file)
      return skipped << [ from, "redirects to itself" ] if to.nil? || same_address?(from, to)

      written[file] = html(from, to, file, site_url)
    end

    rules.each do |rule|
      if rule[:prefix]
        skipped << [ "#{rule[:prefix]}/*", "a prefix rule: the addresses under it aren't known" ]
        next
      end

      from = rule[:exact].presence || "/" # the middleware keeps "/" as ""
      consider.call(from, destination(rules, from))
    end

    # Items' own old addresses (redirect_from:). A redirects.yml rule that
    # matches the address still decides, as it does on Roe, where the rules
    # are answered before the 404 that redirect_from waits for.
    RedirectFrom.entries.each do |entry|
      consider.call(entry.from, destination(rules, entry.from) || entry.record&.public_url)
    end

    removed = remove_stale(output_dir, written.keys)
    written.each do |file, content|
      path = output_dir.join(file)
      FileUtils.mkdir_p(path.dirname)
      File.write(path, content) unless path.exist? && File.read(path) == content
    end

    Result.new(written: written.keys.sort, skipped: skipped, removed: removed)
  end

  def unwritable_reason(from)
    return "not an address on this site" unless from.start_with?("/") && !from.start_with?("//")
    return "the home page" if from == "/"
    return "has a query (?…), which a static host can't match" if from.include?("?") || from.include?("#")
    return "not a usable address" if from.split("/").any? { |part| part == ".." || part == "." }
    return "one of Roe's own addresses" if SKIPPED_PREFIXES.any? { |p| from == p || from.start_with?("#{p}/") }

    ext = File.extname(from).downcase
    "a file address (#{ext}): needs the host's own redirect settings" if ext.present? && !%w[.html .htm].include?(ext)
  end

  # Relative to the build folder.
  def file_for(from)
    path = from.delete_prefix("/")
    File.extname(path).present? ? path : "#{path}/index.html"
  end

  # A page the build wrote at this address: <address>.html, or the file this
  # would be written to when it isn't one of these.
  def page_at?(output_dir, from, file)
    candidates = [ file ]
    candidates << "#{from.delete_prefix('/')}.html" if File.extname(from).empty?
    candidates.any? do |candidate|
      path = output_dir.join(candidate)
      path.file? && !redirect_file?(path)
    end
  end

  # Where Roe would send this address: the first rule that matches it, as in
  # SiteRedirectsMiddleware#match, so an earlier prefix rule still wins.
  def destination(rules, from)
    rule = rules.find do |r|
      r[:prefix] ? from.start_with?("#{r[:prefix]}/") || from == r[:prefix] : from == r[:exact]
    end
    return nil unless rule

    to = rule[:to].dup
    if rule[:prefix]
      remainder = from.delete_prefix(rule[:prefix])
      to += remainder unless remainder.empty? || remainder == "/"
    end
    to
  end

  def same_address?(from, to)
    to.partition(/[?#]/).first.chomp("/") == from.chomp("/")
  end

  def html(from, to, file, site_url)
    href = relative_href(to, file)
    canonical = to.start_with?("/") && !to.start_with?("//") ? "#{site_url.chomp('/')}#{to}" : to
    e = ->(s) { ERB::Util.html_escape(s) }

    <<~HTML
      <!DOCTYPE html>
      <html lang="en">
      <head>
      <meta charset="utf-8">
      #{MARKER} content="#{e.(from)}">
      <title>Moved</title>
      <link rel="canonical" href="#{e.(canonical)}">
      <meta http-equiv="refresh" content="0; url=#{e.(href)}">
      <script>location.replace(#{href.to_json} + location.hash)</script>
      </head>
      <body>
      <p>This page has moved to <a href="#{e.(href)}">#{e.(canonical)}</a>.</p>
      </body>
      </html>
    HTML
  end

  # Like StaticGenerator#rewrite_urls: a link within the site becomes relative
  # and points at the .html file, so it works on hosts that don't map /x to
  # x.html. Anything else (https://…) is kept as written.
  def relative_href(to, file)
    return to unless to.start_with?("/") && !to.start_with?("//")

    depth = file.count("/")
    prefix = depth.positive? ? "../" * depth : "./"
    path, sep, tail = to.partition(/[?#]/)
    clean = path.delete_prefix("/").chomp("/")
    target =
      if clean.empty? || clean == "index" then ""
      elsif File.extname(clean).present? then clean
      else "#{clean}.html"
      end
    "#{prefix}#{target}#{sep}#{tail}"
  end

  def redirect_file?(path)
    File.open(path, "rb") { |f| f.read(MARKER_BYTES).to_s.include?(MARKER) }
  rescue SystemCallError
    false
  end

  # Redirect files from earlier builds whose rule is gone, and the folders
  # they leave empty. Only files carrying MARKER are touched.
  def remove_stale(output_dir, keep)
    keep = keep.to_set
    removed = []
    Dir.glob(output_dir.join("**", "*.{html,htm}").to_s).each do |file|
      relative = Pathname(file).relative_path_from(output_dir).to_s
      next if keep.include?(relative)
      next unless redirect_file?(file)

      File.delete(file)
      removed << relative
    end

    removed.map { |r| output_dir.join(r).dirname }.uniq.sort_by { |d| -d.to_s.length }.each do |dir|
      while dir != output_dir && dir.directory? && Dir.empty?(dir)
        Dir.rmdir(dir)
        dir = dir.dirname
      end
    end
    removed.sort
  end
end
