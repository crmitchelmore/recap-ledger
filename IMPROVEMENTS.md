# Design and regression notes

Use these tests when changing a boundary between collection, storage and publication.

| Area | Behaviour to preserve | Tests |
| --- | --- | --- |
| Collection | Read a private snapshot, reject incompatible layouts and roll back partial scans. | [CLI](test_cli.py), [collector](test_recaps.py) |
| Archive | Preserve accepted revisions on ties and keep expired captures searchable. Recompute month boundaries when changing zones. | [Ledger](test_ledger.py) |
| File exports | Stream records, escape format-specific syntax and protect manual edits with saved digests. | [Exports](test_exports.py) |
| Notion | Check remote identity and drift before mutation. Reconcile interrupted plans on retry. | [Offline sync](test_notion.py) |
| Provenance | Retain separate observations per host and omit raw context from formatted output. | [Metadata](test_provenance.py) |

Run the complete suite with `python3 -B -W error -m unittest -v`. Keep reproductions synthetic and include a failure case for changes to persistence or remote writes.
