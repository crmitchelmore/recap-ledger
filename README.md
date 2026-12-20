# Recap Ledger

Keep a local, searchable archive of Siri Recaps on macOS. Collection stays on the Mac by default. Choose any combination of Markdown, JSONL, JSON, CSV, standalone HTML, iCalendar, plain text, Emacs Org-mode and private monthly Notion pages.

Use Python 3.11+ with SQLite 3.37+ and system time zones. There are no third-party packages. Keep the entire checkout together on a trusted private disk. Run commands from that checkout.

## Install from source

Collection requires a Mac with Siri Recaps already present in the local AgentSessionKit store. This tool cannot enable recording, recover expired items that were never collected or guarantee compatibility with future macOS versions. It archives summaries and key points, without audio.

Extract a trusted source archive or clone the repository, then open its root directory in Terminal. The scripts run directly. For installed commands, build from the same checkout in a virtual environment.

```sh
python3 -m venv .venv
.venv/bin/python -m pip install .
.venv/bin/recap-ledger --version
.venv/bin/recap-ledger-schedule --help
```

Installation can download build tools. The examples below use the checkout scripts. You can substitute `.venv/bin/recap-ledger` for `python3 -IB recaps.py` and `.venv/bin/recap-ledger-schedule` for `python3 -IB schedule.py`.

## Test offline

```sh
python3 -B -W error -m unittest -v
python3 -IB recaps.py --version
python3 -IB recaps.py --help
python3 -IB schedule.py --help
```

The tests use disposable synthetic stores, saved plans and offline fakes. They never need Siri access, an installed job, a network connection or a credential.

**Upgrading from earlier archives** — Stop any existing job, close other writers and back up the whole private state directory first. The next collection or explicit archive export upgrades SQLite v0 or v1 archives to version 2 in one transaction, preserving `Europe/London` as the stored archive timezone. Existing capture ranks, page IDs, verified hashes and pending plans survive. A malformed legacy capture rolls back the upgrade. Unknown versions and unexpected layouts stop the run. Search can still read version 0 and version 1. To roll back, restore the matching code and full backup together.

## Collect, check and search

Start with `python3 -IB recaps.py --doctor` to check access. If macOS blocks access, review **System Settings → Privacy & Security → Full Disk Access** for the app running the command. Relaunch it after any change. Scheduled runs may require separate approval for the executable identified by the schedule generator. Full Disk Access grants broad access to sensitive files. Only authorise trusted software on a Mac you control.

The first command below reads real local data. Run it only on a Mac authorised to access the source.

```sh
python3 -IB recaps.py
python3 -IB recaps.py --check
python3 -IB recaps.py --stats
python3 -IB recaps.py --doctor
python3 -IB recaps.py --search 'example' --month 2026-06 --field title --limit 20
python3 -IB recaps.py --show "$CAPTURE_UUID"
python3 -IB recaps.py --backup "$HOME/Private/recaps-backup.sqlite3"
python3 -IB recaps.py --compact
```

