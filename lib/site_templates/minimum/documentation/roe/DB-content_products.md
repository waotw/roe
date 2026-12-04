---
title: Products
status: published
tags: content
related:
  - store
  - snipcart
  - metadata-properties
  - collections
  - cards
---

##### Related documentation

```collection
source: documentation/roe
related: true
limit: all
template: links
```

# Products in Roe

Products are items you sell through your site using the [Store](/documentation/roe/store) feature. Each Product is a [Markdown](/documentation/roe/glossary#markdown) file (like Pages and Posts) with metadata for price, SKU, and more.

##### Before Products

Products need the Store feature. Enable it in [Admin → Settings](/admin/configs) by clicking `ENABLE STORE` — `store.yml` then appears in the `Features` section.

The Store and Products work with [Snipcart](https://snipcart.com) to handle the shopping cart, checkout, and payment processing.

## Creating Products

Create and edit products in [Admin → Products](/admin/products).

### Metadata

The Admin shows product metadata as a simple form.

![Product Metadata Form UI](/media/images/product-metadata.png){: .screenshot}

### A table of Product metadata options and descriptions

| Field | Required | Description |
|-------|----------|-------------|
| `title` | Yes | Product name |
| `subtitle` | No | A byline, short snippet of text, etc. |
| `sku` | Yes | Unique identifier — how Snipcart tracks the item at checkout (required to publish) |
| `price` | Yes | Price as a number (e.g., `10.00`) |
| `category` | Yes | Product category — used for filtering and SKU generation |
| `image` | Yes | Product image path |
| `status` | Yes | `draft` or `published` |
| `url_name` | No | Custom URL slug (auto-generated from the title if not set) |
| `tags` | No | Tags for filtering and organization |
| `description` | No | Short description used in product collections and layouts |
| `group` | No | Groups variants together — see [Product Variants](#product-variants-groups) |
| `variant` | No | Label for this variant (e.g., "Paperback") |
| `primary` | No | `true` to show this variant first in a grouped collection |
| `digital` | No | Tick to sell a downloadable file — see [Digital goods](#digital-goods) |
| `file_guid` | Yes, if `digital` is toggled on | The file's GUID from your Snipcart dashboard |

## Create a page for your `category`

Categories in Roe describe the type of product: books, shirts, ebooks, music, etc. You can also apply `tags` to products and these would be things like: fiction, screenprinted, rock-and-roll, etc. A product has only one `category` but can have multiple `tags`.

Roe automatically creates pages for product categories with this pattern: `/products/category/<category-name>`. You can create a custom version of these pages by adding `category: <category-name>` to the metadata on a page. For example, `category: books` will tell Roe to use this page instead of the default page it creates.

Roe uses this `collection` format on its default category pages:

````markdown
```collection
source: products
category: <category-name>
template: grid
```
````

You can copy this into your custom page, replace `<category-name>` with your category and it will list all the products in that category in a `grid`.

## Apply tags to multiple products

On the [Products](/admin/products) page, click `SELECT` to select multiple products and use `TAGS ▼` to add or remove tags, or `PUBLISH SELECTED` to publish ready drafts. The Products list shows the same `Draft !` and published `⚠` warnings as Posts — see [Managing the Posts list](/documentation/roe/posts#managing-the-posts-list).

## Digital goods

A Product can be a file Snipcart delivers after payment — an album, a PDF, a sample pack — instead of something you post.

Check `digital` in the Product's metadata and the `file_guid` field appears below it. Paste in the `GUID` that Snipcart gave you when you uploaded the file, and Roe handles the rest: the file is delivered from Snipcart, and the checkout won't ask the buyer for a shipping address.

The two fields travel together. Uncheck `digital` and the GUID field gets removed.

Roe warns you in the editor if the GUID is missing or malformed. If `digital` is checked and the `file_guid` has issues, the `ADD TO CART` button won't render. This is to prevent a user from paying for something that won't be delivered.

We recommend using a `zip` file if you want to deliver multiple files for one purchase (e.g. ePub and PDF or MP3 and WAV).

For uploading the file, finding its GUID, and setting how long the download link lasts, see Snipcart's documentation → [Digital goods](/documentation/roe/snipcart#digital-goods).

## Product Variants (groups)

Groups let you sell different versions of a Product — the same t-shirt in several sizes, or one book in several formats (ebook, paperback). Configure product groups in [Settings → Features → store.yml](/admin/configs/store/edit).

1. Create a Product for each variant
2. Give them all the same `group` name
3. Set `primary: true` on the version that should be the main Product
4. Give each a `variant` (e.g., small)

![Product Group Metadata Form](/media/images/product-group-metadata.png){: .screenshot}

In [Collections](/documentation/roe/collections#products) with `groups: enabled`, Roe shows one price for the group — the lowest, the highest, or a range. You can change this setting in: [Settings → Features → store.yml](/admin/configs/store/edit).

## SKUs

Every product needs a SKU (Stock Keeping Unit) — a unique code that Snipcart uses to identify the item at checkout. ==Once a product is live and someone has bought it, don't change its SKU:== doing so breaks the link to past orders.

Roe includes a SKU generator to help you create standardized SKUs.

### SKU Generator

While editing any product, you'll find the SKU Generator in the metadata editor. It builds a standardized SKU for you:

![](/media/images/sku_metadata.png){: .screenshot}

Suggested Pattern: `{CATEGORY}`-`{NUMBER}`-`{TITLE/NAME}`-`{VARIANT-DETAILS}`

- **Book Example:** `BOOK-001-MYFIRSTBOOK-PAPERBACK`
- **Shirt Example:** `TSHIRT-001-SHIRTNAME-RED-L`

The generator:

- Uses the `category`, `title`, `variant` if present to help build a SKU
- Auto-increments numbers within each category
- Makes sure that the SKU is unique

## How to display Products on your site

Details found in the [Store](/documentation/roe/store#displaying-products-with-collections) article.

## Product Pages

Each product file is also a page: below the metadata, you can add anything you'd write in regular Markdown — a description, sample chapter, or reviews.

Use the `PRODUCT` button in [The Editor](/documentation/roe/the-editor) to insert a starter product page. It reads your metadata to give you a working layout to build on. (The button appears only while you're editing a product.)

To link to a product from a post or another page, use a [Product Link card](/documentation/roe/cards#product-link) (`CARD ▼ → Product Link`); it pulls in the product's title, price, and image automatically.

### Automatic CSS classes

Roe adds a few CSS classes to every product page so you can style common elements in your theme:

- `.product-title` — the product's first heading (its title).
- `.product-image` — the first image or gallery. The class lands on the `<img>` for a single image, or on the wrapper for a gallery.
- `.product-top` — wraps everything above the first `---` divider.

The `PRODUCT` button's template ends with `---`; the image, title, price, and buy button sit inside `.product-top`, while anything you write below the first `---` is outside `.product-top`.

See [Store](/documentation/roe/store) to learn about the Store feature in Roe.
