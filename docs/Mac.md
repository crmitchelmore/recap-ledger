# Recap Ledger for Mac

The app runs on macOS 14 or later. Collecting actual recaps also requires a compatible local Siri store. On a Mac without that store, try the demo first. The app uses an installed Python 3.11+ from Homebrew or python.org. The Python distribution must include SQLite 3.37+ and system time zones.

## Launch

Install the Xcode command line tools and Python. In the root of this checkout, run:

```sh
./script/build_and_run.sh --demo
```

The demo uses nine fictional captures, has no live destinations and does not touch your archive. Choose **Leave Demo** to open the live library. For normal launches, run `./script/build_and_run.sh` or move `dist/Recap Ledger.app` to Applications and open it there. The script builds for the current Mac and signs locally. No notarised download is required to build from source. Only run code you trust.

![Recap Ledger showing fictional recaps](library.png)

## First collection

1. On the empty Library screen choose **Set Up Recap Ledger**. Check your Apple Account and Siri settings first. The app never asks for an Apple password.
2. Leave the source on automatic discovery or select a physical AgentSessionKit folder. Use **Run Diagnostics** under **Source** to check for access problems. A successful scan can still find zero recaps.
3. Select a time zone for a new archive. Existing archives require an explicit regroup operation. Turn off topic collection if you prefer. Raw context is off by default and can contain sensitive location and playback history.
4. Choose a schedule, or leave it off to run manually. The app must stay open, including in the menu bar. On a standalone Mac, **Open at login** registers the installed app with macOS. Sleep, logout and denied folder access can delay collection. Do not also run a LaunchAgent for the same archive.
5. Select file formats and a private folder. Review settings, save them and use **Collect Now**. Open **Maintenance** for checks or a database backup.

![Source configuration](source.png)
![Schedule and interval controls](schedule.png)

## Destinations

Local files are optional. The default export directory lives inside the archive. To use Obsidian, choose Markdown and a private dedicated subfolder of your vault. Existing directories must be owned by your user with mode 0700. A vault or folder may sync content to other devices. Never change permissions on an entire shared vault just to export.

For Notion, follow the [connection guide](Notion.md). Select **Connect Notion** or supply an integration token, choose your destination page and save. Preview the export before enabling a recurring schedule. **Verify & Sync** can write to Notion. File exports and Notion sync cover the entire archive, including captures outside the current filter.

![File formats and Notion setup](destinations.png)

## Find and review

Search titles, dates, summaries, topics and key points together. Open a result to see the details and other recaps with shared topics. Digests group the main summaries and common tags by ISO week or month. Review highlights possible decisions, commitments, reminders and tasks using local English phrase matching. It can miss or misclassify text. It never contacts a model or creates a task. Select a suggestion to inspect its source.

![Weekly digest](digests.png)
![Possible follow-ups](review.png)

## Storage and recovery

Settings and the local archive live under `~/Library/Application Support/RecapLedger`. File exports, the database and metadata are not encrypted at the application level. Changes to privacy controls affect future collection. Existing copies remain until you manage them separately. The desktop database backup goes into a sibling folder named Recap Ledger Backups. Keep a separate encrypted copy of metadata and settings. See [recovery](../README.md#backup-and-recovery).

If an existing worker manages the archive, the app displays **Managed worker**. In that mode collection requests go to the worker, and your configured worker owns the schedule and connection. A managed installation must supply its own worker and authenticated transport. Neither credentials nor a hosted service are bundled.
