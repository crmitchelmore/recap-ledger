"""Capture validation, archive migrations, search and shared projections."""
import base64, json, math, re, unicodedata, uuid
from collections import Counter
from dataclasses import dataclass
from datetime import UTC, datetime, timedelta
from typing import Any, Iterator
from zoneinfo import ZoneInfo, ZoneInfoNotFoundError

from recap_ledger.private_io import BIDI_CONTROL, Problem

LONDON = ZoneInfo("Europe/London")
EPOCH = datetime(2001, 1, 1, tzinfo=UTC)
MAX_BLOB = 8 * 1024 * 1024
MAX_SECTIONS = 256
MAX_POINTS = 2048
MAX_FIELD_CHARS = 100_000
MAX_TOTAL_CHARS = 500_000
INVALID = (ValueError, TypeError, IndexError, KeyError, OverflowError, RecursionError)
# Reject C0 controls (except tab/LF/CR), DEL, and C1 controls (except NEL U+0085).
CONTROL = re.compile(r"[\x00-\x08\x0b\x0c\x0e-\x1f\x7f\x80-\x84\x86-\x9f]")
VISUAL_BIDI = re.compile(r"[\u061c\u200e\u200f\u202a-\u202e\u2066-\u2069]")
SEARCH_FIELDS = ("all", "title", "summary", "points")
SHA256_RE = re.compile(r"[0-9a-f]{64}")
NOTION_ID_RE = re.compile(r"[a-zA-Z0-9-]{1,64}")
ZONE_RE = re.compile(r"^[A-Za-z0-9_+./-]{1,128}$")
LINE_ESCAPES = {code: f"\\u{code:04x}" for code in (0x85, 0x2028, 0x2029)}

__all__ = [
    "EPOCH", "INVALID", "LINE_ESCAPES", "LONDON", "MAX_BLOB", "MAX_FIELD_CHARS",
    "MAX_POINTS", "MAX_SECTIONS", "MAX_TOTAL_CHARS", "Record", "SEARCH_FIELDS",
    "VISUAL_BIDI", "archive_zone", "collect", "decode", "dump_json", "initialize",
    "is_notion_id", "is_sha256", "lookup", "missing_indexes", "month_keys", "number",
    "parse_zone", "rank", "record", "records", "rezone", "sanitize_visual", "schema",
    "search", "stats", "strict_json", "text", "valid_month", "validate",
]


def parse_zone(name: Any) -> ZoneInfo:
    if (not isinstance(name, str) or not ZONE_RE.fullmatch(name)
            or ".." in name or name.startswith("/") or BIDI_CONTROL.search(name)):
        raise Problem("Invalid IANA timezone")
    try:
        tz = ZoneInfo(name)
    except (ZoneInfoNotFoundError, ValueError, KeyError) as exc:
        raise Problem("Invalid IANA timezone") from exc
    return tz


def strict_json(raw: str | bytes) -> Any:
    def reject(value: str) -> None:
        raise ValueError(f"Unsupported JSON constant: {value}")
    return json.loads(raw, parse_constant=reject)


def dump_json(obj: Any, *, escape_lines: bool = False) -> str:
    encoded = json.dumps(obj, ensure_ascii=False, allow_nan=False, separators=(",", ":"))
    return encoded.translate(LINE_ESCAPES) if escape_lines else encoded


def is_sha256(value: Any) -> bool:
    return isinstance(value, str) and bool(SHA256_RE.fullmatch(value))


def is_notion_id(value: Any) -> bool:
    return isinstance(value, str) and bool(NOTION_ID_RE.fullmatch(value))


def number(value: Any) -> int | float:
    if type(value) not in (float, int) or not math.isfinite(value):
        raise ValueError
    return 0.0 if value == 0 and isinstance(value, float) else value


def text(value: Any) -> str:
    if not isinstance(value, str) or CONTROL.search(value):
        raise ValueError
    value.encode()
    return value


def sanitize_visual(value: str) -> str:
    """Replace directional-formatting controls so visual exports cannot spoof display order."""
    return VISUAL_BIDI.sub("\ufffd", value)


