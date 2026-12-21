"""One-way monthly Notion projection. Only reads have automatic network retries."""
import email.utils, hashlib, http.client, json, math, os, re, ssl, subprocess, time, unicodedata
from collections import defaultdict
from contextlib import closing, contextmanager
from contextvars import ContextVar
from dataclasses import dataclass
from datetime import UTC, datetime
from pathlib import Path
from typing import Any, Callable, Iterable, Iterator
from urllib.parse import urlencode

from recap_ledger.ledger import (INVALID, dump_json, is_notion_id, is_sha256, month_keys,
                                 records, sanitize_visual, strict_json, text, valid_month)
from recap_ledger.private_io import Problem, VERSION

MAX_REQUEST = 450_000
MAX_RESPONSE = 16 * 1024 * 1024
MAX_PAGES = 1000
ALLOWED_METHODS = {"GET", "POST", "PATCH", "DELETE"}
USER_AGENT = f"RecapLedger/{VERSION}"
KINDS = {"heading_2", "toggle", "paragraph", "heading_3", "bulleted_list_item"}
DRIFT = "Remote content differs. Check managed page before retrying"
__all__ = [
    "DRIFT", "MAX_PAGES", "MAX_REQUEST", "MAX_RESPONSE", "Notion", "NotionExport", "USER_AGENT",
    "batches", "block", "chunks", "fingerprint", "fingerprints", "identifier", "load_token",
    "months", "plan_for", "preflight", "reconcile", "retry_delay", "rich", "saved", "sync", "wire",
]


def _is_regional_indicator(ch: str) -> bool:
    return 0x1F1E6 <= ord(ch) <= 0x1F1FF


def _is_extend(ch: str) -> bool:
    code = ord(ch)
    return (unicodedata.category(ch) in ("Mn", "Mc", "Me")
            or 0xFE00 <= code <= 0xFE0F
            or 0xE0100 <= code <= 0xE01EF
            or 0x1F3FB <= code <= 0x1F3FF
            or 0xE0020 <= code <= 0xE007F)


def _should_not_split(value: str, start: int, end: int) -> bool:
    left, right = value[end - 1], value[end]
    if left == "\r" and right == "\n":
        return True
    if left == "\u200d" or right == "\u200d" or _is_extend(right):
        return True
    if _is_regional_indicator(left) and _is_regional_indicator(right):
        count = 0
        idx = end - 1
        while idx >= start and _is_regional_indicator(value[idx]):
            count += 1
            idx -= 1
        if count % 2 == 1:
            return True
    return False


def chunks(value: str, limit: int = 950) -> list[str]:
    """Split at common grapheme boundaries where possible, within a hard code-point limit."""
    if type(limit) is not int or limit < 1:
        raise ValueError("Chunk size must be a positive integer")
    out: list[str] = []
    start, total = 0, len(value)
    while start < total:
        end = min(total, start + limit)
        if end < total:
            cut = end
            while cut > start and _should_not_split(value, start, cut):
                cut -= 1
            if cut > start:
                end = cut
        out.append(value[start:end])
        start = end
    return out


def _fits_toggle(title: str, children: list[list[Any]]) -> bool:
    if len(children) > 100 or len(title) > 95000 or len(rich(title)) > 100:
        return False
    try:
        return len(wire({"children": [block(["toggle", title, children])]})) <= MAX_REQUEST
    except Problem:
        return False


def _split_toggle(prefix_title: str, raw_title: str, children: list[list[Any]]) -> list[list[Any]]:
    full_title = prefix_title + raw_title
    if _fits_toggle(full_title, children):
        return [["toggle", full_title, children]]
    base_title = full_title
    body_children = list(children)
    if (len(full_title) > 1800 or len(rich(full_title)) > 2
            or not _fits_toggle(full_title + " (999/999)", [])):
        short = chunks(raw_title, 200)[0] if raw_title else ""
        base_title = prefix_title + short + ("…" if len(short) < len(raw_title) else "")
        body_children = [["paragraph", part, []] for part in chunks(raw_title)] + body_children
    groups: list[list[list[Any]]] = []
    current: list[list[Any]] = []
    probe_title = base_title + " (999/999)"
    for child in body_children:
        if current and (len(current) >= 100 or not _fits_toggle(probe_title, current + [child])):
            groups.append(current)
            current = []
        current.append(child)
    if current or not groups:
        groups.append(current)
    if len(groups) == 1:
        return [["toggle", base_title, groups[0]]]
    total = len(groups)
    return [["toggle", f"{base_title} ({idx}/{total})", group] for idx, group in enumerate(groups, 1)]


