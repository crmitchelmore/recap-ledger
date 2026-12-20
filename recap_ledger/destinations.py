"""Streaming UTF-8 projections. Renderers receive ordered records, never credentials."""
import csv, fcntl, hashlib, io, itertools, json, math, os, re, string, unicodedata
from dataclasses import dataclass
from datetime import timedelta
from html import escape
from pathlib import Path
from typing import Any, Callable, Iterable, Iterator, Protocol

from recap_ledger.ledger import EPOCH, LINE_ESCAPES, Record, dump_json, records, sanitize_visual
from recap_ledger.private_io import (CLOEXEC, Problem, cleanup_staging, directory, private_dir,
                                     private_mode, publish, staged)

Renderer = Callable[[Iterable[Record]], Iterable[str]]
ENTITIES = str.maketrans({c: f"&#{ord(c)};" for c in string.punctuation})
FORMAT_NAME_RE = re.compile(r"^[a-z][a-z0-9_-]{0,31}$")
SUFFIX_RE = re.compile(r"^[a-z0-9][a-z0-9._-]{0,31}$")
__all__ = [
    "Adapter", "FORMATS", "FileExport", "LINE_ESCAPES", "Renderer", "calendar_text", "cell",
    "current", "fold", "format_duration", "html", "icalendar", "json_doc", "jsonl", "literal",
    "markdown", "org_mode", "plain_text", "register_format", "spreadsheet", "utc",
]


class Adapter(Protocol):
    """Uniform interface implemented by file and service export adapters."""
    def __call__(self, db: Any, *, dry_run: bool = False) -> dict[str, Any]: ...


def format_duration(seconds: int | float) -> str:
    hours, rem = divmod(math.ceil(seconds) if seconds > 0 else 0, 3600)
    minutes, secs = divmod(rem, 60)
    return (f"{hours}h {minutes:02d}m {secs:02d}s" if hours
            else f"{minutes}m {secs:02d}s" if minutes else f"{secs}s")


def _normalize_lines(value: str) -> str:
    value = sanitize_visual(value)
    for code in LINE_ESCAPES:
        value = value.replace(chr(code), "\n")
    return value.replace("\r\n", "\n").replace("\r", "\n")


def _by_day(items: Iterable[Record]) -> Iterator[tuple[str, Iterator[Record]]]:
    return itertools.groupby(items, key=lambda item: item.day)


def _indent_lines(value: str, first: str, rest: str,
                  transform: Callable[[str], str] = lambda s: s) -> Iterator[str]:
    lines = _normalize_lines(value).splitlines() or [""]
    yield first + transform(lines[0]) + "\n"
    for line in lines[1:]:
        yield rest + transform(line) + "\n"


def jsonl(items: Iterable[Record]) -> Iterator[str]:
    for item in items:
        yield dump_json(item.to_dict(), escape_lines=True) + "\n"


def json_doc(items: Iterable[Record]) -> Iterator[str]:
    yield '{"schema":1,"captures":['
    for index, item in enumerate(items):
        yield ("," if index else "") + dump_json(item.to_dict(), escape_lines=True)
    yield "]}\n"


def cell(value: str) -> str:
    # Quoting alone does not prevent spreadsheet formula or DDE pipe evaluation.
    for char in unicodedata.normalize("NFKC", value):
        if char in "=+-@\t\r\n|":
            return "'" + value
        if not char.isspace() and unicodedata.category(char) not in {"Cc", "Cf"}:
            break
    return value


def spreadsheet(items: Iterable[Record]) -> Iterator[str]:
    buf = io.StringIO(newline="")
    writer = csv.writer(buf, quoting=csv.QUOTE_ALL, lineterminator="\r\n")
    def row(*values: Any) -> str:
        buf.seek(0)
        buf.truncate()
        writer.writerow(values)
        return buf.getvalue()
    yield row("id", "start_utc", "start_london", "zone", "duration_seconds", "title",
              "summary", "sections_json", "points_json")
    for item in items:
        b = item.body
        sections = [[sanitize_visual(lbl), [sanitize_visual(p) for p in pts]] for lbl, pts in b["sections"]]
        points = [sanitize_visual(p) for p in b["points"]]
        yield row(item.id, item.start.isoformat(), item.local.isoformat(), item.local.tzname(),
                  0 if b["duration"] == 0 else b["duration"],
                  cell(sanitize_visual(b["title"])), cell(sanitize_visual(b["summary"])),
                  json.dumps(sections, ensure_ascii=False, allow_nan=False),
                  json.dumps(points, ensure_ascii=False, allow_nan=False))


