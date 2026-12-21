"""JSON transport for the local macOS app. No listener or model calls."""
import json
import os
import sys
import time
from pathlib import Path
from contextlib import closing
from uuid import UUID

if __name__ == "__main__":
    sys.path.append(str(Path(__file__).resolve().parents[1]))

from recap_ledger import ledger, recaps, provenance, notion
from recap_ledger.private_io import Problem, private_dir, private_file, staged, publish

STATE = recaps.STATE
DEFAULTS = dict(interval=360, enabled=False, formats=[], source="", output="", parent="",
                verify=True, stale=48, staleAlerts=True, topics=True, timing=True, context=False,
                notion=False, zone="Europe/London", lockWait=5, credential="")


def read(path, default):
    return json.loads(path.read_text()) if private_file(path) else default


def write(path, value):
    exists = private_file(path)
    with staged(path) as f:
        f.write(json.dumps(value).encode())
        publish(f, path, replace=exists is not None)


def settings(value, managed=False):
    if not isinstance(value, dict):
        raise Problem("Invalid settings")
    cfg = {k: value.get(k, v) for k, v in DEFAULTS.items()}
    if any(type(cfg[k]) != type(v) for k, v in DEFAULTS.items()):
        raise Problem("Unexpected setting type")
    if not 1 <= cfg["interval"] <= 1440 or not 1 <= cfg["stale"] <= 8760 or not 0 <= cfg["lockWait"] <= 60:
        raise Problem("Check the collection interval and freshness threshold")
    if not all(isinstance(f, str) and f in recaps.FORMATS for f in cfg["formats"]):
        raise Problem("Unknown file format")
    ledger.parse_zone(cfg["zone"])
    if managed and cfg["output"] and Path(cfg["output"]) == STATE/"exports":
        raise Problem("Choose a folder separate from the worker exports")
    for field in ("source", "output"):
        if cfg[field] and not Path(cfg[field]).is_absolute():
            raise Problem("Select an absolute folder")
    if cfg["notion"] and not managed:
        try:
            cfg["parent"] = str(UUID(cfg["parent"].strip()))
        except ValueError:
            raise Problem("Enter the Notion parent page UUID") from None
    return cfg


def cli(cfg, *, files=True, direct=True):
    args = ["--stale-hours", str(cfg["stale"]), "--lock-wait", str(cfg["lockWait"])]
    if cfg["source"]:
        args += ["--source", cfg["source"]]
    if files:
        for fmt in cfg["formats"]:
            args += ["--export", fmt]
        if cfg["formats"] and cfg["output"]:
            args += ["--output", cfg["output"]]
    if direct and cfg["notion"]:
        args += ["--parent", cfg["parent"]]
        if cfg["verify"]:
            args += ["--verify"]
    return args


def library(state, topics):
    archive = state / "archive.sqlite3"
    if not private_file(archive):
        return []
    meta = provenance.load(state / "metadata.json") if topics else {}
    with closing(recaps.connect(archive, readonly=True)) as db:
        result = []
        for item in ledger.records(db):
            row = item.to_dict()
            obs = meta.get(item.id, {}).get("observations", {}).values()
            top = max(obs, key=lambda x: x["modified"], default={})
            row["tags"] = [x for x in top["tags"] if isinstance(x, str)] if isinstance(top.get("tags"), list) else []
            row["points"] = list(dict.fromkeys(
                [p for _, pts in row["sections"] for p in pts] + row["points"]))
            result.append(row)
    return result[::-1]


def load_saved_settings(path, managed):
    raw = read(path, {})
    if isinstance(raw, dict) and not managed and raw.get("notion"):
        parent = raw.get("parent")
        try:
            if not isinstance(parent, str):
                raise ValueError
            UUID(parent.strip())
        except ValueError:
            raw = dict(raw, notion=False, parent="", credential="")
    return settings(raw, managed)


