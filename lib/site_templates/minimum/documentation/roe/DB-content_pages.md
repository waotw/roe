---
title: Pages
status: published
tags: content
related:
  - posts
  - metadata-properties
  - the-editor
  - layouts
---

##### Related documentation

```collection
source: documentation/roe
related: true
limit: all
template: links
```

# Pages

A Roe site is mostly [Markdown](/documentation/roe/glossary#markdown) and [YAML](/documentation/roe/glossary#yaml) files. There are 4 sources of content in Roe: Pages, [Posts](/documentation/roe/posts), [Products](/documentation/roe/products) (if you've enabled the Store) and Documentation.

Your Page files are in the `/site/pages` folder in your `Roe` folder (where you've installed Roe).

## Pages in Roe

Pages are for static content — things that don't change often and aren't part of a chronological feed:

- About page
- Contact page
- Homepage
- Legal pages (Privacy, Terms)
- Member pages (Sign up, Sign in, etc.)

Pages don't have dates and don't appear in RSS feeds.

## Creating Pages

Create a new page in the [Admin → Pages](/admin/pages) section or add a `.md` file directly to `/site/pages`.

### Required Metadata

```yaml
---
title: About Me
status: published
---
```

### Common Metadata Fields

| Field | Description |
|-------|-------------|
| `title` | Page heading (required) |
| `subtitle` | Secondary heading |
| `url_name` | Custom URL slug (auto-generated from title if not set) |
| `status` | `draft`, `published`, or `unlisted` |
| `excerpt` | Short description |
| `image` | Featured image path |

See [Metadata Fields](/documentation/roe/metadata-properties) for the full list.

## Special Pages (`page_type`)

### Homepage

Roe creates a homepage (`home.md`) when you first install it. The homepage is the page with `page_type: home` in the metadata. You can rename or create your own, just make sure to include `page_type: home` in the metadata:

```yaml
---
title: Welcome
page_type: home
status: published
---
```

If Roe doesn't find any page with `page_type: home`, it will create a new one.

### 404 Page (page not found)

Create a custom 404 page by adding `page_type: not_found` to a page's metadata. Once this page is `published`, Roe will show this page to visitors of the site if they land on an unrecognized URL.

Until you create a custom 404 page, Roe serves a generic 404 page.

### Member Pages

When you enable [Members](/documentation/roe/members), Roe generates pages for sign up, sign in, upgrade, and more. These live in `/site/pages/members/` and are regular Markdown files you can edit. Roe uses `page_type:` as a way to explicitly say what these pages are for. Example: `page_type: signin` will let Roe know this is the page used for signing in.

This way, you can change the `title` or `url_name` to whatever you like and Roe will still know how to find the page.

### Release and Podcast Pages

Add `release: <release-key>` to a page to make it a music page for that release, or `podcast: <podcast-key>` to make it a podcast's page. Both are in the editor's `+ Add Field` menu, and on the new-page form, when [Music](/documentation/roe/settings-music) or [Podcasts](/documentation/roe/podcasts) is turned on.

The page then uses the `music-page` or `podcast-page` [content layout](/documentation/roe/layouts#content-layouts). By default that shows:

| Release page | Podcast page |
|---|---|
| Cover | Artwork |
| Release name | Podcast name |
| Artist and release date | Author |
| Feed links, if the release has a feed | [Subscribe links](/documentation/roe/podcasts#subscribe-section) and feed links |
| A player and the tracks | A player and the episodes |
| The page's writing | The page's writing |

The details come from [Settings → Music](/admin/configs/music/edit) or [Settings → Podcasts](/admin/configs/podcast/edit) each time the page is shown, so a change there shows up on the page automatically. Nothing is copied into the page's file.

## Pages vs Posts

| | Pages | Posts |
|---|---|---|
| **Purpose** | Static content | Timed content (articles, episodes) |
| **Date** | No date | Has publish date |
| **Feeds** | Not included | Included in RSS/Atom |
| **Collections** | Can be included | Primary collection source |
| **URL** | `/page-name` | `/posts/post-name` or custom |

## Editing Pages

Use [The Editor](/documentation/roe/the-editor) to write and format page content. The [Pages](/admin/pages) list shows a green `$` next to `audience: paid` pages and a purple `∞` next to `audience: lifetime` pages, along with the same `Draft !` and published `⚠` warnings and `PUBLISH SELECTED` — see [Managing Posts](/documentation/roe/posts#managing-posts).

## Navigation

Add pages to your site's header in [Admin → Layouts](/admin/layouts). More info here: [Layouts](/documentation/roe/layouts#layouts)
