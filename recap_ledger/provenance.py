"""Local capture metadata and formatting helpers for opt-in integrations."""
import base64
import html
import json
from datetime import datetime, timedelta, timezone
from pathlib import Path
from zoneinfo import ZoneInfo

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

def load(path):
    return json.loads(path.read_text()) if path.exists() else {}

def refresh(path, extra=(), *, host, state=None, folder=None):
    from recap_ledger.recaps import discover, STATE
    from recap_ledger.private_io import private_dir, private_file, locked
    state = state or STATE
    private_dir(state)
    private_dir(path.parent, create=False)
    with locked(state):
        private_file(path)
        data = merge(load(path), extra)
        merge(data, extract(discover(folder, state), host))
        save(path, data)
    return data

def save(path, data):
    from recap_ledger.private_io import publish, staged
    encoded = json.dumps(data, ensure_ascii=False, sort_keys=True, allow_nan=False)
    if not path.exists() or path.read_text() != encoded:
        with staged(path) as tmp:
            tmp.write(encoded.encode("utf-8"))
            publish(tmp, path)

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
