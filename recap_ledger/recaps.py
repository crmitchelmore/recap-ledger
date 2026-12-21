"""Archive Siri Recaps privately. Export only to explicitly selected destinations."""
import argparse, base64, errno, json, os, re, signal, sqlite3, ssl, stat, subprocess, sys, tempfile, threading, time, unicodedata, uuid
from contextlib import closing
from dataclasses import dataclass
from datetime import UTC, datetime, timedelta
from pathlib import Path
from typing import Any, Iterator

# -I omits the script directory. Append checkout root AFTER stdlib so nothing shadows stdlib.
if __name__ == "__main__" and sys.flags.safe_path:
    root = str(Path(__file__).resolve().parent.parent)
    if root not in sys.path:
        sys.path.append(root)

from recap_ledger.destinations import FORMATS, LINE_ESCAPES, Adapter, FileExport
from recap_ledger.ledger import (EPOCH, INVALID, LONDON, MAX_BLOB, SEARCH_FIELDS, archive_zone,
                                 collect, decode, dump_json, initialize, is_sha256, lookup,
                                 missing_indexes, month_keys, parse_zone, records, rezone, schema,
                                 search, stats, valid_month)
from recap_ledger.notion import (Notion, NotionExport, batches, block, chunks, fingerprints,
                                 load_token, months, preflight, reconcile, rich, saved, sync)
from recap_ledger.private_io import (BIDI_CONTROL, CLOEXEC, VERSION, Problem, _StagedFile,
                                     cleanup_leftovers, directory, locked, private_dir,
                                     private_file, publish, regular, staged)

HOME = Path.home()
STATE = HOME / "Library/Application Support/RecapLedger"
SOURCE = HOME / "Library/Daemon Containers"
STORE = "AgentSessionStore.sqlite"
DEFAULT_STALE_HOURS, DEFAULT_LOCK_WAIT = 48, 0
DEFAULT_INTERVAL_MINUTES, DEFAULT_LABEL = 30, "local.recapledger"
MAX_STORE_BYTES, MAX_CONTAINERS = 2 * 1024 * 1024 * 1024, 4096
SQLITE_HEADER = b"SQLite format 3\x00"
SOURCE_COLUMNS = {
    "ZARTIFACTENTITY": {"Z_PK", "ZVERSIONNUMBER", "ZSESSION", "ZCONTENTTYPE", "ZCONTENTDATA"},
    "ZAGENTSESSIONRECORDENTITY": {"Z_PK", "ZLASTMODIFIEDDATE", "ZSOURCEBUNDLEID"},
}
LABEL_RE = re.compile(r"^[A-Za-z0-9][A-Za-z0-9._-]{0,127}$")
SAFE_STATUS_KEYS = frozenset({
    "checked", "elapsed_ms", "counts", "latest", "stale", "months", "exports", "sync", "error",
})
DIAGNOSTICS = (
    (FileNotFoundError, "Source or required file missing. Check AgentSessionKit availability"),
    (PermissionError, "Access denied. Check permissions of the scheduled host and state folder"),
    (sqlite3.Error, "SQLite failure. Check store schema, permissions and free space"),
    (subprocess.SubprocessError, "Keychain token unavailable"),
    (TimeoutError, "Operation timed out. Retry later"),
    (OSError, "I/O failure. Check physical paths, permissions and free space"),
)


@dataclass(frozen=True)
class _Mode:
    readonly: bool
    creates_state: bool
    writes_status: bool
    streams: bool
    needs_archive: bool
    cleans_leftovers: bool


def _mode(args: argparse.Namespace) -> _Mode:
    if args.search is not None or args.show is not None:
        return _Mode(True, False, False, True, True, False)
    if args.check or args.stats or args.dry_run:
        return _Mode(True, False, False, False, True, False)
    if args.backup is not None or args.compact or args.rezone is not None:
        return _Mode(False, False, False, False, True, False)
    if args.export_only:
        return _Mode(False, False, False, False, True, True)
    return _Mode(False, True, True, False, False, True)


def stamp(folder: int, name: str):
    try:
        info = os.stat(name, dir_fd=folder, follow_symlinks=False)
    except FileNotFoundError:
        return None
    regular(info)
    return info.st_dev, info.st_ino, info.st_size, info.st_mtime_ns, info.st_ctime_ns


