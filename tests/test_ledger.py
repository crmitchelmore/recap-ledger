"""Synthetic source, migration and archive tests. All paths below are disposable."""
import io
import json
import os
import sqlite3
import unittest
from contextlib import redirect_stderr, redirect_stdout
from datetime import timedelta
from unittest.mock import patch

from recap_ledger import recaps as r
from tests.test_recaps import capture

NOW = r.datetime(2026, 7, 1, tzinfo=r.UTC)
LEGACY = """
    CREATE TABLE captures(id TEXT PRIMARY KEY, started TEXT, body TEXT,
                          modified REAL, version INTEGER, artifact INTEGER);
    CREATE TABLE exports(parent TEXT, month TEXT, page TEXT, verified TEXT, pending TEXT,
                         PRIMARY KEY(parent,month));
"""


def blob(i=1, title="Example", date="2026-06-30T23:15:00Z", **fields):
    encoded = json.loads(capture(title, date)[1:])["data"]["_0"]
    obj = json.loads(r.base64.b64decode(encoded))
    obj["identifier"] = r.uuid.UUID(int=i).hex
    obj.update(fields)
    data = r.base64.b64encode(json.dumps(obj).encode()).decode()
    return b"\x01" + json.dumps({"data": {"_0": data}}).encode()


def store(folder, value=None):
    folder.mkdir(parents=True, exist_ok=True)
    path = folder / r.STORE
    with r.closing(sqlite3.connect(path)) as db:
        db.executescript("""
            CREATE TABLE ZAGENTSESSIONRECORDENTITY(Z_PK,ZLASTMODIFIEDDATE,ZSOURCEBUNDLEID);
            INSERT INTO ZAGENTSESSIONRECORDENTITY VALUES(1,1,'com.apple.MindPalace');
            CREATE TABLE ZARTIFACTENTITY(Z_PK,ZVERSIONNUMBER,ZSESSION,ZCONTENTTYPE,ZCONTENTDATA);
        """)
        db.execute("INSERT INTO ZARTIFACTENTITY VALUES(1,1,1,?,?)",
                   ("com.apple.mindpalace.capture", value if value is not None else capture()))
        db.commit()
    return path


class Sandbox(unittest.TestCase):
    def setUp(self):
        self.root = r.Path(self.enterContext(r.tempfile.TemporaryDirectory())).resolve()
        self.state = self.root / "test state #1"
        self.state.mkdir(mode=0o700)
        self.source = self.root / "source ?"
        self.db = self.enterContext(r.closing(sqlite3.connect(":memory:")))
        self.enterContext(patch.object(r, "SOURCE", self.root / "synthetic"))
        self.enterContext(patch.object(r, "STATE", self.state))
        self.enterContext(patch.dict(os.environ, {"NOTION_TOKEN": ""}))
        self.secret = self.enterContext(patch("subprocess.check_output", side_effect=AssertionError))
        self.network = self.enterContext(patch("http.client.HTTPSConnection", side_effect=AssertionError))

    def cli(self, *args):
        out, err = io.StringIO(), io.StringIO()
        with redirect_stdout(out), redirect_stderr(err):
            try:
                code = r.main(list(map(str, args)))
            except SystemExit as exc:
                code = exc.code
        return code, out.getvalue(), err.getvalue()


