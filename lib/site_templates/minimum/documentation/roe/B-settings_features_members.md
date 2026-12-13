---
title: "Settings: Members"
status: published
url_name: settings-members
tags: settings
related:
  - members
  - postmark
  - stripe
  - paid-content
  - newsletters
---

##### Related documentation

```collection
source: documentation/roe
related: true
limit: all
template: links
```

# Members, Newsletter & Paid Content Settings

Edit these settings in [Admin → Settings → members.yml](/admin/configs/members/edit).

## Display

`Always show member icon`

- When `checked` the member/account icon is visible at all times
  - if signed-out it links to the `/sign-in` page.
  - if signed-in it links to their account page.
- When `unchecked`, the member icon will only show up for signed-in members. 

## Sign-in method (email on/off)

| Setting | Description |
|---------|-------------|
| `Member email: Email enabled` | `checked` (default): members sign in with an emailed magic link. <br>`unchecked`: members sign in with an email address and a password instead, and Roe sends no member email. |

**Notes:**

- With email **on**, members sign in with a magic link and you'll need [Postmark](/documentation/roe/postmark) set up so the link can be sent.
- With email **off**, members set a password at signup and get recovery codes; there are no sign-in emails, confirmations, or newsletters. See [Members → How Members Sign In](/documentation/roe/members#how-members-sign-in).

## Payments

| Setting | Type | Description |
|---------|------|-------------|
| `enabled` | Boolean | Enable paid memberships and/or donations |
| `mode` | String | `memberships` (default), `donations`, or `both` |
| `monthly_price` | String | Recurring monthly subscription price (e.g., `"5.00"`) — leave blank to disable |
| `annual_price` | String | Recurring annual subscription price (e.g., `"50.00"`) — leave blank to disable |
| `price` | String | One-time **Lifetime price** (e.g., `"150.00"`) — leave blank to disable |
| `donation_amounts` | Array | Suggested donation amounts for preset buttons: `[5, 10, 20, 50]` |

**Mode options:**

- `memberships` — Recurring monthly/annual subscriptions and/or one-time lifetime access (offer any combination by filling in the prices you want)
- `donations` — One-time contributions, no account required  
- `both` — Enable both memberships and donations

## Newsletter

| Setting | Type | Description |
|---------|------|-------------|
| `enabled` | Boolean | Enable newsletter broadcasts via Postmark |

**Note:** Newsletters need email. They're unavailable when member email is turned off.

## Paid Content

| Setting | Type | Description |
|---------|------|-------------|
| `everyone.show_paid_content` | Boolean | `true` shows `audience: paid` posts to everyone with a lock icon; `false` hides them from non-paid members. Note: `audience: lifetime` content is never shown in public or standard paid listings — link to it directly or use `show_lifetime: true` in a collection. |

**Notes:**

- All settings live in `site/system/features/members.yml`
- Payments require Stripe integration configured in [Admin → Settings Integrations](/admin/configs/payments/edit)
- Newsletters and emails require Postmark integration configured in [Admin → Settings Integrations](/admin/configs/newsletters/edit)
- Configured prices (`monthly_price`, `annual_price`, `price`) are synced to Stripe as products/prices when you save the members config
- `donation_amounts` only appears when mode is `donations` or `both`