def plan_for(db, month: str) -> list[list[Any]]:
    blocks: list[list[Any]] = []
    previous = None
    for item in records(db, month):
        if item.day != previous:
            blocks.append(["heading_2", item.day, []])
            previous = item.day
        children = [[kind, part, []] for kind, value in item.details()
                    for part in chunks(sanitize_visual(value))]
        prefix = item.local.strftime("%H:%M %Z · ")
        raw_title = sanitize_visual(item.body["title"])
        blocks.extend(_split_toggle(prefix, raw_title, children))
    return blocks


def months(db) -> dict[str, list[list[Any]]]:
    return {m: plan_for(db, m) for m in month_keys(db)}


def rich(value: str) -> list[dict[str, Any]]:
    return [{"type": "text", "text": {"content": part}} for part in chunks(value)]


def block(node: Any, nested: bool = False) -> dict[str, Any]:
    if not isinstance(node, (list, tuple)) or len(node) != 3:
        raise Problem("Unexpected Notion block structure")
    kind, value, children = node
    if (not isinstance(kind, str) or kind not in KINDS or not isinstance(children, list)
            or (children and (kind != "toggle" or nested))
            or (nested and kind in {"toggle", "heading_2"})):
        raise Problem("Unexpected Notion block structure")
    try:
        validated = text(value)
    except INVALID as exc:
        raise Problem("Unexpected Notion block structure") from exc
    spans = rich(validated)
    if len(children) > 100 or len(validated) > 95000 or len(spans) > 100:
        raise Problem("Recap exceeds Notion block limits")
    content: dict[str, Any] = {"rich_text": spans}
    if children:
        content["children"] = [block(child, True) for child in children]
    return {"object": "block", "type": kind, kind: content}


def wire(body: Any) -> bytes:
    return dump_json(body).encode()


def batches(nodes: Iterable[Any]) -> Iterator[list[dict[str, Any]]]:
    batch: list[dict[str, Any]] = []
    overhead = len(wire({"children": []}))
    size, count = overhead, 0
    for node in nodes:
        obj = block(node)
        length, blocks = len(wire(obj)), 1 + len(node[2])
        if overhead + length > MAX_REQUEST:
            raise Problem("Recap exceeds Notion request size")
        if size + length + bool(batch) > MAX_REQUEST or len(batch) == 100 or count + blocks > 1000:
            yield batch
            batch, size, count = [], overhead, 0
        size += length + bool(batch)
        count += blocks
        batch.append(obj)
    if batch:
        yield batch


def identifier(value: Any) -> str:
    if not is_notion_id(value):
        raise Problem("Invalid Notion identifier")
    return value


def _matches_parent(obj: dict[str, Any], expected: str) -> bool:
    """Reject conflicting parent metadata on blocks or newly created pages."""
    if "parent" not in obj:
        return True
    parent = obj["parent"]
    if not isinstance(parent, dict):
        return False
    kind = parent.get("type")
    return kind in ("page_id", "block_id") and parent.get(kind) == expected


def _validate_endpoint(endpoint: Any) -> None:
    if (not isinstance(endpoint, str) or not endpoint or endpoint.startswith("/")
            or any(ord(c) <= 32 or ord(c) == 127 for c in endpoint)
            or ".." in endpoint.split("?", 1)[0].split("/")):
        raise Problem("Invalid Notion endpoint")


