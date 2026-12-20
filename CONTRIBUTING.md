# Contributing to Recap Ledger

Thanks for your interest in improving Recap Ledger! This project prioritizes privacy, durability and zero third-party dependencies.

## Development Setup

Use Python 3.11+ with SQLite 3.37+ and system `tzdata`. No virtual environment or third-party packages are required.

```sh
python3 -B -W error -m unittest -v
python3 -IB recaps.py --version
python3 -IB schedule.py | plutil -lint -   # macOS
```

## Non-Negotiable Invariants

1. **Zero external dependencies**: Standard library only.
2. **Offline-only tests**: Every test must use disposable synthetic stores, in-memory SQLite or offline fakes. Never touch real Siri stores, real Keychain entries or live networks.
3. **Strict warning hygiene**: All tests must pass under `python3 -B -W error -m unittest -v`.
4. **No sensitive leakage**: Errors, `status.json`, `--stats`, `--doctor`, `--check` and `Parser.error` must never echo capture content, file paths, search terms or tokens.
5. **Descriptor-pinned private I/O**: Filesystem checks and atomic publishes must walk physical directories with `O_NOFOLLOW` and preserve `0700` / `0600` ownership and modes.
6. **Strict `.gitignore` allowlist**: The repository ignores everything by default (`*`). Any new tracked source, test or documentation file must be explicitly allowlisted in `.gitignore`.

## Adding an Export Format

Use `destinations.register_format(name, suffix, render)` (or register directly in `destinations.FORMATS` with a unique lowercase format name and file suffix). Renderers must stream UTF-8 text fragments in O(1) memory, produce deterministic output for identical archives and neutralize format-specific injection vectors.
