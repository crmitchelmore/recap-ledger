"""Checkout compatibility shim for recap_ledger.ledger."""
import importlib
import sys

sys.modules[__name__] = importlib.import_module("recap_ledger.ledger")