def validate(body: Any, start: datetime, tz: ZoneInfo = LONDON) -> None:
    if not isinstance(body, dict) or body.keys() != {"title", "summary", "duration", "sections", "points"}:
        raise ValueError
    total_chars = 0

    def check_str(value: Any) -> None:
        nonlocal total_chars
        s = text(value)
        if len(s) > MAX_FIELD_CHARS:
            raise ValueError
        total_chars += len(s)
        if total_chars > MAX_TOTAL_CHARS:
            raise ValueError

    check_str(body["title"])
    check_str(body["summary"])
    duration = number(body["duration"])
    if duration < 0:
        raise ValueError
    (start + timedelta(seconds=duration)).astimezone(tz)  # Event end must be representable.
    sections, flat_points = body["sections"], body["points"]
    if not isinstance(sections, list) or not isinstance(flat_points, list):
        raise ValueError
    if len(sections) > MAX_SECTIONS:
        raise ValueError
    total_points = len(flat_points)
    if total_points > MAX_POINTS:
        raise ValueError
    for section in sections:
        if not isinstance(section, list) or len(section) != 2 or not isinstance(section[1], list):
            raise ValueError
        check_str(section[0])
        total_points += len(section[1])
        if total_points > MAX_POINTS:
            raise ValueError
        for point in section[1]:
            check_str(point)
    for point in flat_points:
        check_str(point)


def rank(modified: Any, version: Any, artifact: Any) -> tuple[float, int, int]:
    mod = number(modified)
    EPOCH + timedelta(seconds=mod)
    ints = []
    for n in (version, artifact):
        if type(n) is float and n.is_integer():
            n = int(n)
        if type(n) is not int or not -(2**63) <= n < 2**63:
            raise ValueError
        ints.append(n)
    return (0.0 if mod == 0 else float(mod), ints[0], ints[1])


def decode(blob: Any, tz: ZoneInfo = LONDON) -> tuple[str, str, str] | None:
    if not isinstance(blob, bytes) or not 0 < len(blob) <= MAX_BLOB or blob[0] != 1:
        raise ValueError
    outer = strict_json(blob[1:])
    if not isinstance(outer, dict) or not isinstance(outer.get("data"), dict):
        raise ValueError
    encoded = outer["data"]["_0"]
    if not isinstance(encoded, str):
        raise ValueError
    obj = strict_json(base64.b64decode(encoded, validate=True))
    if not isinstance(obj, dict):
        raise ValueError
    if text(obj["resultType"]) != "success":
        return None
    identifier = uuid.UUID(text(obj["identifier"])).hex
    interval = obj["captureInterval"]
    if not isinstance(interval, dict):
        raise ValueError
    start = EPOCH + timedelta(seconds=number(interval["start"]))
    start.astimezone(tz)
    groups = obj.get("keypointSections", [])
    if not isinstance(groups, list) or not all(isinstance(g, dict) for g in groups):
        raise ValueError
    body = dict(title=obj["title"], summary=obj["summary"], duration=number(interval["duration"]),
                sections=[[g["title"], g["keyPoints"]] for g in groups],
                points=obj.get("keypoints", []))
    validate(body, start, tz)
    return identifier, start.isoformat(), json.dumps(body, ensure_ascii=False, allow_nan=False)


@dataclass(frozen=True)
class Record:
    id: str
    start: datetime
    body: dict[str, Any]
    modified: float
    sequence: int
    zone: ZoneInfo = LONDON

    @property
    def local(self) -> datetime:
        return self.start.astimezone(self.zone)

    @property
    def day(self) -> str:
        return self.local.date().isoformat()

    def to_dict(self) -> dict[str, Any]:
        body = dict(self.body, duration=0 if self.body["duration"] == 0 else self.body["duration"])
        return dict(id=self.id, start=self.start.isoformat(), local_start=self.local.isoformat(),
                    sequence=self.sequence, **body)

    def details(self) -> Iterator[tuple[str, str]]:
        """Keep section order. Suppress repeats from the flat fallback list."""
        yield "paragraph", self.body["summary"]
        included = set()
        for label, points in self.body["sections"]:
            yield "heading_3", label
            for point in points:
                included.add(point)
                yield "bulleted_list_item", point
        for point in self.body["points"]:
            if point not in included:
                included.add(point)
                yield "bulleted_list_item", point


