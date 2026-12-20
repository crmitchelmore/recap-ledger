"""Checkout compatibility shim for recap_ledger.private_io."""
import importlib
import sys

sys.modules[__name__] = importlib.import_module("recap_ledger.private_io")