def _copy_entry(fd: int, name: str, info, dest: Path) -> bool:
    try:
        handle = os.open(name, os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK | CLOEXEC, dir_fd=fd)
    except FileNotFoundError:
        return False  # A checkpoint can remove the WAL after the initial stat.
    with os.fdopen(handle, "rb") as src:
        current = os.fstat(handle)
        if not current.st_nlink or info[:2] != (current.st_dev, current.st_ino):
            return False
        regular(current)
        out_fd = os.open(dest, os.O_WRONLY | os.O_CREAT | os.O_TRUNC | os.O_NOFOLLOW | CLOEXEC, 0o600)
        with os.fdopen(out_fd, "wb") as out:
            # Never chase an actively growing WAL beyond the preflight size.
            remaining = info[2]
            while remaining:
                chunk = src.read(min(remaining, 1024 * 1024))
                if not chunk:
                    return False
                out.write(chunk)
                remaining -= len(chunk)
            if src.read(1):
                return False
        return dest.stat().st_size == info[2]


def copy_store(folder: Path, tmp: Path) -> bool:
    names = [STORE + suffix for suffix in ("", "-wal", "-journal")]
    for name in names:
        (tmp / name).unlink(missing_ok=True)
    with directory(folder) as fd:
        before = {name: stamp(fd, name) for name in names}
        if not before[STORE]:
            raise Problem("Store disappeared. Retry collection")
        if before[names[-1]] and before[names[-1]][2]:
            raise Problem("Source journal active, retry later")
        if sum(info[2] for info in before.values() if info) > MAX_STORE_BYTES:
            raise Problem("Source store exceeds copy size limit")
        for name, info in before.items():
            if info and not _copy_entry(fd, name, info, tmp / name):
                return False
        with directory(folder) as after_fd:
            same_dir = os.path.samestat(os.fstat(fd), os.fstat(after_fd))
        return same_dir and all(stamp(fd, n) == before[n] for n in names)


def connect(path: Path, *, readonly: bool = False) -> sqlite3.Connection:
    existed = path.exists()
    db = sqlite3.connect(path.absolute().as_uri() + ("?mode=ro" if readonly else "?mode=rwc"),
                         uri=True, timeout=5)
    try:
        if not readonly and not existed:
            os.chmod(path, 0o600)
        pragmas = ("trusted_schema=OFF", "temp_store=MEMORY", "mmap_size=0", "cell_size_check=ON",
                   "busy_timeout=5000") + (("query_only=ON",) if readonly else (
                       "foreign_keys=ON", "secure_delete=ON", "synchronous=FULL",
                       "fullfsync=ON", "checkpoint_fullfsync=ON"))
        for pragma in pragmas:
            db.execute("PRAGMA " + pragma)
        return db
    except Exception:
        db.close()
        raise


def _validate_source_schema(source: sqlite3.Connection) -> None:
    tables = {n for s, n, k, *_ in source.execute("PRAGMA table_list") if s == "main" and k == "table"}
    if not set(SOURCE_COLUMNS) <= tables or any(
            not req <= {r[1] for r in source.execute(f"PRAGMA table_info({tbl})")}
            for tbl, req in SOURCE_COLUMNS.items()):
        raise Problem("Unsupported source tables. Check store schema")


