---
title: Site Sync
status: published
tags: system
related:
  - guide-deploy
  - guide-publish
  - recovery
  - ts-site-sync
  - global-settings
---

##### Related documentation

```collection
source: documentation/roe
related: true
limit: all
template: links
```

**This article covers:** [Site Sync](#when-to-use-site-sync), [Static Site Sync](#static-site-sync), and [Site Backups](#site-backups).

# Site Sync

Roe has a "local site" (the `site/` folder on your computer) and a "live site" (the `site/` folder on your web host or public server). Site Sync keeps both folders in sync so local and live match.

Site Sync:

- Tracks changes on both your local site and your live site
- Syncs changes between them in both directions
- Sends only the files that changed (except on the first sync)

==Note:== Site Sync handles content only. When you update Roe itself to a new version, [Deploy](/documentation/roe/guide-deploy) to update the live app.

**Typical workflow:**

1. Write and edit content locally
2. **Site Sync** → Push content to live
3. (Weeks later) Roe releases an update
4. Update your local version of Roe
5. **Deploy** → Send update to live site
6. Make some edits to a post on the live site
7. **Site Sync** → Pull those changes to your local site

## When to Use Site Sync

| Scenario | Action |
|----------|--------|
| First sync | Syncs entire local `site/` folder to your live site |
| Published new posts on your local site | Syncs new posts to your live site |
| Edited content on the live site | Sync changes to your local site |
| Setting up a new computer | Sync your live site to your new computer |
| Regular backup | Create local backup |

### Setup

#### First Time

1. Deploy your Roe app to your host (see [Guide: Deploy](/documentation/roe/guide-deploy))
2. Go to [Admin → Site Sync](/admin/site_sync) on your **local** site
3. Enter your **Live Site URL** (e.g., `https://yoursite.com`)
4. Click `SAVE SETTINGS`
5. Click `REFRESH SYNC STATUS`
6. You should see "Last contact with Live site: less than a minute ago"

#### Authentication

Site Sync uses a token to authenticate between your local and live sites. Both sites must share the same token.

The token is generated automatically. If you need to set it manually (for example, when restoring from backup):

1. Copy the token from your local Site Sync settings
2. On the live server, sign into the Admin and paste the token in the "Paste local token here" field and click `SAVE TOKEN`.

### How to use Site Sync

Site Sync both pulls changes from your live site and pushes changes from your local site.

1. Make sure sync status shows a successful connection (Roe will tell you if there's no connection)
2. Click `SYNC WITH LIVE`
3. Wait for the sync to complete

The first push may take several minutes depending on how much media you have. Subsequent pushes are faster because only changed files are transferred.

### How Site Sync handles conflicts

You might have edited the same post or page on the live site and the local site. If this happens, you will be asked to confirm which file should be kept. By default, Roe will prioritize the newest version of the file.

In the case of `TAGS`, Roe tracks all tags across the site in `Settings → tags.yml` and this file is merged. Adding a tag on the live site and then adding a tag on the local site will result in both tags being saved.

Click a file to compare the two versions before you choose: `LOCAL` and `LIVE` show each version, `DIFF` shows the difference between them. Click the file again to close it.

Click `APPLY CHOICES & SYNC` (or `RESOLVE ALL BY MOST-RECENT & SYNC`). If that sync finds new conflicts, it stops and asks again. `CANCEL` stops the sync and changes nothing.

### Sync Status

The Site Sync page shows:

- **Last contact** — When the live site was last reached
- **Local changes** — Files changed on the local site since last sync
- **Live changes** — Files changed on the live site since last sync
- **SYNC WITH LIVE button** — Available when connection is healthy

Click a file under `Show local changes` or `Show live changes` to see how the next sync will affect it: `DIFF` shows the changes it will make on the other side, `FILE` the version it will send. Click the file again to close it.

### Sync History

The `SYNC HISTORY` button on the [Site Sync](/admin/site_sync) page lists every sync, newest first, with every change that was made. Before a sync replaces or deletes a file, the old version is saved on this computer for 30 days (`sync_history_days` in site.yml; `forever` keeps everything).

Click a file to open it:

- `FILE` — the version of the file before the sync changed or deleted it
- `DIFF` — what the sync changed
- `COMPARE TO CURRENT` — that version against the local file now, shown when they differ
- `HISTORY` — every saved version of the file
- `DOWNLOAD` — that version

To UNDO part of a sync, you need to manually copy what you need from `FILE` or `DIFF`, or download it, change the local file, then sync.

#### Rewind

`REWIND` undoes the most recent sync. The live and local site files return to exactly as they were before that sync. Live and local will be out of sync afterwards. The next sync makes the same changes again unless you change the files first: make your changes to the live or local site, then sync.

- Only the most recent (unrewound) sync can be rewound. To go back further, rewind each newer sync in turn.
- Before anything changes, Roe lists what will change on local and on live, and names any file changed since the sync. Each file will be saved before a rewind.
- Live has to be reachable. If it isn't, nothing changes on either side.
- A rewind changes files only. The live database (members, newsletter sends, orders), secrets and original video files are left as they are.

### Deleted files

Site Sync deletes files. If a file is deleted on your live site, sync deletes it locally, and vice-versa. Every deleted file is saved first, so `REWIND` or Sync History can bring it back.

A sync that would delete more than 20 files stops and asks first. Change the number with `Confirm deletions over` in Settings → [site.yml](/admin/configs/site/edit), in the `Site Sync` section: `0` asks before every deletion, `never` never asks.

### Best Practices

- **Work locally, sync to live** — Do your writing and editing locally, then push
- **Sync before deploying** — Make sure your content is synced before updating or deploying Roe
- **Pull before major edits** — If you edit on live, sync to local often to keep things in sync
- **Use Sync History to undo a sync** — Rewind the newest sync, or copy an older version of a file from the [Sync History](/admin/site_sync/history) page.

## Static Site Sync

Roe can build a [static site](/documentation/roe/glossary#ssg) that you can publish to **Roe Hosting** or upload to almost any web host. Enable static site generation in [Admin → Settings → site.yml](/admin/configs/site/edit).

==Note:== This section will only be present if Static Site generation is enabled. If you haven't deployed a dynamic live Roe server (or you've clicked **Disable Live Sync** on the Site Sync tab), Site Sync opens directly to the **Static Site Sync** tab and won't ping a live server. When both Live Site Sync and Static Site Sync are active, Roe remembers whichever tab you used last. Once either sync flow is configured locally, a **`PUSH SITE`** / **`SYNC LIVE`** shortcut button appears beside `VIEW SITE` in the top admin bar (active when changes are pending, greyed out when up to date).

### Roe Hosting

Choose **Roe Hosting** to push directly to Roe's managed static hosting (incremental HTTPS uploads — only changed files transfer). Once connected, a **Custom Domains** panel lets you connect your own domain (point an `ALIAS` record at your root domain or a `CNAME` for `www` to `sites.go-roe.net` — HTTPS certificates provision automatically).

### Sync Status

This shows the last time you've pushed a website to a static host or downloaded your zip file. 

### Download Zip

Many static site web hosts can take just a zip or folder:

1. `DOWNLOAD ZIP`
2. Sign into webhost and find the File Manager
3. Upload Zip or Folder (whichever is needed)
4. The site is live

### SFTP & FTPS

These are common protocols for transferring files over the internet. A webhost will have documentation about the right protocol to use. Set up the settings that work with your host.

#### Push

Once settings are in place, `TEST CONNECTION` and once green, `PUSH`. This will send your local `static_site/` folder to a host folder. It will only send files that have changed since your last `PUSH`.

## Site Backups

Every time you `SYNC WITH LIVE`, before it changes anything, Site Sync:

1. Saves every file it will replace or delete, on local and on live, in [Sync History](#sync-history)
2. Downloads a full backup of the live database (encrypted)

A full backup of your local site is separate: make one with `CREATE BACKUP` in [Admin → Site Sync → Site Backups](/admin/site_sync?tab=backups).

To keep things manageable, optimized video files (the 720p and 1080p copies and the poster) are left out of backups. Roe can rebuild them from your original video files.

### Full local backup

`CREATE BACKUP` in [Admin → Site Sync → Site Backups](/admin/site_sync?tab=backups) → **Local** makes a complete copy of your local site. Roe also makes one automatically before restoring a backup. Local backups live in `backups/local/`; Roe keeps the last 15.

The backup system is incremental:

- The first backup copies everything.
- Subsequent backups only store what changed since the previous backup, keeping disk usage small.

### Live files affected by sync

Before a sync changes or deletes files on live, it downloads the live copies and saves them in Sync History, so a sync can be rewound and any old version opened or downloaded. Large files such as videos are saved too — they come down in pieces, so a big file can take a few minutes.

### Full encrypted backup of live database

Site Sync can create a full encrypted backup of your live database, including all your members, payment, and delivery history. Roe keeps up to 15 backups in the `backups` folder (created when the first backup runs). To enable it:

1. Sign into the Admin on your live site.
2. Open **Site Sync** and click `Site Backups`.
3. Add a passphrase for your backup and save it somewhere safe — it's the only way to decrypt and read the backup.
4. Open your local site and go to [Admin → Site Sync → Site Backups](/admin/site_sync?tab=backups). You should see "Database backup encryption: ON". (==Note:== Run a Site Sync to refresh the status if needed.)

Now, each time you use Site Sync, it will download an encrypted backup of your live database.

### Restoring from a Local Backup

You can restore any of these and it will make your site reflect whatever is in that backup. Doing this will trigger a new backup right before the restore so you can reverse any restoration.

1. Go to Site Sync → Site Backups → Local
  - You'll see a list of local backups
2. Click `RESTORE` on any backup

If you regret this decision, refresh the page and you can restore to the backup that was just made before you clicked `RESTORE`.

### Restoring from a Live Backup

This should not be required often and is protection against catastrophic data loss. Only do this if absolutely necessary.

1. Go to Site Sync → Site Backups → Live Site
2. Click `DOWNLOAD .ENC`
  - This will pull an encrypted backup into your downloads folder.
3. Visit Site Sync on your live site and click `RESTORE DATABASE`.
4. Then upload the file you just downloaded.
5. Restart the live site (`kamal app boot` / `fly deploy` as shown on the page)
