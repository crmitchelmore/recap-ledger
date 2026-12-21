# Recap Ledger for Mac

The app runs on macOS 14 or later. Collecting actual recaps also requires a compatible local Siri store. On a Mac without that store, try the demo first. The app uses an installed Python 3.11+ from Homebrew or python.org. The Python distribution must include SQLite 3.37+ and system time zones.

## Launch

Install the Xcode command line tools and Python. In the root of this checkout, run:

```sh
./script/build_and_run.sh --demo
```

The demo uses nine fictional captures, has no live destinations and does not touch your archive. Choose **Leave Demo** to open the live library. For normal launches, run `./script/build_and_run.sh` or move `dist/Recap Ledger.app` to Applications and open it there. The script builds for the current Mac and signs locally. No notarised download is required to build from source. Only run code you trust.

![Recap Ledger showing fictional recaps](library.png)

## Workflow overview

The sidebar mirrors the lifecycle of your recaps:

1. **Ingestion** (**Source & Privacy**, **Auto-Collect**) — view live macOS Full Disk Access and Siri store status, run clean minimal diagnostics, choose metadata privacy options, and configure automatic background collection and optional safeguards.
2. **Organise & Manage** (**Library**, **Digests**, **Follow-ups**, **Archive & Health**) — search, filter by topic or month, read recaps inline with one-click Markdown/summary copy, browse weekly or monthly digests, collect follow-up checklists, and manage time zone, backups, and archive integrity.
3. **Export & Sync** (**Auto-Export**, **One-Off Export**) — configure destinations (Notion monthly sync and local file formats) that update automatically with your schedule, or run an immediate manual one-off export in any format without changing your saved schedule.

## First collection

1. On the empty Library screen choose **Start Guided Setup** (or **Guided Setup…** from the sidebar footer at any time). Check your Apple Account, Siri settings, and Full Disk Access first. The app never asks for an Apple password.
2. Under **Source & Privacy**, leave the source on automatic discovery or select a physical `AgentSessionKit` folder. Use **Run Diagnostics** to check for access problems. Turn off topic collection if you prefer. Raw context is off by default and can contain sensitive location and playback history.
3. Under **Auto-Collect**, choose a collection interval or leave it off to run manually. When enabled, scheduled runs collect new recaps and automatically update any enabled export destinations. On a standalone Mac, **Open Recap Ledger at login** keeps the menu bar icon active across restarts. Do not also run a LaunchAgent for the same archive.
4. Under **Auto-Export**, optionally connect Notion or pick local file formats (or a quick preset like **Obsidian / Notes**) and a private folder. Save settings and use **Collect Now** (or **Save & Collect Now** from Guided Setup). Use **One-Off Export** whenever you want a quick manual snapshot in another format without altering your schedule.

![Source and privacy configuration](source.png)
![Automatic collection schedule](schedule.png)

## Auto-Export & One-Off Export

Local files are optional. The default export directory lives inside the archive. To use Obsidian, choose **Markdown / Obsidian** and a private dedicated subfolder of your vault. Existing directories must be owned by your user with mode `0700`. A vault or folder may sync content to other devices. Never change permissions on an entire shared vault just to export.

For Notion, follow the [connection guide](Notion.md). Select **Connect Notion** or supply an integration token, choose your private destination page, enable monthly sync, and save. Use **One-Off Export** to preview changes or run an immediate export in any format without changing your saved Auto-Export schedule. File exports and Notion sync cover the entire archive, including captures outside the current filter.

Additional capture sources and export destinations can be implemented via adapters in `recap_ledger/` and added to the app.

![Auto-Export Notion and file setup](destinations.png)
![Manual one-off export](manualexport.png)

## Organise, digest and act on recaps

- **Library**: Search titles, dates, summaries, topics and key points together, filter by month or clickable topic pills, sort by newest/oldest/longest, and read recaps inline with **Copy Summary**, **Copy Markdown**, detected follow-ups, and related recaps.
- **Digests**: Review weekly or monthly metrics, click any top topic to jump straight into a filtered Library view, or click **Copy Digest** for a formatted Markdown summary.
- **Follow-ups**: Review possible decisions, commitments, reminders and tasks extracted locally with English phrase matching (no cloud model is contacted). Filter by category with live counts, copy individual tasks, or click **Copy as Checklist**.

![Weekly digest](digests.png)
![Possible follow-ups](review.png)

## Archive & Health

Under **Archive & Health**, inspect archive counts, set or regroup the archive time zone, run verified SQLite backups, check integrity, view statistics, or compact the database.

![Archive and health settings](maintenance.png)

Settings and the local archive live under `~/Library/Application Support/RecapLedger`. File exports, the database and metadata are not encrypted at the application level. Changes to privacy controls affect future collection. Existing copies remain until you manage them separately. The desktop database backup goes into a sibling folder named `Recap Ledger Backups`. Keep a separate encrypted copy of metadata and settings. See [recovery](../README.md#backup-and-recovery).

If an existing worker manages the archive, the app displays **Managed worker**. In that mode collection requests go to the worker, and your configured worker owns the schedule and connection. A managed installation must supply its own worker and authenticated transport. Neither credentials nor a hosted service are bundled.