def snapshot(folder: Path, state: Path | None = None):
    # SQLite opens only the private copy. Never copy or use the original shared memory.
    with tempfile.TemporaryDirectory(dir=state or STATE, prefix=".snapshot-") as tmp:
        tmp_path = Path(tmp)
        private_dir(tmp_path, create=False)
        if not copy_store(folder, tmp_path):
            time.sleep(0.1)
            if not copy_store(folder, tmp_path):
                raise Problem("Source changed during copy, retry later")
        store_copy = tmp_path / STORE
        with store_copy.open("rb") as fh:
            if fh.read(len(SQLITE_HEADER)) != SQLITE_HEADER:
                raise Problem("Corrupt or non-SQLite source store")
        with closing(connect(store_copy, readonly=True)) as source:
            _validate_source_schema(source)
            # Keep oversized payloads and invalid SQLite text out of the Python decoder.
            yield from source.execute("""
                SELECT CASE WHEN a.ZCONTENTDATA IS NULL THEN NULL
                            WHEN typeof(a.ZCONTENTDATA)='blob' AND length(a.ZCONTENTDATA)<=?
                            THEN a.ZCONTENTDATA ELSE x'00' END,
                       CASE WHEN s.ZLASTMODIFIEDDATE IS NULL THEN 0
                            WHEN typeof(s.ZLASTMODIFIEDDATE) IN ('integer','real')
                            THEN s.ZLASTMODIFIEDDATE ELSE 'invalid' END,
                       CASE WHEN a.ZVERSIONNUMBER IS NULL THEN 0
                            WHEN typeof(a.ZVERSIONNUMBER) IN ('integer','real')
                            THEN a.ZVERSIONNUMBER ELSE 'invalid' END,
                       CASE WHEN typeof(a.Z_PK) IN ('integer','real')
                            THEN a.Z_PK ELSE 'invalid' END
                FROM ZARTIFACTENTITY a INNER JOIN ZAGENTSESSIONRECORDENTITY s
                  ON s.Z_PK=a.ZSESSION
                WHERE a.ZCONTENTTYPE=? AND s.ZSOURCEBUNDLEID=?
            """, (MAX_BLOB, "com.apple.mindpalace.capture", "com.apple.MindPalace"))


def discover(folder: Path | None, state: Path | None = None):
    explicit = folder is not None
    if explicit:
        dirs = [folder.expanduser().absolute()]
    else:
        with directory(SOURCE) as fd:
            names = sorted(os.listdir(fd))
            if len(names) > MAX_CONTAINERS:
                raise Problem("Too many source containers. Pass --source explicitly")
            dirs = []
            for name in names:
                try:
                    if stat.S_ISDIR(os.stat(name, dir_fd=fd, follow_symlinks=False).st_mode):
                        dirs.append(SOURCE / name / "Data/AgentSessionKit")
                except FileNotFoundError:
                    pass
    found = False
    denied_errno = None
    for path in dirs:
        try:
            with directory(path) as fd:
                present = stamp(fd, STORE)
        except FileNotFoundError:
            continue
        except PermissionError as exc:
            if explicit:
                raise
            if denied_errno != errno.EPERM:
                denied_errno = exc.errno or errno.EACCES
            continue
        except OSError as exc:
            if explicit or exc.errno not in (errno.ENOTDIR, errno.ELOOP):
                raise
            continue
        if present:
            found = True
            yield from snapshot(path, state)
    if not found:
        if denied_errno is not None:
            raise PermissionError(denied_errno, "Source access denied")
        raise Problem("No store found. Check source folder, Siri availability and access")


class Parser(argparse.ArgumentParser):
    def error(self, message: str):
        # argparse normally echoes raw input (possibly a token or search text).
        match = re.match(r"argument (--[a-z-]+):", message)
        reason = f"Invalid value for {match[1]}" if match else "Invalid arguments"
        self.exit(2, reason + ". See --help for options and allowed values.\n")


def path_arg(value: str) -> Path:
    if value.startswith("~") and not (value == "~" or value.startswith("~/")):
        raise ValueError
    if (not value or BIDI_CONTROL.search(value)
            or any(ord(c) < 32 or ord(c) == 127 or 0xD800 <= ord(c) <= 0xDFFF for c in value)):
        raise ValueError
    path = Path(value).expanduser().absolute()
    if ".." in path.parts:
        raise ValueError
    return path


def london_date(value: str) -> datetime:
    if not re.fullmatch(r"[0-9]{4}-[0-9]{2}-[0-9]{2}", value):
        raise ValueError
    return datetime.strptime(value, "%Y-%m-%d").replace(tzinfo=LONDON)


def month_arg(value: str) -> str:
    try:
        return valid_month(value)
    except Problem as exc:
        raise ValueError from exc


def label_arg(value: str) -> str:
    if not LABEL_RE.fullmatch(value):
        raise ValueError
    return value


def zone_arg(value: str) -> str:
    try:
        return parse_zone(value).key
    except Problem as exc:
        raise ValueError from exc


