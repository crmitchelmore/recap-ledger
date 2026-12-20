import json
import os
import plistlib
import subprocess
import stat
import sys
from unittest.mock import patch

from recap_ledger import recaps as r
from tests.test_ledger import Sandbox, store


class Command(Sandbox):
    def setUp(self):
        super().setUp()
        store(self.source)
        self.archive = self.state / "archive.sqlite3"
        self.report = self.state / "status.json"

    def test_private_defaults(self):
        mask = os.umask(0o022)
        try:
            code, out, err = self.cli("--source", self.source)
            self.assertEqual(os.umask(mask), 0o022)
        finally:
            os.umask(mask)
        self.assertIn(code, (0, 2))
        self.assertEqual(json.loads(out), json.loads(self.report.read_text()))
        self.assertNotIn("Example", out + err)
        self.assertNotIn(str(self.root), out + err)
        self.assertEqual({p.name for p in self.state.iterdir()}, {"archive.sqlite3", "lock", "status.json"})
        for path in self.state.iterdir():
            self.assertEqual(stat.S_IMODE(path.stat().st_mode), 0o600)
        self.secret.assert_not_called()
        self.network.assert_not_called()

    def test_readonly_commands(self):
        self.assertEqual(self.cli("--search", "")[0], 1)
        self.assertFalse(self.archive.exists())
        self.cli("--source", self.source)
        before = [p.read_bytes() for p in (self.archive, self.report)]
        with patch.object(r, "discover", side_effect=AssertionError):
            code, out, _ = self.cli("--search", "EXAMPLE", "--limit", 1)
            self.assertEqual(code, 0)
            self.assertEqual(json.loads(out)["title"], "Example")
            code, out, _ = self.cli("--check")
            self.assertEqual(code, 0)
            self.assertEqual(json.loads(out)["captures"], 1)
        self.assertEqual(before, [p.read_bytes() for p in (self.archive, self.report)])

    def test_bound_arguments(self):
        for args in [("--parent", "sensitive"), ("--par", str(r.uuid.uuid4())),
                     ("--search", "", "--since", "2026-02-30"), ("--limit", "1"),
                     ("--search", "sensitive", "--limit", "-1"), ("--stale-hours", "0"),
                     ("--state", self.source / "child", "--source", self.source),
                     ("--parent", str(r.uuid.uuid4()), "--search", "")]:
            code, out, err = self.cli(*args)
            self.assertEqual(code, 2)
            self.assertNotIn("sensitive", out + err)
        self.assertEqual(list(self.state.iterdir()), [])
        self.secret.assert_not_called()

    def test_unsafe_directory(self):
        self.state.chmod(0o750)
        self.assertEqual(self.cli("--source", self.source)[0], 1)
        self.assertEqual(list(self.state.iterdir()), [])
        link = self.root / "link"
        link.symlink_to(self.root)
        self.assertEqual(self.cli("--state", link / "new", "--source", self.source)[0], 1)
        self.assertFalse((self.root / "new").exists())

    def test_links(self):
        other = self.root / "secret"
        other.write_bytes(b"sensitive")
        for name in ("lock", "archive.sqlite3", "archive.sqlite3-journal",
                     "archive.sqlite3-shm", "archive.sqlite3-wal", "status.json"):
            path = self.state / name
            path.unlink(missing_ok=True)
            path.symlink_to(other)
            code, out, err = self.cli("--source", self.source)
            self.assertEqual(code, 1, name)
            self.assertNotIn("sensitive", out + err)
            self.assertTrue(path.is_symlink())
            path.unlink()
        self.assertEqual(other.read_bytes(), b"sensitive")

    def test_busy_does_not_clobber(self):
        self.cli("--source", self.source)
        before = self.report.read_bytes()
        with r.locked(self.state):
            self.assertEqual(self.cli("--source", self.source)[0], 1)
        self.assertEqual(before, self.report.read_bytes())

    def test_atomic_report_failure(self):
        self.cli("--source", self.source)
        before = self.report.read_bytes()
        with patch.object(os, "replace", side_effect=OSError("sensitive")):
            code, out, err = self.cli("--source", self.source)
            self.assertEqual(code, 1)
            self.assertNotIn("sensitive", out + err)
        self.assertEqual(before, self.report.read_bytes())
        self.assertEqual(list(self.state.glob(".recaps-*")), [])

    def test_private_file_rejects_exec_special_and_ancestor_symlink(self):
        target = self.state / "status.json"
        target.write_text("{}")
        target.chmod(0o700)
        with self.assertRaisesRegex(r.Problem, "private file"):
            r.private_file(target)
        target.chmod(0o4600)
        with self.assertRaisesRegex(r.Problem, "private file"):
            r.private_file(target)
        target.chmod(0o600)
        self.assertIsNotNone(r.private_file(target))
        alias = self.root / "alias_state"
        alias.symlink_to(self.state)
        with self.assertRaises(OSError):
            r.private_file(alias / "status.json")

    def test_shared_locks_and_lock_wait(self):
        import threading
        import time

        with r.locked(self.state, shared=True):
            with r.locked(self.state, shared=True):
                pass
            with self.assertRaises(BlockingIOError):
                with r.locked(self.state, shared=False, wait=0):
                    pass
        # Exclusive lock released asynchronously while --lock-wait waits.
        self.cli("--source", self.source)
        entered = threading.Event()

        def holder():
            with r.locked(self.state):
                entered.set()
                time.sleep(0.15)

        t = threading.Thread(target=holder)
        t.start()
        entered.wait(timeout=2)
        try:
            code, out, _ = self.cli("--check", "--lock-wait", "2")
        finally:
            t.join(timeout=2)
        self.assertEqual(code, 0)
        self.assertEqual(json.loads(out)["integrity"], "ok")

    def test_cleanup_leftovers_ignores_symlinks(self):
        orphan_file = self.state / ".recaps-0123456789abcdef"
        orphan_file.write_text("junk")
        orphan_dir = self.state / ".snapshot-abcd1234"
        orphan_dir.mkdir(mode=0o700)
        (orphan_dir / "AgentSessionStore.sqlite").write_bytes(b"old")
        outside = self.root / "keep.txt"
        outside.write_text("keep")
        symlink = self.state / ".recaps-link"
        symlink.symlink_to(outside)
        removed = r.cleanup_leftovers(self.state)
        self.assertEqual(removed, 2)
        self.assertFalse(orphan_file.exists())
        self.assertFalse(orphan_dir.exists())
        self.assertTrue(symlink.is_symlink())
        self.assertEqual(outside.read_text(), "keep")

    def test_cleanup_preserves_unrelated_data(self):
        folder = self.state / ".snapshot-abcdefgh"
        folder.mkdir(mode=0o700)
        keep = [self.state / ".recaps-notes", folder / "notes", folder / r.STORE]
        for path in keep:
            path.write_text("keep")
        self.assertEqual(r.cleanup_leftovers(self.state), 0)
        for path in keep:
            self.assertEqual(path.read_text(), "keep")

    def test_backup_does_not_overwrite_concurrent_file(self):
        self.cli("--source", self.source)
        target = self.root / "new.sqlite3"
        publish = r.publish

        def race(out, path, **kwargs):
            path.write_bytes(b"keep")
            return publish(out, path, **kwargs)

        with patch.object(r, "publish", side_effect=race):
            code, report, _ = self.cli("--backup", target)
        self.assertEqual(code, 1)
        self.assertIn("already exists", report)
        self.assertEqual(target.read_bytes(), b"keep")

    def test_version_flag(self):
        code, out, err = self.cli("--version")
        self.assertEqual(code, 0)
        self.assertIn(f"RecapLedger {r.VERSION}", out)
        self.assertEqual(err, "")
        self.assertEqual(list(self.state.iterdir()), [])

    def test_search_cli_options_and_show(self):
        from tests.test_ledger import blob

        src2 = self.root / "source2"
        store(src2, blob(1, title="Alpha\u2028One", summary="Budget", date="2026-07-01T10:00:00Z"))
        self.cli("--source", src2)
        before_status = self.report.read_bytes()
        code, out, _ = self.cli("--search", "alpha", "--month", "2026-07", "--field", "title", "--oldest-first")
        self.assertEqual(code, 0)
        self.assertEqual(len(out.splitlines()), 1)
        self.assertEqual(json.loads(out)["title"], "Alpha\u2028One")
        uid = str(r.uuid.UUID(int=1))
        code, out, _ = self.cli("--show", uid)
        self.assertEqual(code, 0)
        self.assertEqual(json.loads(out)["id"], r.uuid.UUID(int=1).hex)
        code, _, err = self.cli("--show", str(r.uuid.UUID(int=99)))
        self.assertEqual(code, 1)
        self.assertIn("Capture not found", err)
        self.assertEqual(self.report.read_bytes(), before_status)

    def test_stats_and_doctor_commands(self):
        # Doctor on fresh empty state directory.
        code, out, _ = self.cli("--doctor")
        self.assertEqual(code, 0)
        doc = json.loads(out)
        self.assertTrue(doc["ok"])
        self.assertFalse(doc["archive_exists"])
        self.assertEqual(list(self.state.iterdir()), [])
        # Collect, then check --stats and --doctor.
        self.cli("--source", self.source)
        before_status = self.report.read_bytes()
        code, out, _ = self.cli("--stats")
        self.assertEqual(code, 0)
        st = json.loads(out)
        self.assertEqual(st["captures"], 1)
        self.assertEqual(st["per_month"], {"2026-07": 1})
        self.assertNotIn("Example", out)
        code, out, _ = self.cli("--doctor")
        self.assertEqual(code, 0)
        doc = json.loads(out)
        self.assertTrue(doc["ok"])
        self.assertEqual(doc["integrity"], "ok")
        self.assertEqual(doc["archive_version"], 2)
        self.assertEqual(doc["archive_zone"], "Europe/London")
        self.assertTrue(doc["tls_ca_available"])
        self.assertEqual(self.report.read_bytes(), before_status)
        # Doctor catches unsafe state permissions without modifying anything.
        self.state.chmod(0o755)
        try:
            code, out, _ = self.cli("--doctor")
            self.assertEqual(code, 1)
            self.assertFalse(json.loads(out)["ok"])
        finally:
            self.state.chmod(0o700)

    def test_backup_and_compact_commands(self):
        self.cli("--source", self.source)
        before_status = self.report.read_bytes()
        backup_file = self.root / "backups" / "recaps-backup.sqlite3"
        code, out, _ = self.cli("--backup", backup_file)
        self.assertEqual(code, 0)
        self.assertEqual(json.loads(out)["backup"], "ok")
        self.assertEqual(stat.S_IMODE(backup_file.stat().st_mode), 0o600)
        self.assertEqual(stat.S_IMODE(backup_file.parent.stat().st_mode), 0o700)
        # Refuses to overwrite existing backup.
        code, out, _ = self.cli("--backup", backup_file)
        self.assertEqual(code, 1)
        self.assertIn("already exists", out)
        # Compact cleans leftovers and runs VACUUM.
        (self.state / ".recaps-1234567890abcdef").write_text("stale")
        code, out, _ = self.cli("--compact")
        self.assertEqual(code, 0)
        comp = json.loads(out)
        self.assertTrue(comp["compacted"])
        self.assertEqual(comp["leftovers_removed"], 1)
        self.assertFalse((self.state / ".recaps-1234567890abcdef").exists())
        self.assertEqual(self.report.read_bytes(), before_status)

    def test_dry_run_cli(self):
        self.cli("--source", self.source)
        before_archive = self.archive.read_bytes()
        before_status = self.report.read_bytes()
        out_dir = self.root / "dry-out"
        code, out, _ = self.cli("--export-only", "--dry-run", "--export", "json",
                                "--export", "org", "--output", out_dir)
        self.assertEqual(code, 0)
        data = json.loads(out)
        self.assertTrue(data["exports"]["json"]["dry_run"])
        self.assertTrue(data["exports"]["org"]["changed"])
        self.assertFalse(out_dir.exists())
        self.assertEqual(self.archive.read_bytes(), before_archive)
        self.assertEqual(self.report.read_bytes(), before_status)

    def test_option_validation_round2(self):
        bad_cases = [
            ("--state", "/"),
            ("--state", self.root, "--source", self.source),  # source nested in state
            ("--export", "csv", "--output", self.root, "--source", self.source),  # state inside output
            ("--state", str(self.root / "bad\x7fname")),
            ("--search", "x", "--since", "2026-6-1"),
            ("--search", "x", "--month", "2026-07", "--since", "2026-07-01"),
            ("--month", "2026-07"),
            ("--field", "title"),
            ("--oldest-first",),
            ("--check", "--source", self.source),
            ("--stats", "--source", self.source),
            ("--dry-run", "--export", "json"),
            ("--lock-wait", "61"),
            ("--show", "sensitive-not-uuid"),
            ("--backup", self.state / "archive.sqlite3"),
        ]
        for flags in bad_cases:
            code, out, err = self.cli(*flags)
            self.assertEqual(code, 2, flags)
            self.assertNotIn("sensitive", out + err)

    def test_broken_pipe_and_timeout_diagnostic(self):
        self.assertEqual(r.diagnostic(TimeoutError("secret")), "Operation timed out. Retry later")
        self.cli("--source", self.source)
        with patch("builtins.print", side_effect=BrokenPipeError):
            self.assertEqual(r.main(["--state", str(self.state), "--search", ""]), 0)

    def test_lock_fd_not_inheritable(self):
        opened = []
        orig_open = os.open

        def spy(path, flags, *args, **kw):
            fd = orig_open(path, flags, *args, **kw)
            if path == "lock":
                opened.append(os.get_inheritable(fd))
            return fd

        with patch.object(os, "open", spy):
            with r.locked(self.state):
                pass
        self.assertEqual(opened, [False])

    def test_bidi_and_redaction_everywhere(self):
        for flags in [
            ("--state", str(self.root / "bad\u202ename")),
            ("--output", str(self.root / "bad\u2066out"), "--export", "json"),
            ("--backup", str(self.root / "bad\u202dbak.sqlite3")),
            ("--unknown=supersecret",),
            ("--parent=supersecret",),
        ]:
            code, out, err = self.cli(*flags)
            self.assertEqual(code, 2, flags)
            self.assertNotIn("supersecret", out + err)
        for exc in (FileNotFoundError("supersecret"), PermissionError("supersecret"),
                    r.sqlite3.OperationalError("supersecret"), TimeoutError("supersecret"),
                    OSError("supersecret"), RuntimeError("supersecret")):
            self.assertNotIn("supersecret", r.diagnostic(exc))

    def test_archive_backup_permissions_and_safe_status(self):
        mask = os.umask(0o022)
        try:
            db = r.connect(self.archive)
            db.close()
        finally:
            os.umask(mask)
        self.assertEqual(stat.S_IMODE(self.archive.stat().st_mode), 0o600)
        self.archive.unlink()
        self.cli("--source", self.source)
        report = json.loads(self.report.read_text())
        self.assertTrue(set(report) <= r.SAFE_STATUS_KEYS)
        # Backup integrity failure aborts without publishing destination.
        target = self.root / "bad-backup.sqlite3"
        orig_connect = r.sqlite3.connect

        class BadCheck(r.sqlite3.Connection):
            def execute(self, sql, *args):
                if "integrity_check" in sql:
                    return type("C", (), {"fetchall": lambda self: [("corrupt",)]})()
                return super().execute(sql, *args)

        with r.closing(r.connect(self.archive, readonly=True)) as src_db, \
                patch.object(r.sqlite3, "connect", side_effect=lambda *a, **kw: orig_connect(*a, factory=BadCheck, **kw)):
            with self.assertRaisesRegex(r.Problem, "Backup integrity"):
                r.backup_archive(src_db, target)
        self.assertFalse(target.exists())

    def test_doctor_runtime_and_container_cap(self):
        from zoneinfo import ZoneInfo

        with patch.object(sys, "version_info", (3, 10, 0)):
            doc = r.doctor_report(r.options(["--doctor", "--state", str(self.state)]))
            self.assertFalse(doc["ok"])
            self.assertTrue(any("Python 3.11+" in i for i in doc["issues"]))
        with patch.object(r, "LONDON", ZoneInfo("UTC")):
            doc = r.doctor_report(r.options(["--doctor", "--state", str(self.state)]))
            self.assertFalse(doc["london_tz"])
            self.assertFalse(doc["ok"])
            self.assertTrue(any("London" in i for i in doc["issues"]))
        r.SOURCE.mkdir(parents=True, exist_ok=True)
        for i in range(3):
            (r.SOURCE / f"c{i}").mkdir()
        with patch.object(r, "MAX_CONTAINERS", 2):
            with self.assertRaisesRegex(r.Problem, "Too many source containers"):
                list(r.discover(None))

    def test_staged_survives_parent_swap_without_writing_to_symlink(self):
        target_dir = self.root / "real_dir"
        target_dir.mkdir(mode=0o700)
        moved_dir = self.root / "moved_dir"
        evil_dir = self.root / "evil_dir"
        evil_dir.mkdir(mode=0o700)
        # Swap parent to a symlink mid-staging: nothing written to symlink target.
        with self.assertRaises(OSError):
            with r.staged(target_dir / "out.txt") as out:
                out.write(b"private")
                target_dir.rename(moved_dir)
                target_dir.symlink_to(evil_dir)
                r.publish(out, target_dir / "out.txt")
        self.assertEqual(list(evil_dir.iterdir()), [])
        self.assertEqual(list(moved_dir.iterdir()), [])
        # Swap parent to a brand-new real directory (different inode): publish refuses.
        target_dir.unlink()
        moved_dir.rename(target_dir)
        replacement = self.root / "replacement_dir"
        replacement.mkdir(mode=0o700)
        with self.assertRaisesRegex(r.Problem, "Destination directory changed"):
            with r.staged(target_dir / "out.txt") as out:
                out.write(b"private")
                target_dir.rename(moved_dir)
                replacement.rename(target_dir)
                r.publish(out, target_dir / "out.txt")
        self.assertEqual(list(target_dir.iterdir()), [])
        self.assertEqual(list(moved_dir.iterdir()), [])

    def test_public_repo_hygiene(self):
        import re
        import tomllib

        repo = r.Path(__file__).resolve().parents[1]
        pyproject = tomllib.loads((repo / "pyproject.toml").read_text())
        self.assertEqual(pyproject["project"]["version"], r.VERSION)
        self.assertEqual(pyproject["project"]["dependencies"], [])
        self.assertEqual(pyproject["tool"]["setuptools"]["packages"], ["recap_ledger"])
        self.assertIn("4 - Beta", pyproject["project"]["classifiers"][0])
        self.assertTrue((repo / "LICENSE").is_file())
        self.assertTrue((repo / "SECURITY.md").is_file())
        self.assertTrue((repo / "CONTRIBUTING.md").is_file())
        self.assertTrue((repo / ".github/workflows/ci.yml").is_file())
        forbidden = re.compile(r"/Users/|ntn_[A-Za-z0-9]{10,}|secret_[A-Za-z0-9]{10,}|gh[op]_[A-Za-z0-9]{10,}")
        for name in ("recap_ledger/__init__.py", "recap_ledger/__main__.py",
                     "recap_ledger/private_io.py", "recap_ledger/ledger.py", "recap_ledger/provenance.py",
                     "recap_ledger/destinations.py", "recap_ledger/notion.py",
                     "recap_ledger/recaps.py", "recap_ledger/schedule.py",
                     "recaps.py",
                     "schedule.py", "README.md", "SECURITY.md", "CONTRIBUTING.md",
                     "docs/IMPROVEMENTS.md", "LICENSE", "pyproject.toml", ".github/workflows/ci.yml"):
            self.assertIsNone(forbidden.search((repo / name).read_text()), name)
        ci = (repo / ".github/workflows/ci.yml").read_text()
        uses_lines = [line.strip() for line in ci.splitlines() if "uses:" in line]
        self.assertTrue(uses_lines)
        for line in uses_lines:
            self.assertRegex(line, r"@[0-9a-f]{40}\b", line)
            self.assertNotRegex(line, r"@v[0-9]", line)
        self.assertIn("recap-ledger", ci)
        self.assertIn("recap-ledger-schedule", ci)

    def test_backup_rejects_state_and_reserved_names(self):
        for target in (
            self.state / "backup.sqlite3",
            self.state / "archive.sqlite3-journal",
            self.state / ".recaps-x.sqlite3",
            self.root / ".recaps-backup.sqlite3",
            self.root / ".RECAPS-backup.sqlite3",
            self.root / ".snapshot-backup.sqlite3",
        ):
            code, _, _ = self.cli("--backup", target)
            self.assertEqual(code, 2, target)
            self.assertFalse(target.exists())

    def test_writable_fullfsync_pragmas(self):
        with r.closing(r.connect(self.archive)) as db:
            self.assertEqual(db.execute("PRAGMA fullfsync").fetchone(), (1,))
            self.assertEqual(db.execute("PRAGMA checkpoint_fullfsync").fetchone(), (1,))
        with r.closing(r.connect(self.archive, readonly=True)) as db:
            self.assertEqual(db.execute("PRAGMA query_only").fetchone(), (1,))

    def test_full_disk_access_diagnostics_and_doctor(self):
        import errno
        from recap_ledger import schedule

        eperm = PermissionError(errno.EPERM, "Operation not permitted")
        eacces = PermissionError(errno.EACCES, "Permission denied")
        with patch.object(sys, "executable", "/private/example/python"):
            self.assertIn("Full Disk Access", r.diagnostic(eperm))
            self.assertNotIn("/private", r.diagnostic(eperm))
        self.assertIn("Access denied", r.diagnostic(eacces))
        self.assertIn("Full Disk Access binary:", schedule.grant_hint())
        with patch.object(r, "directory", side_effect=eperm):
            doc = r.doctor_report(r.options(["--doctor", "--state", str(self.state)]))
            self.assertEqual(doc["source_access"], "full_disk_access_required")
            self.assertFalse(doc["ok"])
        with patch.object(r, "directory", side_effect=eacces):
            doc = r.doctor_report(r.options(["--doctor", "--state", str(self.state)]))
            self.assertEqual(doc["source_access"], "denied")

    def test_sigterm_rollback_and_hot_journal_diagnostic(self):
        import signal
        repo = r.Path(__file__).resolve().parents[1]
        db_path = self.state / "archive.sqlite3"
        script = f"""
import os, signal, sqlite3, sys
sys.path.append({str(repo)!r})
import recap_ledger.recaps as r
r._install_sigterm()
db = r.connect(r.Path({str(db_path)!r}))
r.initialize(db)
db.execute("PRAGMA cache_size=1")
with db:
    db.execute("BEGIN IMMEDIATE")
    for i in range(400):
        db.execute("INSERT INTO captures VALUES(?,?,?,1,1,1,'2026-07',0)",
                   (f"{{i:032x}}", "2026-07-01T00:00:00+00:00", "x" * 200))
    os.kill(os.getpid(), signal.SIGTERM)
"""
        proc = subprocess.run([sys.executable, "-IB", "-c", script], capture_output=True, timeout=15)
        self.assertEqual(proc.returncode, 143)
        self.assertFalse(db_path.with_name(db_path.name + "-journal").exists())
        with r.closing(r.connect(db_path, readonly=True)) as db:
            self.assertEqual(db.execute("SELECT count(*) FROM captures").fetchone(), (0,))
        # Simulate SQLITE_READONLY_ROLLBACK from a SIGKILL hot journal.
        err = r.sqlite3.OperationalError("readonly")
        err.sqlite_errorname = "SQLITE_READONLY_ROLLBACK"
        self.assertIn("Interrupted archive write", r.diagnostic(err))
        with patch.object(r, "connect", side_effect=err):
            doc = r.doctor_report(r.options(["--doctor", "--state", str(self.state)]))
            self.assertTrue(doc["interrupted_write"])
            self.assertFalse(doc["ok"])

    def test_cli_zone_and_rezone(self):
        from tests.test_ledger import blob

        src2 = self.root / "source_la"
        store(src2, blob(1, date="2026-02-01T04:00:00Z"))
        code, out, _ = self.cli("--source", src2, "--zone", "America/Los_Angeles")
        self.assertIn(code, (0, 2))
        self.assertEqual(json.loads(out)["months"], ["2026-01"])
        code, out, _ = self.cli("--stats")
        self.assertEqual(code, 0)
        self.assertEqual(json.loads(out)["zone"], "America/Los_Angeles")
        code, out, _ = self.cli("--rezone", "Europe/London")
        self.assertEqual(code, 0)
        self.assertEqual(json.loads(out)["moved"], 1)
        code, out, _ = self.cli("--check")
        self.assertEqual(code, 0)
        self.assertEqual(json.loads(out)["zone"], "Europe/London")

    def test_installed_package_no_stdlib_shadowing(self):
        import shutil

        repo = r.Path(__file__).resolve().parents[1]
        venv = self.root / "venv"
        subprocess.run([sys.executable, "-m", "venv", "--without-pip", str(venv)],
                       check=True, capture_output=True, timeout=15)
        vpy = venv / "bin" / "python"
        site = r.Path(subprocess.run(
            [str(vpy), "-c", "import sysconfig; print(sysconfig.get_path('purelib'))"],
            check=True, capture_output=True, text=True, timeout=10).stdout.strip())
        shutil.copytree(repo / "recap_ledger", site / "recap_ledger")
        (site / "recaps.py").write_text("raise RuntimeError('unrelated module')\n")
        (site / "csv.py").write_text("raise RuntimeError('stdlib shadowed!')\n")
        plist = subprocess.run([str(vpy), "-IB", "-m", "recap_ledger.schedule",
                                "--source", str(self.source), "--state", str(self.state),
                                "--export", "csv"],
                               capture_output=True, timeout=15)
        self.assertEqual(plist.returncode, 0, plist.stderr)
        cmd = plistlib.loads(plist.stdout)["ProgramArguments"]
        self.assertEqual(cmd[1:4], ["-IB", "-m", "recap_ledger"])
        run_res = subprocess.run(cmd, cwd=self.root, capture_output=True, timeout=15)
        self.assertIn(run_res.returncode, (0, 2), run_res.stderr)
        self.assertTrue((self.state / "exports" / "Recaps.csv").is_file())


