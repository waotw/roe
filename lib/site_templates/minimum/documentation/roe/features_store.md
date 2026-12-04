---
title: Store
status: published
tags: feature
url_name: store
related:
  - products
  - snipcart
  - collections
---

##### Related documentation

```collection
source: documentation/roe
related: true
limit: all
template: links
```

# Store

The Store feature lets you showcase and sell products from your site. Products are Markdown files — just like pages and posts — with metadata for images, categories, tags, price, SKU, and more.

You can use the Store in two ways:

- **With [Snipcart](https://snipcart.com)** (default) — sell directly on your site with a shopping cart, checkout, and payment processing.
- **Without Snipcart** — list your products, organize them into grids and categories, and link out to wherever people buy them (Amazon, Bandcamp, Bookshop, etc.). See [Using the Store without Snipcart](#using-the-store-without-snipcart).

## Quick Start

To sell directly with Snipcart, three pieces need to be in place:

1. Roe needs the API keys from Snipcart (covered in [Snipcart](/documentation/roe/snipcart))
2. Your Store settings need to be set up (covered in this article)
3. You need at least one product (covered in [Products](/documentation/roe/products))

This document covers the Roe side. Follow [Snipcart's documentation](https://docs.snipcart.com/v3/dashboard/store-configuration) for setting things up on their side.

On the Roe side:

1. **Enable the Store** — Go to [Admin → Settings → Store](/admin/configs/store/edit) and configure your store.
2. **Connect Snipcart** *(optional)* — Add your Test Snipcart snippet in [Admin → Settings → Snipcart](/admin/configs/snipcart/edit), or turn off **Use Snipcart** in [Admin → Settings → store.yml](/admin/configs/store/edit) if you don't need a cart.
3. **Create Products** — Use [Admin → Products](/admin/products) to add items. If you're using Snipcart, add [SKUs](/documentation/roe/products#sku-generator) and prices to each product's metadata.
4. **Display Products** — Use collections with `source: products` to show your catalog on any page.

## Using the Store without Snipcart

If you want a product catalog on your site without handling checkout in Roe — for example, books sold on Amazon or albums sold on Bandcamp — you can turn Snipcart off:

1. Open [Admin → Settings → store.yml](/admin/configs/store/edit).
2. Under **Snipcart**, uncheck **Use Snipcart** (`snipcart.enabled: false`).
3. Click `SAVE`.

Everything that makes a Roe store useful stays on: product pages, categories, tags, grouped variants, `source: products` grids, and Product Link cards. A few things change to fit a catalog without a cart:

- **`price` and `sku` become optional.** You can publish a product without them. Both still work if you include them — `price` displays on the page and in grids, and `sku` still lets a `button` block target that product.
- **No cart or Snipcart warnings.** Snipcart's integration settings, cart script, and digital-delivery fields are hidden.
- **Collection buttons link to the product page.** Because there is no cart, buttons in product grids always open the product's page.
- **Link to external stores on each product page.** Add Markdown links (or buttons) in the product's body pointing to Amazon, Bandcamp, or wherever the item is sold.
- **Product `button` blocks become page links.** A `button` block placed in a post or another page links to the product's page (labeled `View` unless you set a custom `text:`). On the product's own page, an "Add to Cart" button block won't render.

## Store Page

There is no Store page by default. Create a page called `Store` and add a product [Collection](/documentation/roe/collections#products) to it.

## Displaying Products with Collections

Products work with the collection system. Use `source: products` to create product grids — see [Collections → Products](/documentation/roe/collections#products) for the full option list.

### Basic Product Grid

````
```collection
source: products
template: grid
```
````

This creates a responsive grid (3-4 columns on desktop, 2 on tablet, 1 on mobile) with:

- Product images
- Titles (linked to product pages)
- Prices (when set)
- "Add to Cart" buttons (or links to the product page when Snipcart is off)

### Filter by Category

````
```collection
source: products
category: book
heading: Books
```
````

### Filter by Tags

````
```collection
source: products
tags: featured
limit: 6
```
````

### Control Image Display

````
```collection
source: products
aspect_ratio: portrait
category: poster
```
````

**Aspect ratio options:**

These options are provided by Roe out of the box.

- `original` - Natural sizing (default)
- `square` - (good for album covers, wallpapers)
- `portrait` - (good for books, posters)
- `tv` - 4:3
- `wide` - 16:9
- `cinema` - 21:9 (super wide)

==Note:== Setting `aspect_ratio` adds a CSS class to the product grid so you can target it. All of Roe's built-in themes style it automatically.

### Show Descriptions

````
```collection
source: products
heading: Featured Products
show_description: true
```
````

Product descriptions are truncated to ~100 characters in grids.

## Product Pages

Each published product gets a page at `/products/product-url-name`.

Product pages display:

- Breadcrumbs (`Home > Store > [Category] > Product`)
- Your Markdown content
- Any product buttons you've added via the PRODUCT button

Breadcrumbs can be disabled per-product with `breadcrumbs: false` in product/page metadata.

## `Add to Cart` Buttons

Add product add-to-cart buttons anywhere (pages/posts) using the button block syntax:

````
```button
sku: BOOK-001-THEFIRESERMON
text: Add to Cart
style: primary
```
````

**Options:**

- **sku** - Required, must match a published product
- **text** - Button text (default: "Add to Cart")
- **style** - `primary` or `secondary`
- **quantity** - Default quantity to add (default: 1)

On a product page, you can omit the SKU and it will use the current product:

````
```button
text: Buy Now
style: primary
```
````

## Store settings

The Store integrates with Snipcart.  [Setting up Snipcart to work with Roe](/documentation/roe/snipcart)

Configure your store in [Admin → Settings → store.yml](/admin/configs/store/edit):

### Currency

Set your default currency (USD, EUR, GBP, CAD, AUD, JPY). This affects:

- Price display symbols
- Product button templates
- Snipcart checkout

Make sure to add your currency to Snipcart as well under [Settings → REGIONAL SETTINGS](https://app.snipcart.com/dashboard/settings/regional): 

### Product Categories

Comma-separated list of categories for organization and SKU generation:

```
book, ebook, poster, pin, tshirt
```

When you add a new category to a Product, it will be added to this list automatically.  
==Note:== only use one category per Product.

### Product Button Template

Customize the Markdown template inserted by the `PRODUCT` button. Use these placeholders:

- `@image` - Product image
- `@title` - Product title
- `@price` - Formatted price with currency symbol
- `@description` - Product description
- `@sku` - Product SKU

### Snipcart Settings

- **Use Snipcart** - Turn off to use the Store as a product catalog without a shopping cart (see [Using the Store without Snipcart](#using-the-store-without-snipcart))
- **Load Strategy** - How Snipcart loads (`on-user-interaction` recommended)
- **Modal Style** - How the cart displays when open (`side` or `full`)
- **Show Taxes** - Display taxes in cart
- **Show Quantity** - Allow quantity changes in cart

Taxes can be set up in Snipcart as needed: [Settings → TAXES](https://app.snipcart.com/dashboard/taxes)

## Order Validation

Snipcart validates orders by checking product data on your site. For this to work:

1. **Set Default Domain** - Add your Default Domain to [Admin → Settings → store.yml](/admin/configs/store/edit#default-domain)
2. **Publish Products** - In Roe, make sure your product is published so Snipcart can verify it
3. **Add Domain to Snipcart** - In your Snipcart dashboard, add your domain to allowed domains: [Domains & URLs](https://docs.snipcart.com/v3/dashboard/domains-urls)

The domain of your site has to be registered with Snipcart for this to work.

## Going Live

To add a Live API key to Roe, deploy your site to a web host first: [Guide: Deploy](/documentation/roe/guide-deploy).

1. **Add a credit card to Snipcart** — required to use LIVE mode.
2. **Get Live API Key** — from your Snipcart dashboard.
3. **Add to Snipcart Config** — on your live site, open [Admin → Settings → Snipcart](/admin/configs/snipcart/edit).
4. **Switch to Live Mode** — toggle from Test to Live.
5. **Configure Domain** — set your production domain in store settings.
6. **Test Checkout** — complete a test order.

Snipcart charges 2% per transaction (no monthly fee) and handles:

- Shopping cart
- Checkout flow
- Payment processing
- Order emails
- Customer management