class Migration(Sandbox):
    def setUp(self):
        super().setUp()
        self.db.executescript(LEGACY)
        self.db.execute("INSERT INTO captures VALUES(?,?,?,?,?,?)", (*r.decode(capture()), 1, 2, 3))
        self.db.execute("INSERT INTO exports VALUES('root','2026-07','1','[]','[]')")
        self.db.commit()

    def test_migrate_twice(self):
        r.initialize(self.db)
        r.initialize(self.db)
        self.assertEqual(self.db.execute("SELECT month,sequence FROM captures").fetchone(),
                         ("2026-07", 0))
        self.assertEqual(self.db.execute("SELECT * FROM exports").fetchone(),
                         ("root", "2026-07", "1", "[]", "[]"))
        self.assertEqual(r.check_archive(self.db, 2)["captures"], 1)
        self.assertEqual(r.schema(self.db), 2)
        self.assertEqual(r.archive_zone(self.db).key, "Europe/London")

    def test_transactional_migration(self):
        self.db.execute("UPDATE captures SET body='broken'")
        self.db.commit()
        with self.assertRaisesRegex(r.Problem, "rolled back"):
            r.initialize(self.db)
        self.assertEqual(r.schema(self.db), 0)
        self.assertEqual(self.db.execute("SELECT body FROM captures").fetchone(), ("broken",))

    def test_future_version(self):
        self.db.execute("PRAGMA user_version=3")
        with self.assertRaises(r.Problem):
            r.initialize(self.db)
        self.assertEqual(self.db.execute("PRAGMA user_version").fetchone(), (3,))

    def test_foreign_layout(self):
        self.db.execute("CREATE VIEW other AS SELECT * FROM captures")
        with self.assertRaises(r.Problem):
            r.initialize(self.db)

    def test_legacy_corrupt_exports_rollback(self):
        self.db.execute("UPDATE exports SET verified='not-json'")
        self.db.commit()
        with self.assertRaisesRegex(r.Problem, "rolled back"):
            r.initialize(self.db)
        self.assertEqual(r.schema(self.db), 0)


