---
title: Updates & Deploy
status: published
tags: admin
related:
  - guide-deploy
  - settings-deployment
  - troubleshoot-deployment
  - site-sync
---

##### Related documentation

```collection
source: documentation/roe
related: true
limit: all
template: links
```

# Updates & Deployment

Roe makes updates and deployment nearly one-click.

==Note:== If you've edited Roe's application code inside `/current`, don't use the in-app updater — it replaces `/current` with the new release. Your `/site` folder is never overwritten by an update.

## Updates

Updates run through a safe sequence:

1. Backs up your databases before anything else changes.
2. Tests any database migrations against a copy first.
3. Rolls back automatically if any step fails, leaving your site as it was.
4. Applies the migrations to your database once the test passes.
5. Swaps the new code into `/current`.

Manage updates in [Admin → Updates & Deploy](/admin/updates). When a new release is available, an amber dot appears on the link in Admin. You can also check manually:

- Click `CHECK FOR UPDATES`.
- If a newer release is available, click `Update Now`.
- Watch the live log as each step runs.
- When it finishes, Roe will restart automatically.
    - If something goes wrong during the update, open your Roe folder in Terminal, stop it with `ctrl-c`, and start it again with `./roe.sh start`.

## Deployment

For full instructions on deploying Roe to Fly.io or Kamal, see [Guide: Deploy](/documentation/roe/guide-deploy).
