# Changelog

## 2.2.0

- Added browser authorisation, a native page chooser, access testing and connection management for standalone Mac users.
- Added direct token entry with Keychain storage. Existing managed worker integrations remain separate.
- Browser sign-in needs a configured Notion OAuth registration. See the [connection guide](docs/Notion.md).

## 2.1.0

- Added a native Mac library, menu bar controls and guided source, schedule and destination setup.
- Added local search, weekly and monthly digests, related captures and phrase-based review suggestions.
- Added a private desktop settings file, optional contextual metadata and a managed-worker interface.
- Organised tests, macOS sources, build scripts and documentation by responsibility. Import modules from `recap_ledger`. The checkout CLI scripts retain their original names.
- Included synthetic UI examples and a local build procedure. macOS still controls access to the Siri store.

## 2.0.0

- Added a versioned SQLite archive, time zone grouping, revision handling, export previews, recoverable Notion sync, optional metadata and integrity checks.
- Added eight file destinations and a Python package with isolated CLI entry points.
