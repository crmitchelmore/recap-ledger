"""Checkout compatibility shim for recap_ledger.schedule."""
import importlib
import sys
from pathlib import Path

if __name__ == "__main__":
    if sys.flags.safe_path:
        # Append after stdlib so checkout files can never shadow stdlib modules.
        root = str(Path(__file__).resolve().parent)
        if root not in sys.path:
            sys.path.append(root)
    sys.exit(importlib.import_module("recap_ledger.schedule").main())
else:
    sys.modules[__name__] = importlib.import_module("recap_ledger.schedule")
