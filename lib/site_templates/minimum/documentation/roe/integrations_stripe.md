---
title: Stripe
status: published
url_name: stripe
tags: integration
related:
  - payments
  - members
  - settings-members
  - roe-application-commands
---

##### Related documentation

```collection
source: documentation/roe
related: true
limit: all
template: links
```

# Setting up Stripe to work with Roe

Stripe has Sandboxes that let you test everything before processing real payments. Roe matches this with two modes: Test and Live. See [Sandboxes on Stripe](https://docs.stripe.com/sandboxes#manage-sandboxes-in-the-dashboard).

Stripe's onboarding walks you through accepting payments. This guide assumes you've created an account and finished basic Stripe setup: [Getting started with Stripe](https://support.stripe.com/topics/getting-started).

#### Before Stripe

Stripe is a paid service; see [Stripe Pricing & Fees](https://stripe.com/pricing). You'll need a Stripe account to use Roe's Payments feature.

Enable Members in [Admin → Settings](/admin/configs) (`ENABLE MEMBERS`), then enable `Payments` in Members setup to turn on Stripe in Roe.

==Note:== Live Stripe keys are set up on your live/deployed site. To test Stripe payments locally, use [`roe stripe`](/documentation/roe/roe-application-commands#testing-stripe-payments-locally).

## 1. Create a Secret API Key on Stripe

Go to your [Stripe settings](/admin/configs/payments/edit) page in Roe and you'll find the instructions for creating your secret API key (either a scoped `rk_` key with only the permissions Roe needs, or a standard `sk_` secret key). Follow those instructions to create your key on Stripe.

## 2. Add Keys to Roe

Once you've created the key, come back to your Stripe settings in Roe:

1. Select the tab for the mode you want: Test or Live
2. Paste your Secret API Key
3. Click `SAVE TEST KEYS` (test mode) or `SAVE LIVE KEYS` (live mode)
4. You'll see a full list of checks under **Integration Status**
  - If there are any issues, you will be directed to fix them on Roe or Stripe as needed.

Roe automatically registers the Stripe webhooks needed for checkouts, recurring subscription updates, renewals, and cancellations (`checkout.session.completed`, `customer.subscription.updated`, `customer.subscription.deleted`, `invoice.paid`). 

### Update mode

At the top of the settings page, choose the mode you want to use and click `UPDATE MODE`.

When everything has a green ✓, you're all set.
