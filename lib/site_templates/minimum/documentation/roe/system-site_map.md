---
title: sitemap.xml
status: published
tags: system
---

##### Related documentation

```collection
source: documentation/roe
related: true
limit: all
template: links
```

# XML Sitemap

Roe automatically generates a `sitemap.xml` file for all websites. An XML Sitemap lists out all the pages and links of your site. This makes it easier for search engines to navigate and find the necessary pages.

If you want search engines to reliably discover and index the important pages on your website, you'll need a sitemap.xml file.

- The address for the sitemap is `/sitemap.xml`.
- `robots.txt` points search engines to the sitemap.
- `draft`, `unlisted`, paid-only, member pages and the 404 page are left out of the sitemap.
- The sitemap uses your Site URL set in [settings](/admin/configs/site/edit) as the root URL for all links.

You can submit this sitemap to [Google Search Console](https://search.google.com/search-console/about) for faster indexing.
