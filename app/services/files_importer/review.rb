# Groups a Files import's documents into patterns for the review screen, so
# it asks once per pattern instead of once per file: pages that only list
# other pages, podcast episodes, and each folder with the kind the importer
# guessed. Each group has one choice; any single file can still be changed.
#
#   review = FilesImporter::Review.new(docs)
#   review.groups          # => [Group, ...]
#   review.overrides(group_choices, file_choices)  # => { path => "post" | "page" | "skip" }
class FilesImporter::Review
  Group = Struct.new(:key, :label, :note, :default, :docs, :unsure, keyword_init: true)

  CHOICES = %w[post page skip].freeze

  # A page that links to this many other imported files is a list of them
  # (an archive, a home page of posts), which Roe builds itself.
  LIST_LINKS = 5

  def initialize(docs)
    @docs = docs
  end

  def groups
    @groups ||= begin
      lists, rest = @docs.partition { |doc| list_page?(doc) }
      episodes, rest = rest.partition(&:episode_like)
      found = []
      # COPY: review groups
      found << Group.new(key: "lists", label: "Pages that list other pages",
                         note: "An archive or a home page listing posts. Roe builds those lists itself, so these are skipped unless you choose otherwise.",
                         default: "skip", docs: lists, unsure: false) if lists.any?
      found << Group.new(key: "episodes", label: "These look like podcast episodes",
                         note: "They have audio. Feed Imports brings episodes in with their real data (duration, GUID, artwork), so these are skipped unless you choose otherwise.",
                         default: "skip", docs: episodes, unsure: false) if episodes.any?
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

  private

  def folder_group(dir, kind, docs)
    where = dir.empty? ? "At the top level" : "In #{dir}/"
    if kind == :ambiguous
      Group.new(key: "folder:#{dir}:unsure", label: "#{where}: not sure", unsure: true, default: "post", docs: docs,
                note: "Nothing says whether these are posts or pages (no date, no folder name that tells). Pick one for all of them.")
    else
      noun = kind == :page ? "pages" : "posts"
      Group.new(key: "folder:#{dir}:#{kind}", label: "#{where}: #{noun}", unsure: false, default: kind.to_s, docs: docs,
                note: kind == :page ? "Undated, or in a pages folder." : "Dated, or in a posts folder.")
    end
  end

  # The top folder: category/design/ and category/web/ are one pattern.
  def folder(doc)
    parts = doc.source_path.split("/")
    parts.size > 1 ? parts.first : ""
  end

  # Lists this many other files: links in its headings or list items (one
  # entry per post), not counting the site's frame (a recent-posts sidebar
  # on every page). Links in a sentence ("Filed under: design, web") don't
  # make a list.
  def list_page?(doc)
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
