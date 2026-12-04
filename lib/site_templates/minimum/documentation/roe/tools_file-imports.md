---
title: File Imports
status: published
tags: tool
---

# Importing a site from files

This tool is in the Admin under: 🛠️ → Imports → [Files →](/admin/file_imports/).

Roe can import a folder of HTML or Markdown files. It will do its best to categorize which files are pages, posts, or episodes. You'll be able to review and choose how various files are categorized.

This import should work for Jekyll, Hugo and Blot.im sites as well. If you run into any trouble here, let us know: [Issues](https://github.com/waotw/roe/issues)

## How to import files

1. Click the `ZIP FILE` or `FOLDER` button and choose a ZIP or Folder to upload
2. Review and update any settings for types of content you uploaded
3. If Navigation or a footer is detected, choose how you would like to import them.
4. Previous URLs (slugs) are imported as `redirect_from:` so the previous links continue to work
5. Check "Copy **all** bundled media if you want all the media in this upload to be imported into your site.
6. Click `IMPORT AS DRAFTS`

When done, you'll see a report of the entire import. You can delete an import which will remove all imported pages, posts and media.

This will import the posts, pages, layouts and media in the upload. If you would like Roe to download any media that is external (Cloudflare, CDN, another host) you can use the [Media Imports](/admin/media_imports/) tool. It automatically detects external references and offers to import them into your `site/` folder.
