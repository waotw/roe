---
title: "Settings: Editor"
url_name: settings-editor
status: published
tags: settings
related:
  - the-editor
  - settings-content
  - global-settings
---

##### Related documentation

```collection
source: documentation/roe
related: true
limit: all
template: links
```

# Edit your Editor Settings

Your Editor Settings control how the writing editor looks and behaves when you edit posts, pages, products, or documentation. Edit them in [Admin → Settings → Editor](/admin/configs/editor/edit) and click `SAVE` when you're done. Settings are stored in `site/system/global/editor.yml`.

## Writing

- `Writing editor` — Choose which editor you want to write in.
  - `Live (formatted as you write)` *(default)* — formats headings, links, bold/italic text, and Roe-anji blocks as you type. You can switch between Live and Source at any time using the toggle above the editor.
  - `Source (plain markdown)` — uses the same editor, showing plain Markdown syntax.
  - `Plain textarea (the old editor)` — Roe's original plain-text editor, with no live formatting.
- `Remember position in editor` — Controls where the editor opens when you return to a post, page, product, or doc. Saving always keeps your place.
  - `Cursor position (where you were last editing)` *(default)* — returns to the line where your cursor was last placed.
  - `Scroll position (where you were looking)` — returns to the scroll position you last viewed.
  - `Off (always open at the top)` — opens every file at the top.
- `Show word count` *(on by default)* — Shows the word count for the current file in the bar above the editor.

For a full walkthrough of the editor toolbar, keyboard shortcuts, and Markdown checks, see [The Editor](/documentation/roe/the-editor).
