---
title: "Settings: Collections"
status: published
url_name: settings-collections
tags: settings
related:
  - collections
  - collections_templates
  - collections_pagination
---

##### Related documentation

```collection
source: documentation/roe
related: true
limit: all
template: links
```

# Collections: Default Settings

These settings decide what a collection does by default. If the collection itself specifies something, the collection will win. Set the defaults at [Settings → collections.yml](/admin/configs/collections/edit) and all collections will work that way unless you change a specific collection.

## Defaults

- `default_source` — `posts`, `pages`, `documentation` or `products`.
- `default_post_type` — which posts to include: `all`, `article`, `podcast`, `music`, `audio` or `video`. Only applies when the source is `posts`.
- `default_order` — `date` (newest first), `date-asc` (oldest first), `title` or `filename`. Using `filename` lets you set an exact order by naming files `01-first-post`, `02-second-post` and so on.
- `default_limit` — how many items to show. A number, or `all`.
- `default_template` — how a collection is displayed: `list`, `compact`, `links`, `full`, `menu`, `glossary`, or `playlist`. When `source: products`, it defaults to `grid`.

## Pagination

These two apply to collections with `show_more: true`.

- `items_per_page` — how many items each page holds.
- `pagination_template` — the collection template used by the pagination pages.

## How the collection builder uses default settings

`COLLECTION` in [the editor](/documentation/roe/the-editor) opens the collection builder, with each field starting on your defaults above. Change what you want and click `INSERT`.

If you leave an option on its default, the builder omits it from the inserted collection. That way, changing a global default updates every collection at once instead of having to manually update them one-by-one.

To use a specific option on one collection (such as a particular template), add it to that collection directly — it overrides the global default.

See all available [options for Collections](/documentation/roe/collections#options).