def _reserved_backup_name(path: Path) -> bool:
    folded = unicodedata.normalize("NFC", path.name).casefold()
    return folded.startswith((".recaps-", ".snapshot-"))


def _overlaps(first: Path, second: Path) -> bool:
    return first.is_relative_to(second) or second.is_relative_to(first)


def _build_parser(scheduled: bool) -> Parser:
    parser = Parser(description="Print a LaunchAgent without installing it." if scheduled else __doc__,
                    allow_abbrev=False)
    if not scheduled:
        parser.add_argument("--version", action="version",
                            version=f"RecapLedger {VERSION} (Python {sys.version.split()[0]}, SQLite {sqlite3.sqlite_version})")
    parser.add_argument("--state", type=path_arg, default=STATE, help="Private state directory")
    parser.add_argument("--source", type=path_arg, help="Physical AgentSessionKit directory")
    parser.add_argument("--stale-hours", type=int, default=DEFAULT_STALE_HOURS, help="Freshness threshold (1-8760)")
    parser.add_argument("--lock-wait", type=int, default=DEFAULT_LOCK_WAIT, help="Seconds to wait for state lock (0-60)")
    parser.add_argument("--zone", type=zone_arg, help="IANA timezone when creating a new archive (default Europe/London)")
    parser.add_argument("--parent", type=lambda v: str(uuid.UUID(v)), help="Opt in to Notion by page UUID")
    parser.add_argument("--verify", action="store_true", help="Also check unchanged Notion pages")
    parser.add_argument("--export", action="append", choices=FORMATS, default=[], help="Write a private file (repeatable)")
    parser.add_argument("--output", type=path_arg, help="Dedicated private folder (default STATE/exports)")
    if scheduled:
        parser.add_argument("--interval-minutes", type=int, default=DEFAULT_INTERVAL_MINUTES, help="Interval in minutes (1-1440)")
        parser.add_argument("--label", type=label_arg, default=DEFAULT_LABEL, help="LaunchAgent job label")
        parser.add_argument("--no-run-at-load", action="store_true", help="Do not run immediately when loaded")
        return parser
    mode = parser.add_mutually_exclusive_group()
    mode.add_argument("--export-only", action="store_true", help="Export the archive without collection")
    mode.add_argument("--search", metavar="TERM", help="Print private matches as JSON lines")
    mode.add_argument("--show", metavar="UUID", type=lambda v: uuid.UUID(v).hex, help="Print one capture by UUID")
    mode.add_argument("--check", action="store_true", help="Check archive integrity offline")
    mode.add_argument("--stats", action="store_true", help="Print non-sensitive archive summary offline")
    mode.add_argument("--doctor", action="store_true", help="Check environment and state permissions offline")
    mode.add_argument("--compact", action="store_true", help="Verify, clean leftovers and VACUUM archive")
    mode.add_argument("--backup", metavar="FILE", type=path_arg, help="Write online SQLite backup to a new file")
    mode.add_argument("--rezone", metavar="IANA", type=zone_arg, help="Change archive timezone and recompute months")
    parser.add_argument("--dry-run", action="store_true", help="Preview export changes without writing destinations")
    parser.add_argument("--since", type=london_date, help="Search from date YYYY-MM-DD in archive timezone")
    parser.add_argument("--until", type=london_date, help="Search before date YYYY-MM-DD in archive timezone")
    parser.add_argument("--month", type=month_arg, help="Search within archive month YYYY-MM")
    parser.add_argument("--field", choices=SEARCH_FIELDS, default="all", help="Limit search field")
    parser.add_argument("--oldest-first", action="store_true", help="Return search matches oldest first")
    parser.add_argument("--limit", type=int, help="Maximum search results")
    return parser