- The default state directory is `~/Library/Application Support/RecapLedger`. Pass `--state "$HOME/Private/Recaps"` consistently to use another location.
- New archives default to `Europe/London`; pass `--zone IANA_ZONE` when initializing a new archive or `--rezone IANA_ZONE` to migrate an existing archive's timezone and recompute monthly buckets.
- Discovery checks physical immediate directories under `~/Library/Daemon Containers` for `Data/AgentSessionKit/AgentSessionStore.sqlite`, skipping unrelated unreadable or non-directory containers. To select a specific store, pass `--source "/physical/path/to/AgentSessionKit"`. The tool never starts Siri or changes permissions.
- Each run copies the database and WAL into private `0600` temporary storage (capped at 2 GiB by default), verifies the SQLite header and required columns, and opens only the copy. A changing snapshot gets one immediate retry. An active rollback journal, missing store or incompatible source schema stops collection.
- Full scans include backfills and late arrivals. The archive keeps one successful capture per UUID. Session modification time, artifact version and artifact row number rank revisions in that order. Exact ties preserve the accepted row. Expiry at the source never deletes history.
- `--check` verifies SQLite integrity, required index definitions, capture fields, month assignments and stored export metadata. `--stats` prints non-sensitive aggregate counts, stored timezone and durations. `--doctor` checks runtime versions, timezone transitions, TLS CA availability, Full Disk Access on `~/Library/Daemon Containers`, state permissions and archive health without creating or modifying files.
- `--search` prints private JSON lines (escaping Unicode line separators), newest first (or oldest first with `--oldest-first`). Matching is NFC-normalized and case-insensitive across actual capture fields (`--field all|title|summary|points`), never JSON key names. Filter with `--month YYYY-MM` or `--since`/`--until` dates (`YYYY-MM-DD`) in the archive's timezone. `--show UUID` prints one capture. Read-only commands use shared locks and leave `status.json` intact.
- `--backup FILE` writes an integrity-checked online SQLite backup (`0600`) via atomic staging outside `--state` and `--source` without overwriting existing files or using reserved `.recaps-`/`.snapshot-` prefixes. `--compact` verifies integrity, sweeps orphaned `.snapshot-*`/`.recaps-*` leftovers and runs `VACUUM` + `PRAGMA optimize`.
- Pass `--lock-wait SECONDS` (0–60, default 0) to wait briefly if another run holds the state lock. `SIGTERM` unwinds open SQLite transactions cleanly (exit 143).

## Export private files

**Each selected file contains the entire latest archive.** Use a dedicated directory on a private disk. Consider sharing, indexing, vault plugins and cloud backup settings before choosing another location. Files default to the `exports` subdirectory of the state directory.

```sh
# Use only the existing archive, without reading Siri.
python3 -IB recaps.py --export-only --export jsonl --export json --export csv
python3 -IB recaps.py --export-only --export html --export ics --export text --export org

# Preview which destinations would change without writing files or Notion blocks.
python3 -IB recaps.py --export-only --dry-run --export markdown --export json

# Write a generated note in a dedicated private folder inside an existing vault.
python3 -IB recaps.py --export-only --export markdown \
  --output "$HOME/PrivateVault/Generated Recaps"

# Collect and update two files together.
python3 -IB recaps.py --export markdown --export html
```

| Flag value | Generated file | What to expect |
| --- | --- | --- |
| `markdown` | `Recaps.md` | One Obsidian-compatible note with archive-local days and times, section headings and bullets. Preview decodes punctuation entities. Captured links and embeds stay literal. |
| `jsonl` | `Recaps.jsonl` | UTF-8 objects with stable UUID, UTC and archive-local starts, revision sequence, title, summary, duration, sections and original flat points. Use this for lossless text interchange. |
| `json` | `Recaps.json` | One deterministic UTF-8 JSON document (`{"schema":1,"captures":[...]}`), streamed in O(1) memory with Unicode line-separator escaping. |
| `csv` | `Recaps.csv` | Quoted UTF-8 fields, CRLF rows, UTC and archive-local columns and JSON arrays. Potential formulas and DDE pipes get a leading apostrophe. Import as text to preserve identifiers. Spreadsheet software can reinterpret cells when resaving. |
| `html` | `Recaps.html` | One self-contained, script-free document with expandable recaps, duration badges, print CSS, literal text and no links or remote resources. Open locally in a browser. |
| `ics` | `Recaps.ics` | Private, transparent events with stable UIDs, revision sequences, `LAST-MODIFIED` and UTC starts. Positive durations round up to whole seconds. Zero duration omits the duration property. Calendar apps may duplicate manual imports. Use a dedicated calendar and check its sharing. |
| `text` | `Recaps.txt` | Clean chronological plain-text digest grouped by archive-local day with formatted durations and indented bullet lists. |
| `org` | `Recaps.org` | Emacs Org-mode outline with `:PROPERTIES:` drawers and leading `*`/`#+`/`:` neutralization so captured text cannot inject Org structure. |