class Source(Sandbox):
    def setUp(self):
        super().setUp()
        self.path = store(self.source)

    def test_discovery(self):
        for name in ["b", "a"]:
            store(r.SOURCE / name / "Data/AgentSessionKit", capture(name))
        (r.SOURCE / "link").symlink_to(r.SOURCE / "a")
        self.assertEqual([row[0] for row in r.discover(None)], [capture("a"), capture("b")])

    def test_linked_file(self):
        link = self.path.with_name(r.STORE + "-wal")
        link.symlink_to(self.path)
        with self.assertRaises(r.Problem):
            list(r.discover(self.source))
        link.unlink()
        os.link(self.path, link)
        with self.assertRaises(r.Problem):
            list(r.discover(self.source))

    def test_ancestor_symlink(self):
        link = self.root / "alias"
        link.symlink_to(self.root)
        with self.assertRaises(OSError):
            list(r.discover(link / self.source.name))

    def test_journal(self):
        self.path.with_name(r.STORE + "-journal").write_bytes(b"active")
        with self.assertRaisesRegex(r.Problem, "journal"):
            list(r.discover(self.source))

    def test_growing_snapshot_is_bounded(self):
        dest = self.state / "copy"
        with r.directory(self.source) as fd:
            info = r.stamp(fd, r.STORE)
            with self.path.open("ab") as stream:
                stream.write(b"extra" * 1000)
            self.assertFalse(r._copy_entry(fd, r.STORE, info, dest))
        self.assertEqual(dest.stat().st_size, info[2])

    def test_dynamic_copy(self):
        copy = r._copy_entry
        calls = []

        def touch(*args):
            result = copy(*args)
            if not calls:
                os.utime(self.path, (0, 0))
            calls.append(True)
            return result

        with patch.object(r, "_copy_entry", touch):
            self.assertEqual(len(list(r.discover(self.source))), 1)
        self.assertEqual(len(calls), 2)
        self.assertEqual(list(self.state.iterdir()), [])

    def test_checkpoint_removes_wal(self):
        wal = self.path.with_name(r.STORE + "-wal")
        wal.write_bytes(b"transient")
        original = os.open

        def checkpoint(path, flags, *args, **kw):
            if path == wal.name:
                wal.unlink()
            return original(path, flags, *args, **kw)

        with patch.object(os, "open", checkpoint):
            self.assertEqual(len(list(r.discover(self.source))), 1)
        self.assertEqual(list(self.state.iterdir()), [])

    def test_unstable_copy(self):
        with patch.object(r, "copy_store", return_value=False) as copy:
            with self.assertRaisesRegex(r.Problem, "changed"):
                list(r.discover(self.source))
        self.assertEqual(copy.call_count, 2)
        self.assertEqual(list(self.state.iterdir()), [])

    def test_invalid_storage_classes(self):
        with r.closing(sqlite3.connect(self.path)) as db:
            db.execute("UPDATE ZARTIFACTENTITY SET ZCONTENTDATA=CAST(x'FF' AS TEXT)")
            db.commit()
        self.assertEqual(list(r.discover(self.source))[0][0], b"\x00")

    def test_oversize(self):
        with patch.object(r, "MAX_BLOB", 64):
            self.assertEqual(list(r.discover(self.source))[0][0], b"\x00")

    def test_reject_views(self):
        with r.closing(sqlite3.connect(self.path)) as db:
            db.executescript("DROP TABLE ZARTIFACTENTITY; CREATE VIEW ZARTIFACTENTITY AS SELECT 1;")
        with self.assertRaisesRegex(r.Problem, "schema"):
            list(r.discover(self.source))

    def test_resilient_autodiscovery(self):
        r.SOURCE.mkdir(parents=True, exist_ok=True)
        (r.SOURCE / "01-file-data").mkdir()
        (r.SOURCE / "01-file-data" / "Data").write_text("not a dir")
        (r.SOURCE / "02-link-data").mkdir()
        (r.SOURCE / "02-link-data" / "Data").symlink_to(self.source)
        locked_dir = r.SOURCE / "03-denied" / "Data"
        locked_dir.mkdir(parents=True)
        locked_dir.chmod(0o000)
        self.addCleanup(lambda: locked_dir.chmod(0o700))
        store(r.SOURCE / "04-real" / "Data/AgentSessionKit", capture("Found"))
        self.assertEqual([row[0] for row in r.discover(None)], [capture("Found")])
        # If only denied containers exist, PermissionError surfaces (for non-root users).
        (r.SOURCE / "04-real" / "Data/AgentSessionKit" / r.STORE).unlink()
        if os.geteuid() != 0:
            with self.assertRaises(PermissionError):
                list(r.discover(None))

    def test_non_sqlite_store(self):
        self.path.write_bytes(b"not a sqlite database at all")
        with self.assertRaisesRegex(r.Problem, "non-SQLite"):
            list(r.discover(self.source))

    def test_missing_source_columns(self):
        with r.closing(sqlite3.connect(self.path)) as db:
            db.executescript("DROP TABLE ZARTIFACTENTITY; CREATE TABLE ZARTIFACTENTITY(Z_PK);")
        with self.assertRaisesRegex(r.Problem, "schema"):
            list(r.discover(self.source))

    def test_malformed_rank_storage_classes(self):
        with r.closing(sqlite3.connect(self.path)) as db:
            db.execute("UPDATE ZAGENTSESSIONRECORDENTITY SET ZLASTMODIFIEDDATE=CAST(x'FF' AS TEXT)")
            db.commit()
        rows = list(r.discover(self.source))
        self.assertEqual(rows[0][1], "invalid")
        r.initialize(self.db)
        self.assertEqual(r.collect(self.db, rows, NOW)["counts"]["invalid"], 1)

    def test_copy_size_limit(self):
        with patch.object(r, "MAX_STORE_BYTES", 16):
            with self.assertRaisesRegex(r.Problem, "size limit"):
                list(r.discover(self.source))

    def test_snapshot_copy_mode(self):
        mask = os.umask(0o022)
        try:
            with r.tempfile.TemporaryDirectory(dir=self.state) as tmp:
                tmp_path = r.Path(tmp)
                self.assertTrue(r.copy_store(self.source, tmp_path))
                self.assertEqual((tmp_path / r.STORE).stat().st_mode & 0o777, 0o600)
        finally:
            os.umask(mask)