def retry_delay(after: str | None, default: int) -> int:
    if after is None:
        return default
    raw = after.strip()
    if re.fullmatch(r"[0-9]{1,3}", raw):
        return int(raw)
    try:
        dt = email.utils.parsedate_to_datetime(raw)
    except (TypeError, ValueError, IndexError):
        return 31
    if dt is None:
        return 31
    dt = dt.replace(tzinfo=UTC) if dt.tzinfo is None else dt
    return max(0, math.ceil((dt - datetime.now(UTC)).total_seconds()))


def _tls_context() -> ssl.SSLContext:
    ctx = ssl.create_default_context()
    ctx.minimum_version = ssl.TLSVersion.TLSv1_2
    ctx.check_hostname = True
    ctx.verify_mode = ssl.CERT_REQUIRED
    return ctx


def _read_span(span: Any) -> str:
    if not isinstance(span, dict):
        raise Problem(DRIFT)
    annotations, text_obj, plain = span.get("annotations", {}), span.get("text"), span.get("plain_text")
    if (span.get("type") != "text" or span.get("href")
            or not isinstance(text_obj, dict) or text_obj.get("link")
            or not isinstance(text_obj.get("content"), str)
            or not isinstance(plain, str) or text_obj["content"] != plain
            or not isinstance(annotations, dict)
            or any(v != ("default" if k == "color" else False) for k, v in annotations.items())):
        raise Problem(DRIFT)
    return plain


class Notion:
    def __init__(self, token: str) -> None:
        if not isinstance(token, str) or not re.fullmatch(r"[!-~]{1,4096}", token):
            raise Problem("Invalid Notion token")
        self.token, self.ready = token, 0.0
        self.tls_context = _tls_context()

    def __repr__(self) -> str:
        return "Notion(<redacted>)"

    __str__ = __repr__

    def request(self, method: str, endpoint: str, body: Any = None) -> dict[str, Any]:
        if method not in ALLOWED_METHODS:
            raise Problem("Invalid Notion HTTP method")
        _validate_endpoint(endpoint)
        data = wire(body) if body is not None else None
        if data and len(data) > MAX_REQUEST:
            raise Problem("Notion request too large")
        headers = {"Authorization": "Bearer " + self.token,
                   "Notion-Version": "2026-03-11", "User-Agent": USER_AGENT}
        if data is not None:
            headers["Content-Type"] = "application/json"
        for attempt in range(3):
            wait = self.ready - time.monotonic()
            if wait > 0:
                time.sleep(wait)
            self.ready = time.monotonic() + 0.36
            retry, delay = method == "GET" and attempt < 2, 2**attempt
            try:
                with closing(http.client.HTTPSConnection("api.notion.com", timeout=30,
                                                         context=self.tls_context)) as conn:
                    conn.request(method, "/v1/" + endpoint, data, headers)
                    response = conn.getresponse()
                    status = response.status
                    if 200 <= status < 300:
                        raw_len = response.getheader("Content-Length")
                        if isinstance(raw_len, str) and raw_len.strip().isdigit() and int(raw_len.strip()) > MAX_RESPONSE:
                            raise Problem("Oversized Notion response")
                        payload = response.read(MAX_RESPONSE + 1)
                        if len(payload) > MAX_RESPONSE:
                            raise Problem("Oversized Notion response")
                        try:
                            result = strict_json(payload)
                            if not isinstance(result, dict):
                                raise ValueError
                            return result
                        except INVALID as exc:
                            raise Problem("Malformed Notion response") from exc
                    delay = retry_delay(response.getheader("Retry-After"), delay)
                    if not retry or status not in {429, 500, 502, 503, 504} or delay > 30:
                        raise Problem(f"Notion HTTP {status}. Check access or retry later")
            except ssl.SSLCertVerificationError as exc:
                raise Problem("TLS certificate verification failed. Check system CA certificates or HTTPS proxy") from exc
            except (OSError, http.client.HTTPException) as exc:
                if not retry:
                    raise Problem("Notion connection failed. Retry sync later") from exc
            time.sleep(delay)
        raise Problem("Notion connection failed. Retry sync later")

    def children(self, parent: str) -> Iterator[dict[str, Any]]:
        parent, query, cursors, seen = identifier(parent), {"page_size": 100}, set(), set()
        for _ in range(MAX_PAGES):
            data = self.request("GET", f"blocks/{parent}/children?" + urlencode(query))
            results = data.get("results")
            if (not isinstance(results, list) or type(data.get("has_more")) is not bool
                    or (not data["has_more"] and data.get("next_cursor") is not None)):
                raise Problem("Invalid Notion block listing")
            for obj in results:
                if not isinstance(obj, dict) or "id" not in obj:
                    raise Problem("Invalid Notion block listing")
                key = identifier(obj["id"])
                if (key in seen or key == parent or obj.get("archived") or obj.get("in_trash")
                        or not _matches_parent(obj, parent)):
                    raise Problem("Inconsistent Notion block listing")
                seen.add(key)
                yield obj
            if not data["has_more"]:
                return
            cursor = data.get("next_cursor")
            if not isinstance(cursor, str) or not 0 < len(cursor) <= 4096 or cursor in cursors:
                raise Problem("Invalid Notion pagination")
            cursors.add(cursor)
            query["start_cursor"] = cursor
        raise Problem("Invalid Notion pagination")

    def read(self, obj: Any, nested: bool = False) -> list[Any]:
        if not isinstance(obj, dict):
            raise Problem("Unexpected block on managed page")
        kind, has_children = obj.get("type"), obj.get("has_children")
        content = obj.get(kind) if isinstance(kind, str) and kind in KINDS else None
        if (type(has_children) is not bool or not isinstance(content, dict)
                or (has_children and (nested or kind != "toggle"))
                or (nested and kind in {"toggle", "heading_2"})):
            raise Problem("Unexpected block on managed page")
        if content.get("color", "default") != "default" or content.get("is_toggleable"):
            raise Problem(DRIFT)
        spans = content.get("rich_text")
        if not isinstance(spans, list):
            raise Problem("Unexpected block on managed page")
        value = "".join(_read_span(span) for span in spans)
        kids = [self.read(k, True) for k in self.children(obj["id"])] if has_children else []
        return [kind, value, kids]

    def inspect(self, page: str) -> tuple[list[str], list[str]]:
        ids, hashes = [], []
        for row in self.children(page):
            ids.append(row["id"])
            hashes.append(fingerprint(self.read(row)))
        return ids, hashes


