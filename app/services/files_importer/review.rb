# Groups a Files import's documents into patterns for the review screen, so
# it asks once per pattern instead of once per file: pages that only list
# other pages, podcast episodes, and each folder with the kind the importer
# guessed. Each group has one choice; any single file can still be changed.
#
#   review = FilesImporter::Review.new(docs)
#   review.groups          # => [Group, ...]
#   review.overrides(group_choices, file_choices)  # => { path => "post" | "page" | "skip" }
class FilesImporter::Review
  # folder_tags: the folder names its files would be tagged with, offered as
  # a checkbox (ticked for posts, unticked for pages); only folders holding
  # two or more files, and not folders that only say what the files are
  # (Posts, Pages) or hold one page (Blot's video/video.md).
  Group = Struct.new(:key, :label, :note, :default, :docs, :unsure, :folder_tags, keyword_init: true)

  CHOICES = %w[post page skip].freeze

  # A page that links to this many other imported files is a list of them
  # (an archive, a home page of posts), which Roe builds itself.
  LIST_LINKS = 5

  # content_dir: the folder a tool keeps content in (Hugo's content/), so
  # groups follow the folders inside it (its sections).
  def initialize(docs, content_dir: nil)
    @docs = docs
    @content_dir = content_dir
  end

  def groups
    @groups ||= begin
      templates, rest = @docs.partition(&:template_like)
      stubs, rest = rest.partition(&:stub)
      lists, rest = rest.partition { |doc| list_page?(doc) }
      episodes, rest = rest.partition(&:episode_like)
      # One page with audio is a page with audio (a venue's song), not a
      # podcast: episodes are a set.
      rest, episodes = rest + episodes, [] if episodes.size < 2
      found = []
      found << Group.new(key: "stubs", label: "Error pages and redirects",
                         note: "\"Page not found\" and \"Page has moved\" pages from the imported site. Set to Skip unless you choose otherwise.",
                         default: "skip", docs: stubs, unsure: false, folder_tags: []) if stubs.any?
      found << Group.new(key: "templates", label: "Templates, not content",
                         note: "Template files (in a templates folder, or full of {{ }} and {% %}) from the imported site's design. Roe doesn't use a templating language, so these are set to Skip unless you choose otherwise.",
                         default: "skip", docs: templates, unsure: false, folder_tags: []) if templates.any?
      found << Group.new(key: "lists", label: "Pages that list other pages or posts",
                         note: "Archive or home pages that list other posts. Roe uses Collections on its own pages for these instead of importing static list pages, so these are set to Skip unless you choose otherwise.",
                         default: "skip", docs: lists, unsure: false, folder_tags: []) if lists.any?
      found << Group.new(key: "episodes", label: "These look like podcast episodes",
                         note: "These files contain audio. Use Feed Imports to bring podcast episodes in with their duration, GUID, and artwork — these are set to Skip unless you choose otherwise.",
                         default: "skip", docs: episodes, unsure: false, folder_tags: []) if episodes.any?
      rest.group_by { |doc| [ folder(doc), doc.kind ] }.sort_by { |(dir, kind), _| [ kind == :ambiguous ? 0 : 1, dir ] }.each do |(dir, kind), docs|
        found << folder_group(dir, kind, docs)
      end
      found
    end
  end

  # Every file's choice: its own when it was changed, else its group's.
  def overrides(group_choices, file_choices)
    group_choices = (group_choices || {}).to_h.transform_keys(&:to_s)
    file_choices = (file_choices || {}).to_h.transform_keys(&:to_s)
    groups.each_with_object({}) do |group, out|
      choice = CHOICES.include?(group_choices[group.key].to_s) ? group_choices[group.key].to_s : group.default
      group.docs.each do |doc|
        own = file_choices[doc.source_path].to_s
        out[doc.source_path] = CHOICES.include?(own) ? own : choice
      end
    end
  end

  # A class the old site put on posts of one kind (link-post, audio), with
  # what to do with it: "nothing", "tag:<name>" or "type:audio"/"type:video".
  Kind = Struct.new(:name, :count, :default, :tag, keyword_init: true)
  GENERIC_CLASSES = %w[post posts entry hentry article content single item clearfix a_post blog-post
                       type-post status-publish format-standard].freeze

  def markup_kinds
    @markup_kinds ||= begin
      counts = Hash.new(0)
      @docs.reject { |doc| doc.kind == :page }.each { |doc| Array(doc.markup_classes).uniq.each { |name| counts[name] += 1 } }
      counts.select { |name, n| n >= 2 && !GENERIC_CLASSES.include?(name.downcase) }
            .sort_by { |name, n| [ -n, name ] }
            .map { |name, n| tag = kind_tag(name); Kind.new(name: name, count: n, tag: tag, default: default_kind(tag)) }
    end
  end

  # Every class's choice: the one made in the review, else its default.
  def markup_choices(choices)
    choices = (choices || {}).to_h.transform_keys(&:to_s)
    markup_kinds.to_h { |kind| [ kind.name, choices[kind.name].presence || kind.default ] }
  end

  # The documents carrying a markup class, each paired with its review group
  # key, so the review screen can recount and show/hide the row live as the
  # user switches groups or files between Post, Page, and Skip.
  def markup_docs(kind_name)
    groups.flat_map do |group|
      group.docs.select { |doc| Array(doc.markup_classes).include?(kind_name) }
                .map { |doc| { path: doc.source_path, group: group.key } }
    end
  end

  # How many documents with this markup class are currently set to import as
  # posts under the given overrides map.
  def active_markup_count(kind_name, overrides)
    markup_docs(kind_name).count { |entry| overrides[entry[:path]].to_s == "post" }
  end

  # Where a link in the old site's nav goes:
  #   [:imported, href]  to a page being imported (its new address later)
  #   [:home, "/"]       the old home page
  #   [:feed, path]      the old feed → Roe's
  #   [:list, path]      a skipped list page (Archive, Podcast) → Roe's archive
  #   [:dropped, nil]    another skipped page: left out of the nav
  #   [:outside, href]   not a page of the import: kept as it is
  def nav_link(href, overrides)
    text = href.to_s.strip
    return [ :outside, text ] if text.match?(%r{\A(?:[a-z][a-z0-9+.-]*:|//)}i)
    return [ :feed, "/feed.xml" ] if text.split(/[?#]/).first.to_s.match?(%r{(?:\.(?:xml|rss|atom)|/feed/?)\z}i)

    key = FilesImporter::FeedDates.key(text)
    return [ :home, "/" ] if key == "/"

    doc = docs_by_address[key]
    return [ :outside, text ] unless doc
    return [ :imported, text ] unless overrides[doc.source_path].to_s == "skip"

    group = groups.find { |g| g.docs.include?(doc) }
    if %w[lists episodes].include?(group&.key)
      [ :list, SystemPages.path("archive", fallback: "/posts") ]
    else
      [ :dropped, nil ]
    end
  end

  # Source paths to tag with their folder's name: the groups whose box is
  # ticked (checked by default, so a missing value means yes).
  def folder_tag_paths(tag_choices)
    tag_choices = (tag_choices || {}).to_h.transform_keys(&:to_s)
    groups.select { |g| g.folder_tags.any? && tag_choices.fetch(g.key, folder_tags_default(g) ? "1" : "0").to_s == "1" }
          .flat_map { |g| g.docs.select { |d| g.folder_tags.include?(File.basename(File.dirname(d.source_path))) }.map(&:source_path) }
  end

  def folder_tags_default(group) = group.default != "page"

  private

  def docs_by_address
    @docs_by_address ||= @docs.each_with_object({}) do |doc, out|
      ([ "/#{doc.source_path}" ] + Array(doc.old_paths)).each { |address| out[FilesImporter::FeedDates.key(address)] ||= doc }
    end
  end

  # "link-post" → "link", "format-audio" → "audio".
  def kind_tag(name)
    name.downcase.sub(/\A(?:post|entry|format|type)[-_]/, "").sub(/[-_](?:post|entry)\z/, "").tr("_", "-")
  end

  def default_kind(tag)
    return "type:#{tag}" if %w[audio video].include?(tag)
    return "tag:link" if tag == "link"

    "nothing"
  end

  SIGNAL_DIRS = (FilesImporter::Classifier::POST_DIRS + FilesImporter::Classifier::PAGE_DIRS).freeze

  def folder_tags_for(docs)
    docs.group_by { |doc| File.basename(File.dirname(doc.source_path)) }
        .select { |dir, in_dir| in_dir.size >= 2 && dir != "." && !SIGNAL_DIRS.include?(dir.downcase) }
        .keys
  end

  def folder_group(dir, kind, docs)
    where = dir.empty? ? "At the top level" : "In #{dir}/"
    if kind == :ambiguous
      Group.new(key: "folder:#{dir}:unsure", label: "#{where}: not sure", unsure: true, default: "post", docs: docs,
                folder_tags: folder_tags_for(docs),
                note: "Nothing tells Roe whether these are posts or pages (no date, no folder name). Select pages or posts.")
    else
      noun = kind == :page ? "pages" : "posts"
      Group.new(key: "folder:#{dir}:#{kind}", label: "#{where}: #{noun}", unsure: false, default: kind.to_s, docs: docs,
                folder_tags: folder_tags_for(docs),
                note: kind == :page ? "These are undated, or in a pages folder." : "These are dated, or in a posts folder.")
    end
  end

  # The top folder: category/design/ and category/web/ are one pattern.
  def folder(doc)
    path = doc.source_path
    prefix = @content_dir && "#{@content_dir}/"
    path = path.delete_prefix(prefix) if prefix && path.start_with?(prefix)
    parts = path.split("/")
    parts.size > 1 ? parts.first : ""
  end

  # Lists this many other files: links in its headings or list items (one
  # entry per post), not counting the site's frame (a recent-posts sidebar
  # on every page). Links in a sentence ("Filed under: design, web") don't
  # make a list.
  def list_page?(doc)
    return true if doc.list_page
    return false if doc.kind == :post || @docs.size <= LIST_LINKS

    (linked[doc.source_path] - frame_links).size >= LIST_LINKS
  end

  ENTRY_LINE = /^\s*(?:\#{1,6}\s|[-*+]\s|\d+\.\s)/

  def linked
    @linked ||= @docs.to_h do |doc|
      entries = doc.body.to_s.lines.grep(ENTRY_LINE).join
      [ doc.source_path, addresses.linked_keys(entries, item_for(doc)) ]
    end
  end

  # Files linked from more than half the pages: that's the site's frame.
  def frame_links
    @frame_links ||= linked.values.flatten.tally.select { |_, n| n * 2 > @docs.size }.keys
  end

  # Only for counting links between files; the addresses are placeholders.
  def addresses
    @addresses ||= begin
      hosts = @docs.flat_map { |doc| Array(doc.old_paths) }.filter_map { |a| a[%r{\A(?:https?:)?//([^/?#:]+)}i, 1] }
      ImportAddresses.new(@docs.map { |doc| item_for(doc) }, hosts: hosts)
    end
  end

  def item_for(doc)
    @items ||= {}
    @items[doc.source_path] ||= ImportAddresses::Item.new(
      key: doc.source_path, old_paths: doc.old_paths, link_paths: doc.link_paths,
      base_path: "/#{doc.source_path}", new_url: "/#{doc.source_path}"
    )
  end
end