def _validate_options(parser: Parser, args: argparse.Namespace, scheduled: bool) -> argparse.Namespace:
    def reject(cond: bool, msg: str) -> None:
        if cond:
            parser.exit(2, msg + "\n")
    src = args.source or SOURCE
    args.export = list(dict.fromkeys(args.export))
    selected = bool(args.parent or args.export)
    reject(not 1 <= args.stale_hours <= 8760, "--stale-hours must be between 1 and 8760.")
    reject(not 0 <= args.lock_wait <= 60, "--lock-wait must be between 0 and 60.")
    reject(args.state == Path(args.state.anchor), "--state must not be the filesystem root.")
    reject(bool(args.output) and (not args.export or args.output in (args.state, Path(args.output.anchor))
                                  or args.state.is_relative_to(args.output) or _overlaps(args.output, src)),
           "--output needs a file export and a dedicated folder outside the source.")
    reject(args.verify and not args.parent, "--verify needs --parent.")
    reject(_overlaps(args.state, src), "Keep --state outside the source.")
    if scheduled:
        reject(not 1 <= args.interval_minutes <= 1440, "--interval-minutes must be between 1 and 1440.")
        return args
    reject(args.limit is not None and args.limit < 1, "--limit must be positive.")
    search_opts = any(x is not None for x in (args.since, args.until, args.month, args.limit)) or args.field != "all" or args.oldest_first
    reject(search_opts and args.search is None, "Search filters, ordering and result limits require --search.")
    reject(args.month is not None and (args.since is not None or args.until is not None), "--month cannot be combined with --since or --until.")
    reject(bool(args.since and args.until and args.since >= args.until), "--since must precede --until.")
    reject(args.dry_run and (not args.export_only or not selected), "--dry-run requires --export-only and at least one export destination.")
    reject(args.export_only and (not selected or bool(args.source) or args.zone is not None),
           "--export-only needs a destination and excludes --source and --zone.")
    non_collect = any((args.check, args.search is not None, args.show is not None, args.stats,
                       args.doctor, args.compact, args.backup is not None, args.rezone is not None))
    reject(non_collect and (selected or (bool(args.source) and not args.doctor) or args.zone is not None),
           "Read-only and maintenance modes exclude export, source and --zone options.")
    reject(args.backup is not None and (args.backup == Path(args.backup.anchor)
                                        or args.backup.is_relative_to(args.state)
                                        or _reserved_backup_name(args.backup)
                                        or _overlaps(args.backup, src)),
           "--backup needs a new private file outside state, source and reserved staging names.")
    return args


def options(argv=None, *, scheduled: bool = False) -> argparse.Namespace:
    parser = _build_parser(scheduled)
    return _validate_options(parser, parser.parse_args(argv), scheduled)


def check_archive(db: sqlite3.Connection, version: int) -> dict[str, Any]:
    if db.execute("PRAGMA integrity_check").fetchall() != [("ok",)]:
        raise Problem("Archive integrity check failed")
    if not version:
        raise Problem("Legacy archive. Run collection to upgrade before checking")
    if missing_indexes(db):
        raise Problem("Missing archive indexes. Restore or rebuild archive")
    try:
        total = sum(1 for _ in records(db))
        health_rows = db.execute("SELECT blocked FROM health").fetchall()
        if len(health_rows) != 1 or health_rows[0] not in ((0,), (1,)):
            raise Problem("Invalid archive health marker")
        pending_files = pending_months = 0
        for key, verified, pending in db.execute("SELECT * FROM file_exports"):
            hashes = [key] + [h for h in (verified, pending) if h is not None]
            if len(hashes) < 2 or not all(is_sha256(h) for h in hashes):
                raise Problem("Damaged file export receipt")
            pending_files += pending is not None
        for parent, month in db.execute("SELECT parent,month FROM exports"):
            if (plan := saved(db, parent, month)[2]) is not None:
                preflight(plan)
                pending_months += 1
        months_list = month_keys(db)
    except INVALID as exc:
        raise Problem("Invalid archive record or export plan") from exc
    return dict(integrity="ok", schema_version=version, zone=archive_zone(db).key, captures=total,
                months=len(months_list), blocked=bool(health_rows[0][0]),
                pending_files=pending_files, pending_months=pending_months)