def literal(value: str) -> str:
    clean = sanitize_visual(value)
    return "<br>".join(line.strip().translate(ENTITIES) for line in (clean.expandtabs().splitlines() or [""]))


def markdown(items: Iterable[Record]) -> Iterator[str]:
    yield "# Siri Recaps\n"
    for day, group in _by_day(items):
        yield f"\n## {day}\n"
        for item in group:
            yield f"\n### {item.local:%H:%M %Z} · {literal(item.body['title'])}\n\n"
            in_list = False
            for kind, value in item.details():
                if kind == "bulleted_list_item":
                    yield "- " + literal(value) + "\n"
                    in_list = True
                else:
                    lead, in_list = ("\n" if in_list else ""), False
                    yield lead + ("#### " if kind == "heading_3" else "") + literal(value) + "\n\n"


HTML_HEAD = (
    '<!doctype html>\n<html lang="en"><head><meta charset="utf-8">\n'
    '<meta http-equiv="Content-Security-Policy" content="default-src \'none\'; style-src \'unsafe-inline\'; base-uri \'none\'; form-action \'none\'">\n'
    '<meta name="color-scheme" content="light dark"><meta name="referrer" content="no-referrer">\n'
    '<meta name="viewport" content="width=device-width, initial-scale=1"><title>Siri Recaps</title>\n'
    '<style>body{color-scheme:light dark;background:Canvas;color:CanvasText;font:1rem/1.55 system-ui;'
    'max-width:46rem;margin:auto;padding:1.5rem;overflow-wrap:anywhere}h2{margin-top:2rem}'
    'details{border-top:1px solid GrayText;padding:.8rem 0}summary{cursor:pointer;font-weight:bold}'
    'time{font-variant-numeric:tabular-nums}.meta{font-weight:normal;color:GrayText;margin-left:.4rem;font-size:.9em}'
    'bdi,p,h3,li{white-space:pre-wrap}@media print{details{break-inside:avoid}}</style>'
    '</head><body><main><h1>Siri Recaps</h1>\n'
)


def html(items: Iterable[Record]) -> Iterator[str]:
    yield HTML_HEAD
    for day, group in _by_day(items):
        yield f'<h2 id="day-{day}">{day}</h2>\n'
        for item in group:
            dur = f' <span class="meta">({format_duration(item.body["duration"])})</span>' if item.body["duration"] else ""
            yield (f'<details><summary><time datetime="{item.start.isoformat()}">{item.local:%H:%M %Z}'
                   f'</time> · <bdi>{escape(sanitize_visual(item.body["title"]))}</bdi>{dur}</summary>\n')
            listing = False
            for kind, value in item.details():
                tag = {"paragraph": "p", "heading_3": "h3", "bulleted_list_item": "li"}[kind]
                if (tag == "li") != listing:
                    listing = not listing
                    yield "<ul>\n" if listing else "</ul>\n"
                yield f'<{tag} dir="auto">{escape(sanitize_visual(value))}</{tag}>\n'
            if listing:
                yield "</ul>\n"
            yield "</details>\n"
    yield "</main></body></html>\n"


def plain_text(items: Iterable[Record]) -> Iterator[str]:
    yield "Siri Recaps\n"
    for day, group in _by_day(items):
        yield f"\n=== {day} ===\n"
        for item in group:
            dur = f" ({format_duration(item.body['duration'])})" if item.body["duration"] else ""
            title = " ".join(_normalize_lines(item.body["title"]).splitlines())
            yield f"\n{item.local:%H:%M %Z} · {title}{dur}\n"
            for kind, value in item.details():
                if kind == "paragraph":
                    yield _normalize_lines(value) + "\n"
                elif kind == "heading_3":
                    yield "\n" + " ".join(_normalize_lines(value).splitlines()) + ":\n"
                else:
                    yield from _indent_lines(value, "  - ", "    ")


ORG_DELIMITER = re.compile(r"\[(?=\[)|\{(?=\{\{)|<(?=<<)")
ORG_INLINE_CODE = re.compile(r"\b(src|call)_", re.IGNORECASE)
ORG_TIMESTAMP = re.compile(r"<(?=[0-9]{4}-[0-9]{2}-[0-9]{2})")
ORG_TAG_GROUP = re.compile(r":(?=[A-Za-z0-9_@#%]+:)")


