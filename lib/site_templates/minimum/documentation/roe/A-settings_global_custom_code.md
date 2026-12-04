---
title: "Settings: Custom Code"
status: published
url_name: custom-code
tags: settings
related:
  - global-settings
  - themes
---

##### Related documentation

```collection
source: documentation/roe
related: true
limit: all
template: links
```

# Custom Code

Add your own JavaScript and CSS in [Admin → Settings → Custom Code](/admin/configs/custom_code/edit). Use this for analytics, fonts, third-party widgets, and other code that normally goes in a site's `<head>` or before the closing `</body>`.

> ⚠︎ Warning and CSP  
> Only paste code from sources you trust. Roe automatically adds hostnames from `src=` and `href=` attributes to your Content Security Policy (CSP), so you don't need to configure CSP yourself.

### Scripts in the Header

Header scripts run **only on initial page load**, so a `<script>` in the header runs once per visitor session.

### Scripts in the Footer

Footer scripts run **every time a visitor lands on a page**, so a `<script>` in the footer will initialize on every page.

## JavaScript

Opening and closing `<script>` tags are required.

### Inline

```html
<script>
  // your code
</script>
```

### External file

```html
<script src="https://example.com/file.js"></script>
```

## CSS

Opening and closing `<style>` tags are required.

### Inline

```html
<style>
  .my-class { color: red; }
</style>
```

### External file

```html
<link rel="stylesheet" href="https://example.com/file.css">
```
