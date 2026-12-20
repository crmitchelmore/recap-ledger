"""Module entry point for `python3 -IB -m recap_ledger`."""
import sys

from recap_ledger.recaps import main

if __name__ == "__main__":
    sys.exit(main())