def _org_neutralize(value: str) -> str:
    value = ORG_DELIMITER.sub(lambda match: match[0] + "\u200b", value)
    value = ORG_INLINE_CODE.sub("\\1\u200b_", value)
    value = ORG_TIMESTAMP.sub("<\u200b", value)
    return ORG_TAG_GROUP.sub(":\u200b", value)


def _org_inline(value: str) -> str:
    cleaned = _org_neutralize(" ".join(_normalize_lines(value).splitlines()).strip())
    return "\u200b" + cleaned if cleaned else ""


def _org_escape(line: str) -> str:
    line = _org_neutralize(line)
    return "," + line if line.lstrip(" \t").startswith(("*", "#", ":", "|")) else line


def org_mode(items: Iterable[Record]) -> Iterator[str]:
    yield "#+TITLE: Siri Recaps\n#+OPTIONS: toc:nil\n#+PROPERTY: header-args :eval never\n"
    for day, group in _by_day(items):
        yield f"\n* {day}\n"
        for item in group:
            yield (f"\n** {item.local:%H:%M %Z} · {_org_inline(item.body['title'])}\n"
                   f":PROPERTIES:\n:ID: {item.id}\n:START_UTC: {item.start.isoformat()}\n"
                   f":DURATION: {format_duration(item.body['duration'])}\n:SEQUENCE: {item.sequence}\n:END:\n\n")
            for kind, value in item.details():
                if kind == "paragraph":
                    yield from _indent_lines(value, "", "", _org_escape)
                    yield "\n"
                elif kind == "heading_3":
                    yield f"*** {_org_inline(value)}\n"
                else:
                    yield from _indent_lines(value, "- ", "  ", _org_escape)


def calendar_text(value: str) -> str:
    return (_normalize_lines(value).replace("\\", "\\\\").replace(";", "\\;")
            .replace(",", "\\,").replace("\n", "\\n"))


def fold(line: str) -> Iterator[str]:
    """RFC 5545 lines are limited by UTF-8 octets, including continuation spaces."""
    data = line.encode()
    if not data:
        yield "\r\n"
        return
    start = 0
    while start < len(data):
        end = min(len(data), start + (74 if start else 75))
        while end < len(data) and data[end] & 0xC0 == 0x80:
            end -= 1
        yield (" " if start else "") + data[start:end].decode() + "\r\n"
        start = end


def utc(value) -> str:
    return f"{value.year:04d}{value:%m%dT%H%M%SZ}"


def icalendar(items: Iterable[Record]) -> Iterator[str]:
    yield ("BEGIN:VCALENDAR\r\nVERSION:2.0\r\nPRODID:-//Recap Ledger//Recaps//EN\r\n"
           "CALSCALE:GREGORIAN\r\nX-WR-CALNAME:Siri Recaps\r\n")
    for item in items:
        stamp = EPOCH + timedelta(seconds=item.modified) if item.modified else item.start
        yield (f"BEGIN:VEVENT\r\nCLASS:PRIVATE\r\nTRANSP:TRANSPARENT\r\n"
               f"UID:{item.id}@recapledger.invalid\r\nSEQUENCE:{item.sequence}\r\n"
               f"DTSTAMP:{utc(stamp)}\r\nDTSTART:{utc(item.start)}\r\n")
        if item.modified:
            yield f"LAST-MODIFIED:{utc(stamp)}\r\n"
        if item.body["duration"]:
            yield f"DURATION:PT{math.ceil(item.body['duration'])}S\r\n"
        yield from fold("SUMMARY:" + calendar_text(item.body["title"]))
        desc = "\n".join(("- " if k == "bulleted_list_item" else "") + v for k, v in item.details())
        yield from fold("DESCRIPTION:" + calendar_text(desc))
        yield "END:VEVENT\r\n"
    yield "END:VCALENDAR\r\n"


FORMATS: dict[str, tuple[str, Renderer]] = {
    "markdown": ("md", markdown), "jsonl": ("jsonl", jsonl), "json": ("json", json_doc),
    "csv": ("csv", spreadsheet), "html": ("html", html), "ics": ("ics", icalendar),
    "text": ("txt", plain_text), "org": ("org", org_mode),
}


