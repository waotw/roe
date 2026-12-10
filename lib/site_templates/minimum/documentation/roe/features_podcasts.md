---
title: Podcasts
tags: feature
status: published
related:
  - podcast-feed-tags
  - posts
  - pages
  - paid-content
  - settings-music
---

##### Related documentation

```collection
source: documentation/roe
related: true
limit: all
template: links
```

# Podcasts

## Global Settings

To create a podcast, go to [Admin → Settings](/admin/configs) and click `ADD PODCAST`. Roe generates `podcast.yml` and opens it for editing.

Fill in all the global settings for your podcast — see [Podcast Feed & Tags](/documentation/roe/podcast-feed-tags) for what each one controls.

==Note:== A podcast can be set to `audience: paid` globally. Every episode in that podcast is then `paid` unless an individual episode sets `audience: everyone`, letting you mix free and paid episodes in one feed. See [Paid podcasts and releases](/documentation/roe/paid-content#paid-podcasts-and-releases).

## Episode

To create a podcast episode:

1. Create a new post in [Admin → Posts](/admin/posts).
2. Change `post_type` to `podcast`.
3. Fill in the required fields.

==Note:== Every podcast episode needs a `GUID` (globally unique identifier), which lets podcast apps recognize an episode even if you edit its title or description later. Roe generates and locks `guid` automatically when you publish an episode, and restores it if it's ever edited or removed.

## Podcast Properties (fields)

Every podcast episode is a post with `post_type: podcast`. Below is the full list of properties the editor recognizes.

### Required

Without these, the post won't publish.

| Property | Description |
|-------|------|-------|
| `title` | Episode title. |
| `date` | Publish date. |
| `status` | `draft`, `published`, or `unlisted`. |
| `post_type` | Set to `podcast`. |
| `audio` | Audio file path, e.g. `/media/audio/episode-1.mp3`. |
| `duration` | Auto-extracted from the audio file when possible. Manual entry accepts seconds (`3600`) or HH:MM:SS (`01:00:00`). |

### Conditionally Required

Required only when a specific feature in Roe is enabled.

| Property | Required by | Description |
|---|---|---|---|
| `audience` | Memberships | `everyone` or `paid`. |
| `published_to` | Newsletters | `site`, `newsletter`, or `both`. |

### Recommended

You can skip these, but the episode will be missing something common.

| Property | Description |
|---|---|---|
| `podcast` | Which podcast feed this episode belongs to. Leave blank for a local-only episode that won't appear in any RSS feed. |
| `episode_number` | Episode number, e.g. `1`. |
| `subtitle` | Short episode description. Shown in podcast directories. |

### Optional

Everything else the editor surfaces for podcast posts.

| Property | Description |
|-------|------|-------|
| `excerpt` | Longer excerpt. |
| `season` | Season number, e.g. `1`. |
| `episode_type` | `full`, `trailer`, or `bonus`. |
| `explicit` | `true` or `false`. |
| `author` | Overrides the podcast's default author for this episode. |
| `image` | Episode artwork override, e.g. `/media/images/episode-1.jpg`. |
| `video` | Adds a video version. The site plays video when present; the RSS feed still uses the audio file. |
| `captions` | VTT captions/transcript path, e.g. `/media/captions/episode-1.en.vtt`. |
| `tags` | Comma-separated tags. |
| `url_name` | Auto-generated from title if blank. |
| `show_sidebar` | `true` or `false`. |
| `image_in_header` | `true` or `false`. |

### Auto-managed

You don't write these yourself; Roe sets and maintains them.

| Property | Description |
|---|---|---|
| `guid` | Auto-generated UUID, locked once published — podcast clients depend on stability. When importing from another platform (Substack etc.), the original GUID is preserved verbatim so existing subscribers don't see every episode as new. |

## Subscribe Section

Podcast pages and episodes show two separate boxes by default: **`[subscribe]`** for external podcast apps (Apple Podcasts, Overcast, Pocket Casts, Spotify, YouTube, Amazon Music) and **`[feed links]`** for your RSS feed. Leave either one out of your layout if you only want the other. You can also place them on an ordinary page (see [Podcast Pages](#podcast-pages) below).

### App / service links (podcast.yml)

Each podcast in Settings → Roe → [Podcasts](/admin/configs/podcast/edit) has a set of subscribe-link properties. Paste your show's page URL on each platform to show those links on the Podcast and episode pages.

| Property | Description
|---|---|
| `apple_podcasts` | URL for your podcast on Apple Podcasts |
| `spotify` | URL for your podcast on Spotify |
| `youtube` | URL for your podcast on YouTube |
| `overcast` | URL for your podcast on Overcast |
| `pocket_casts` | URL for your podcast on Pocket Casts |
| `amazon_music` | URL for your podcast on Amazon Music |

Use the `Share → Copy Link` flow for each platform to get your podcast's URL. Avoid using app specific links such as `overcast://` or `pocketcasts://` and use the web URL (`https://`).

### RSS Feeds

Roe automatically adds RSS feeds for all podcasts to their pages and episodes. More details here: [Podcast Feeds & Tags](/documentation/roe/podcast-feed-tags).

### Display: all links, or a Subscribe button

| Property | Options |
|---|---|
| `subscribe_display` | `links` (default) shows every link inline<br>`menu` collapses them behind a single **Subscribe** button |

## Podcast Pages

You can connect a podcast to a page by adding `podcast: <podcast-key>` to the metadata for that page — this is the same way you connect a podcast post to its podcast. By default, podcast pages show:

- the podcast's artwork, name and author
- the subscribe section with links and RSS feeds
- a player and the list of episodes, above the page's writing

This allows you to create a "home page" for the podcast. Change what it shows in the `podcast-page` [content layout](/documentation/roe/layouts#content-layouts). More here: [Release and Podcast Pages](/documentation/roe/pages#release-and-podcast-pages)

## The player on episodes

Each episode gets a player at the top, from the `podcast` content layout. It shows the episode label (`S1E10`), the episode's chapters if it has any, and the episodes either side. `[playlist]` in the layout lists every episode, folded, and the player plays it. In the writing, the same is a [player card](/documentation/roe/cards#player) followed by a [`playlist` collection](/documentation/roe/collections_templates#when-to-use-the-playlist-template).

Episodic podcasts list newest first and serial podcasts oldest first. An episode without an `episode_number` shows no number in the list.
