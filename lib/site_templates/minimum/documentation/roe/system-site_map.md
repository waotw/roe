---
title: sitemap.xml
status: published
tags: system
related:
  - global-settings
  - system-feeds
  - roe-search
---

##### Related documentation

```collection
source: documentation/roe
related: true
limit: all
template: links
```

# XML Sitemap

Roe generates a `sitemap.xml` file automatically for every site. An XML Sitemap lists your site's public pages and links so search engines can reliably discover and index them.

- The sitemap lives at `/sitemap.xml`.
- `robots.txt` points search engines to it automatically.
- `draft`, `unlisted`, paid-only, member pages, and the 404 page are left out.
- The sitemap uses the Site URL from [Admin → Settings → site.yml](/admin/configs/site/edit) as the root URL for all links.

You can submit this sitemap to [Google Search Console](https://search.google.com/search-console/about) for faster indexing.
