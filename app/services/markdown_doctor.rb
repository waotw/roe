# frozen_string_literal: true

# Diagnostics for Roe-authored Markdown.
#
# Checks:
#   1. Fence validity — backtick fences must be 3 or 4 backticks long (1 is
#      allowed inline but not alone on a line; 2 and 5+ are invalid).
#   2. Fence matching — an opening fence must be closed by a fence of the same
#      length. A 4-backtick fence should contain a nested 3-backtick fence;
#      otherwise it should be 3.
#   3. List spacing — a list item immediately following a non-list element
#      without a blank line in between. Kramdown/Roe needs the blank line.
#
# Takes CONTENT, not a path: the editor lints the text in the textarea, which
# hasn't been saved yet, so reading from disk would check the wrong thing.
# .diagnose_file is the convenience for callers that do have a file.
#
# DEPENDENCY-FREE ON PURPOSE. bin/roe-markdown-doctor requires this file
# directly rather than booting Rails, so it must stay plain Ruby — no
# ActiveSupport (`present?`, `blank?`) and nothing from the app.
require "set"

class MarkdownDoctor
  ISSUE_TYPES = {
    invalid_fence_length: "Invalid backtick count",
    mismatched_fence: "Mismatched closing backticks",
    nested_same_length_fence: "Nested block uses the same backtick count",
    four_fence_without_nesting: "4-backtick block with nothing nested inside",
    unclosed_fence: "Unclosed block",
    list_spacing: "List missing a blank line above it",
    unindented_blockquote_in_list: "Unindented blockquote breaking a list",
    absorbed_by_list: "Heading or block pulled into the list above",
    orphaned_footnote: "Footnote reference with no definition",
    unused_footnote: "Footnote defined but never referenced",
    duplicate_footnote: "Footnote defined more than once",
    over_indented_fence: "Block indented too far",
    unindented_fence_in_list: "Unindented block breaking a list",
    under_indented_footnote: "Footnote line not indented enough",
    list_indent_too_shallow: "List item not indented enough to nest",
    unindented_footnote_line: "Footnote line not indented",
    content_after_footnotes: "Text below footnotes shows above them",
    marker_across_lines: "Formatting marker left open",
    broken_anchor_link: "Link to a missing heading or id",
    broken_internal_link: "Link to a missing file",
    unclear_internal_link: "Link matches more than one file",
    unclear_name: "Name matches more than one item",
    draft_link: "Link to a draft",
    old_address: "Link uses an older URL",
    missing_media: "Media file missing from library",
    site_name: "Names one of the site's own posts or pages"
  }.freeze

  ROE_BLOCK_LABELS = {
    "card"       => "Card",
    "collection" => "Collection",
    "gallery"    => "Gallery",
    "form"       => "Form",
    "button"     => "Button",
    "search"     => "Search block"
  }.freeze

  LANGUAGE_LABELS = {
    "js" => "JavaScript", "javascript" => "JavaScript",
    "ts" => "TypeScript", "typescript" => "TypeScript",
    "md" => "Markdown", "markdown" => "Markdown",
    "rb" => "Ruby", "ruby" => "Ruby",
    "py" => "Python", "python" => "Python",
    "sh" => "Shell", "bash" => "Bash", "zsh" => "Zsh", "shell" => "Shell",
    "yml" => "YAML", "yaml" => "YAML",
    "json" => "JSON", "html" => "HTML", "css" => "CSS", "scss" => "SCSS",
    "xml" => "XML", "sql" => "SQL", "toml" => "TOML", "erb" => "ERB",
    "txt" => "Text", "text" => "Text"
  }.freeze

  # Which issues Fix All is allowed to touch.
  #
  # Only where there is exactly one correct rewrite and no guess about intent.
  # The fence problems are all excluded on purpose: an unclosed fence has no
  # knowable closing point, and choosing wrongly swallows the rest of the
  # document into a code block. Same for a mismatched closer — changing the
  # opener and changing the closer mean different things, and only the author
  # knows which was meant. Those stay as warnings.
  #
  # content_after_footnotes moves text to where it already renders, so the
  # page doesn't change — the file just stops misleading. It's withheld
  # (issue[:unsafe]) when the text below holds an unclosed fence, because
  # moved above the notes, that fence would swallow them.
  #
  # old_address swaps a link for the address it already arrives at (a
  # product's /store/<name> for /products/<name>), so the page goes to the
  # same place. Only found when address_status is given, as in the editor.
  FIXABLE_TYPES = %i[
    old_address
    list_spacing
    unindented_blockquote_in_list
    absorbed_by_list
    under_indented_footnote
    unindented_footnote_line
    content_after_footnotes
  ].freeze

  def self.fixable?(type)
    FIXABLE_TYPES.include?(type.to_sym)
  end

  # `[^label]` anywhere in a line, and `[^label]:` starting one. Kramdown takes
  # any label without whitespace — digits, dashes and underscores all work — and
  # allows the definition to be indented.
  FOOTNOTE_REF_RE = /\[\^([^\]\s]+)\]/
  FOOTNOTE_DEF_RE = /^\s*\[\^([^\]\s]+)\]:/
  INLINE_CODE_RE = /`[^`]*`/

  # Up to three spaces of indentation, because that's what kramdown accepts —
  # a fence indented that far still opens a code block. Anchoring at column
  # zero meant an indented fence wasn't seen at all, so its partner looked like
  # a lone opener and every one of them was reported as an unclosed fence.
  #
  # Four or more is deliberately not a fence: at top level that's an indented
  # code block, and inside a list item or footnote it's a continuation, where
  # the fence belongs to a context this doesn't track.
  #
  # The indent is not captured, so the group numbers every check reads stay put.
  FENCE_RE = /^ {0,3}(\`+)([^\`]*?)\s*$/
  LIST_RE  = /^(\s*)(?:[-*+]|\d+\.)\s+/
  # Indent, marker and the space after it. The column the item's own content
  # starts at is what a child has to reach to nest under it.
  LIST_PARTS_RE = /^( *)([-*+]|\d+\.)( +)/
  # Four or more spaces: too far to be a fence, so kramdown reads it as an
  # indented code block instead of opening one.
  OVER_INDENTED_FENCE_RE = /^( {4,})(`{3,})([^`]*)$/
  BLOCKQUOTE_RE = /^>/
  HEADING_RE = /^\s*\#{1,6}(\s|$)/
  SETEXT_UNDERLINE_RE = /^\s*(=+|-+)\s*$/
  HR_RE = /^\s*(?:-{3,}|\*{3,}|_{3,})\s*$/
  # An in-page link: `[text](#anchor)` or `href="#anchor"`. The anchor is in
  # group 1 or 2.
  ANCHOR_LINK_RE = /\[[^\]]*\]\(#([^)\s]+)\)|href=["']#([^"']+)["']/
  # Links to the site's own files: `[[posts/x]]`, `[[posts/x|text]]`, and
  # `[text](/posts/x.md)`. The target is in group 1 or 2. Same shapes as
  # InternalLinks, kept here so the CLI runs without Rails.
  INTERNAL_LINK_RE = %r{\[\[([^\[\]|\n]+?)(?:\|[^\[\]\n]*)?\]\]|\]\((?!(?:[a-z][a-z0-9+.-]*:)|//)([^)\s?#]+?\.md(?:#[^)\s]*)?)\)}i

  # gfm: whether the site renders with Kramdown's GFM parser, which Roe uses
  # when soft line breaks are on (HasMarkdownExtensions#to_html). The two
  # parsers nest lists differently, and a rule that's right for one is a
  # false alarm for the other.
  def self.diagnose(content, page_ids: nil, gfm: false, link_status: nil, name_matches: nil,
                    address_status: nil, media_exists: nil, site_names: nil)
    new(content, page_ids: page_ids, gfm: gfm, link_status: link_status, name_matches: name_matches,
                 address_status: address_status, media_exists: media_exists, site_names: site_names).diagnose
  end

  def self.diagnose_file(path, gfm: false)
    new(File.read(path), gfm: gfm).diagnose
  end

  # page_ids: the id of every element on the rendered page, for checking
  # `[text](#anchor)` links against. Optional — the CLI runs without Rails and
  # can't render, so it passes nothing and that check is skipped. The editor's
  # endpoint renders the post and passes them in. They come from the real page
  # rather than from re-deriving heading ids here: collection items, glossary
  # terms and galleries make ids of their own, and a guess would call good
  # links broken.
  #
  # link_status: a callable taking a link target and returning what
  # InternalLinks.status does ([:ok | :draft | :missing | :ambiguous, detail]),
  # for checking links to the site's files. Optional, like page_ids.
  #
  # name_matches: a callable taking a card's `post:`/`product:` value and
  # returning a description of every item it could mean, the one Roe uses
  # first (ItemName.matches). Optional too. Also used for a collection's
  # `order:` names.
  #
  # address_status: a callable taking a link written as an address
  # (`/posts/x`, `/about`, `/documentation/roe/cards`) and returning
  # [:ok | :draft | :missing, detail], like link_status. Optional.
  #
  # media_exists: a callable taking a `/media/...` path and returning whether
  # the file is there. Optional.
  #
  # site_names: for text that ships to many sites (Roe's own docs), a callable
  # taking where a name is (:card, or :order with the collection's source)
  # and returning true when names there mean the site's own posts and pages.
  # Those can't be checked here: the name works on a site that has that item
  # and nowhere else. Optional; without it every name is checked.
  def initialize(content, page_ids: nil, gfm: false, link_status: nil, name_matches: nil,
                 address_status: nil, media_exists: nil, site_names: nil)
    @options = { page_ids: page_ids, gfm: gfm, link_status: link_status, name_matches: name_matches,
                 address_status: address_status, media_exists: media_exists, site_names: site_names }
    @lines = content.to_s.lines
    @issues = []
    @page_ids = page_ids
    @link_status = link_status
    @name_matches = name_matches
    @address_status = address_status
    @media_exists = media_exists
    @site_names = site_names
    @gfm = gfm
  end

  def diagnose
    skip_front_matter!
    check_fences
    check_list_spacing
    check_absorbed_blocks
    check_list_interruptions
    check_footnotes
    check_footnote_placement
    check_indentation
    check_markers_across_lines
    check_anchor_links if @page_ids
    check_internal_links if @link_status
    check_address_links if @address_status
    check_card_names if @name_matches
    check_order_names if @name_matches
    check_media if @media_exists
    @issues.each do |issue|
      issue[:fixable] = self.class.fixable?(issue[:type]) && !issue.delete(:unsafe)
    end
    @issues
  end

  # Content with every fixable issue corrected, and the issues it corrected.
  # Anything not in FIXABLE_TYPES is left exactly as written.
  #
  # Returns [fixed_content, applied_issues]. Applying to already-clean content
  # returns it unchanged, so this is safe to run repeatedly.
  def fix
    issues = diagnose
    fixable = issues.select { |i| i[:fixable] }
    return [ @lines.join, [] ] if fixable.empty?

    # Moving text above the footnotes shifts every line number below the
    # notes, so it goes first and alone, and the rest is worked out afresh on
    # the result — the line-by-line fixes then find the moved lines where they
    # now are. After the move nothing is below the notes, so it can't recur;
    # @moved is a guard all the same.
    if !@moved && (move = fixable.find { |i| i[:type] == :content_after_footnotes })
      next_pass = self.class.new(move_above_footnotes(move), **@options)
      next_pass.instance_variable_set(:@moved, true)
      moved, more = next_pass.fix
      return [ moved, [ move, *more ] ]
    end

    # Work back to front so earlier line numbers stay valid as lines shift.
    out = @lines.dup
    fixable.sort_by { |i| -i[:line] }.each do |issue|
      idx = issue[:line] - 1
      next unless out[idx]

      case issue[:type]
      when :list_spacing, :absorbed_by_list
        # Both want the same thing: a blank line above. Insert rather than
        # replace so the line above is untouched.
        out.insert(idx, "\n")
      when :unindented_blockquote_in_list, :unindented_footnote_line
        # A `>` at column 0 escapes the list; four spaces keeps it in the item.
        # The same four spaces keep a line in the footnote above it.
        out[idx] = "    " + out[idx]
      when :under_indented_footnote
        # Already indented, just not to four. Top it up rather than prepending,
        # so the line ends up at four rather than four-plus-what-was-there.
        out[idx] = "    " + out[idx].sub(/\A[ \t]+/, "")
      when :old_address
        # Only where it's a link's address, so the same text elsewhere on
        # the line (in prose, in code) stays as written.
        out[idx] = out[idx].gsub(/(\]\(<?|href=["'])#{Regexp.escape(issue[:target])}(?=[)\s>"'])/) do
          "#{Regexp.last_match(1)}#{issue[:replacement]}"
        end
      end
    end

    [ out.join, fixable ]
  end

  # The same options as diagnose. Without address_status, links aren't
  # checked, so old addresses stay as written.
  def self.fix(content, **options)
    new(content, **options).fix
  end

  private

  # Formatting that opens and doesn't close where it needs to, so the markers
  # print as written. Tested against the renderer, not assumed:
  #
  #   ==highlight==   must open and close on one line. process_highlights
  #                   works a line at a time, so `==` with its partner on the
  #                   next line shows both `==` on the page. **bold**, _em_,
  #                   ~~strike~~ and `code` are fine across a line break.
  #
  #   any of them     must close in the same paragraph. A blank line ends the
  #                   paragraph, and `**` left open there prints as `**`.
  #
  # Warning only: where the closing marker was meant to go is the writer's call.
  #
  # Per paragraph: lines between blank lines, skipping code, headings, lists'
  # markers and HTML. Inline code is removed first so `a==b` in backticks says
  # nothing, and `\*` escapes don't count.
  MARKERS = {
    "**" => "bold", "__" => "bold", "~~" => "strikethrough", "==" => "highlight"
  }.freeze

  def check_markers_across_lines
    paragraph = [] # [[line_num, text], ...]
    flush = lambda do
      check_paragraph_markers(paragraph)
      paragraph = []
    end

    scan_lines do |line, line_num, inside_code_block|
      # Code, fences and blank lines end a paragraph and aren't part of one.
      if inside_code_block || line.match?(FENCE_RE) || line.strip.empty?
        flush.call
        next
      end
      # A heading is a paragraph of its own, as is the start of a list item or
      # a footnote — each begins a new one.
      flush.call if line.match?(HEADING_RE) || line.match?(LIST_RE) || line.match?(FOOTNOTE_DEF_RE)
      paragraph << [ line_num, line ]
      flush.call if line.match?(HEADING_RE)
    end
    flush.call
  end

  def check_paragraph_markers(paragraph)
    return if paragraph.empty?

    open = {} # marker => line it opened on
    paragraph.each do |line_num, raw|
      # Replace inline code, escaped markers, and HTML tags with a non-space
      # placeholder ("X") rather than stripping them to "". Stripping to ""
      # turned "**`code` and such:**" into "** and such:**", which made the
      # opening "**" look space-padded on both sides (skipped as math/operator),
      # causing both false positives on valid bold-code and missed warnings on
      # actually unclosed "**`code` and such".
      text = raw.gsub(INLINE_CODE_RE, "X").gsub(/\\[*_~=]/, "X").gsub(/<[^>]*>/, "X")

      MARKERS.each_key do |marker|
        # Runs of exactly two: `===` (a setext underline, a comparison) and
        # `****` aren't markers. Nor is one with a space on both sides —
        # `2 ** 3`, `a == b` — which can neither open nor close formatting.
        c = Regexp.escape(marker[0])
        pattern = /(?<![#{c}])#{Regexp.escape(marker)}(?![#{c}])/
        count = 0
        text.scan(pattern) do
          match = Regexp.last_match
          spaced_before = match.pre_match.empty? || match.pre_match[-1].match?(/\s/)
          spaced_after = match.post_match.empty? || match.post_match[0].match?(/\s/)
          count += 1 unless spaced_before && spaced_after
        end
        count.times do
          if open.key?(marker)
            opened = open.delete(marker)
            next unless marker == "==" && opened != line_num

            @issues << {
              type: :marker_across_lines,
              line: opened,
              message: "This ==highlight== closes on a later line. Keep both == on the same line, or they'll print as text on the page."
            }
          else
            open[marker] = line_num
          end
        end
      end
    end

    open.each do |marker, line_num|
      @issues << {
        type: :marker_across_lines,
        line: line_num,
        message: "This #{marker} (#{MARKERS[marker]}) isn't closed in this paragraph, so it will print as #{marker} on the page."
      }
    end
  end

  # `[text](#anchor)` links whose anchor isn't an id on the rendered page.
  # Clicking one goes nowhere. Usually a heading that was renamed after the
  # link was written. Links to other pages (`/about#team`) aren't checked —
  # only this page is rendered. (ANCHOR_LINK_RE is with the other patterns.)
  def check_anchor_links
    known = @page_ids.to_set
    scan_lines do |line, line_num, inside_code_block|
      next if inside_code_block

      line.gsub(INLINE_CODE_RE, "").scan(ANCHOR_LINK_RE).each do |md, html|
        anchor = md || html
        next if known.include?(anchor) || known.include?(decode_anchor(anchor))

        suggestion = anchor_suggestion(anchor, known)
        @issues << {
          type: :broken_anchor_link,
          line: line_num,
          message: "Nothing on this page has the heading or id \"#{anchor}\", so this link goes nowhere#{suggestion.empty? ? '.' : suggestion}"
        }
      end
    end
  end

  # `[[posts/x]]` and `[text](/posts/x.md)` that name no file, more than one,
  # or a draft. The first two show as plain text on the site; a draft link
  # does too, until the draft is published.
  def check_internal_links
    scan_blocks do |line, line_num, block|
      next if block

      line.gsub(INLINE_CODE_RE, "").scan(INTERNAL_LINK_RE).each do |wiki, file|
        target = (wiki || file).strip
        state, detail = @link_status.call(target)
        issue = internal_link_issue(state, detail, wiki ? "[[#{wiki}]]" : target)
        @issues << issue.merge(line: line_num, target: target) if issue
      end
    end
  end

  # A card names its post or product by url_name or file name. A short name
  # can mean two things (a page and a post both called `about`); Roe uses the
  # first, and this says which.
  CARD_NAME_RE = /\A\s*(?:post|product):[ \t]*["']?([^"'\n]+?)["']?\s*\z/

  def check_card_names
    scan_blocks do |line, line_num, block|
      next unless block == "card"

      name = line[CARD_NAME_RE, 1]
      next unless name

      if @site_names&.call(:card, nil)
        site_name_issue(name, line_num, "this post is on this site, so this card only shows on a site that has it")
      else
        name_issue(name, line_num, missing: "so the card can't show it")
      end
    end
  end

  def site_name_issue(name, line_num, what)
    @issues << { type: :site_name, line: line_num, target: name, message: "#{name}: #{what}" }
  end

  # A name that matches nothing, or more than one thing. Shared by cards and
  # `order:`, which read names the same way (ItemName).
  def name_issue(name, line_num, missing:)
    found = Array(@name_matches.call(name))
    if found.empty?
      @issues << { type: :broken_internal_link, line: line_num, target: name,
                   message: "#{name} doesn't match any post, page, product, or doc, #{missing}." }
    elsif found.size > 1
      @issues << { type: :unclear_name, line: line_num, target: name,
                   message: "#{name} could mean #{found.join(' or ')}. Roe uses #{found.first}. Add the folder name to clarify." }
    end
  end

  # A collection's `order:` lists names (url_names or file names) in the
  # order to show them. One that matches nothing is skipped on the page. Sort
  # words (`order: date`) and menu links (`[RSS](/feed.xml)`) aren't names.
  # Same words as CollectionQuery.sort_keyword?, kept here so the CLI runs
  # without Rails (a test checks the two agree).
  SORT_KEYWORDS = %w[date date-asc title filename track_number episode_number chapter_number].freeze
  ORDER_LINE_RE = /\A\s*order:[ \t]*(.+?)\s*\z/
  MENU_ENTRY_LINK_RE = /\A\[[^\]]*\]\([^)\s]+\)\z/

  def check_order_names
    collection_blocks.each do |lines|
      source = lines.map { |line, _| line[/\A\s*source:\s*(.+?)\s*\z/, 1] }.compact.first
      lines.each do |line, line_num|
        list = line[ORDER_LINE_RE, 1]
        check_order_list(list, line_num, source) if list
      end
    end
  end

  # Each ```collection block as [[line, line_num], ...]. A block's lines come
  # one after another; a gap means the next block.
  def collection_blocks
    blocks = []
    scan_blocks do |line, line_num, block|
      next unless block == "collection"

      blocks << [] if blocks.empty? || blocks.last.last[1] != line_num - 1
      blocks.last << [ line, line_num ]
    end
    blocks
  end

  def check_order_list(list, line_num, source)
    site = @site_names&.call(:order, source)
    list = list.delete_prefix("[").delete_suffix("]") if list.start_with?("[") && !list.match?(/\A\[[^\]]*\]\(/)
    return if SORT_KEYWORDS.include?(list.strip.downcase)

    split_order(list).each do |entry|
      name = entry.strip.delete_prefix('"').delete_suffix('"').delete_prefix("'").delete_suffix("'").strip
      next if name.empty? || name.match?(MENU_ENTRY_LINK_RE) || SORT_KEYWORDS.include?(name.downcase)

      if site
        site_name_issue(name, line_num, "this is a page on this site, so this list only shows it on a site that has this page")
      else
        name_issue(name, line_num, missing: "so it's left out")
      end
    end
  end

  # Commas split entries, except inside a menu link's [ ] or ( ).
  def split_order(list)
    entries = []
    buf = +""
    depth = 0
    list.each_char do |ch|
      case ch
      when "[", "(" then depth += 1
      when "]", ")" then depth -= 1 if depth.positive?
      end
      if ch == "," && depth.zero?
        entries << buf
        buf = +""
      else
        buf << ch
      end
    end
    entries << buf
  end

  # Links written as an address rather than a file: `[x](/posts/lab)`,
  # `[x](/about)`, `href="/products/mug"`. Anything Roe can't tell is one of its
  # own pages (a feed, a tag page, the admin) is left alone; the callable
  # decides. `.md` links and /media/ files have checks of their own.
  ADDRESS_LINK_RE = %r{\]\(<?(/(?!/)[^)\s>]*)>?(?:\s+"[^"]*")?\)|href=["'](/(?!/)[^"']*)["']}

  def check_address_links
    scan_blocks do |line, line_num, block|
      next if block

      line.gsub(INLINE_CODE_RE, "").scan(ADDRESS_LINK_RE).each do |md, html|
        target = (md || html).strip
        path = target.split(/[?#]/, 2).first.to_s
        next if path.empty? || path == "/" || path.start_with?("/media/") || path.match?(/\.md\z/i)

        state, detail = @address_status.call(path)
        if state == :moved
          replacement = detail + target.delete_prefix(path)
          @issues << { type: :old_address, line: line_num, target: target, replacement: replacement,
                       message: "#{target} still works, but it uses an older URL. Update it to #{replacement}." }
          next
        end
        issue = internal_link_issue(state, nil, target)
        @issues << issue.merge(line: line_num, target: target) if issue
      end
    end
  end

  # `/media/...` files the text uses that aren't there: images, audio and
  # video in Markdown, src/href/poster in HTML, and `key: /media/...` lines
  # inside cards and galleries. Code is skipped, since it shows paths as
  # examples.
  MEDIA_LINK_RE = %r{\]\(<?(/media/[^)>]+?)>?(?:\s+"[^"]*")?\)|(?:src|href|poster)\s*=\s*["'](/media/[^"']+)["']}i
  MEDIA_VALUE_RE = %r{\A\s*[\w-]+:[ \t]*["']?(/media/[^"'\n]+?)["']?\s*\z}

  def check_media
    scan_blocks do |line, line_num, block|
      next if block && !ROE_BLOCKS.include?(block)

      text = block ? line : line.gsub(INLINE_CODE_RE, "")
      paths = text.scan(MEDIA_LINK_RE).flatten.compact
      paths << line[MEDIA_VALUE_RE, 1] if block && line.match?(MEDIA_VALUE_RE)
      paths.compact.map(&:strip).uniq.each do |path|
        next if @media_exists.call(media_path(path))

        @issues << { type: :missing_media, line: line_num, target: path,
                     message: "#{path} isn't in your media library." }
      end
    end
  end

  # `/media/my%20clip.mp4?v=2` → `/media/my clip.mp4`.
  def media_path(path)
    path.split(/[?#]/, 2).first.to_s.gsub(/%([0-9A-Fa-f]{2})/) { Regexp.last_match(1).hex.chr }
        .force_encoding("UTF-8")
  end

  # Roe's own fenced blocks (HasMarkdownExtensions::ROE_BLOCK_FENCES): their
  # lines are settings, not code.
  ROE_BLOCKS = %w[collection card gallery form button search].freeze

  # Each body line with the fenced block it sits in: nil outside one, else
  # the fence's first word (`card`, `ruby`, "" for a bare fence). Fence lines
  # themselves aren't yielded.
  #
  # A fence may be indented any amount: inside a list item it's indented to
  # the item's text, and Roe's renderer (protect_fenced_code) still reads it
  # as code. Counting only fences at column 0–3 took the examples in a list
  # for real links and images.
  def scan_blocks
    fence = nil
    info = nil
    effective_lines.each_with_index do |line, idx|
      if (open = line.match(/\A[ \t]*(`{3,}|~{3,})(.*?)\s*\z/))
        if fence.nil?
          fence = open[1]
          info = open[2].strip.split(/\s+/).first.to_s.downcase
          next
        elsif open[1][0] == fence[0] && open[1].length >= fence.length && open[2].strip.empty?
          fence = nil
          info = nil
          next
        end
      end
      yield line, effective_line_number(idx), (fence ? info : nil)
    end
  end

  def internal_link_issue(state, detail, shown)
    case state
    when :missing
      { type: :broken_internal_link, message: "#{shown} doesn't match any post, page, product, or doc, so it will show as plain text." }
    when :ambiguous
      { type: :unclear_internal_link, message: "#{shown} matches more than one item (#{detail.join(' or ')}). Add the folder name to clarify." }
    when :draft
      { type: :draft_link, message: "#{shown} is still a draft, so it will show as plain text until it's published." }
    end
  end

  # `#caf%C3%A9` in a link and `café` as the id are the same anchor.
  def decode_anchor(anchor)
    anchor.gsub(/%([0-9A-Fa-f]{2})/) { Regexp.last_match(1).hex.chr }.force_encoding("UTF-8")
  rescue StandardError
    anchor
  end

  # The nearest id, when one is close enough to be the one that was meant.
  # Ids are words joined by dashes, so "close" is judged in words: every word
  # of the link appears in the id, or the other way round (a heading that
  # gained or lost a word — `just-text` and `just-text-example`), or the two
  # are a typo apart. Anything looser suggests ids that happen to share
  # letters, which is worse than no suggestion.
  def anchor_suggestion(anchor, known)
    return "" if known.empty?

    words = anchor.split("-").reject(&:empty?)
    by_words = known.select do |id|
      id_words = id.split("-").reject(&:empty?)
      next false if id_words.empty? || words.empty? || id_words == words

      # One side's words all found in the other. A one-word side only counts
      # against a one-word other side, or "aside" matches every link that
      # mentions an aside.
      fewer, more = words.length <= id_words.length ? [ words, id_words ] : [ id_words, words ]
      next false if fewer.length == 1 && more.length > 1

      (fewer - more).empty?
    end
    best = by_words.min_by { |id| (id.length - anchor.length).abs }
    best ||= known.select { |id| edit_distance(anchor, id) <= [ 2, anchor.length / 5 ].max }
                  .min_by { |id| edit_distance(anchor, id) }
    best ? " — did you mean ##{best}?" : ""
  end

  def edit_distance(a, b)
    return b.length if a.empty?
    return a.length if b.empty?

    previous = (0..b.length).to_a
    a.each_char.with_index(1) do |ca, i|
      current = [ i ]
      b.each_char.with_index(1) do |cb, j|
        current << [ previous[j] + 1, current[j - 1] + 1, previous[j - 1] + (ca == cb ? 0 : 1) ].min
      end
      previous = current
    end
    previous.last
  end

  # Where a footnote's text ends up, against where it was written.
  #
  # kramdown renders every footnote at the very end of the page, whatever
  # comes after it in the file. Two things follow from that, and neither shows
  # while writing:
  #
  #   unindented_footnote_line — a line straight under a note, not indented:
  #     it isn't part of the note. It renders in the body, far from the note
  #     it was typed under. Fix: indent it four spaces.
  #
  #   content_after_footnotes — text below the last footnote: on the page it's
  #     the end of the body, above every note. Fix: move it above the notes,
  #     where it already shows. The page doesn't change; the file stops
  #     disagreeing with it.
  #
  # Only text after the *last* definition counts, and only up to the next
  # heading. Definitions written beside the paragraph that uses them are a
  # style of their own, and the text between them is meant to be there; a new
  # heading starts a new section on purpose.
  def check_footnote_placement
    lines = effective_lines
    inside_code = false
    code_len = nil
    in_note = false      # inside a note's text: its definition and what follows
    prev_blank = true
    last_def_idx = nil
    note_end_idx = nil   # last line belonging to the last note
    note_lines = Set.new # every non-blank line that belongs to some note

    lines.each_with_index do |line, idx|
      fence = line.match(FENCE_RE)
      blank = line.strip.empty?

      unless inside_code
        if line.match?(FOOTNOTE_DEF_RE) && line_indent(line) <= 3
          in_note = true
          last_def_idx = idx
          note_end_idx = idx
        elsif in_note
          if blank
            # Blank lines may sit between a note's paragraphs.
          elsif line_indent(line) >= 1
            # Four spaces is the note's text. One to three is aiming for it
            # and missing — check_footnote_continuation reports that one.
            note_end_idx = idx
          elsif !prev_blank && lazy_note_line?(line)
            # Straight under the note's text, no blank line, no indent.
            @issues << {
              type: :unindented_footnote_line,
              line: effective_line_number(idx),
              message: "This line sits under a footnote without indentation, so it will show in the main body. Indent it by 4 spaces to keep it in the footnote."
            }
            note_lines << idx
            note_end_idx = idx
          else
            in_note = false
          end
        end
      end

      note_lines << idx if in_note && !blank

      prev_blank = blank
      next unless fence

      length = fence[1].length
      if inside_code && length >= code_len
        inside_code = false
        code_len = nil
      elsif !inside_code
        inside_code = true
        code_len = length
      end
    end

    return unless note_end_idx

    check_content_after_notes(lines, last_def_idx, note_end_idx, note_lines)
  end

  # Text a writer would mean to belong to the note above it. A heading or a
  # fence straight under a note is more likely the start of something new, and
  # indenting a fence could leave it unclosed inside the note.
  def lazy_note_line?(line)
    !line.match?(HEADING_RE) && !line.match?(FENCE_RE) && !line.match?(HR_RE)
  end

  def check_content_after_notes(lines, last_def_idx, note_end_idx, note_lines)
    from = (note_end_idx + 1...lines.length).find { |i| !lines[i].strip.empty? }
    return unless from

    # Up to the next heading — one outside a code block — or the end.
    to = lines.length - 1
    inside_code = false
    code_len = nil
    (from...lines.length).each do |i|
      line = lines[i]
      if !inside_code && line.match?(HEADING_RE) && i > from
        to = i - 1
        break
      end
      fence = line.match(FENCE_RE)
      next unless fence

      length = fence[1].length
      if inside_code && length >= code_len
        inside_code = false
      elsif !inside_code
        inside_code = true
        code_len = length
      end
    end
    to -= 1 while to > from && lines[to].strip.empty?
    return if lines[from].match?(HEADING_RE)

    offset = @front_matter_lines || 0
    @issues << {
      type: :content_after_footnotes,
      line: effective_line_number(from),
      message: "This text is written below your footnotes, but on the page it will appear above them at the end of the post.",
      move: { from: from + offset, to: to + offset, before: footnote_run_start(lines, last_def_idx, note_lines) + offset },
      # Moved above the notes, an unclosed fence would swallow them.
      unsafe: inside_code
    }
  end

  # The first definition of the run of notes the last one belongs to: walk up
  # over notes, their text and the blank lines between them, and stop at the
  # first line of body text.
  def footnote_run_start(lines, last_def_idx, note_lines)
    start = last_def_idx
    i = last_def_idx - 1
    while i >= 0
      line = lines[i]
      if line.match?(FOOTNOTE_DEF_RE) && line_indent(line) <= 3
        start = i
      elsif !line.strip.empty? && !note_lines.include?(i)
        break
      end
      i -= 1
    end
    start
  end

  # The text below the notes, moved to just above the first of them, with a
  # blank line on each side. Trailing blank lines left at the end are tidied
  # to one newline.
  def move_above_footnotes(issue)
    move = issue[:move]
    out = @lines.dup
    block = out[move[:from]..move[:to]]
    block[-1] = "#{block[-1]}\n" unless block[-1].end_with?("\n")
    # Take the blank lines after the text with it: they separated it from
    # whatever follows (a heading, say), and the notes above are already
    # separated by the blank line before the text.
    last = move[:to]
    last += 1 while last + 1 < out.length && out[last + 1].strip.empty? && last + 2 < out.length
    out.slice!(move[:from]..last)

    before = move[:before]
    insert = block + [ "\n" ]
    insert.unshift("\n") if before.positive? && !out[before - 1].strip.empty?
    out.insert(before, *insert)

    # The notes are now last; end the file on them, with one newline.
    out.pop while out.length > 1 && out[-1].strip.empty?
    out[-1] = "#{out[-1].chomp}\n"
    out.join
  end

  # Skip YAML front matter (--- ... ---) so we don't treat it as Markdown.
  def skip_front_matter!
    return unless @lines.first&.strip == "---"

    @lines.each_with_index do |line, idx|
      next if idx == 0
      if line.strip == "---"
        @front_matter_lines = idx + 1
        break
      end
    end
  end

  def effective_lines
    @effective_lines ||= @lines[(@front_matter_lines || 0)..-1] || []
  end

  def effective_line_number(idx)
    idx + 1 + (@front_matter_lines || 0)
  end

  def check_fences
    stack = [] # each: { length, line, info, has_nested_three }

    effective_lines.each_with_index do |line, idx|
      match = line.match(FENCE_RE)
      next unless match

      length = match[1].length
      info = match[2].strip
      line_num = effective_line_number(idx)

      if length == 1
        if line.strip == "`"
          @issues << {
            type: :invalid_fence_length,
            line: line_num,
            message: "A single backtick on its own line doesn't open or close a block. Use 3 backticks (or 4 when wrapping another block)."
          }
        end
        next
      end

      if length == 2
        @issues << {
          type: :invalid_fence_length,
          line: line_num,
          message: "Two backticks won't open or close a block — use 3 backticks (or 4 when wrapping another block)."
        }
        next
      end

      if length > 4
        @issues << {
          type: :invalid_fence_length,
          line: line_num,
          message: "Blocks use 3 backticks (or 4 when wrapping another block), not #{length}."
        }
        next
      end

      has_info = !info.empty?

      if has_info
        if stack.any? && length == stack.last[:length]
          outer = stack.last
          @issues << {
            type: :nested_same_length_fence,
            line: line_num,
            message: "#{describe_block(info, capitalize: true)} uses #{length} backticks inside #{describe_block(outer[:info])} (line #{outer[:line]}), which also uses #{length}. Use 4 backticks on the outer block."
          }
        end

        if stack.any? && stack.last[:length] == 4 && length == 3
          stack.last[:has_nested_three] = true
        end

        stack << { length: length, line: line_num, info: info, has_nested_three: false }
      else
        if stack.empty?
          stack << { length: length, line: line_num, info: "", has_nested_three: false }
        elsif length == stack.last[:length]
          popped = stack.pop
          if popped[:length] == 4 && !popped[:has_nested_three]
            @issues << {
              type: :four_fence_without_nesting,
              line: popped[:line],
              message: "#{describe_block(popped[:info], capitalize: true)} uses 4 backticks, which is only needed when wrapping a 3-backtick block inside it. Use 3 backticks instead."
            }
          end
        else
          outer = stack.last
          @issues << {
            type: :mismatched_fence,
            line: line_num,
            message: "Closing line has #{length} backticks, but #{describe_block(outer[:info])} opened at line #{outer[:line]} uses #{outer[:length]}. Both lines need the same number of backticks."
          }
          stack.pop
        end
      end
    end

    stack.each do |frame|
      @issues << {
        type: :unclosed_fence,
        line: frame[:line],
        message: "#{describe_block(frame[:info], capitalize: true)} opened here is never closed — add a matching closing line of #{frame[:length]} backticks."
      }
    end
  end

  def check_list_spacing
    inside_code_block = false
    code_block_fence_len = nil

    effective_lines.each_with_index do |line, idx|
      line_num = effective_line_number(idx)

      # Track fenced code blocks so we don't flag list-like lines inside them.
      if (match = line.match(FENCE_RE))
        length = match[1].length
        if inside_code_block && length >= code_block_fence_len
          inside_code_block = false
          code_block_fence_len = nil
        elsif !inside_code_block
          inside_code_block = true
          code_block_fence_len = length
        end
        next
      end

      next if inside_code_block
      next unless line.match?(LIST_RE)

      # Only top-level list items need a blank line before them. Nested list
      # items (indented under a parent item) are valid without one.
      current_indent = line_indent(line)
      next if current_indent > 0

      # If the line immediately before this list item is blank, spacing is fine.
      next if idx > 0 && effective_lines[idx - 1].strip.empty?

      prev_idx = previous_non_blank_with_indent_leq(effective_lines, idx, 0)
      next unless prev_idx

      prev_line = effective_lines[prev_idx]
      next if list_item?(prev_line)
      next if prev_line.match?(HEADING_RE) || prev_line.match?(SETEXT_UNDERLINE_RE) || prev_line.match?(HR_RE)

      @issues << {
        type: :list_spacing,
        line: line_num,
        message: "Add a blank line above this list so it renders as a list."
      }
    end
  end

  # The mirror of check_list_spacing: a heading or code fence written straight
  # after a list, with no blank line, is swallowed by the last list item.
  #
  #     - first item
  #     - second item
  #     ## A heading      ->  <li>second item<h2>A heading</h2></li>
  #
  # A blank line is all it takes to end the list, and there's no reading of this
  # where the heading was meant to be part of the bullet, so it's fixable.
  #
  # Plain text is deliberately not flagged: an unindented line after a list item
  # is lazy continuation, which is how a long item gets wrapped over two lines.
  # Thematic breaks are left out too — `---` after a list is also a setext
  # underline, and the rule shouldn't guess which was meant.
  def check_absorbed_blocks
    in_list = false
    previous_blank = true
    inside_code_block = false
    code_block_fence_len = nil

    effective_lines.each_with_index do |line, idx|
      blank = line.strip.empty?
      fence = line.match(FENCE_RE)

      if !inside_code_block && in_list && !previous_blank && absorbing_block?(line)
        what = fence ? describe_block(fence[2]) : "this heading"
        @issues << {
          type: :absorbed_by_list,
          line: effective_line_number(idx),
          message: "Add a blank line above #{what}, or it gets pulled into the list above."
        }
      end

      if fence
        length = fence[1].length
        if inside_code_block && length >= code_block_fence_len
          inside_code_block = false
          code_block_fence_len = nil
        elsif !inside_code_block
          inside_code_block = true
          code_block_fence_len = length
        end
      end

      unless inside_code_block
        if blank
          # A blank line alone doesn't close a list — loose lists are full of
          # them. It only ends when unindented, non-list content follows one.
        elsif line.match?(LIST_RE)
          in_list = true
        elsif line_indent(line) > 0
          # Indented continuation: still inside the item.
        elsif previous_blank
          in_list = false
        end
      end

      previous_blank = blank
    end
  end

  def absorbing_block?(line)
    return false unless line_indent(line).zero?

    line.match?(HEADING_RE) || line.match?(FENCE_RE)
  end

  ORDERED_LIST_RE = /\A[ \t]*\d+[.)][ \t]+/

  # Detect blockquotes and fences at column 0 that appear between two top-level
  # list items. In kramdown a `>` or fence at column 0 breaks out of the list;
  # to keep it inside a list item it must be indented by 4 spaces.
  def check_list_interruptions
    inside_code_block = false
    code_block_fence_len = nil
    pending_blockquotes = []
    last_list_item_line = nil
    last_list_ordered = false
    previous_blank = false

    effective_lines.each_with_index do |line, idx|
      line_num = effective_line_number(idx)
      blank_before = previous_blank
      previous_blank = line.strip.empty? unless inside_code_block

      # Track fenced code blocks
      if (match = line.match(FENCE_RE))
        length = match[1].length
        if inside_code_block && length >= code_block_fence_len
          inside_code_block = false
          code_block_fence_len = nil
        elsif !inside_code_block
          # A fence at column 0 leaves the list the same way a blockquote does,
          # and for the same reason — it isn't indented into the item. Only the
          # opener is recorded; the closer is part of the same block.
          #
          # Exceptions:
          # - aside and pullquote cards float alongside the block that follows
          #   them, so sitting at column 0 before the next list item is how
          #   they're meant to be written.
          # - Any Roe-anji block (card, gallery, collection, form, button,
          #   search) at column 0 between unordered list items (`-`, `*`, `+`)
          #   is intentional — there is no numbering to reset, and full-width
          #   Roe blocks are normally placed at column 0. In an ordered list
          #   (`1.`, `2.`), a non-floated Roe block at column 0 resets the
          #   numbering back to 1, so we still warn there.
          if last_list_item_line && line_indent(line).zero? &&
             !floated_card_at?(idx, match[2], length) &&
             !(roe_block_fence?(match[2], length) && !last_list_ordered)
            pending_blockquotes << { line: line_num, type: :unindented_fence_in_list, what: describe_block(match[2], capitalize: true) }
          end
          inside_code_block = true
          code_block_fence_len = length
        end
        next
      end
      next if inside_code_block

      # Blockquote at column 0 between list items likely breaks the list
      if line.match?(BLOCKQUOTE_RE) && line_indent(line) == 0
        if last_list_item_line
          pending_blockquotes << { line: line_num, type: :unindented_blockquote_in_list, what: "The blockquote" }
        end
        next
      end

      # Top-level list item confirms any pending blockquotes broke the list
      if line.match?(LIST_RE) && line_indent(line) == 0
        pending_blockquotes.each do |bq|
          @issues << {
            type: bq[:type],
            line: bq[:line],
            message: "#{bq[:what]} at line #{bq[:line]} breaks out of the list that continues at line #{line_num}. Indent it by 4 spaces to keep it inside the list item."
          }
        end
        pending_blockquotes = []
        last_list_item_line = line_num
        last_list_ordered = line.match?(ORDERED_LIST_RE)
        next
      end

      # Plain text at column 0 after a blank line is a paragraph of its own:
      # the list has ended, and a fence or blockquote after it isn't breaking
      # anything. (Straight under an item, with no blank line, it's that
      # item's text and the list goes on.)
      if blank_before && !line.strip.empty? && line_indent(line).zero?
        pending_blockquotes = []
        last_list_item_line = nil
        last_list_ordered = false
        next
      end

      # Heading, HR, or setext at column 0 ends list context
      if line.match?(HEADING_RE) || line.match?(SETEXT_UNDERLINE_RE) || line.match?(HR_RE)
        if line_indent(line) == 0
          pending_blockquotes = []
          last_list_item_line = nil
          last_list_ordered = false
        end
      end
    end
  end

  def roe_block_fence?(info, fence_len)
    fence_len == 3 && HasMarkdownExtensions::ROE_BLOCK_FENCES.include?(info.to_s.strip.downcase)
  end

  def floated_card_at?(open_idx, info, fence_len)
    return false unless info.to_s.strip.downcase == "card"

    type = nil
    effective_lines[(open_idx + 1)..].each do |body_line|
      if (close = body_line.match(FENCE_RE)) && close[1].length >= fence_len
        break
      end
      if (m = body_line.match(/\A[ \t]*type[ \t]*:[ \t]*(\S+)/i))
        type = m[1].downcase
        break
      end
    end
    # A card with no `type:` defaults to pullquote (see HasMarkdownExtensions#render_card).
    type.nil? || type == "aside" || type == "pullquote"
  end

  # Footnotes fail quietly, which is what makes them worth checking. A reference
  # with no definition prints as `[^9]` in the finished post; a definition
  # nobody references renders nothing at all, so a note someone wrote simply
  # isn't there. None of the three is fixable — the missing half is writing, and
  # deleting the half that exists is not a repair.
  def check_footnotes
    references = {}   # label => line it first appears on, prose only
    definitions = {}  # label => line of its first definition
    used_anywhere = {} # label => true, including inside fences — see below

    scan_lines do |line, line_num, inside_code_block|
      # `[^1]` written inside a code span is being shown, not used.
      body = line.gsub(INLINE_CODE_RE, "")

      if (definition = body.match(FOOTNOTE_DEF_RE))
        label = definition[1]

        unless inside_code_block
          if definitions.key?(label)
            @issues << {
              type: :duplicate_footnote,
              line: line_num,
              message: "Footnote [^#{label}] is defined more than once — Roe will use this definition and ignore the earlier one."
            }
          else
            definitions[label] = line_num
          end
        end

        # The definition names its own label, which isn't a reference to it.
        body = body.sub(FOOTNOTE_DEF_RE, "")
      end

      body.scan(FOOTNOTE_REF_RE).flatten.each do |label|
        used_anywhere[label] = true
        next if inside_code_block

        references[label] ||= line_num
      end
    end

    references.each do |label, line|
      next if definitions.key?(label)

      @issues << {
        type: :orphaned_footnote,
        line: line,
        message: "Footnote [^#{label}] has no matching definition, so it will print as plain text."
      }
    end

    # Generous on purpose: a reference inside a fence still counts as use here.
    # Roe's own blocks are fences, so a footnote used inside a card would
    # otherwise look unreferenced — and telling someone to delete a note they
    # are using is worse than missing one they aren't.
    definitions.each do |label, line|
      next if used_anywhere.key?(label)

      @issues << {
        type: :unused_footnote,
        line: line,
        message: "Footnote [^#{label}] is never referenced in the text, so it won't appear on the page."
      }
    end
  end

  # Walk the body with fenced-code state tracked, which every check needs and
  # each one used to repeat.
  def scan_lines
    inside_code_block = false
    code_block_fence_len = nil

    effective_lines.each_with_index do |line, idx|
      fence = line.match(FENCE_RE)
      yield line, effective_line_number(idx), inside_code_block

      next unless fence

      length = fence[1].length
      if inside_code_block && length >= code_block_fence_len
        inside_code_block = false
        code_block_fence_len = nil
      elsif !inside_code_block
        inside_code_block = true
        code_block_fence_len = length
      end
    end
  end

  # Indentation that was clearly meant and didn't take.
  #
  # These share a shape: the author indented something on purpose, kramdown
  # needed a different amount, and the result still renders — just not where it
  # was put. Nothing looks broken, which is what makes them worth reporting.
  def check_indentation
    inside_code_block = false
    code_block_fence_len = nil
    previous_item = nil
    over_indented = nil

    effective_lines.each_with_index do |line, idx|
      fence = line.match(FENCE_RE)
      line_num = effective_line_number(idx)

      unless inside_code_block
        over_indented = check_over_indented_fence(line, idx, line_num, over_indented)
        check_footnote_continuation(line, idx, line_num)
        previous_item = check_list_nesting(line, line_num, previous_item)
      end

      next unless fence

      length = fence[1].length
      if inside_code_block && length >= code_block_fence_len
        inside_code_block = false
        code_block_fence_len = nil
      elsif !inside_code_block
        inside_code_block = true
        code_block_fence_len = length
      end
    end
  end

  # Four spaces or more and kramdown reads the line as an indented code block,
  # so the fence is printed rather than obeyed — you get backticks inside your
  # code block. Only at top level: the same four spaces under a list item or a
  # footnote is a continuation, and correct.
  # `open` is the backtick count of an over-indented fence still waiting for its
  # closer, so the pair is reported once rather than at both ends — the closer
  # is the same mistake, not a second one. Returned for the next line.
  def check_over_indented_fence(line, idx, line_num, open)
    match = line.match(OVER_INDENTED_FENCE_RE)
    return open unless match

    length = match[2].length
    return nil if open && length >= open
    return open if open
    return nil if continuation_context(idx)

    @issues << {
      type: :over_indented_fence,
      line: line_num,
      message: "#{describe_block(match[3], capitalize: true)} is indented #{match[1].length} spaces, so Roe treats it as plain code instead of opening a block. Remove the leading spaces."
    }
    length
  end

  # A footnote's continuation has to reach four spaces. One to three is someone
  # aiming for it and missing, and the paragraph silently leaves the note.
  # An unindented line isn't reported: that's also how a footnote ends.
  def check_footnote_continuation(line, idx, line_num)
    return if line.strip.empty?

    indent = line_indent(line)
    return unless indent.between?(1, 3)
    return unless continuation_context(idx) == :footnote

    @issues << {
      type: :under_indented_footnote,
      line: line_num,
      message: "Indented #{indent} #{indent == 1 ? 'space' : 'spaces'}, which breaks out of the footnote. Indent by 4 spaces to keep it inside."
    }
  end

  # A child item has to reach the column its parent's own text starts at, which
  # is two for `- ` and three for `1. `. Indented less than that and it stays a
  # sibling — `1. a` over `  1. b` looks nested and isn't.
  #
  # Returns the item to compare the next one against.
  def check_list_nesting(line, line_num, previous_item)
    parts = line.match(LIST_PARTS_RE)
    return previous_item unless parts

    indent = parts[1].length
    item = { indent: indent, content_column: parts[0].length, ordered: parts[2].end_with?(".") }

    # GFM nests a shallow item when it's the other kind of list (bullets
    # under a number, or the reverse): `1. Click` then `  - Add` renders as
    # a nested list there. Plain kramdown folds the line into the item's text.
    if @gfm && previous_item && indent > previous_item[:indent] && item[:ordered] != previous_item[:ordered]
      return item
    end

    if previous_item && indent > previous_item[:indent] && indent < previous_item[:content_column]
      @issues << {
        type: :list_indent_too_shallow,
        line: line_num,
        message: "Indented #{indent} #{indent == 1 ? 'space' : 'spaces'}, which isn't enough to nest under the item above (needs #{previous_item[:content_column]} spaces)."
      }
      # Compare the next item against the parent, not against this one — its
      # indent didn't establish a level.
      return previous_item
    end

    # A shallower item closes the deeper ones; the nearest enclosing item is
    # what the next one has to clear.
    return item if previous_item.nil? || indent >= previous_item[:indent]

    item
  end

  # Whether an indented line is a continuation of something, which is what
  # decides whether its indentation is deliberate or a mistake. Four spaces
  # under a list item or a footnote is a continuation; the same four spaces at
  # top level is a code block.
  def continuation_context(idx)
    i = idx - 1
    while i >= 0
      line = effective_lines[i]

      if line.strip.empty?
        i -= 1
        next
      end
      return :footnote if line.match?(FOOTNOTE_DEF_RE)
      return :list if line.match?(LIST_RE) && line_indent(line).zero?
      return nil if line_indent(line).zero?

      i -= 1
    end
    nil
  end

  def line_indent(line)
    line.to_s[/^\s*/].gsub("\t", "    ").length
  end

  def list_item?(line)
    line.match?(LIST_RE)
  end

  def previous_non_blank_with_indent_leq(lines, start_idx, max_indent)
    idx = start_idx - 1
    while idx >= 0
      line = lines[idx]
      return idx if !line.strip.empty? && line_indent(line) <= max_indent
      idx -= 1
    end
    nil
  end

  # Plain-language name for a fenced block from its opening info string
  # (e.g. "card" -> "the Card", "markdown" -> "the Markdown block", "" -> "the code block").
  def describe_block(info, capitalize: false)
    token = info.to_s.strip.split(/\s+/).first.to_s.downcase
    prefix = capitalize ? "The" : "the"
    if ROE_BLOCK_LABELS.key?(token)
      "#{prefix} #{ROE_BLOCK_LABELS[token]}"
    elsif !token.empty?
      "#{prefix} #{LANGUAGE_LABELS[token] || token.capitalize} block"
    else
      "#{prefix} code block"
    end
  end
end