def fingerprint(node: Any) -> str:
    # Keep the original serialization for existing verified and pending rows.
    return hashlib.sha256(json.dumps(node).encode()).hexdigest()


def fingerprints(nodes: Iterable[Any]) -> list[str]:
    return list(map(fingerprint, nodes))


def _progress(old: list[str], new: list[str], live: list[str], *,
              require_intact: bool = False) -> tuple[int, int, int]:
    """Validate a pending write. Return shared prefix, next append offset and old blocks left."""
    prefix = 0
    while prefix < min(len(old), len(new)) and old[prefix] == new[prefix]:
        prefix += 1
    appended = len(live) - len(old)
    if (0 <= appended <= len(new) - prefix and live[:len(old)] == old
            and live[len(old):] == new[prefix:prefix + appended]):
        return prefix, prefix + appended, len(old)
    # A completed append can be followed by a partial deletion, working backwards.
    keep = len(live) - (len(new) - prefix)
    if require_intact or not prefix <= keep <= len(old) or live != old[:keep] + new[prefix:]:
        raise Problem(DRIFT)
    return prefix, len(new), keep


def reconcile(api: Notion, page: str, old: list[str], target: list[Any],
              initial: tuple[list[str], list[str]] | None = None) -> None:
    """Append the replacement, verify both parts, then retire the old suffix backwards."""
    page, new = identifier(page), fingerprints(target)
    ids, live = initial if initial is not None else api.inspect(page)
    prefix, offset, keep = _progress(old, new, live)
    if offset < len(new):
        for batch in batches(target[offset:]):
            api.request("PATCH", f"blocks/{page}/children", {"children": batch})
        ids, live = api.inspect(page)
        if live != old + new[prefix:]:
            raise Problem(DRIFT)
    for key in reversed(ids[prefix:keep]):
        api.request("DELETE", "blocks/" + identifier(key))
    if keep != prefix and api.inspect(page)[1] != new:
        raise Problem("Notion verification failed")