def register_format(name: str, suffix: str, render: Renderer) -> None:
    """Register a validated local file renderer in FORMATS."""
    if not FORMAT_NAME_RE.fullmatch(name) or not SUFFIX_RE.fullmatch(suffix) or ".." in suffix:
        raise Problem("Invalid export format registration")
    if name in FORMATS or any(ext == suffix for ext, _ in FORMATS.values()):
        raise Problem("Duplicate export format or file extension")
    FORMATS[name] = (suffix, render)


def current(path: Path) -> str | None:
    if not path.name or path == Path(path.anchor):
        raise Problem("Expected a regular file without links")
    try:
        with directory(path.parent) as dir_fd:
            info = private_mode(os.stat(path.name, dir_fd=dir_fd, follow_symlinks=False))
            handle = os.open(path.name, os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK | CLOEXEC,
                             dir_fd=dir_fd)
            with os.fdopen(handle, "rb") as src:
                if not os.path.samestat(info, private_mode(os.fstat(src.fileno()))):
                    raise Problem("Export changed while opening. Check destination")
                return hashlib.file_digest(src, "sha256").hexdigest()
    except FileNotFoundError:
        return None


def _stream_digest(items: Iterable[Record], render: Renderer, out=None) -> tuple[str, int]:
    digest, size = hashlib.sha256(), 0
    for part in render(items):
        data = part.encode()
        digest.update(data)
        size += len(data)
        if out is not None:
            out.write(data)
    return digest.hexdigest(), size


def _receipt_keys(path: Path) -> tuple[str, str]:
    legacy = hashlib.sha256(os.fsencode(path)).hexdigest()
    if hasattr(fcntl, "F_GETPATH"):
        try:
            with directory(path.parent) as fd:
                canon_dir = fcntl.fcntl(fd, fcntl.F_GETPATH, bytes(1024)).split(b"\x00", 1)[0]
                if canon_dir:
                    canon_path = os.path.join(canon_dir, os.fsencode(path.name))
                    return hashlib.sha256(canon_path).hexdigest(), legacy
        except OSError:
            pass
    return legacy, legacy


@dataclass(frozen=True)
class FileExport:
    """An adapter is a callable taking the locked archive and returning safe counts."""
    path: Path
    render: Renderer

    def _check_existing(self, db, key: str, legacy: str) -> tuple[Any, str | None, bool]:
        receipt = db.execute("SELECT verified,pending FROM file_exports WHERE destination=?", (key,)).fetchone()
        migrated = False
        if receipt is None and legacy != key:
            receipt = db.execute("SELECT verified,pending FROM file_exports WHERE destination=?", (legacy,)).fetchone()
            migrated = receipt is not None
        previous = current(self.path)
        if previous is not None and previous not in (receipt or ()):
            raise Problem("Unmanaged or edited export. Preserve it and choose an empty destination")
        return receipt, previous, migrated

    def preview(self, db) -> dict[str, Any]:
        try:
            private_dir(self.path.parent, create=False)
            key, legacy = _receipt_keys(self.path)
            _, previous, _ = self._check_existing(db, key, legacy)
        except FileNotFoundError:
            previous = None
        new, size = _stream_digest(records(db), self.render)
        return dict(bytes=size, changed=previous != new, dry_run=True)

    def __call__(self, db, *, dry_run: bool = False) -> dict[str, Any]:
        if dry_run:
            return self.preview(db)
        private_dir(self.path.parent)
        cleanup_staging(self.path.parent)
        key, legacy = _receipt_keys(self.path)
        receipt, previous, migrated = self._check_existing(db, key, legacy)
        with staged(self.path) as out:
            new, size = _stream_digest(records(db), self.render, out)
            if previous != new:
                # Persist both acceptable versions across a crash on either side of rename.
                with db:
                    db.execute("INSERT OR REPLACE INTO file_exports VALUES(?,?,?)", (key, previous, new))
                if current(self.path) != previous:
                    raise Problem("Export changed while rendering. Check destination")
                publish(out, self.path)
            if previous != new or receipt != (new, None) or migrated:
                with db:
                    db.execute("INSERT OR REPLACE INTO file_exports VALUES(?,?,NULL)", (key, new))
                    if migrated:
                        db.execute("DELETE FROM file_exports WHERE destination=?", (legacy,))
        return dict(bytes=size, changed=previous != new)
