---
title: "Roe Hosting (Static Sites)"
status: draft
url_name: roe-hosting
tags: guide, publish, hosting
related:
  - guide-publish
  - site-sync
  - how-to-publish-your-roe-site
---

##### Related documentation

```collection
source: documentation/roe
related: true
limit: all
template: links
```

# Roe Hosting (Managed Static Sites)

Roe Hosting is managed static hosting built directly into Roe's [Static Site Sync](/documentation/roe/site-sync#static-site-sync). You write and preview locally, and push only your changed files straight to a global edge network with automatic HTTPS.

*(Draft — pricing and self-serve signup details to be added before launch.)*

## 1. Enable Static Site Generation

1. Go to [Admin → Settings → site.yml](/admin/configs/site/edit).
2. Set your **Site URL** (e.g., `https://yourdomain.com`).
3. Turn on **Static Site Generation** and save.

## 2. Connect Roe Hosting

1. Open [Admin → Site Sync](/admin/site_sync?tab=static-sync).
2. In the **Static Site Sync** tab, choose **Roe Hosting**.
3. Enter your **Site URL** (`https://<your-site>.go-roe.net`) and **Site Token**.
4. Click **SAVE**, then **TEST CONNECTION**.
5. Click **PUSH NOW** to publish your site. Every future push only uploads files that changed.

## 3. Connect a Custom Domain

Once your site is live on `<your-site>.go-roe.net`, you can attach your own domain right from the **Custom Domains** panel inside **Static Site Sync**:

1. Enter your domain (for example, `example.org` — and `www.example.org` if you want `www` to work too) and click **CONNECT DOMAIN**.
2. At your DNS provider, point your domain to `sites.go-roe.net`:
   - **Root domain (`@` / `example.org`):** add an `ALIAS` or `ANAME` record pointing to `sites.go-roe.net` (or a flattened `CNAME` if your DNS provider supports it, such as Porkbun or Cloudflare DNS).
   - **`www` subdomain (`www.example.org`):** add a `CNAME` record pointing to `sites.go-roe.net`.
3. Click **REFRESH STATUS** in Roe. Once DNS resolves, Cloudflare issues an HTTPS certificate automatically and the status badge turns green (**Active (HTTPS)**).
4. If you connect both `example.org` and `www.example.org`, `www.example.org` automatically 301-redirects to `https://example.org`.

### Storage limits

- Standard static plans include **5 GB** of storage and up to **100 MB per file**.
- Before connecting, Roe checks your local `static_site/` folder and tells you whether your site fits within the standard plan.
- Once connected, a live **Storage** bar above **Custom Domains** shows how much of your quota is in use.

### Note on DNS providers

Standard DNS does not allow a plain `CNAME` on a root (`@`) domain. Use a registrar or DNS host that supports `ALIAS` / `ANAME` / CNAME flattening (such as Porkbun, Cloudflare DNS, DNSimple, or Route 53) so both your root domain and `www` point cleanly to `sites.go-roe.net`.
