---
title: "Settings: Custom Fonts"
status: published
tags: settings
related:
  - themes
  - global-settings
---

##### Related documentation

```collection
source: documentation/roe
related: true
limit: all
template: links
```

# Global Custom Fonts

Manage your custom fonts in [Admin → Settings → fonts.yml](/admin/configs/fonts/edit).

## Themes

Choose which themes should use these fonts:

- Leave all unchecked to disable custom fonts entirely.

## Custom Fonts

To upload custom fonts, click `FONTS` (next to **Manage:**) to open the font manager in a new tab.

#### Supported formats:

- `.woff2` (recommended for best compression)
- `.woff`
- `.ttf`
- `.otf`

After uploading the font file, use the `COPY FILENAME` button in the fonts list.

![custom font in font browser](/media/images/custom-font-with-buttons.png)

Paste the filename into the Settings like so:

![font filename pasted into UI](/media/images/font-manager-paste-fontfile.png)

`SAVE CONFIGURATION` and the fonts should update on the site.

## Font roles

There are 4 font roles in Roe:

| Role      | For                       | CSS variable     |
| --------- | ------------------------- | ---------------- |
| Heading   | headings, logo/site title | `--font-heading` |
| Body      | body/smaller text         | `--font-body`    |
| Monospace | Code, tables              | `--font-mono`    |
| Accent    | Additional font as needed | `--font-accent`  |

You can also `+ Add Custom Family` if you need to. If you add "Display", this will create a new CSS variable which you can then use in your theme:

- `--font-display`

Each font role can support as many variants as you like but we recommend as few as possible:

#### Recommended for Heading
- **bold/semibold/black** (one of these)
- **light** (optional)

#### Recommended for Body
- **regular**
- **bold**
- **italic**
- **bold_italic** (optional)

#### Recommended for Mono
- **regular**
- **bold** (optional)
