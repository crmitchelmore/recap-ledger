import json
import io
import sys
import tempfile
import unittest
from pathlib import Path
from unittest.mock import patch

from recap_ledger import desktop as ui
from tests.test_ledger import store


class DesktopTests(unittest.TestCase):
    def setUp(self):
        folder = tempfile.TemporaryDirectory()
        self.addCleanup(folder.cleanup)
        self.home = Path(folder.name).resolve()
        self.state = self.home / "archive"
        self.source = self.home / "store"
        store(self.source)
        self.enterContext(patch.object(ui, "STATE", self.state))
        self.enterContext(patch.object(ui.recaps, "STATE", self.state))
        self.enterContext(patch.object(ui.recaps, "options", wraps=ui.recaps.options))
        self.config = dict(source=str(self.source), interval=60, formats=["jsonl"])

    def call(self, mode):
        payload = json.dumps(dict(mode=mode, config=self.config))
        with patch.object(sys, "stdin", io.StringIO(payload)):
            return ui.main()

    def test_source_files_and_preview(self):
        self.call("save")
        self.assertFalse(self.call("collect")["failed"])
        self.assertEqual(len(self.call("refresh")["rows"]), 1)
        self.assertFalse(self.call("preview")["failed"])
        self.assertEqual((self.state/"desktop.json").stat().st_mode & 0o777, 0o600)
        self.assertFalse(self.call("check")["failed"])

    def test_managed_does_not_launch_second_writer(self):
        self.state.mkdir(mode=0o700)
        ui.write(self.state / "service.json", dict(next=1))
        with patch.object(ui.recaps, "main", side_effect=AssertionError):
            for op in ("collect", "backup", "verify"):
                self.call(op)
                self.assertEqual(ui.read(self.state / "request.json", {})["mode"], op)

    def test_reject_invalid_config(self):
        for bad in (dict(interval=0), dict(interval=1441), dict(interval=True),
                    dict(formats=["shell"]), dict(source="relative"), dict(notion=True)):
            with self.assertRaises(ui.Problem):
                ui.settings(bad)

    def test_managed_never_uses_direct_notion(self):
        self.assertNotIn("--parent", ui.cli(ui.settings(dict(notion=True), managed=True), direct=False))