def _decode_json_list(raw: Any, message: str) -> list[Any]:
    if not isinstance(raw, str):
        raise Problem(message)
    try:
        parsed = strict_json(raw)
    except INVALID as exc:
        raise Problem(message) from exc
    if not isinstance(parsed, list):
        raise Problem(message)
    return parsed


def saved(db, parent: str, month: str) -> tuple[str | None, list[str], list[Any] | None]:
    valid_month(month)
    identifier(parent)
    row = db.execute("SELECT page,verified,pending FROM exports WHERE parent=? AND month=?",
                     (parent, month)).fetchone()
    if not row:
        return None, [], None
    page, verified, pending = row
    hashes = _decode_json_list(verified, "Damaged Notion fingerprints")
    if not all(is_sha256(h) for h in hashes):
        raise Problem("Damaged Notion fingerprints")
    plan = _decode_json_list(pending, "Damaged pending Notion plan") if pending is not None else None
    return identifier(page), hashes, plan


def preflight(nodes: Iterable[Any]) -> None:
    for _ in batches(nodes):
        pass


def _check_baseline(old: list[str], target: list[str], live: list[str]) -> None:
    # Adopt only an exact prefix when no verified blocks are on record.
    if live != (old if old else target[:len(live)]):
        raise Problem(DRIFT)


@dataclass
class _MonthState:
    page: str | None
    old: list[str]
    pending: bool
    invalid_pending: bool
    changed: bool
    target_hashes: list[str]


def _preflight_months(db, parent: str, order: list[str]) -> dict[str, _MonthState]:
    states: dict[str, _MonthState] = {}
    for month in order:
        page, old, plan = saved(db, parent, month)
        invalid_pending = False
        if plan is not None:
            try:
                preflight(plan)
            except Problem as exc:
                if "limits" in str(exc) or "request size" in str(exc):
                    invalid_pending = True
                else:
                    raise
        target = plan_for(db, month)
        hashes = fingerprints(target)
        changed = plan is not None or hashes != old
        if changed:
            preflight(target)
        states[month] = _MonthState(page, old, plan is not None,
                                    invalid_pending, changed, hashes)
    return states


def _match_remote_pages(api: Notion, parent: str, states: dict[str, _MonthState], verify: bool) -> set[str]:
    titles: dict[str, list[str]] = defaultdict(list)
    known = set()
    for obj in api.children(parent):
        known.add(obj["id"])
        kind = obj.get("type")
        if not isinstance(kind, str):
            raise Problem("Invalid Notion block listing")
        if kind == "child_page":
            cp = obj.get("child_page")
            if not isinstance(cp, dict) or not isinstance(cp.get("title"), str):
                raise Problem("Invalid Notion block listing")
            titles[cp["title"]].append(obj["id"])
    for month, state in states.items():
        matches = titles["Siri Recaps · " + month]
        if len(matches) > 1 or (state.page and matches != [state.page]):
            raise Problem("Managed month missing, renamed or duplicated")
        if matches:
            state.page = matches[0]
        if verify and not state.changed and state.page and api.inspect(state.page)[1] != state.old:
            raise Problem(DRIFT)
    return known