def record(key: Any, started: str, raw: str, modified: Any, version: Any,
           artifact: Any, sequence: Any, month: str | None = None,
           tz: ZoneInfo = LONDON) -> Record:
    start = datetime.fromisoformat(started)
    if start.tzinfo != UTC or start.isoformat() != started or uuid.UUID(text(key)).hex != key:
        raise ValueError
    body = strict_json(raw)
    mod, _, _ = rank(modified, version, artifact)
    validate(body, start, tz)
    if type(sequence) is not int or sequence < 0:
        raise ValueError
    item = Record(key, start, body, mod, sequence, tz)
    if month is not None and month != item.day[:7]:
        raise ValueError
    return item


def archive_zone(db) -> ZoneInfo:
    if _schema_version(db) < 2:
        return LONDON
    row = db.execute("SELECT value FROM meta WHERE key='zone'").fetchone()
    if not row:
        raise Problem("Invalid archive timezone")
    return parse_zone(row[0])


def records(db, month: str | None = None, *, tz: ZoneInfo | None = None) -> Iterator[Record]:
    if month is not None:
        valid_month(month)
    zone = tz or archive_zone(db)
    sql = "SELECT id,started,body,modified,version,artifact,sequence,month FROM captures"
    sql += (" WHERE month=?" if month is not None else "") + " ORDER BY started,id"
    for row in db.execute(sql, (month,) if month is not None else ()):
        yield record(*row, tz=zone)


def valid_month(month: Any) -> str:
    if not isinstance(month, str) or not re.fullmatch(r"[0-9]{4}-(0[1-9]|1[0-2])", month):
        raise Problem("Invalid archive month")
    return month


def month_keys(db) -> list[str]:
    return [valid_month(m) for m, in db.execute("SELECT DISTINCT month FROM captures ORDER BY month")]


EXPECTED_INDEXES = {
    "chronological": ["started", "id"],
    "by_month": ["month", "started", "id"],
}


def missing_indexes(db) -> list[str]:
    valid = set()
    for _, name, unique, origin, partial in db.execute("PRAGMA index_list(captures)"):
        if name not in EXPECTED_INDEXES or unique != 0 or origin != "c" or partial != 0:
            continue
        cols = [row[2] for row in sorted(db.execute(f"PRAGMA index_info({name})"), key=lambda r: r[0])]
        if cols == EXPECTED_INDEXES[name]:
            valid.add(name)
    return sorted(set(EXPECTED_INDEXES) - valid)


def _schema_version(db) -> int:
    return db.execute("PRAGMA user_version").fetchone()[0]


def _capture_columns(version: int, *, full: bool = False) -> str:
    tail = "sequence,month" if version >= 1 else "0,NULL"
    return f"id,started,body,modified,version,artifact,{tail}" if full else (
        "id,started,body,sequence,month" if version >= 1 else "id,started,body,0,NULL")


EXPECTED_COLUMNS_V0 = {
    "captures": [
        ("id", "TEXT", 0, None, 1),
        ("started", "TEXT", 0, None, 0),
        ("body", "TEXT", 0, None, 0),
        ("modified", "REAL", 0, None, 0),
        ("version", "INTEGER", 0, None, 0),
        ("artifact", "INTEGER", 0, None, 0),
    ],
    "exports": [
        ("parent", "TEXT", 0, None, 1),
        ("month", "TEXT", 0, None, 2),
        ("page", "TEXT", 0, None, 0),
        ("verified", "TEXT", 0, None, 0),
        ("pending", "TEXT", 0, None, 0),
    ],
}
EXPECTED_COLUMNS_V1 = {
    "captures": EXPECTED_COLUMNS_V0["captures"] + [
        ("month", "TEXT", 1, "''", 0),
        ("sequence", "INTEGER", 1, "0", 0),
    ],
    "exports": EXPECTED_COLUMNS_V0["exports"],
    "file_exports": [
        ("destination", "TEXT", 0, None, 1),
        ("verified", "TEXT", 0, None, 0),
        ("pending", "TEXT", 0, None, 0),
    ],
    "health": [
        ("id", "INTEGER", 0, None, 1),
        ("blocked", "INTEGER", 0, None, 0),
    ],
}


