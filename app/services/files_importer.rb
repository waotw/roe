# Imports a ZIP/folder of markdown + HTML into Roe as draft posts and pages.
# A source adapter in the same family as FeedImporter: it parses each file into
# a normalized Document, classifies it as a post or page, maps it to Roe
# frontmatter, and writes it through the shared ContentWriter. Bundled media
# handling and the review UI build on top of this core.
module FilesImporter
  # One source file, normalized to the fields the classifier, mapper, and
  # writer need. `custom` carries any frontmatter Roe doesn't map, passed
  # through verbatim so nothing is lost.
  Document = Struct.new(
    :source_path,  # path relative to the import root, e.g. "blog/2024/hi.md"
    :format,       # :markdown | :html
    :basename,     # filename without extension, preserved as the Roe filename
    :title,
    :slug,         # explicit slug/permalink from the source, else nil
    :date,         # raw date string (frontmatter, Jekyll filename, or <meta>)
    :tags,
    :author,
    :subtitle,
    :excerpt,
    :body,         # markdown
    :custom,       # leftover frontmatter (Hash), passed through as custom fields
    :type_hint,    # "post" | "page" | nil (from frontmatter layout/type)
    :dated,        # true when a real publish date is known
    :episode_like, # looks like a podcast episode (has audio) → suggest Feed Imports
    :kind,         # :post | :page | :ambiguous (filled by Classifier)
    :page_title,   # HTML only: the <title>, which usually carries the site name
    :title_from,   # :frontmatter | :heading | :page_title | :filename
    :old_paths,    # where it lived on the old site (ImportAddresses)
    :link_paths,   # addresses only links use (a Markdown file's own path)
    :redirect_from, # redirect_from:/aliases: the source file already listed
    :old_site_status, # "hidden" (a _ file) or "draft" (Drafts/, Draft: yes) on the old site
    :old_home,     # was the old site's home page (Blot's Link: /)
    :menu,         # was in the old site's menu (Menu: yes) → collection: nav
    :template_like, # a template, not content (Templates/, {{ }} / {% %})
    :list_page,    # the tool says it lists other pages (Hugo's _index.md)
    :date_from,    # :front_matter, :meta, :feed, :time or :page (strongest first)
    :stub,         # an error page or a redirect the old site saved ("Page not found")
    :markup_classes, # classes on the element holding the title (post audio, link-post)
    keyword_init: true
  )
end
