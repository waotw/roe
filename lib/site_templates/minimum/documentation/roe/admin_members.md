---
title: "Admin: Members"
status: published
url_name: admin_members
tags:
- admin
related:
  - members
  - settings-members
  - postmark
  - stripe
  - paid-content
---

##### Related documentation

```collection
source: documentation/roe
related: true
limit: all
template: links
```

# Manage your Members

Members are able to edit their accounts by signing in and going to `/account`. Users can:

- edit their name and email
- upgrade
- cancel their membership
- see a receipt link for their payment
- delete their accounts (this cannot be undone and requires confirmation)
- unsubscribe or resubscribe to the newsletter (if enabled)
- change their password and view/regenerate recovery codes (if email is disabled)

## [Admin → Members](/admin/members)

This is the section that allows you to see all members, edit their tier, grant a lifetime membership, cancel their membership, delete their account, edit their name/email, or run a **Stripe Transfer** from Substack.

You can click on any email address or `View/Edit` to see the full details of each account.

### Granting Lifetime Membership

From any member's page you can click **Grant Lifetime Membership** to upgrade them to the `lifetime` tier directly. If they already have an active recurring Stripe subscription, Roe cancels that subscription automatically so they aren't billed again.

### System Emails (Enable / Disable)

Each automated member email template under [Admin → Emails](/admin/emails) can be toggled on or off individually (`enabled: true` / `false` in its frontmatter) if you want Roe to skip sending a particular notification.

### Transferring Paid Substack Subscribers

If you imported paid subscribers from Substack and both Substack and Roe use the same Stripe account, click **STRIPE TRANSFER** on [Admin → Members](/admin/members) to migrate recurring subscriptions off Substack without requiring members to re-enter their cards. See [Substack Imports → Transferring Paid Subscriptions](/documentation/roe/substack-imports#transferring-paid-subscriptions-stripe-transfer).

### Inviting members (password sign-in)

Roe supports email through Postmark and if you have email enabled and configured, Roe will send sign-in links to your members so they can sign in. Roe also supports password sign-in if email is disabled.

When your site uses password sign-in (email off), existing members need a password before they can get back in. From the Members page you can **invite** a member — Roe sends them a temporary password to sign in with. You compose the email before it's sent. ==Note:== Email must be on and configured to send invites.

This matters most right before you turn email off: invite everyone who needs to sign in before disabling email. New members who sign up after email is off create their own password — no invite needed.

### Deleting members

What happens when an account is deleted (by the site owner or by the member) depends on its history:

- If the account has no payment, delivery, or order history, it is removed from the database completely.
- If the account has payment, delivery, or order history, the member's name and email are deleted while the history stays for your records.

Either option removes all user identifiable information from the account.

### Permanently delete accounts

If you don't need the payment, delivery or order history for an account, you can delete it permanently. On your [Members](/admin/members) page:

1. Open the account status filter and choose `Deleted`.
2. Select a deleted member by clicking the checkbox on the left of the account
    - This will bring up the bulk action menu. You can choose to `SELECT ALL VISIBLE` here.
3. Click `DELETE PERMANENTLY` and confirm.

These accounts and any information in them are gone.

### Filters

- Use the tabs: `ALL`, `FREE`, `PAID` to see those members only.
- You can filter by `status`, `newsletter status` and then `sort` or search.

### Payment History (memberships and donations)

Click on a member's email to reveal their page. This page lists their payments — memberships and donations alike. Each payment links straight to that payment in Stripe (**Receipt & Refund**), where you can:

- view the receipt,
- issue a refund.

Refunds and receipts are handled in Stripe, not inside Roe — the link just takes you to the right place. The link lands in the matching Stripe environment (test or live). The payment's reference stays on the record even if the account is later deleted, so a payment can still be matched in Stripe.

### Payments

For payment-related configuration (price, mode, donation amounts), see: [Settings → Members](/documentation/roe/settings-members).