EXPECTED_COLUMNS_V2 = {
    **EXPECTED_COLUMNS_V1,
    "meta": [
        ("key", "TEXT", 0, None, 1),
        ("value", "TEXT", 0, None, 0),
    ],
}


def schema(db, writable: bool = False) -> int | None:
    """Refuse unknown layouts before changing files. Version 0 is the original archive."""
    version = _schema_version(db)
    if version not in (0, 1, 2):
        raise Problem("Unsupported archive version. Check the installed script")
    expected_tables = (EXPECTED_COLUMNS_V2 if version == 2
                       else EXPECTED_COLUMNS_V1 if version == 1 else EXPECTED_COLUMNS_V0)
    # Ignore SQLite internal tables such as sqlite_stat1/sqlite_stat4 created by PRAGMA optimize.
    layout = set(db.execute(
        "SELECT name,type FROM sqlite_schema WHERE type!='index' AND name NOT GLOB 'sqlite_*'"))
    if not layout and not version and writable:
        return None
    if layout != {(name, "table") for name in expected_tables}:
        raise Problem("Unexpected archive layout. Check the state directory")
    for table, expected in expected_tables.items():
        actual = [(r[1], (r[2] or "").upper(), r[3], r[4], r[5])
                  for r in db.execute(f"PRAGMA table_info({table})")]
        if actual != expected:
            raise Problem("Unexpected archive columns or keys")
    return version


def _validate_legacy_exports(db) -> None:
    for parent, month, page, verified, pending in db.execute(
            "SELECT parent,month,page,verified,pending FROM exports"):
        valid_month(month)
        if not (is_notion_id(parent) and is_notion_id(page)):
            raise ValueError
        hashes = strict_json(verified)
        if not isinstance(hashes, list) or not all(is_sha256(h) for h in hashes):
            raise ValueError
        if pending is not None and not isinstance(strict_json(pending), list):
            raise ValueError


def initialize(db, *, zone: str | ZoneInfo | None = None) -> None:
    requested = parse_zone(zone) if isinstance(zone, str) else zone
    version = schema(db, writable=True)
    if version == 2:
        current = archive_zone(db)
        if requested is not None and requested.key != current.key:
            raise Problem("Archive timezone mismatch. Use --rezone to change timezone")
        return
    if version in (0, 1) and requested is not None and requested.key != LONDON.key:
        raise Problem("Archive timezone mismatch. Use --rezone to change timezone")
    target_tz = requested or LONDON
    with db:
        db.execute("BEGIN IMMEDIATE")
        if version is None:
            db.execute("CREATE TABLE captures(id TEXT PRIMARY KEY,started TEXT,body TEXT,"
                       "modified REAL,version INTEGER,artifact INTEGER)")
            db.execute("CREATE TABLE exports(parent TEXT,month TEXT,page TEXT,verified TEXT,"
                       "pending TEXT,PRIMARY KEY(parent,month))")
        if version in (None, 0):
            db.execute("ALTER TABLE captures ADD COLUMN month TEXT NOT NULL DEFAULT ''")
            db.execute("ALTER TABLE captures ADD COLUMN sequence INTEGER NOT NULL DEFAULT 0")
            try:
                for row in db.execute("SELECT id,started,body,modified,version,artifact FROM captures"):
                    item = record(*row, 0, tz=target_tz)
                    db.execute("UPDATE captures SET month=? WHERE id=?", (item.day[:7], item.id))
                _validate_legacy_exports(db)
            except (*INVALID, Problem) as exc:
                raise Problem("Invalid legacy record. Migration rolled back") from exc
            db.execute("CREATE INDEX chronological ON captures(started,id)")
            db.execute("CREATE INDEX by_month ON captures(month,started,id)")
            db.execute("CREATE TABLE file_exports(destination TEXT PRIMARY KEY,verified TEXT,pending TEXT)")
            db.execute("CREATE TABLE health(id INTEGER PRIMARY KEY CHECK(id=1), blocked INTEGER)")
            db.execute("INSERT INTO health VALUES (1,0)")
        db.execute("CREATE TABLE meta(key TEXT PRIMARY KEY,value TEXT)")
        db.execute("INSERT INTO meta VALUES ('zone',?)", (target_tz.key,))
        db.execute("PRAGMA user_version=2")