def main():
    os.umask(0o077)
    request = json.load(sys.stdin)
    mode = request["mode"]
    private_dir(STATE)
    service = read(STATE/"service.json", {})
    managed = bool(service)
    cfg_path = STATE/"desktop.json"
    cfg = load_saved_settings(cfg_path, managed)
    if mode == "disconnect" and not managed:
        cfg.update(notion=False, parent="", credential="")
        write(cfg_path, cfg)
        return dict(message="Disconnected")
    if mode == "save":
        cfg = settings(request["config"], managed)
        if cfg["output"]:
            out = Path(cfg["output"])
            if out.exists():
                private_dir(out, create=False)
        write(cfg_path, cfg)
    elif mode == "refresh":
        report = read(STATE / "status.json", {})
        rows = library(STATE, cfg["topics"])
        return dict(config=cfg, rows=rows, managed=managed,
                    checked=service.get("checked") or report.get("checked"),
                    latest=report.get("latest"),
                    stale=bool(report.get("stale", False) and cfg["staleAlerts"]),
                    issue=service.get("error") or report.get("error"),
                    nextRun=service.get("next"), destination=service.get("destination"),
                    backup=service.get("backup"), version=recaps.VERSION)
    elif managed and mode in ("collect", "verify", "backup"):
        write(STATE / "request.json", dict(mode=mode, when=time.time()))
        return dict(message="Request queued for the connected worker.")
    else:
        args = []
        if mode == "collect":
            args = cli(cfg)
            if not (STATE/"archive.sqlite3").exists():
                args += ["--zone", cfg["zone"]]
        elif mode in ("preview", "export", "verify"):
            one_off = request.get("oneOff")
            run_cfg = settings(one_off, managed) if isinstance(one_off, dict) else cfg
            args = cli(dict(run_cfg, source="", output=(run_cfg["output"] or str(STATE/"files")) if managed else run_cfg["output"]), direct=not managed) + ["--export-only"]
            if mode == "preview":
                args += ["--dry-run"]
            if mode == "verify" and run_cfg["notion"] and "--verify" not in args:
                args += ["--verify"]
        elif mode in ("check", "doctor", "stats", "compact"):
            args = ["--"+mode]
            if mode == "doctor" and cfg["source"]:
                args += ["--source", cfg["source"]]
        elif mode == "backup":
            args = ["--backup", str(STATE.parent/"Recap Ledger Backups"/("ledger-"+str(time.time_ns())+".sqlite3"))]
        elif mode == "rezone" and not managed:
            args = ["--rezone", cfg["zone"]]
        else:
            raise Problem("Unsupported action")
        import io
        from contextlib import redirect_stdout, redirect_stderr
        buf = io.StringIO()
        # A revoked or changed app binding must never fall back to an unrelated CLI token.
        active_cfg = settings(request["oneOff"], managed) if mode in ("preview", "export", "verify") and isinstance(request.get("oneOff"), dict) else cfg
        bound = active_cfg["notion"] and active_cfg["credential"] and not managed
        grant = None
        if bound and request.get("config", {}).get("credential") == active_cfg["credential"]:
            grant = request.get("accessToken")
        with redirect_stdout(buf), redirect_stderr(buf), notion.desktop_token(grant if bound else None, bool(bound)):
            code = recaps.main(args)
        if code in (0, 2) and mode == "collect" and (cfg["topics"] or cfg["context"]):
            metadata = STATE/"metadata.json"
            folder = Path(cfg["source"]) if cfg["source"] else None
            from recap_ledger.recaps import discover
            def observations():
                for record in provenance.extract(discover(folder, STATE), "local"):
                    if not cfg["context"]:
                        record.pop("context", None)
                    if not cfg["topics"]:
                        record.pop("tags", None)
                    yield record
            with recaps.locked(STATE):
                saved = provenance.merge(provenance.load(metadata), observations())
                provenance.save(metadata, saved)
        return dict(message=buf.getvalue().strip(), failed=code == 1)
    return dict(message="Saved")


if __name__ == "__main__":
    try:
        print(json.dumps(main()))
    except (Exception, SystemExit) as exc:
        print(json.dumps(dict(failed=True, message=recaps.diagnostic(exc))))
