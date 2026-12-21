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

    def test_disconnect_only_changes_notion_settings(self):
        self.config.update(notion=True, parent="a"*32, credential="account")
        self.call("save")
        self.call("disconnect")
        cfg=self.call("refresh")["config"]
        self.assertFalse(cfg["notion"])
        self.assertEqual(cfg["credential"], "")
        self.assertEqual(cfg["parent"], "")
        self.assertEqual(cfg["formats"], ["jsonl"])

    def test_missing_app_grant_never_falls_back(self):
        with patch.dict("os.environ", NOTION_TOKEN="other-account"):
            with ui.notion.desktop_token(None, True):
                with self.assertRaises(ui.Problem):
                    ui.notion.load_token()
            with ui.notion.desktop_token("selected-account", True):
                self.assertEqual(ui.notion.load_token(), "selected-account")
            self.assertEqual(ui.notion.load_token(), "other-account")

    def test_missing_grant_preserves_local_collection(self):
        self.config.update(notion=True, parent="a"*32, credential="account")
        self.call("save")
        with patch.dict("os.environ", NOTION_TOKEN="unrelated"), patch.object(ui.notion.Notion, "request", side_effect=AssertionError) as send:
            result=self.call("collect")
            self.assertTrue(result["failed"])
            send.assert_not_called()
            self.assertEqual(len(self.call("refresh")["rows"]),1)

    def test_one_off_export_does_not_modify_saved_settings(self):
        self.call("save")
        self.assertFalse(self.call("collect")["failed"])
        one_off_dir = self.home / "oneoff"
        payload = json.dumps(dict(
            mode="export",
            config=self.config,
            oneOff=dict(formats=["csv"], output=str(one_off_dir)),
        ))
        with patch.object(sys, "stdin", io.StringIO(payload)):
            res = ui.main()
        self.assertFalse(res["failed"])
        self.assertTrue((one_off_dir / "Recaps.csv").exists())
        saved = self.call("refresh")["config"]
        self.assertEqual(saved["formats"], ["jsonl"])
        self.assertEqual(saved["output"], "")

    def test_stale_alerts_can_be_disabled(self):
        self.config.update(staleAlerts=False)
        self.call("save")
        ui.write(self.state / "status.json", dict(stale=True))
        self.assertFalse(self.call("refresh")["stale"])
        self.config.update(staleAlerts=True)
        self.call("save")
        self.assertTrue(self.call("refresh")["stale"])

    def test_doctor_checks_configured_source(self):
        self.call("save")
        res = self.call("doctor")
        doc = json.loads(res["message"])
        self.assertEqual(doc["source_access"], "ok")

    def test_refresh_preserves_library_after_leaving_managed_mode(self):
        self.call("save")
        self.assertFalse(self.call("collect")["failed"])
        # Simulate a desktop.json written under managed worker mode (notion=True, parent="")
        ui.write(self.state / "desktop.json", dict(ui.DEFAULTS, notion=True, parent="", formats=["markdown"]))
        refreshed = self.call("refresh")
        self.assertEqual(len(refreshed["rows"]), 1)
        self.assertFalse(refreshed["config"]["notion"])
