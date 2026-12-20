"""Local capture metadata and formatting helpers for opt-in integrations."""
import base64
import html
import json
from datetime import datetime, timedelta, timezone
from pathlib import Path
from zoneinfo import ZoneInfo

from recap_ledger.private_io import Problem, private_dir, private_file, locked, publish, staged

LONDON = ZoneInfo("Europe/London")
EPOCH = datetime(2001, 1, 1, tzinfo=timezone.utc)
FIELDS = ("createdAt", "captureInterval", "sourceInterval", "wasManualCapture",
          "wasMerged", "mergedResultIdentifiers", "_category", "_isFrozen",
          "_isTranscriptOnlyNote", "_isLowImportance", "_chunkIdentifiers",
          "conversationIdentifier", "tags", "context")

def extract(rows, host):
    from recap_ledger.ledger import decode, strict_json
    for blob, modified, version, artifact in rows:
        if not blob:
            continue
        dec = decode(blob)
        if dec is None:
            continue
        uid, start, body = dec
        data = strict_json(base64.b64decode(strict_json(blob[1:])["data"]["_0"], validate=True))
        fields = {k: data[k] for k in FIELDS if k in data}
        fields.update(id=uid, start=start, observed_on=host, version=version,
                      observed_at=datetime.now(timezone.utc).isoformat(),
                      modified=modified, source_bundle="com.apple.MindPalace",
                      content_type="com.apple.mindpalace.capture")
        yield fields

def merge(saved, rows):
    for item in rows:
        entry = saved.setdefault(item["id"], {"observations": {}})
        obs = entry["observations"]
        host = item["observed_on"]
        if host not in obs or (item["modified"],item["version"]) > (obs[host]["modified"],obs[host]["version"]):
            obs[host] = item
    return saved

def _check_path(path: Path):
    from recap_ledger.recaps import SOURCE
    name = path.name.casefold()
    if (path.is_relative_to(SOURCE) or not name.endswith(".json")
            or name in {"status.json", "recaps.json"}
            or name.startswith((".recaps-", ".snapshot-"))):
        raise Problem("Use a dedicated metadata JSON file outside the source")
    private_dir(path.parent, create=False)
    return private_file(path)


def load(path):
    if _check_path(path) is None:
        return {}
    saved = json.loads(path.read_text(encoding="utf-8"))
    if not isinstance(saved, dict) or any(
            not isinstance(entry, dict) or not isinstance(entry.get("observations"), dict)
            for entry in saved.values()):
        raise Problem("Unexpected metadata file structure")
    return saved


def refresh(path, extra=(), *, host, state=None, folder=None):
    from recap_ledger.recaps import discover, STATE, SOURCE, _overlaps
    state = state or STATE
    if folder is not None:
        folder = Path(folder).expanduser().absolute()
    for source in (SOURCE, folder):
        if source is not None and (_overlaps(state, source) or path.is_relative_to(source)):
            raise Problem("Keep metadata and state outside the source")
    private_dir(state)
    with locked(state):
        data = merge(load(path), extra)
        merge(data, extract(discover(folder, state), host))
        save(path, data)
    return data

def save(path, data):
    existing = _check_path(path)
    encoded = json.dumps(data, ensure_ascii=False, sort_keys=True, allow_nan=False)
    if existing is None or path.read_text(encoding="utf-8") != encoded:
        with staged(path) as tmp:
            tmp.write(encoded.encode("utf-8"))
            publish(tmp, path, replace=existing is not None)

def pretty(row, saved):
    obs = saved.get(row["id"], {}).get("observations", {})
    matches = [item for item in obs.values() if item["start"] == row["start"]]
    record = max(matches, key=lambda r: (r["modified"], r["version"]), default={})
    start = datetime.fromisoformat(row["start"])
    local = start.astimezone(LONDON)
    end = (start + timedelta(seconds=row["duration"])).astimezone(LONDON)
    def stamp(d):
        return d.strftime("%H:%M" if d.date()==local.date() else "%-d %b %H:%M")
    mins, secs = divmod(round(row["duration"]), 60)
    clock = local.strftime("%-d %b %Y %H:%M")
    if local.utcoffset() != end.utcoffset():
        clock += " " + local.tzname()
    clock += "–" + stamp(end) + " " + end.tzname()
    source = {True: "Manual", False: "Automatic"}.get(record.get("wasManualCapture"),"")
    line = ["Siri Recap", clock, f"{mins}m {secs:02d}s", source]
    if record.get("wasMerged"):
        line.append("Merged")
    created = record.get("createdAt")
    if type(created) in (int, float):
        try:
            created_local = (EPOCH + timedelta(seconds=created)).astimezone(LONDON)
            line.append("Created " + stamp(created_local))
        except (OverflowError, ValueError):
            pass
    topics = record.get("tags")
    tags = [html.escape(" ".join(x.split())) for x in topics
            if isinstance(x, str) and x.strip()] if isinstance(topics, list) else []
    return " · ".join(x for x in line if x) + ("\n\nTopics · " + " · ".join(tags) if tags else "")
