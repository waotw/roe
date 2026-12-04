---
title: "Settings: Cards"
status: published
url_name: settings-cards
tags: settings
related:
  - cards
---

##### Related documentation

```collection
source: documentation/roe
related: true
limit: all
template: links
```

# Cards: Default Settings

These settings decide what a card does by default. If the card itself specifies something, the card will win. Set the defaults here and all cards will work that way unless you change a specific card.

Leave an option off a card and it follows the setting you've set in [Settings → cards.yml](/admin/configs/cards/edit)

## Post-link

- `default_style` — `small`, `medium` or `large`. The post-link size. This adds a CSS class to the post-link which can be styled in CSS.
- `default_image` — used when a post has no image of its own.
- `default_link_text` — the wording for the link to the post.
- `default_show_subtitle` — whether post-links show the subtitle. Leave it blank and the style decides: off for `small`, on for `medium` and `large`.
- `default_show_excerpt` — the same, for the excerpt. Blank means the style decides, which is on for `large` only.

## Pullquote

- `default_position` — `left`, `right` or `center`.

## Product-link

- `default_link_text` — the wording of the link on a product card. Defaults to `View product →`.

## Aside

Nothing to set. An aside's text is Markdown, so write links directly in the `text:` of the aside. See [Aside options](/documentation/roe/cards#aside).

## How the card builder uses default settings

`CARD ▼` in [the editor](/documentation/roe/the-editor) opens the card builder, with each field starting on your defaults above. Change what you want and click `INSERT`.

If you leave an option on its default, the builder omits it from the inserted card. That way, changing a global default updates every card at once instead of having to manually update them one-by-one.

To use a specific option on one card, add it to that card directly — it overrides the global default.

See all available options for:

- [Aside options](/documentation/roe/cards#aside)
- [Pullquote options](/documentation/roe/cards#pull-quote)
- [Post-link options](/documentation/roe/cards#post-link)
- [Product-link options](/documentation/roe/cards#product-link)