def backup_archive(db: sqlite3.Connection, target: Path) -> dict[str, Any]:
    private_dir(target.parent)
    if private_file(target) is not None or target.exists() or target.is_symlink():
        raise Problem("Backup destination already exists. Choose a new file")
    with staged(target) as out:
        out.close()
        with directory(target.parent) as live_fd:
            if not os.path.samestat(os.fstat(out._dir_fd), os.fstat(live_fd)):
                raise Problem("Destination directory changed before publication")
        with closing(sqlite3.connect(out.name)) as dest_db:
            db.backup(dest_db)
            if dest_db.execute("PRAGMA integrity_check").fetchall() != [("ok",)]:
                raise Problem("Backup integrity check failed")
        fd = os.open(out._basename, os.O_RDWR | os.O_NOFOLLOW | CLOEXEC, dir_fd=out._dir_fd)
        with _StagedFile(os.fdopen(fd, "rb+"), out.name, out._basename, out._dir_fd) as synced:
            publish(synced, target, replace=False)
    info = private_file(target)
    return dict(backup="ok", bytes=info.st_size if info else target.stat().st_size)


def compact_archive(db: sqlite3.Connection, state: Path, path: Path) -> dict[str, Any]:
    check_archive(db, schema(db))
    removed, before = cleanup_leftovers(state), path.stat().st_size
    for sql in ("PRAGMA wal_checkpoint(TRUNCATE)", "VACUUM", "PRAGMA optimize"):
        db.execute(sql)
    return dict(compacted=True, before_bytes=before, after_bytes=path.stat().st_size, leftovers_removed=removed)


def _check_archive_health(state: Path, report: dict[str, Any], issues: list[str]) -> None:
    path = state / "archive.sqlite3"
    try:
        for suffix in ("-wal", "-shm", "-journal"):
            private_file(path.with_name(path.name + suffix))
        info = private_file(path)
    except Exception as exc:
        issues.append(diagnostic(exc))
        return
    if info is None:
        return
    report["archive_exists"] = True
    try:
        with closing(connect(path, readonly=True)) as db:
            ver = schema(db)
            report["archive_version"] = ver
            if ver:
                report["archive_zone"] = archive_zone(db).key
                report["missing_indexes"] = missing_indexes(db)
                chk = check_archive(db, ver)
                report["integrity"], report["blocked"] = chk["integrity"], chk["blocked"]
                if chk["blocked"]:
                    issues.append("Unsupported captures. Export paused until a clean collection")
            else:
                ok = db.execute("PRAGMA integrity_check").fetchall() == [("ok",)]
                report["integrity"] = "ok" if ok else "failed"
                if not ok:
                    issues.append("Archive integrity check failed")
    except sqlite3.Error as exc:
        if getattr(exc, "sqlite_errorname", "") == "SQLITE_READONLY_ROLLBACK":
            report["interrupted_write"] = True
        issues.append(diagnostic(exc))
    except Exception as exc:
        issues.append(diagnostic(exc))


def _check_source_access(folder: Path, issues: list[str]) -> str:
    try:
        with directory(folder) as fd:
            os.listdir(fd)
        return "ok"
    except FileNotFoundError:
        return "missing"
    except PermissionError as exc:
        if exc.errno == errno.EPERM:
            issues.append(diagnostic(exc))
            return "full_disk_access_required"
        issues.append(diagnostic(exc))
        return "denied"
    except Exception as exc:
        issues.append(diagnostic(exc))
        return "error"


def _tls_ca_available() -> bool:
    paths = ssl.get_default_verify_paths()
    candidates = [paths.cafile, paths.capath, paths.openssl_cafile, paths.openssl_capath]
    return any(p and Path(p).exists() for p in candidates)


def _probe_london_tz(tz) -> bool:
    try:
        winter = datetime(2026, 1, 15, 12, 0, tzinfo=tz)
        summer = datetime(2026, 7, 15, 12, 0, tzinfo=tz)
        fold0 = datetime(2026, 10, 25, 1, 30, fold=0, tzinfo=tz)
        fold1 = datetime(2026, 10, 25, 1, 30, fold=1, tzinfo=tz)
        rt0 = datetime(2026, 10, 25, 0, 30, tzinfo=UTC).astimezone(tz)
        rt1 = datetime(2026, 10, 25, 1, 30, tzinfo=UTC).astimezone(tz)
        return (winter.utcoffset() == timedelta(0)
                and summer.utcoffset() == timedelta(hours=1)
                and fold0.utcoffset() == timedelta(hours=1)
                and fold1.utcoffset() == timedelta(0)
                and rt0.utcoffset() == timedelta(hours=1)
                and rt1.utcoffset() == timedelta(0)
                and (rt0.hour, rt0.minute, rt0.fold) == (1, 30, 0)
                and (rt1.hour, rt1.minute, rt1.fold) == (1, 30, 1))
    except Exception:
        return False


