"""Checkout compatibility shim for recap_ledger.notion."""
import importlib
import sys

sys.modules[__name__] = importlib.import_module("recap_ledger.notion")