def rezone(db, target: str | ZoneInfo) -> dict[str, Any]:
    tz = parse_zone(target) if isinstance(target, str) else target
    initialize(db)
    previous = archive_zone(db)
    moved = 0
    with db:
        db.execute("BEGIN IMMEDIATE")
        db.execute("INSERT OR REPLACE INTO meta VALUES ('zone',?)", (tz.key,))
        try:
            for row in db.execute("SELECT id,started,body,modified,version,artifact,sequence,month FROM captures"):
                old_month = row[7]
                item = record(*row[:7], tz=tz)
                new_month = item.day[:7]
                if new_month != old_month:
                    db.execute("UPDATE captures SET month=? WHERE id=?", (new_month, item.id))
                    moved += 1
        except INVALID as exc:
            raise Problem("Invalid archive record") from exc
    return dict(rezoned=True, previous_zone=previous.key, zone=tz.key, moved=moved)


def collect(db, rows, now: datetime, stale_hours: int = 48, *, tz: ZoneInfo | None = None) -> dict[str, Any]:
    zone = tz or archive_zone(db)
    counts: Counter[str] = Counter()
    latest = latest_dt = None
    with db:
        for blob, modified, version, artifact in rows:
            counts["seen"] += 1
            if blob is None or blob == b"":
                counts["pending"] += 1
                continue
            try:
                mod, ver, art = rank(modified, version, artifact)
                item = decode(blob, zone)
            except INVALID:
                counts["invalid"] += 1
                continue
            if not item:
                counts["unsuccessful"] += 1
                continue
            counts["successful"] += 1
            dt = datetime.fromisoformat(item[1])
            if latest_dt is None or dt > latest_dt:
                latest_dt, latest = dt, item[1]
            month = dt.astimezone(zone).date().isoformat()[:7]
            counts["updates"] += db.execute("""
                INSERT INTO captures(id,started,body,modified,version,artifact,month)
                VALUES(?,?,?,?,?,?,?)
                ON CONFLICT(id) DO UPDATE SET
                  started=excluded.started, body=excluded.body, month=excluded.month,
                  modified=excluded.modified, version=excluded.version,
                  artifact=excluded.artifact, sequence=sequence+1
                WHERE (modified,version,artifact) <
                      (excluded.modified,excluded.version,excluded.artifact)
            """, (*item, mod, ver, art, month)).rowcount
        db.execute("UPDATE health SET blocked=? WHERE id=1", (int(bool(counts["invalid"])),))
    return dict(counts=counts, latest=latest,
                stale=latest_dt is None or now - latest_dt > timedelta(hours=stale_hours))


def _fold(value: str) -> str:
    return unicodedata.normalize("NFC", value).casefold()


def _parse_row(key: str, started: str, raw: str, seq: int,
               month: str | None = None, tz: ZoneInfo = LONDON) -> Record:
    try:
        start = datetime.fromisoformat(started)
        data = strict_json(raw)
        validate(data, start, tz)
    except INVALID as exc:
        raise Problem("Invalid archive record") from exc
    item = Record(key, start, data, 0.0, seq, tz)
    if month is not None and month != item.day[:7]:
        raise Problem("Invalid archive record")
    return item