class Scheduled(Sandbox):
    def script(self, name, *args):
        script = r.Path(r.__file__).resolve().with_name(name)
        return subprocess.run([sys.executable, "-IB", str(script), *args], cwd=self.root,
                              capture_output=True, timeout=15,
                              env={"HOME": str(self.root), "NOTION_TOKEN": "synthetic-secret"})

    def test_default_isolated(self):
        result = self.script("schedule.py")
        self.assertEqual(result.returncode, 0, result.stderr)
        spec = plistlib.loads(result.stdout)
        self.assertEqual(spec["StartInterval"], 1800)
        self.assertEqual(spec["Umask"], 0o077)
        self.assertNotIn(b"synthetic-secret", result.stdout)
        self.assertEqual(len(spec["ProgramArguments"]), 3)
        self.assertFalse((self.root / "Library").exists())

    def test_plist_roundtrip(self):
        parent = r.uuid.uuid4()
        spec = self.script("schedule.py", "--parent", parent.hex, "--state", self.state,
                           "--export", "csv", "--export", "html", "--export", "csv",
                           "--output", "private & local", "--verify", "--interval-minutes", "15",
                           "--source", self.source, "--stale-hours", "24")
        self.assertEqual(spec.returncode, 0)
        self.assertNotIn(b"synthetic-secret", spec.stdout)
        job = plistlib.loads(spec.stdout)
        self.assertEqual(job["StartInterval"], 900)
        command = job["ProgramArguments"]
        self.assertEqual(command[1], "-IB")
        parsed = r.options(command[3:])
        self.assertEqual(parsed.source, self.source)
        self.assertEqual(parsed.state, self.state)
        self.assertEqual(parsed.parent, str(parent))
        self.assertEqual(parsed.stale_hours, 24)
        self.assertTrue(parsed.verify)
        self.assertEqual(parsed.export, ["csv", "html"])
        self.assertEqual(parsed.output, self.root / "private & local")

    def test_schedule_invalid(self):
        for args in [("--interval-minutes", "0"), ("--interval-minutes", "1441"),
                     ("--search", "sensitive"), ("--verify",), ("--parent", "sensitive")]:
            result = self.script("schedule.py", *args)
            self.assertEqual(result.returncode, 2)
            self.assertFalse(result.stdout)
            self.assertNotIn(b"sensitive", result.stderr)

    def test_isolated_collector(self):
        store(self.source)
        (self.root / "notion.py").write_text("raise RuntimeError")
        result = self.script("recaps.py", "--source", self.source, "--state", self.state,
                             "--export", "jsonl", "--export", "markdown")
        self.assertIn(result.returncode, (0, 2), result.stderr)
        self.assertEqual(json.loads(result.stdout)["counts"]["updates"], 1)
        self.assertTrue((self.state / "exports" / "Recaps.md").is_file())
        self.assertFalse(list(self.root.glob("**/__pycache__")))

    def test_schedule_custom_label_and_flags(self):
        result = self.script("schedule.py", "--label", "com.example.private_recaps",
                             "--no-run-at-load", "--lock-wait", "15",
                             "--export", "json", "--export", "org")
        self.assertEqual(result.returncode, 0, result.stderr)
        spec = plistlib.loads(result.stdout)
        self.assertEqual(spec["Label"], "com.example.private_recaps")
        self.assertFalse(spec["RunAtLoad"])
        self.assertEqual(spec["Nice"], 10)
        self.assertEqual(spec["ExitTimeOut"], 30)
        parsed = r.options(spec["ProgramArguments"][3:])
        self.assertEqual(parsed.lock_wait, 15)
        self.assertEqual(parsed.export, ["json", "org"])
        bad = self.script("schedule.py", "--label", "bad/sensitive label")
        self.assertEqual(bad.returncode, 2)
        self.assertNotIn(b"sensitive", bad.stderr)
