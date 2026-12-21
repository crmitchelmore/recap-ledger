# Recap Ledger

**Keep Siri Recaps searchable after they disappear from your Mac’s source store.** Recap Ledger saves summaries and key points in SQLite. Use the native Mac app or Terminal. Browse an offline HTML export or sync monthly pages to a private Notion workspace.

**macOS · Python 3.11+ · SQLite 3.37+ · MIT · Beta**

[Quick start](#quick-start) · [Try a sample](#try-a-sample) · [Search](#search) · [Exports](#exports) · [Notion](#notion) · [Schedule](#schedule-collection) · [Recovery](#backup-and-recovery) · [Troubleshooting](#troubleshooting)

> [!IMPORTANT]
> Collection runs locally. Notion is opt-in through the app or the CLI’s `--parent` flag. Every export covers the **entire archive**, even if your last search returned one match. The archive and exports are unencrypted. Use a private disk and check cloud sync, backups and sharing before you start.

## Mac app

[Install and set up the app](docs/Mac.md) · [Code map](docs/Architecture.md) · [Changelog](CHANGELOG.md)

![Recap Ledger on macOS, using fictional sample data](docs/library.png)

Build with `./script/build_and_run.sh --demo` to try the library without reading your own recaps. Use **Source**, **Schedule** and **Destinations** to configure collection. The Mac app requires macOS 14+, the Swift toolchain and Python 3.11+. The CLI works independently.

## Quick start

You need a Mac where Siri Recaps have already synced, a Python build with SQLite and system time zone data. There are no third-party runtime dependencies. Apple’s local store is undocumented and can change. Recap Ledger cannot enable recording, retrieve audio or recover recaps that expired before collection.

### 1. Check your installation

From a trusted source checkout, run the scripts directly. If you already have the source, skip the first two lines.

```sh
git clone https://github.com/crmitchelmore/recap-ledger.git
cd recap-ledger
python3 -IB recaps.py --version
python3 -IB recaps.py --help
```

<details>
<summary>Install the command-line tools in a virtual environment</summary>

```sh
python3 -m venv .venv
.venv/bin/python -m pip install .
.venv/bin/recap-ledger --version
.venv/bin/recap-ledger-schedule --help
```

Installation may download build tools. In the examples, substitute `.venv/bin/recap-ledger` for `python3 -IB recaps.py` and `.venv/bin/recap-ledger-schedule` for `python3 -IB schedule.py`. Reinstall after updating the source. Keep the environment in place while a scheduled job uses it.

</details>

### 2. Check access

```sh
python3 -IB recaps.py --doctor
```

A new installation can report `State directory does not exist yet` and exit 1. Collection creates it. A successful directory check alone cannot guarantee a compatible store.

If macOS blocks access, review **System Settings → Privacy & Security → Full Disk Access** for the application running the command, then restart that application. This permission is broad. Only grant it to trusted software. To explore without accessing Siri, [try a sample](#try-a-sample).

### 3. Collect and verify

These commands read your local Siri store and create a private archive. The default archive zone is `Europe/London`. For another zone, add a flag such as `--zone America/New_York` to the first collection.

```sh
python3 -IB recaps.py
python3 -IB recaps.py --check
python3 -IB recaps.py --stats
```

Look for `"integrity": "ok"` and check the capture count. A collection with `"stale": true` exits 2. That can simply mean there have been no recent recaps. See [run status](#run-status).

## Try a sample

Run this offline example from the repository root. It creates a disposable store with one invented recap, checks the archive and previews a Markdown export. All files disappear when the example finishes.

```sh
python3 -B - <<'PYTHON'
import subprocess
import sys
import tempfile
from pathlib import Path
from test_ledger import store

with tempfile.TemporaryDirectory() as tmp:
    root = Path(tmp).resolve()
    store(root / "source")
    cli = [sys.executable, "-IB", "recaps.py", "--state", root / "state"]
    result = subprocess.run([*cli, "--source", root / "source"])
    if result.returncode not in (0, 2):  # The fixed sample date can be stale.
        result.check_returncode()
    subprocess.run([*cli, "--check"], check=True)
    subprocess.run([*cli, "--search", "example"], check=True)
    subprocess.run([*cli, "--export-only", "--dry-run", "--export", "markdown"], check=True)
PYTHON
```

The search returns one record titled `Example`. Its UTC start is June 30 at 23:15. London is on summer time, so it appears under July 1 at 00:15. The preview reports `"changed": true` without writing a note.

## Search

Search prints private JSON Lines, newest first. Search terms can appear in shell history and process listings. Avoid redirecting results to shared logs.

```sh
python3 -IB recaps.py --search 'garden' --field title --limit 5
python3 -IB recaps.py --search 'garden' --month 2026-07 --oldest-first
python3 -IB recaps.py --search '' --since 2026-07-01 --until 2026-07-08
python3 -IB recaps.py --show "$CAPTURE_UUID"
```

Use an `id` from search as `CAPTURE_UUID`. Matching ignores case and normalises Unicode. Choose `all`, `title`, `summary` or `points`. Dates use the archive zone. The start is inclusive and the end is exclusive, so the third command lists the first seven days of July.

## Exports

Preview changes, then write a browsable archive and a machine-readable copy. Both commands use the existing archive without reading Siri.

```sh
python3 -IB recaps.py --export-only --dry-run --export html --export jsonl
python3 -IB recaps.py --export-only --export html --export jsonl
```

Files land in `~/Library/Application Support/RecapLedger/exports` by default. Omit `--export-only` to collect before writing. Repeat `--export` to combine formats.

| Flag value | Generated file | What to expect |
| --- | --- | --- |
| `markdown` | `Recaps.md` | One Obsidian-compatible note with archive-local days and times, section headings and bullets. Preview decodes punctuation entities. Captured links and embeds stay literal. |
| `jsonl` | `Recaps.jsonl` | UTF-8 objects with stable UUID, UTC and archive-local starts, revision sequence, title, summary, duration, sections and original flat points. Use this for lossless text interchange. |
| `json` | `Recaps.json` | One deterministic UTF-8 JSON document (`{"schema":1,"captures":[...]}`), streamed in O(1) memory with Unicode line-separator escaping. |
| `csv` | `Recaps.csv` | Quoted UTF-8 fields, CRLF rows, UTC and archive-local columns and JSON arrays. Potential formulas and DDE pipes get a leading apostrophe. Import as text to preserve identifiers. Spreadsheet software can reinterpret cells when resaving. |
| `html` | `Recaps.html` | One self-contained, script-free document with expandable recaps, duration badges, print CSS, literal text and no links or remote resources. Open locally in a browser. |
| `ics` | `Recaps.ics` | Private, transparent events with stable UIDs, revision sequences, `LAST-MODIFIED` and UTC starts. Positive durations round up to whole seconds. Zero duration omits the duration property. Calendar apps may duplicate manual imports. Use a dedicated calendar and check its sharing. |
| `text` | `Recaps.txt` | Clean chronological plain-text digest grouped by archive-local day with formatted durations and indented bullet lists. |
| `org` | `Recaps.org` | Emacs Org-mode outline with `:PROPERTIES:` drawers and leading `*`/`#+`/`:` neutralization to reduce accidental Org markup. |

For Obsidian, choose a dedicated private folder inside a vault. Check vault sync and plugin access first.

```sh
python3 -IB recaps.py --export-only --export markdown \
  --output "$HOME/PrivateVault/Generated Recaps"
```

Use one writer per folder. Recap Ledger checks saved hashes before replacing files and leaves unchanged files alone. If you edit a generated file, preserve your version and select an empty destination. Disabling an export leaves existing copies in place. The CSV header `start_london` is retained for compatibility and carries the configured archive-local time. Read its UTC offset or the `zone` column.

## Notion

**Mac app** — [Connect Notion and select a page](docs/Notion.md). Browser sign-in requires the hosted OAuth registration. You can also enter an integration token in the app. Both paths store credentials in Keychain. Managed installations keep their own connector.

**Command line** — use the separate CLI credentials below.

> [!WARNING]
> Publishing sends archived titles, summaries, key points and local dates and times to Notion. Inherited permissions apply. Keep personal notes and comments off generated pages because a refresh can replace their blocks.

1. Create a private parent page and check who can access it. Give the connection read, insert and update access to this page.
2. In Keychain Access, save the integration token as a generic password with service `RecapLedger`. A nonempty `NOTION_TOKEN` environment variable takes precedence. Keep secrets out of command arguments, plists and the checkout.
3. Set `PARENT_PAGE_ID` to the parent page UUID. Preview with the command below. It authenticates and reads Notion without publishing changes.

```sh
python3 -IB recaps.py --export-only --parent "$PARENT_PAGE_ID" --verify --dry-run
```

**To publish**, remove `--dry-run`. The `--verify` flag checks unchanged pages too and still permits writes.

```sh
python3 -IB recaps.py --export-only --parent "$PARENT_PAGE_ID" --verify
```

Each `Siri Recaps · YYYY-MM` page has day headings and time-stamped toggles. Large recaps can span several toggles. A matching empty page or exact partial prefix may be adopted. Moving a capture can leave an empty month.

If a request times out, rerun the same command. Recap Ledger records the pending plan locally, verifies new blocks and retires old blocks in reverse order. Temporary duplicates can appear. If sync reports drift, inspect edits, renamed pages and duplicates before retrying. Keep the archive and pending plan intact. The client requests Notion API version `2026-03-11`.

## How collection works

| Location | Purpose |
| --- | --- |
| `~/Library/Daemon Containers` | Discovery checks immediate containers for `Data/AgentSessionKit/AgentSessionStore.sqlite`. Use `--source` with a physical AgentSessionKit directory to choose one. |
| `~/Library/Application Support/RecapLedger` | Default state directory. Pass the same `--state` on every command if you change it. |
| `archive.sqlite3` | Captures, archive zone, export receipts and pending sync plans. |
| `status.json` | Last collection outcome, including counts, timestamps and selected destination results. |
| `lock` | Coordinates local readers and writers. Use `--lock-wait 10` for short overlaps. |

Collection copies the source database and write-ahead log into a private temporary directory and opens only the copy. It retries once if the source changes. An active rollback journal, incompatible schema or snapshot above 2 GiB stops collection.

A full scan catches late arrivals. For each UUID, session modification time, artifact version and row number determine the winning revision, in that order. Exact ties keep the accepted record. Source expiry leaves archived records intact. The archive keeps the winning revision, so use backups if you need older versions.

Use physical paths without symlinks or `..`. State and output directories must belong to you and have mode `0700`. New private files use `0600`. Keep the source, state and checkout separate. Permissions cannot prevent access by other software running under your account.

## Optional capture provenance

The Python module can store a separate metadata JSON file after collection. This example uses the default state and **reads the Siri store again**. Run it after a successful collection and JSONL export.

```python
import json
from pathlib import Path
from recap_ledger import provenance

state = Path.home() / "Library/Application Support/RecapLedger"
metadata = provenance.refresh(state / "metadata.json", host="local", state=state)
with (state / "exports/Recaps.jsonl").open(encoding="utf-8") as rows:
    for line in rows:
        print(provenance.pretty(json.loads(line), metadata))
```

For custom collection paths, pass the same `state` and `folder` as `Path` objects. The host label identifies the observing Mac. It cannot establish the recording device. Each host retains the highest-ranked observation by modification time and version.

The sidecar may include location, media context, merge information, topic tags and internal identifiers. The formatter uses London time and omits raw context and IDs. **Tags can still contain private names.** The built-in Notion exporter does not upload this sidecar. Back it up separately.

## Schedule collection

Choose one scheduler. An authorised host can run the same absolute Python and script paths with `-IB` every 30 minutes. Alternatively, preview a per-user LaunchAgent locally. The generator only prints a plist.

```sh
python3 -IB schedule.py | plutil -lint -
python3 -IB schedule.py --interval-minutes 15 --stale-hours 72 \
  --export markdown --export jsonl | plutil -lint -
```

The default interval is 30 minutes. Valid intervals range from 1 to 1440 minutes. Collection flags including `--source`, `--state`, `--output`, `--export`, `--parent`, `--verify` and `--lock-wait` work on the generator, along with `--label` and `--no-run-at-load`. Generated jobs set `Umask` `0077`, `LowPriorityIO`, `Nice` `10` and `ExitTimeOut` `30`. The plist stores absolute paths and the page UUID if requested. Test the exact settings manually first.

The following commands install and start **local collection** for the logged-in user. For a new job, use a private, stable checkout and avoid overwriting an existing plist.

```sh
umask 077
mkdir -p "$HOME/Library/LaunchAgents"
job="$HOME/Library/LaunchAgents/local.recapledger.plist"
( set -C && python3 -IB schedule.py > "$job" ) &&
  plutil -lint "$job" && launchctl bootstrap "gui/$(id -u)" "$job"
launchctl print "gui/$(id -u)/local.recapledger"
```

Check status after launch and the next interval. Sleep and logout can defer runs. Terminal access does not guarantee launchd access to protected folders or Keychain. Respect managed restrictions. Stop the job before changing it and move its plist out of LaunchAgents to keep it disabled at login.

```sh
launchctl bootout "gui/$(id -u)" "$HOME/Library/LaunchAgents/local.recapledger.plist"
```

## Run status

```sh
cat "$HOME/Library/Application Support/RecapLedger/status.json"
```

Only collection refreshes this file. Check its timestamp after a scheduled run. Lock or launch failures can leave an older report in place. Search and export-only runs leave it unchanged.

| Exit | Meaning | What to do |
| --- | --- | --- |
| 0 | Requested work completed | Check destination counts if exporting. |
| 1 | A check or operation failed | Read the error and each export result. Independent destinations may have succeeded. |
| 2 | Stale collection or invalid arguments | Look for `stale` in JSON or usage text on stderr. |
| 143 | Collector received SIGTERM | Check the next run before assuming the archive is current. |

The default freshness window is 48 hours. Use `--stale-hours 72` to change it. Empty blobs remain pending. Unsupported payloads, including blobs above 8 MiB, pause exports until a clean collection. Valid rows survive that scan. An interrupted collection transaction rolls back.

## Backup and recovery

Before upgrades or a time zone change, stop scheduled writers and keep a private copy of the full state directory. For a standalone SQLite backup, use a new filename outside state and source on a filesystem supporting hard links.

```sh
python3 -IB recaps.py --backup "$HOME/Private/RecapBackups/archive-$(date +%Y%m%d-%H%M%S).sqlite3"
```

The command checks SQLite integrity before publishing. It excludes the provenance sidecar, generated files and scheduler configuration. To test recovery, copy the backup as `archive.sqlite3` into a new private directory and run `python3 -IB recaps.py --state "$RESTORE_DIR" --check` against it. Keep writers stopped during a real restore. Review remote changes before resuming Notion sync from an older backup.

- **Upgrade** — Collection or a writable export upgrades legacy v0 and v1 archives to v2 with `Europe/London` preserved. Restore the matching code and full state together to roll back.
- **Change zones** — Run `python3 -IB recaps.py --rezone America/New_York` to recompute month assignments. Update any scheduled `--zone` argument and preview exports again.
- **Compact** — Run `python3 -IB recaps.py --compact` with free space for SQLite to rebuild the archive. It also checks integrity and removes recognised leftover staging files.

## Troubleshooting

| Symptom | Next step |
| --- | --- |
| No store found | Check that Recaps have synced to this Mac. Run `--doctor` from the same host and verify the source folder and permissions. |
| Snapshot busy or schema unsupported | Retry after sync finishes. If the layout has changed, keep your archive intact and use `--export-only` while investigating. |
| Lock held | Check for overlapping jobs. Wait for the writer or retry with `--lock-wait 10`. Leave its lock file in place. |
| Export conflict | Save manual edits separately. Use a new private output directory or inspect the affected Notion page before retrying. |

## Development

```sh
python3 -B -W error -m unittest -v
python3 -IB schedule.py | plutil -lint -  # macOS
```

Tests use synthetic stores and offline fakes. [CI](.github/workflows/ci.yml) covers Python 3.11–3.14 on macOS and Ubuntu, builds a wheel and checks both installed commands. Linux tests cover portable logic. Collection requires macOS.

See [Contributing](CONTRIBUTING.md) for development and export adapters, [design notes](docs/IMPROVEMENTS.md) for regression coverage and [Security](SECURITY.md) for private reporting. Use synthetic examples in bug reports. Never attach a real archive, plist, metadata sidecar or export.

## Licence and attribution

[MIT](LICENSE) · Copyright © 2026 Recap Ledger Contributors.

The store layout and capture format used by [siri-recap-collector](https://github.com/wthrwthr/siri-recap-collector) informed this independent implementation. No upstream files are bundled. Recap Ledger is an independent project unaffiliated with Apple or Notion.
