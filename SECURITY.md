# Security Policy

## Scope and Privacy Model

Recap Ledger processes private local Siri Recap captures on macOS. Its default mode is **100% local and offline**:

- The CLI reads credentials and makes Notion requests only with `--parent`.
- The Mac app reads its Keychain connection when you open Destinations. Browser authorisation uses the [token broker](docs/Notion.md). Notion page operations go directly to Notion. The app passes an access token to the bundled local Python process through stdin for exports. Never log that input.
- State and export directories must be physical paths (no symlinks or `..`) owned by the current user with mode `0700`.
- Archives, locks, status reports, backups, temporary snapshots and exported files are restricted to owner-only permissions (`0600`, no execute or special mode bits).
- CLI argument errors, exception diagnostics, `status.json`, `--stats` and `--doctor` never echo private capture text, paths, search terms or credentials.

## Secrets and Storage

- Store Notion integration tokens in macOS Keychain under generic password service `RecapLedger` (or provide `NOTION_TOKEN` in a private environment). Never pass tokens on the command line or store them in a LaunchAgent plist or repository checkout.
- The local SQLite archive and exported files are sensitive and have no application-level encryption. Use FileVault / full-disk encryption and review cloud sync, Spotlight indexing and vault plugin settings before choosing an `--output` folder.
- Notion HTTPS requests require TLS 1.2+ with certificate and hostname verification, reject HTTP redirects, bound response sizes and never automatically replay non-idempotent mutations (`POST`/`PATCH`/`DELETE`).

## Supported Versions

| Version | Supported |
| --- | --- |
| 2.x | Yes (Python 3.11+, SQLite 3.37+) |
| < 2.0 | No |

## Reporting a Vulnerability

Please **do not** open a public issue for security vulnerabilities. Report suspected vulnerabilities privately through GitHub Security Advisories (or directly to the repository maintainer) with:

- A minimal offline reproduction (using synthetic stores or fakes—never real personal recaps or credentials).
- Affected module/function and impact assessment.
- Any suggested mitigation.