Use one writer per destination. The tool creates missing directories privately. Existing state and output directories must be owned by you and mode 0700. Use physical paths without symlinks or `..`. Keep state and generated files outside the source. A local file can be refreshed only when absent or matching a saved checksum. Edits and unrelated files are protected. Preserve edited copies elsewhere and select an empty destination to start afresh.

Each adapter renders to a private adjacent file. The tool records the proposed digest before atomic replacement, so an interruption on either side of the rename can be reconciled on rerun. Identical output keeps its modification time. Changes of month and corrections replace old content. Each destination succeeds or fails separately. Check every result and rerun the same command after fixing a failure. Disabling an adapter leaves earlier copies in place.

## Optional Notion

**Passing `--parent` sends all archived titles, summaries, key points and archive-local dates and times to Notion.** Use a fresh private parent page with inherited sharing checked. Give a connection read, insert and update content access to that page. Reserve its generated pages for this single writer. Manual notes, formatting and comments may be lost when replacing blocks.

Store the secret in macOS Keychain as a generic password with service name `RecapLedger`. Keychain Access avoids shell history. A nonempty `NOTION_TOKEN` environment variable takes precedence. Never put the secret in command arguments, a plist, this checkout or an export. Use only the parent page UUID for `PARENT_PAGE_ID`.

```sh
# Preview first. This authenticates and reads Notion without publishing.
python3 -IB recaps.py --export-only --dry-run --parent "$PARENT_PAGE_ID"
# Both commands below publish changes.
python3 -IB recaps.py --export-only --parent "$PARENT_PAGE_ID" --verify
python3 -IB recaps.py --parent "$PARENT_PAGE_ID" --export jsonl
```

`--verify` also reads unchanged pages and stops on detected drift. **It still publishes changes.** Without it, unchanged months skip content reads. The pinned Notion API version is `2026-03-11`. Child pages named `Siri Recaps · YYYY-MM` contain ascending day headings and time/title toggles in the archive timezone. A move can leave the old page empty. A matching empty page or an exact partial prefix may be adopted.

The client checks block and request limits and page identities before remote writes. It saves a pending month, appends replacement blocks, verifies their text and structure, then retires the superseded suffix backwards. Temporary duplicates can be visible. A retry finishes interrupted plans before newer revisions. Reads have bounded retries. A write timeout requires a rerun so the client can inspect what happened. Never blindly clear the ledger. Check duplicate, renamed or edited pages before retrying. Long recaps can span multiple toggles. Content that still exceeds request limits pauses Notion sync. Other selected destinations still run.

## Privacy and diagnostics

```sh
cat "$HOME/Library/Application Support/RecapLedger/status.json"
```

A nonblocking state lock covers collection, exports and publication of the status report. The report includes UTC check time, duration, source counts, newest successful source capture, archive months and selected destination outcomes. Search, integrity checks and export-only runs leave collection status intact. A stale report may indicate a launch, access or lock failure.

| Exit | Meaning |
| --- | --- |
| 0 | Requested operations completed. |
| 1 | Failure. Inspect the redacted report or stderr. A successful independent destination may already be up to date. |
| 2 | Collection saw no successful source captures or the newest was older than 48 hours. Adjust with `--stale-hours 72`. Argument errors also return 2 and print usage guidance. |

Staleness can mean ordinary inactivity. Archived data can still export while stale. Empty blobs remain pending. Unsupported payloads, including blobs over 8 MiB, pause all exports until a clean collection. Valid rows from that scan are kept. A scan that fails part way through rolls back its capture changes.

The archive, pending plans, status, temporary copies and exports are sensitive. There is no application-level encryption. Use disk encryption and private backups. A hard kill may leave `.snapshot-*` or `.recaps-*` files. Check for an active writer before removing leftovers. Trust the owning account, checkout and parent directories. Mode checks cannot detect every ACL, sync service or simultaneous edit. Git ignores everything except explicitly listed source, tests and documentation.