def sync(db, api: Notion, parent: str, verify: bool = False, *, dry_run: bool = False) -> dict[str, Any]:
    parent = identifier(parent)
    active = set(month_keys(db))
    tracked = {m for m, in db.execute("SELECT month FROM exports WHERE parent=?", (parent,))}
    order = sorted(active) + sorted(tracked - active)
    states = _preflight_months(db, parent, order)
    known = _match_remote_pages(api, parent, states, verify)
    changed = [m for m in order if states[m].changed]
    pending = sorted(m for m in order if states[m].pending)
    if dry_run:
        for month in changed:
            st = states[month]
            if not st.page:
                continue
            live = api.inspect(st.page)[1]
            if st.pending:
                _, _, plan = saved(db, parent, month)
                _progress(st.old, fingerprints(plan), live, require_intact=st.invalid_pending)
            else:
                _check_baseline(st.old, st.target_hashes, live)
        return dict(months=len(order), changed=len(changed), resumed=len(pending), dry_run=True)

    def apply(month: str, plan: list[Any], old: list[str], resume: bool, initial=None) -> None:
        page, hashes = states[month].page, fingerprints(plan)
        initial = api.inspect(page) if initial is None else initial
        if not resume:
            _check_baseline(old, hashes, initial[1])
            with db:
                db.execute("UPDATE exports SET pending=? WHERE parent=? AND month=?",
                           (json.dumps(plan), parent, month))
        reconcile(api, page, old, plan, initial)
        with db:
            db.execute("UPDATE exports SET verified=?,pending=NULL WHERE parent=? AND month=?",
                       (json.dumps(hashes), parent, month))

    for month in pending:
        _, old, plan = saved(db, parent, month)
        if states[month].invalid_pending:
            page = states[month].page
            ids, live = api.inspect(page)
            _progress(old, fingerprints(plan), live, require_intact=True)
            for key in reversed(ids[len(old):]):
                api.request("DELETE", "blocks/" + identifier(key))
            if len(live) > len(old) and api.inspect(page)[1] != old:
                raise Problem("Notion verification failed")
            with db:
                db.execute("UPDATE exports SET pending=NULL WHERE parent=? AND month=?",
                           (parent, month))
            continue
        apply(month, plan, old, True)
    for month in changed:
        page, old, _ = saved(db, parent, month)
        target = plan_for(db, month)
        hashes = fingerprints(target)
        if hashes == old:
            continue
        initial = None
        if not page:
            if not states[month].page:
                response = api.request("POST", "pages", {
                    "parent": {"page_id": parent},
                    "properties": {"title": {"type": "title", "title": rich("Siri Recaps · " + month)}}})
                created = identifier(response["id"]) if isinstance(response, dict) and "id" in response else None
                if (not created or created == parent or created in known
                        or response.get("object", "page") != "page"
                        or response.get("archived") or response.get("in_trash")
                        or not _matches_parent(response, parent)):
                    raise Problem("Unexpected Notion page identity")
                states[month].page = created
                known.add(created)
            else:
                initial = api.inspect(states[month].page)
                _check_baseline(old, hashes, initial[1])
            with db:
                db.execute("INSERT INTO exports VALUES(?,?,?,'[]',NULL)", (parent, month, states[month].page))
        apply(month, target, old, False, initial)
    return dict(months=len(order), changed=len(changed), resumed=len(pending))


_desktop_grant = ContextVar("notion_grant", default=None)


@contextmanager
def desktop_token(value: str | None, bound: bool):
    reset = _desktop_grant.set((value or "") if bound else None)
    try:
        yield
    finally:
        _desktop_grant.reset(reset)


def load_token(home: Path | None = None) -> str:
    grant = _desktop_grant.get()
    if grant is not None:
        if not grant:
            raise Problem("Reconnect Notion in Destinations and save the selected page")
        return grant
    if token := os.getenv("NOTION_TOKEN"):
        return token
    env = {"PATH": "/usr/bin:/bin", "HOME": str(home or Path.home())}
    raw = subprocess.check_output(
        ["/usr/bin/security", "find-generic-password", "-s", "RecapLedger", "-w"],
        stdin=subprocess.DEVNULL, stderr=subprocess.DEVNULL, env=env, timeout=10)
    try:
        return raw.decode().strip()
    except UnicodeDecodeError as exc:
        raise Problem("Keychain token unavailable") from exc


@dataclass(frozen=True)
class NotionExport:
    """Adapter implementing the shared export interface for Notion sync."""
    parent: str
    verify: bool = False
    client_factory: Callable[[str], Notion] = Notion

    def __repr__(self) -> str:
        return f"NotionExport(verify={self.verify!r})"

    def __call__(self, db, *, dry_run: bool = False) -> dict[str, Any]:
        return sync(db, self.client_factory(load_token()), self.parent, self.verify, dry_run=dry_run)
