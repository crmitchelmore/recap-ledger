"""Print a LaunchAgent to stdout. No installation or account changes."""
import plistlib, stat, sys
from pathlib import Path
from typing import Any

if __name__ == "__main__" and sys.flags.safe_path:
    root = str(Path(__file__).resolve().parent.parent)
    if root not in sys.path:
        sys.path.append(root)

from recap_ledger import recaps
from recap_ledger.private_io import BIDI_CONTROL, Problem

__all__ = ["config", "main"]


def config(parent: str | None = None, *, args=None) -> dict[str, Any]:
    if args is None:
        args = recaps.options(["--parent", str(parent)] if parent else [], scheduled=True)
    exe = sys.executable
    if (not exe or not Path(exe).is_absolute() or BIDI_CONTROL.search(exe)
            or any(ord(c) < 32 or ord(c) == 127 for c in exe)):
        raise Problem("Unsupported Python executable path")
    pkg_dir = Path(__file__).resolve().parent
    checkout_shim = pkg_dir.parent / "recaps.py"
    if checkout_shim.is_file() and stat.S_ISREG(checkout_shim.stat().st_mode):
        command = [exe, "-IB", str(checkout_shim)]
    else:
        collector = pkg_dir / "recaps.py"
        if not collector.is_file() or not stat.S_ISREG(collector.stat().st_mode):
            raise Problem("Collector script missing from package")
        command = [exe, "-IB", "-m", "recap_ledger"]
    defaults = (("source", None), ("state", recaps.STATE), ("output", None), ("parent", None),
                ("zone", None), ("stale_hours", recaps.DEFAULT_STALE_HOURS),
                ("lock_wait", recaps.DEFAULT_LOCK_WAIT))
    for name, default in defaults:
        if (value := getattr(args, name)) != default:
            command.extend(["--" + name.replace("_", "-"), str(value)])
    for name in args.export:
        command.extend(["--export", name])
    if args.verify:
        command.append("--verify")
    return dict(Label=args.label, ProgramArguments=command, Umask=0o077,
                StartInterval=60 * args.interval_minutes, RunAtLoad=not args.no_run_at_load,
                LowPriorityIO=True, Nice=10, ExitTimeOut=30, ProcessType="Background")


def grant_hint() -> str:
    return f"Full Disk Access binary: {Path(sys.executable).resolve()}"


def main(argv=None) -> int:
    args = recaps.options(argv, scheduled=True)
    try:
        plistlib.dump(config(args=args), sys.stdout.buffer)
        if sys.stderr.isatty():
            print(grant_hint(), file=sys.stderr)
    except BrokenPipeError:
        return 0
    except Exception as error:
        print(recaps.diagnostic(error), file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main())