def doctor_report(args: argparse.Namespace) -> dict[str, Any]:
    issues: list[str] = []
    if sys.version_info < (3, 11):
        issues.append("Python 3.11+ is required")
    if sqlite3.sqlite_version_info < (3, 37, 0):
        issues.append("SQLite 3.37+ is required")
    london_ok = _probe_london_tz(LONDON)
    if not london_ok:
        issues.append("Europe/London timezone data is unavailable or outdated")
    tls_ok = _tls_ca_available()
    if not tls_ok:
        issues.append("System TLS CA certificates not found")
    report: dict[str, Any] = {
        "version": VERSION, "python": sys.version.split()[0], "sqlite": sqlite3.sqlite_version,
        "london_tz": london_ok, "tls_ca_available": tls_ok,
        "source_access": _check_source_access(args.source or SOURCE, issues),
        "state_exists": False, "state_private": False, "archive_exists": False,
        "archive_version": None, "archive_zone": None, "integrity": None,
        "interrupted_write": False, "missing_indexes": [], "blocked": None,
    }
    try:
        private_dir(args.state, create=False)
        report["state_exists"] = report["state_private"] = True
    except FileNotFoundError:
        issues.append("State directory does not exist yet")
    except Exception as exc:
        report["state_exists"] = True
        issues.append(diagnostic(exc))
    if report["state_private"]:
        _check_archive_health(args.state, report, issues)
    report["issues"], report["ok"] = issues, not issues
    return report


def export_notion(db: sqlite3.Connection, parent: str, verify: bool, *, dry_run: bool = False) -> dict[str, Any]:
    return NotionExport(parent, verify, client_factory=lambda t: Notion(t))(db, dry_run=dry_run)


def adapters(args: argparse.Namespace) -> Iterator[tuple[str, Adapter]]:
    folder, seen_paths, items = args.output or args.state / "exports", set(), []
    for name in args.export:
        suffix, render = FORMATS[name]
        dest = folder / ("Recaps." + suffix)
        if dest in seen_paths:
            raise Problem("Duplicate export destination filename")
        seen_paths.add(dest)
        items.append((name, FileExport(dest, render)))
    if args.parent:
        items.append(("notion", NotionExport(args.parent, args.verify, client_factory=lambda t: Notion(t))))
    return iter(items)


def export_all(db: sqlite3.Connection, targets: Iterator[tuple[str, Adapter]],
               status: dict[str, Any], *, dry_run: bool = False) -> None:
    results = status["exports"] = {}
    for name, export in targets:
        try:
            results[name] = dict(ok=True, **export(db, dry_run=dry_run))
        except Exception as error:
            db.rollback()
            results[name] = dict(ok=False, error=diagnostic(error))
        if name == "notion":
            status["sync"] = ("dry_run" if dry_run else "complete") if results[name]["ok"] else "pending"
    if any(not r["ok"] for r in results.values()):
        raise Problem("One or more exports failed. Check destination results")


def _run_readonly(db: sqlite3.Connection, args: argparse.Namespace, status: dict[str, Any]) -> None:
    version = schema(db)
    if args.check:
        status.update(check_archive(db, version))
    elif args.stats:
        status.update(stats(db, version))
    elif args.show is not None:
        if (found := lookup(db, args.show)) is None:
            raise Problem("Capture not found")
        print(dump_json(found, escape_lines=True))
    else:
        zone = archive_zone(db)
        since = args.since.replace(tzinfo=zone) if args.since else None
        until = args.until.replace(tzinfo=zone) if args.until else None
        for result in search(db, args.search, since, until, args.limit,
                             month=args.month, field=args.field,
                             oldest_first=args.oldest_first, tz=zone):
            print(dump_json(result, escape_lines=True))


