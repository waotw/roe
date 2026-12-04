---
title: "Dashboard"
status: published
tags: admin
related:
  - redirects
  - the-editor
  - store
  - payments
---

##### Related documentation

```collection
source: documentation/roe
related: true
limit: all
template: links
```

# Roe Dashboard

The [Admin Dashboard](/admin) has five sections:

1. [Content](#content)
2. [Links](#links)
3. [System](#system)
4. [Payments](#payments)
5. [Orders](#orders)

## Content

This section counts all your pages, posts, episodes, tracks, and products, broken down by `published`, `draft`, and `unlisted`.

Published, Unlisted, Drafts, and Total are links straight to those filtered views. Clicking [Published](/admin/posts?status=published&type=article) under Articles opens [Admin → Posts](/admin/posts) filtered to published articles.

==Note:== Episodes, tracks, and products only appear when Podcasts, Music, and Store are enabled.

## Links

The Links section tracks internal and media link issues across your site:

- Missing media
- Broken links
- Links to drafts
- Total (all internal and media links in your site)
- 404s (last 30 days)

Click `VIEW LINKS →` to open [Admin → Links](/admin/links) (see [Links page ↓](#links-page)). Roe refreshes this check when it starts up, after you save content, after an upload or rename, and whenever you click `CHECK NOW`.

The `live` and `local` sites each check their own links. External links are skipped.

### 404s (last 30 days)

When someone visits an address that doesn't exist on your site, Roe serves the 404 page and counts the hit. Click `404s (last 30 days)` to open [Admin → 404s](/admin/404s) (see [404s page ↓](#404s-page)).

### Links page

[Admin → Links](/admin/links) has four sections:

1. **Media** — broken media paths
2. **Links** — broken internal links
3. **Links to Drafts** — links pointing to a `draft`
4. **In Drafts** — broken links inside a `draft`

Click any item to open [The Editor](/documentation/roe/the-editor) with the broken link or media path selected.

The first two sections show issues in your public content. Links to a `draft` render as plain text until the draft is published, so you can link to upcoming work without exposing broken links.

### 404s page

[Admin → 404s](/admin/404s) lists addresses visitors tried that couldn't be found, sorted by visit count, so you can turn them into [redirects](/documentation/roe/redirects).

For example, if an old site used `/2019/05/my-post/` and Roe uses `/posts/my-post/`, add a redirect to `/posts/my-post/` and visitors to the old URL land on the new one.

On this page:

- See every missing path and how many times it was visited.
- Click `ADD REDIRECT` to point a missing address to any page, post, product, or external URL.
- Click `IGNORE` to hide a path you don't want to redirect (it still returns 404).
- Click `CLEAR LIST` to clear recorded hits and ignored paths while keeping your redirects intact.
- Probes from bots and scanners aren't recorded.

==Note:== Roe does not track IP addresses, cookies, or anything tied to a person. The browser's user agent is read only to skip scanners and is never stored.

## System

Shows the size of your backups and database, along with how many backups you have.

## Payments

Appears when Members and Payments are enabled and [Stripe](/documentation/roe/stripe) is configured in [Admin → Settings](/admin/configs). Logs membership upgrades and donations received through Roe.

## Orders

Appears when the [Store](/documentation/roe/store) is enabled with [Snipcart](/documentation/roe/snipcart) in [Admin → Settings](/admin/configs). Logs store orders — click `VIEW ORDERS →` to open [Admin → Orders](/admin/orders).