def _searchable_parts(item: Record, field: str) -> list[str]:
    data = item.body
    if field in ("title", "summary"):
        return [data[field]]
    points = [p for label, pts in data["sections"] for p in (label, *pts)] + list(data["points"])
    if field == "points":
        return points
    return [item.id, item.start.isoformat(), item.local.isoformat(),
            data["title"], data["summary"], *points]


def _month_bounds(month: str, tz: ZoneInfo = LONDON) -> tuple[datetime, datetime]:
    year, num = map(int, valid_month(month).split("-"))
    return (datetime(year, num, 1, tzinfo=tz),
            datetime(year + (num == 12), 1 if num == 12 else num + 1, 1, tzinfo=tz))


def search(db, term: str, since: datetime | None = None, until: datetime | None = None,
           limit: int | None = None, *, month: str | None = None,
           field: str = "all", oldest_first: bool = False,
           tz: ZoneInfo | None = None) -> Iterator[dict[str, Any]]:
    if field not in SEARCH_FIELDS:
        raise Problem("Unsupported search field")
    if limit is not None and (type(limit) is not int or limit < 1):
        raise Problem("Search limit must be positive")
    version = _schema_version(db)
    zone = tz or archive_zone(db)
    filters, params = [], []
    if month is not None:
        since, until = _month_bounds(month, zone)
    for op, bound in ((">=", since), ("<", until)):
        if bound:
            filters.append(f"started {op} ?")
            params.append(bound.astimezone(UTC).isoformat())
    where = (" WHERE " + " AND ".join(filters)) if filters else ""
    order = "ORDER BY started ASC,id ASC" if oldest_first else "ORDER BY started DESC,id DESC"
    needle = _fold(term)
    for row in db.execute(f"SELECT {_capture_columns(version)} FROM captures{where} {order}", params):
        item = _parse_row(*row, tz=zone)
        if not needle or any(needle in _fold(part) for part in _searchable_parts(item, field)):
            yield item.to_dict()
            if limit is not None:
                limit -= 1
                if not limit:
                    return


def lookup(db, capture_id: str, *, tz: ZoneInfo | None = None) -> dict[str, Any] | None:
    key = uuid.UUID(capture_id).hex
    zone = tz or archive_zone(db)
    row = db.execute(f"SELECT {_capture_columns(_schema_version(db))} FROM captures WHERE id=?",
                     (key,)).fetchone()
    return _parse_row(*row, tz=zone).to_dict() if row else None


def stats(db, version: int) -> dict[str, Any]:
    zone = archive_zone(db)
    per_month: Counter[str] = Counter()
    total, total_duration = 0, 0.0
    earliest_day = latest_day = None
    try:
        for row in db.execute(f"SELECT {_capture_columns(version, full=True)} FROM captures ORDER BY started,id"):
            item = record(*row, tz=zone)
            total += 1
            total_duration += item.body["duration"]
            day = item.day
            per_month[day[:7]] += 1
            earliest_day = day if earliest_day is None else min(earliest_day, day)
            latest_day = day if latest_day is None else max(latest_day, day)
    except INVALID as exc:
        raise Problem("Invalid archive record") from exc
    blocked = file_exports = None
    if version >= 1:
        health = db.execute("SELECT blocked FROM health WHERE id=1").fetchone()
        blocked = bool(health[0]) if health in ((0,), (1,)) else None
        file_exports = db.execute("SELECT count(*) FROM file_exports").fetchone()[0]
    return dict(
        schema_version=version, zone=zone.key, captures=total, months=len(per_month),
        per_month=dict(sorted(per_month.items())), earliest_day=earliest_day,
        latest_day=latest_day, total_duration_seconds=round(total_duration, 3),
        average_duration_seconds=round(total_duration / total, 3) if total else 0.0,
        blocked=blocked, file_exports=file_exports or 0,
        notion_months=db.execute("SELECT count(*) FROM exports").fetchone()[0],
    )