def run(args: argparse.Namespace, status: dict[str, Any]) -> None:
    mode, path = _mode(args), args.state / "archive.sqlite3"
    for suffix in ("-wal", "-shm", "-journal"):
        private_file(path.with_name(path.name + suffix))
    if not private_file(path) and mode.needs_archive:
        raise Problem("No archive. Collect successfully first")
    if mode.cleans_leftovers:
        cleanup_leftovers(args.state)
    with closing(connect(path, readonly=mode.readonly or args.backup is not None)) as db:
        if args.dry_run:
            if not schema(db):
                raise Problem("Legacy archive. Run collection to upgrade before exporting")
            status["months"] = month_keys(db)
            if db.execute("SELECT blocked FROM health WHERE id=1").fetchone() != (0,):
                raise Problem("Unsupported captures. Export paused until a clean collection")
            export_all(db, adapters(args), status, dry_run=True)
        elif mode.readonly:
            _run_readonly(db, args, status)
        elif args.backup is not None:
            schema(db)
            status.update(backup_archive(db, args.backup))
        elif args.rezone is not None:
            status.update(rezone(db, args.rezone))
        else:
            initialize(db, zone=args.zone)
            if args.compact:
                status.update(compact_archive(db, args.state, path))
                return
            if not args.export_only:
                status.update(collect(db, discover(args.source, args.state), datetime.now(UTC), args.stale_hours))
            status["months"] = month_keys(db)
            if db.execute("SELECT blocked FROM health WHERE id=1").fetchone() != (0,):
                raise Problem("Unsupported captures. Export paused until a clean collection")
            if args.export or args.parent:
                export_all(db, adapters(args), status)


def diagnostic(error: BaseException) -> str:
    if isinstance(error, Problem):
        return str(error)
    if isinstance(error, sqlite3.Error) and getattr(error, "sqlite_errorname", "") == "SQLITE_READONLY_ROLLBACK":
        return "Interrupted archive write. Run a collection to recover"
    if isinstance(error, PermissionError) and error.errno == errno.EPERM:
        return "Operation denied. Check permissions and Full Disk Access for the running application"
    for exc_type, message in DIAGNOSTICS:
        if isinstance(error, exc_type):
            return message
    return "Unexpected failure. Check configuration and archive integrity"


def execute(args: argparse.Namespace) -> int:
    mode, started = _mode(args), time.monotonic()
    if mode.writes_status:
        private_file(args.state / "status.json")
    status: dict[str, Any] = {"checked": datetime.now(UTC).isoformat()}
    try:
        run(args, status)
    except BrokenPipeError:
        return 0
    except Exception as error:
        status["error"] = diagnostic(error)
    if mode.streams:
        if "error" in status:
            print(status["error"], file=sys.stderr)
    else:
        status["elapsed_ms"] = round((time.monotonic() - started) * 1000)
        report = json.dumps({k: v for k, v in status.items() if k in SAFE_STATUS_KEYS}
                            if mode.writes_status else status)
        if mode.writes_status:
            path = args.state / "status.json"
            private_file(path)
            with staged(path) as out:
                out.write(report.encode())
                publish(out, path)
        try:
            print(report)
        except BrokenPipeError:
            return 0
    return 1 if "error" in status else 2 if status.get("stale") else 0


def _install_sigterm():
    if hasattr(signal, "SIGTERM") and threading.current_thread() is threading.main_thread():
        return signal.signal(signal.SIGTERM, lambda *_: sys.exit(143))
    return None


def main(argv=None) -> int:
    args = options(argv)
    if args.doctor:
        started = time.monotonic()
        report = doctor_report(args)
        report.update(checked=datetime.now(UTC).isoformat(),
                      elapsed_ms=round((time.monotonic() - started) * 1000))
        try:
            print(json.dumps(report))
        except BrokenPipeError:
            return 0
        return 0 if report["ok"] else 1
    mode, mask = _mode(args), os.umask(0o077)
    prev_sigterm = _install_sigterm()
    try:
        private_dir(args.state, create=mode.creates_state)
        with locked(args.state, shared=mode.readonly, wait=args.lock_wait):
            return execute(args)
    except BlockingIOError:
        print("Collection already running", file=sys.stderr)
    except BrokenPipeError:
        return 0
    except Exception as error:
        print(diagnostic(error), file=sys.stderr)
    finally:
        if prev_sigterm is not None:
            signal.signal(signal.SIGTERM, prev_sigterm)
        os.umask(mask)
    return 1


if __name__ == "__main__":
    sys.exit(main())
