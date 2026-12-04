---
title: "Settings: Tags"
url_name: tags
status: published
tags: settings
related:
  - posts
  - pages
  - collections
---

##### Related documentation

```collection
source: documentation/roe
related: true
limit: all
template: links
```

# Edit your Tags

Manage every tag used across your site in [Admin → Settings → Tags](/admin/tags).

- **See where a tag is used:** click its count to list every post, page, product, or doc carrying that tag.
- **Rename a tag:** renaming updates the tag across every file that uses it.
- **Merge tags:** rename one tag to an existing tag's name. For example, renaming `all-music` (2 posts) to `music` (5 posts) merges them into 7 posts tagged `music`.
- **Delete a tag:** removing a tag strips it from every file.
- **Create a tag:** new or unused tags show a `0` count and appear in the unused tags list below the table.
- **Fix case differences:** `music` and `Music` are listed as separate tags. Rename `Music` to `music` to unify them across your files.

## Styling by tag

Every post, page, product, and doc carries a `tag-<name>` CSS class on its outer element for each of its tags (lowercased and hyphenated, so `Sound Journal` becomes `.tag-sound-journal`). You can target these classes in your [theme CSS](/documentation/roe/themes) to style tagged items differently.
