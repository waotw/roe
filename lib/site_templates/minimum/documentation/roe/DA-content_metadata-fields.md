---
title: Metadata Properties
status: published
tags: content
related:
  - the-editor
  - posts
  - pages
  - products
---

##### Related documentation

```collection
source: documentation/roe
related: true
limit: all
template: links
```

# Metadata Properties

Every content file in Roe — posts, pages, products, documentation — opens with a section of [YAML](/documentation/roe/glossary#yaml) called frontmatter. These properties are the `metadata` for that content.

Frontmatter sits between two `---` lines at the top of the file:

```yaml
---
title: The first post
subtitle: Before all the other posts
date: 2024-05-22
status: published
post_type: article
---
```

When editing in the admin, the Metadata panel reads and writes this YAML for you. You can also edit it directly in the file.

![Metadata in Admin](/media/images/metadata-editor.png)(*The metadata editor writes directly to the YAML frontmatter in your markdown file*)

Properties show up in the editor automatically based on `post_type`, whether members or newsletters are enabled, and other context. The `+ Add Field` button lets you add any field manually.

---

## Shared Properties

These properties work across posts, pages, and products.

| Property | Values | Description |
|-------|--------|-------------|
| `title` | Any text | The title of the content. Required. |
| `subtitle` | Any text | A secondary heading or short description. |
| `url_name` | `my-slug` | Custom URL slug. Auto-generated from title if not set. |
| `status` | `draft` `published` `unlisted` | Controls visibility. Defaults to `draft` if not set. |
| `excerpt` | Any text | Short summary. Used in collections, SEO, and social sharing. |
| `image` | `/media/images/...` | Featured image path. Used in collections, social sharing, and post headers. |
| `tags` | `[tag-one, tag-two]` | Tags for filtering collections. Managed from [Settings → Tags](/admin/tags). |
| `redirect_from` | `[/old-path]` | Old addresses that redirect (301) to this item. See [Redirects](/documentation/roe/redirects#per-item-redirects-redirect_from). |

`subtitle`, `excerpt`, and a product's `description` support:

- Inline Markdown: bold, italic, links, and code.
- Single line breaks, shown as line breaks.

### Status Values

| Value | Behavior |
|-------|-----------|
| `draft` | Not visible to the public. Default when `status` is missing. |
| `published` | Visible to all (or to members, depending on `audience`). |
| `unlisted` | Accessible via direct URL but not listed in collections or feeds. Not indexed by search engines. |

---

## Posts

Posts are dated content — blog articles, podcast episodes, audio, and video. In addition to the shared properties above, posts have:

| Property | Values | Description |
|-------|--------|-------------|
| `date` | `YYYY-MM-DD` | Publish date. Controls sort order in collections and feeds. Required for published posts. |
| `post_type` | `article` `podcast` `music` `audio` `video` `link` | Controls the post layout and which extra properties appear. Defaults to `article`. |
| `author` | Any text | Post author. Defaults to the site-wide author if not set. |

### Audience (when Members is enabled)

| Property | Values | Description |
|-------|--------|-------------|
| `audience` | `everyone` `paid` `lifetime` | `paid` restricts it to paid and lifetime members; `lifetime` restricts it exclusively to lifetime members (and hides it from public and standard paid listings). Both protect the post's files. |

### Distribution (when Newsletters is enabled)

| Property | Values | Description |
|-------|--------|-------------|
| `published_to` | `site` `newsletter` `both` | Where to publish. `site` is the default. Use `both` to publish to the site and send as a newsletter. |

---

## Post Types

The `post_type` field unlocks additional metadata properties in the editor. These are the available types:

### `article` (default)

A standard blog post. No additional properties beyond the shared and post properties above.

### `audio`

An article with a featured audio player. Adds:

| Property | Required | Description |
|-------|----------|-------------|
| `audio` | Yes | Path to the audio file (e.g., `/media/audio/my-song.mp3`). |
| `duration` | No | Duration string (e.g., `12:34`). |

### `video`

An article with a featured video player. Adds:

| Property | Required | Description |
|-------|----------|-------------|
| `video` | Yes | Path to the video file (e.g., `/media/video/my-talk.mp4`). |
| `duration` | No | Duration string (e.g., `45:00`). |

### `podcast`

A podcast episode with RSS feed support. Adds:

| Property | Required | Description |
|-------|----------|-------------|
| `audio` | Yes* | Path to the audio file. *Required for RSS feed; optional if `video` is set. |
| `video` | No | Path to a video version of the episode. |
| `duration` | Yes | Duration string (e.g., `00:42:15`). Required for the RSS feed. |
| `podcast` | No | Which podcast feed this episode belongs to. Set to a podcast key from your podcast config. |
| `episode_number` | No | Episode number (e.g., `12`). |
| `season` | No | Season number (e.g., `2`). |
| `episode_type` | No | `full` `trailer` `bonus`. Defaults to `full`. |
| `explicit` | No | `true` or `false`. Marks the episode as explicit in the RSS feed. |
| `subtitle` | No | Short episode description for the RSS feed. |
| `image` | No | Episode-specific artwork. Falls back to the podcast's cover art. |
| `captions` | No | Path to a captions or transcript file. |
| `guid` | — | Unique episode identifier. **Set automatically — do not edit.** Changing it breaks existing subscribers' players. |

==Note:== The `guid` field is managed by Roe automatically when a podcast episode is published. It is intentionally locked to prevent it from changing, since podcast apps use it to track which episodes a listener has already downloaded.

### `music`

A track, grouped into a release. Needs the Music feature on — see [Settings → Music](/documentation/roe/settings-music). Adds:

| Property | Required | Description |
|-------|----------|-------------|
| `audio` | Yes | Path to the audio file. |
| `release` | No | Which release this track belongs to. Chosen from the releases in your music config. Defaults to `singles`. |
| `track_number` | No | Its place in the release's running order. Also becomes the episode number if you create a podcast feed out of the release. |
| `duration` | No | Duration string (e.g., `3:45`). Extracted from the audio file. |
| `explicit` | No | `true` or `false`. One explicit track marks its release's whole feed as explicit. |
| `isrc` | No | The recording's code (e.g., `QMZ123456789`). Stored with the track; not shown anywhere yet. |
| `songwriters` | No | Legal names, comma-separated. Stored with the track; not shown anywhere yet. |
| `lyrics` | No | The full text. Stored with the track; not shown anywhere yet. |
| `image` | No | Track artwork. Falls back to the release's cover. |
| `guid` | — | Unique track identifier. **Set automatically — do not edit.** |

==Note:== Published tracks get a locked `guid` for the same reason podcast episodes do. A release can be published as a podcast feed, since podcast apps use it to track which episodes a listener has already downloaded.

### `link`

An external link post. In collections, its title links straight to the `link` URL and its date is hidden by default (while still using `date` for chronological sorting). Adds:

| Property | Required | Description |
|-------|----------|-------------|
| `link` | Yes | External URL this post links to (e.g., `https://example.com`). |

---

## Pages

Pages use the shared properties. The only page-specific behavior is:

| Property | Values | Description |
|-------|--------|-------------|
| `page_type` | `home`, `not_found`, member page types | Marks a special page. `home` makes the page your homepage; `not_found` makes it your 404 page. See [Pages → Special Pages](/documentation/roe/pages#special-pages-page_type). |
| `audience` | `everyone` `paid` `lifetime` | When Members is enabled, restricts the page to paid members (`paid`) or exclusively to lifetime members (`lifetime`). |
| `podcast` | a podcast key | Connects the page to a podcast show: renders the show's name as the page heading and its subscribe section. (Distinct from the *post* `podcast` field above, which assigns an episode to a feed.) |
| `release` | a release key | Connects the page to a music release: renders the cover, artist, player, and tracks. |

---

## Products

Products require a few additional properties for the store to work:

| Property | Required | Description |
|-------|----------|-------------|
| `sku` | Yes | Unique product identifier. Used by Snipcart for checkout. **Never change after purchase.** |
| `price` | Yes | Price as a number (e.g., `19.99`). |
| `category` | Yes | Product category. Must match a category defined in your store config. |
| `image` | Yes | Product image path. |
| `description` | No | Short description shown in product grids. |
| `group` | No | Groups variants together (e.g., same book in different formats). Use the same value on all variants. |
| `variant` | No | Label for this variant (e.g., `Paperback`, `Digital`). |
| `primary` | `true` `false` | When grouping variants, marks which one shows first in collections. |
| `digital` | `true` `false` | A downloadable file rather than something you ship. Reveals `file_guid` and drops shipping from the cart. |
| `file_guid` | When `digital` | The file's GUID from your Snipcart dashboard. See [Digital goods](/documentation/roe/snipcart#digital-goods). |

See [Products](/documentation/roe/products) for a full guide to creating and grouping products.

---

## Documentation

Documentation files (like this one) use the shared properties plus:

| Property | Values | Description |
|-------|--------|-------------|
| `tags` | `[tag-one, tag-two]` | Tags for filtering documentation collections. |
| `related` | `[url-name, url-name]` | List of related doc `url_name` values. Used by the `related: true` collection filter to show bidirectional links. |
| `link` | Any URL | An external URL. Used by the `glossary` collection template to make the term title a link. |
