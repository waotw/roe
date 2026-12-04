---
title: How Roe Works
status: published
url_name: how-roe-works
tags: guide, getting-started
related:
  - guide-installation
  - getting-started-with-roe
  - roeanji
---

##### Related documentation

```collection
source: documentation/roe
related: true
limit: all
template: links
```

# How Roe works

Most website software stores your content in a database that is complex to set up and requires its own software to edit. Roe doesn't — it builds your site from plain files on your computer.

Your site uses three kinds of files:

- **[Markdown](/documentation/roe/glossary#markdown) files** hold your writing. Markdown formats headings, links, and images with ordinary characters — `*this*` becomes *this*.
- **Media files** hold the images, audio, and video you add to your site (`.jpg`, `.mp3`, `.mp4`, `.gif`, and so on).
- **Settings files** tell Roe how your site should look and behave. Edit them in [Admin → Settings](/admin/configs) for clarity and easy or edit the files directly.

If you know Markdown, you'll feel at home right away. If you don't, you can learn as you go: create a post, make a change, and watch the live preview update. Keep a [cheat sheet](https://www.markdowntools.io/cheat-sheet) nearby if you want a quick reference.

## How your site is organized

Roe sites have three main parts:

- **Header** — your site title and navigation at the top of the page.
- **Footer** — your copyright notice and links at the bottom of the page. Edit both in [Admin → Layouts](/admin/layouts).
- **Content** — your [Pages](/admin/pages) and [Posts](/admin/posts).

There is also an optional sidebar which can act as navigation, extra links, etc.

## Building more advanced pages

Once you're comfortable creating posts and pages, you can build richer layouts without writing code using [Roe-anji](/documentation/roe/roeanji) — simple extensions to Markdown:

- **Collections** list your content automatically (such as latest posts or featured articles) inside posts, pages, and layouts. [Learn more about Collections →](/documentation/roe/collections)
- **Cards** drop styled content blocks (pull quotes, asides, links to other posts) into a page or post. [Learn more about Cards →](/documentation/roe/cards)
- **Image galleries** arrange groups of images into a grid. [Learn more about Galleries →](/documentation/roe/galleries)

Like Markdown, Roe-anji is easy to pick up as you go.