## Schedule collection

Choose one scheduler. An authorised host can run the same absolute Python and script paths with `-IB` every 30 minutes. Alternatively, preview a per-user LaunchAgent locally. The generator only prints a plist.

```sh
python3 -IB schedule.py | plutil -lint -
python3 -IB schedule.py --interval-minutes 15 --stale-hours 72 \
  --export markdown --export jsonl | plutil -lint -
```

The default interval is 30 minutes. Valid intervals range from 1 to 1440 minutes. Collection flags including `--source`, `--state`, `--output`, `--export`, `--parent`, `--verify` and `--lock-wait` work on the generator, along with `--label` and `--no-run-at-load`. Generated jobs set `Umask` `0077`, `LowPriorityIO`, `Nice` `10` and `ExitTimeOut` `30`. It stores absolute paths and the page UUID if requested. Test the exact settings manually first.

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

## Troubleshooting

| Symptom | Next step |
| --- | --- |
| No store found | Check that Recaps have synced to this Mac. Run `--doctor` from the same host and verify the source folder and permissions. |
| Snapshot busy or schema unsupported | Retry after sync finishes. If the layout has changed, keep your archive intact and use `--export-only` while investigating. |
| Lock held | Check for overlapping jobs. Wait for the writer or retry with `--lock-wait 10`. Leave its lock file in place. |
| Export conflict | Save manual edits separately. Use a new private output directory or inspect the affected Notion page before retrying. |

## Add an adapter

A file renderer consumes ordered `Record` objects and yields text fragments. Register a validated flag and extension via `destinations.register_format(name, suffix, render)` (or add directly to `destinations.FORMATS`). The shared `FileExport` adapter implements the `destinations.Adapter` protocol and handles UTF-8 encoding, permissions, checksums, `--dry-run` previews and publication. A minimal renderer for a private ID list would be

```python
from destinations import register_format

def ids(items):
    for item in items:
        yield item.id + "\n"

register_format("ids", "ids.txt", ids)
```

For a service, implement the `destinations.Adapter` protocol (`__call__(self, db, *, dry_run=False) -> dict`, as `notion.NotionExport` does) and yield a name and adapter from `recaps.adapters` only when explicitly selected. Never return raw server errors or private fields. Use an offline fake to exercise failures before and after every write.

## Provenance, security and licence

Released under the [MIT License](LICENSE). See [SECURITY.md](SECURITY.md) for the privacy model and vulnerability reporting, [CONTRIBUTING.md](CONTRIBUTING.md) for offline development guidelines, and [IMPROVEMENTS.md](IMPROVEMENTS.md) for design and regression notes. Independent implementation informed by the store layout and capture format used by [siri-recap-collector](https://github.com/wthrwthr/siri-recap-collector); no upstream files or runtime dependencies are included. Apple's private schema may change.

## Optional capture provenance

This module is separate from built-in Notion sync. It makes no network requests. For a local integration, pass a `pathlib.Path` and call `recap_ledger.provenance.refresh(path, host="local")` after collection with a dedicated metadata JSON path in a private directory (0700). Use the same state and source folder as collection when overriding the defaults. The call reads a new snapshot and keeps the highest-ranked revision by modification time and version per capture and collecting Mac, even after a capture expires. The host label identifies the observing computer. It does not establish which device recorded the recap.

The sidecar contains sensitive metadata, including any inferred location, media context, source interval, merge information, topic tags and internal identifiers supplied by Siri. Store and back it up privately alongside the ledger. The SQLite-only backup does not include it. Observation time records the metadata scan, which can be later than capture or sync.

Use `provenance.pretty(row, metadata)` with a JSONL export row to produce London capture times, duration, capture mode, record creation time and topic tags. The formatter excludes raw context and identifiers. Siri's creation timestamp may fall inside a capture interval. Tags may contain private names or subjects. Share only with the intended audience. This is an opt-in adapter for existing integrations and does not change the built-in export formats.