class Archive(Sandbox):
    def setUp(self):
        super().setUp()
        r.initialize(self.db)

    def test_invalid_payloads(self):
        bad = [False, 0, "", b"\x01" + b"[" * 2000, blob(title="\ud800"), blob(summary="\0"),
               blob(identifier=3), blob(keypoints=[None]), blob(keypointSections=""), blob(resultType=1)]
        for start, dur in [(True, 2), (1e30, 0), (0, -1), (0, False), (0, 1e30),
                           (0, float("nan")), (float("inf"), 1)]:
            bad.append(blob(captureInterval=dict(start=start, duration=dur)))
        rows = [(x, 1, 1, 1) for x in bad + [blob(), blob(resultType="failed"), None, b""]]
        self.assertEqual(r.collect(self.db, rows, NOW)["counts"],
                         dict(invalid=len(bad), seen=len(rows), successful=1, updates=1,
                              pending=2, unsuccessful=1))
        self.assertEqual(self.db.execute("SELECT blocked FROM health").fetchone(), (1,))
        r.collect(self.db, [], NOW)
        self.assertEqual(self.db.execute("SELECT blocked FROM health").fetchone(), (0,))

    def test_rank_metadata(self):
        rows = [(blob(), *rank) for rank in [(1, 2**64, 1), (1, 1, "3"), (None, 1, 1),
                                              (float("nan"), 1, 1), (1, 1.5, 1)]]
        self.assertEqual(r.collect(self.db, rows, NOW)["counts"]["invalid"], len(rows))

    def test_full_rank_and_ties(self):
        ranks = [(1, 2, 1), (1, 2, 2), (1, 3, 1), (2, 1, 1), (2, 1, 1), (1, 4, 3)]
        rows = [(blob(title=str(i)), *rank) for i, rank in enumerate(ranks)]
        self.assertEqual(r.collect(self.db, rows, NOW)["counts"]["updates"], 4)
        result = next(r.records(self.db))
        self.assertEqual(result.sequence, 3)
        self.assertEqual(result.body["title"], "3")
        self.assertEqual(r.collect(self.db, rows, NOW)["counts"]["updates"], 0)

    def test_collection_rollback(self):
        def rows():
            yield capture(), 1, 1, 1
            raise OSError

        with self.assertRaises(OSError):
            r.collect(self.db, rows(), NOW)
        self.assertEqual(list(r.records(self.db)), [])

    def test_threshold(self):
        row = [(blob(date=NOW.isoformat()), 1, 1, 1)]
        self.assertFalse(r.collect(self.db, row, NOW + timedelta(hours=48))["stale"])
        self.assertTrue(r.collect(self.db, row, NOW + timedelta(hours=48), 47)["stale"])

    def test_indexed_order(self):
        for clause in ["ORDER BY started,id", "WHERE month='2026-07' ORDER BY started,id"]:
            plan = self.db.execute("EXPLAIN QUERY PLAN SELECT body FROM captures " + clause)
            self.assertIn("USING INDEX", str(plan.fetchall()))

    def test_dst_search(self):
        dates = ["2026-10-24T22:59:59Z", "2026-10-25T00:30:00Z",
                 "2026-10-25T01:30:00Z", "2026-10-26T00:00:00Z"]
        r.collect(self.db, [(blob(i, "Straße", d), 1, 1, 1) for i, d in enumerate(dates)], NOW)
        results = list(r.search(self.db, "STRASSE", r.london_date("2026-10-25"),
                                r.london_date("2026-10-26")))
        self.assertEqual(len(results), 2)
        self.assertEqual(len(list(r.search(self.db, "", limit=1))), 1)

    def test_corrupt_month(self):
        r.collect(self.db, [(capture(), 1, 1, 1)], NOW)
        self.db.execute("UPDATE captures SET month='2001-01'")
        with self.assertRaises(r.Problem):
            r.check_archive(self.db, 1)

    def test_check_export_state(self):
        self.db.execute("INSERT INTO exports VALUES('root','2026-07','1','[]','[]')")
        self.db.execute("INSERT INTO file_exports VALUES(?,NULL,?)", ("a" * 64, "b" * 64))
        report = r.check_archive(self.db, 1)
        self.assertEqual(report["pending_months"], 1)
        self.assertEqual(report["pending_files"], 1)
        self.db.execute("UPDATE file_exports SET pending='broken'")
        with self.assertRaisesRegex(r.Problem, "receipt"):
            r.check_archive(self.db, 1)
        self.db.execute("DELETE FROM file_exports")
        self.db.execute("UPDATE exports SET pending='[42]'")
        with self.assertRaises(r.Problem):
            r.check_archive(self.db, 1)
        self.db.execute("DELETE FROM health")
        with self.assertRaisesRegex(r.Problem, "health"):
            r.check_archive(self.db, 1)

    def test_no_private_month_in_report(self):
        r.collect(self.db, [(capture(), 1, 1, 1)], NOW)
        self.db.execute("UPDATE captures SET month='sensitive'")
        with self.assertRaisesRegex(r.Problem, "Invalid archive month"):
            r.month_keys(self.db)

    def test_schema_rejects_triggers(self):
        self.db.execute("CREATE TRIGGER captures AFTER UPDATE ON captures BEGIN SELECT 1; END")
        with self.assertRaises(r.Problem):
            r.initialize(self.db)

    def test_month_listing_never_loads_bodies(self):
        def deny_body(action, table, field, *_):
            if action == sqlite3.SQLITE_READ and table == "captures" and field == "body":
                return sqlite3.SQLITE_DENY
            return sqlite3.SQLITE_OK

        r.collect(self.db, [(capture(), 1, 1, 1)], NOW)
        self.db.set_authorizer(deny_body)
        self.assertEqual(r.month_keys(self.db), ["2026-07"])

    def test_strict_validation_and_c1(self):
        bad = [
            blob(title="esc\x9b[31m"),
            blob(summary="ctrl\x80"),
            blob(keypointSections=["not-a-dict"]),
            blob(keypointSections=[{"title": "ab", "keyPoints": "xy"}]),
            b"\x01" + b'{"data":{"_0":"e30="}}',
        ]
        rows = [(x, 1, 1, 1) for x in bad]
        # Also test non-2-element section list and JSON NaN in stored record.
        self.assertEqual(r.collect(self.db, rows, NOW)["counts"]["invalid"], len(bad))
        # Canonical rank types and -0.0 normalization.
        self.assertEqual(r.collect(self.db, [(blob(captureInterval={"start": 0, "duration": -0.0}),
                                              -0.0, 2.0, 3.0)], NOW)["counts"]["updates"], 1)
        row = self.db.execute("SELECT typeof(modified),modified,typeof(version),typeof(artifact) "
                              "FROM captures").fetchone()
        self.assertEqual(row, ("real", 0.0, "integer", "integer"))
        self.assertFalse(r.json.loads(self.db.execute("SELECT body FROM captures").fetchone()[0])["duration"] != 0)
        # Validate rejects 2-char section string and NaN body.
        from recap_ledger import ledger
        with self.assertRaises(ValueError):
            ledger.record(r.uuid.UUID(int=1).hex, "2026-06-30T23:15:00+00:00",
                          '{"title":"a","summary":"b","duration":NaN,"sections":[],"points":[]}',
                          1, 1, 1, 0)
        with self.assertRaises(ValueError):
            ledger.record(r.uuid.UUID(int=1).hex, "2026-06-30T23:15:00+00:00",
                          '{"title":"a","summary":"b","duration":1,"sections":["ab"],"points":[]}',
                          1, 1, 1, 0)

    def test_missing_indexes_detected(self):
        self.db.execute("DROP INDEX by_month")
        with self.assertRaisesRegex(r.Problem, "indexes"):
            r.check_archive(self.db, 1)

    def test_search_content_only_and_nfc(self):
        r.collect(self.db, [
            (blob(1, title="Cafe\u0301 Notes", summary="Quarterly budget",
                  date="2026-06-30T23:15:00Z",
                  keypointSections=[{"title": "Finance", "keyPoints": ["Forecast"]}],
                  keypoints=["Forecast"]), 1, 1, 1),
            (blob(2, title="Walk", summary="Sunny morning", date="2026-08-05T09:00:00Z",
                  keypointSections=[], keypoints=["Park"]), 1, 1, 2),
        ], NOW)
        # Must NOT match JSON dict keys like "title", "summary", "sections", "points".
        for key_name in ("title", "summary", "sections", "points", "duration"):
            self.assertEqual(list(r.search(self.db, key_name)), [])
        # NFC query matches NFD stored text.
        hits = list(r.search(self.db, "caf\u00e9"))
        self.assertEqual(len(hits), 1)
        self.assertEqual(hits[0]["id"], r.uuid.UUID(int=1).hex)
        self.assertEqual(hits[0]["local_start"], "2026-07-01T00:15:00+01:00")
        self.assertEqual(hits[0]["sequence"], 0)
        # Match by London local date across UTC midnight and by capture UUID.
        self.assertEqual(len(list(r.search(self.db, "2026-07-01"))), 1)
        self.assertEqual(len(list(r.search(self.db, r.uuid.UUID(int=2).hex))), 1)

    def test_search_filters_and_order(self):
        r.collect(self.db, [
            (blob(1, title="Alpha", summary="Beta", date="2026-07-01T10:00:00Z",
                  keypointSections=[{"title": "Gamma", "keyPoints": ["Delta"]}],
                  keypoints=["Delta"]), 1, 1, 1),
            (blob(2, title="Beta", summary="Alpha", date="2026-08-01T10:00:00Z",
                  keypointSections=[], keypoints=["Epsilon"]), 1, 1, 2),
        ], NOW)
        self.assertEqual([x["title"] for x in r.search(self.db, "alpha", field="title")], ["Alpha"])
        self.assertEqual([x["title"] for x in r.search(self.db, "alpha", field="summary")], ["Beta"])
        self.assertEqual([x["title"] for x in r.search(self.db, "delta", field="points")], ["Alpha"])
        self.assertEqual([x["title"] for x in r.search(self.db, "", month="2026-07")], ["Alpha"])
        self.assertEqual([x["title"] for x in r.search(self.db, "", oldest_first=True)], ["Alpha", "Beta"])
        self.assertEqual([x["title"] for x in r.search(self.db, "")], ["Beta", "Alpha"])
        # Corrupt row surfaces clean Problem.
        self.db.execute("UPDATE captures SET body='{broken' WHERE id=?", (r.uuid.UUID(int=1).hex,))
        with self.assertRaisesRegex(r.Problem, "Invalid archive record"):
            list(r.search(self.db, ""))

    def test_lookup_and_stats(self):
        r.collect(self.db, [
            (blob(1, title="SecretOne", date="2026-06-30T23:15:00Z",
                  captureInterval={"start": (r.datetime(2026, 6, 30, 23, 15, tzinfo=r.UTC) - r.EPOCH).total_seconds(),
                                   "duration": 30}), 1, 1, 1),
            (blob(2, title="SecretTwo", date="2026-08-01T10:00:00Z",
                  captureInterval={"start": (r.datetime(2026, 8, 1, 10, 0, tzinfo=r.UTC) - r.EPOCH).total_seconds(),
                                   "duration": 90}), 1, 1, 2),
        ], NOW)
        found = r.lookup(self.db, str(r.uuid.UUID(int=1)))
        self.assertEqual(found["title"], "SecretOne")
        self.assertIsNone(r.lookup(self.db, str(r.uuid.UUID(int=999))))
        report = r.stats(self.db, 1)
        self.assertEqual(report["captures"], 2)
        self.assertEqual(report["months"], 2)
        self.assertEqual(report["per_month"], {"2026-07": 1, "2026-08": 1})
        self.assertEqual(report["earliest_day"], "2026-07-01")
        self.assertEqual(report["latest_day"], "2026-08-01")
        self.assertEqual(report["total_duration_seconds"], 120.0)
        self.assertEqual(report["average_duration_seconds"], 60.0)
        self.assertNotIn("SecretOne", json.dumps(report))

    def test_schema_rejects_lookalike_internal_table(self):
        self.db.execute("CREATE TABLE sqliteXextra(value)")
        with self.assertRaisesRegex(r.Problem, "Unexpected archive layout"):
            r.schema(self.db)

    def test_schema_allows_sqlite_stat_tables_after_optimize(self):
        _, start, body = r.decode(blob())
        self.db.executemany("INSERT INTO captures VALUES(?,?,?,1,1,1,'2026-07',0)",
                            ((r.uuid.UUID(int=i).hex, start, body) for i in range(3000)))
        self.db.execute("ANALYZE")
        self.db.execute("PRAGMA optimize")
        stat_tables = {n for n, in self.db.execute(
            "SELECT name FROM sqlite_schema WHERE name LIKE 'sqlite_stat%'")}
        self.assertTrue(stat_tables)
        self.assertEqual(r.schema(self.db), 2)
        self.assertEqual(r.check_archive(self.db, 2)["captures"], 3000)

    def test_month_search_integrity_and_bounds(self):
        r.collect(self.db, [(blob(1, date="2026-07-01T10:00:00Z"), 1, 1, 1)], NOW)
        for bad_limit in (0, -1, True):
            with self.assertRaises(r.Problem):
                list(r.search(self.db, "", limit=bad_limit))
        for bad_month in ("bogus", "", "2026-13"):
            with self.assertRaises(r.Problem):
                list(r.records(self.db, month=bad_month))
        self.db.execute("UPDATE captures SET month='2026-08'")
        with self.assertRaisesRegex(r.Problem, "Invalid archive record"):
            list(r.search(self.db, "", month="2026-07"))

    def test_index_definitions_and_column_types_checked(self):
        self.db.execute("DROP INDEX chronological")
        self.db.execute("CREATE INDEX chronological ON captures(body)")
        with self.assertRaisesRegex(r.Problem, "indexes"):
            r.check_archive(self.db, 1)
        self.db.execute("DROP INDEX chronological")
        self.db.execute("CREATE INDEX chronological ON captures(started,id)")
        self.db.execute("DROP INDEX by_month")
        self.db.execute("CREATE UNIQUE INDEX by_month ON captures(month,started,id)")
        with self.assertRaisesRegex(r.Problem, "indexes"):
            r.check_archive(self.db, 1)
        bad_db = self.enterContext(r.closing(sqlite3.connect(":memory:")))
        bad_db.executescript("""
            CREATE TABLE captures(id TEXT PRIMARY KEY, started TEXT, body BLOB,
                                  modified REAL, version INTEGER, artifact INTEGER);
            CREATE TABLE exports(parent TEXT, month TEXT, page TEXT, verified TEXT, pending TEXT,
                                 PRIMARY KEY(parent,month));
        """)
        with self.assertRaisesRegex(r.Problem, "columns or keys"):
            r.schema(bad_db)

    def test_capture_structural_caps(self):
        from recap_ledger import ledger

        with patch.object(ledger, "MAX_SECTIONS", 2), \
                patch.object(ledger, "MAX_POINTS", 4), \
                patch.object(ledger, "MAX_FIELD_CHARS", 20), \
                patch.object(ledger, "MAX_TOTAL_CHARS", 50):
            ok = blob(1, title="ok", summary="ok",
                      keypointSections=[{"title": "s1", "keyPoints": ["a", "b"]}],
                      keypoints=["c", "d"])
            too_many_sections = blob(2, keypointSections=[{"title": f"s{i}", "keyPoints": []} for i in range(3)],
                                     keypoints=[])
            too_many_points = blob(3, keypointSections=[], keypoints=["a"] * 5)
            too_long_field = blob(4, title="x" * 21, summary="ok", keypointSections=[], keypoints=[])
            too_long_total = blob(5, title="x" * 20, summary="y" * 20, keypointSections=[], keypoints=["z" * 15])
            rows = [(b, 1, 1, i) for i, b in enumerate(
                [ok, too_many_sections, too_many_points, too_long_field, too_long_total])]
            report = r.collect(self.db, rows, NOW)
            self.assertEqual(report["counts"]["successful"], 1)
            self.assertEqual(report["counts"]["invalid"], 4)
            self.assertEqual(self.db.execute("SELECT blocked FROM health").fetchone(), (1,))

    def test_archive_timezone_and_rezone(self):
        la_db = self.enterContext(r.closing(sqlite3.connect(":memory:")))
        r.initialize(la_db, zone="America/Los_Angeles")
        self.assertEqual(r.archive_zone(la_db).key, "America/Los_Angeles")
        # 2026-02-01T04:00Z is 2026-01-31 20:00 PST (January in LA, February in London).
        r.collect(la_db, [(blob(1, date="2026-02-01T04:00:00Z"), 1, 1, 1)], NOW)
        self.assertEqual(r.month_keys(la_db), ["2026-01"])
        item = next(r.records(la_db))
        self.assertEqual(item.day, "2026-01-31")
        self.assertEqual(item.local.tzname(), "PST")
        with self.assertRaisesRegex(r.Problem, "rezone"):
            r.initialize(la_db, zone="Europe/London")
        result = r.rezone(la_db, "Europe/London")
        self.assertEqual(result, dict(rezoned=True, previous_zone="America/Los_Angeles",
                                      zone="Europe/London", moved=1))
        self.assertEqual(r.month_keys(la_db), ["2026-02"])
        self.assertEqual(r.check_archive(la_db, 2)["zone"], "Europe/London")
