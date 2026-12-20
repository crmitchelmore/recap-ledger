import tempfile
import unittest
from pathlib import Path
from unittest.mock import patch
from recap_ledger import provenance as p
from tests.test_recaps import capture


class Provenance(unittest.TestCase):
    def setUp(self):
        self.raw = [(capture(), 42, 2, 1)]
        self.row = next(p.extract(self.raw, "local"))
        self.summary = dict(id=self.row["id"], start=self.row["start"], duration=10)

    def test_redaction(self):
        self.row.update(context={"inferredLocation": "Private Place"},
                        conversationIdentifier="hidden", wasManualCapture=False,
                        tags=["Music", "<unsafe>"])
        text = p.pretty(self.summary, p.merge({}, [self.row]))
        self.assertIn("Automatic", text)
        self.assertIn("Music · &lt;unsafe&gt;", text)
        self.assertNotIn("Private Place", text)
        self.assertNotIn("hidden", text)
        self.assertNotIn(self.row["id"], text)

    def test_timezone(self):
        text = p.pretty(self.summary, {})
        self.assertIn("1 Jul 2026 00:15", text)
        self.assertIn("BST", text)
        self.assertNotIn("Manual", text)
        self.assertNotIn("Automatic", text)

    def test_overnight(self):
        self.summary.update(start="2026-12-31T23:59:40+00:00", duration=80)
        self.assertIn("31 Dec 2026 23:59–1 Jan 00:01 GMT", p.pretty(self.summary, {}))

    def test_dst(self):
        self.summary.update(start="2026-10-25T00:55:00+00:00", duration=600)
        self.assertIn("01:55 BST–01:05 GMT", p.pretty(self.summary, {}))

    def test_newer_wins_and_hosts_preserved(self):
        records = p.merge({}, [self.row, dict(self.row, version=1),
                               dict(self.row, observed_on="another")])
        obs = records[self.row["id"]]["observations"]
        self.assertEqual(set(obs), {"local", "another"})
        self.assertEqual(obs["local"]["version"], 2)

    def test_protected_paths(self):
        with tempfile.TemporaryDirectory() as tmp:
            d = Path(tmp).resolve()
            source = d / "source"
            source.mkdir(mode=0o700)
            state = d / "state"
            state.mkdir(mode=0o700)
            for path in (state / "STATUS.json", state / "archive.sqlite3",
                         state / "Recaps.json", source / "metadata.json"):
                with self.assertRaises(p.Problem):
                    p.refresh(path, host="one", state=state, folder=source)
                self.assertFalse(path.exists())
            path = state / "metadata.json"
            path.write_text("{}")
            path.chmod(0o644)
            with self.assertRaises(p.Problem):
                p.save(path, {"private": True})
            with self.assertRaises(p.Problem):
                p.load(path)
            path.chmod(0o600)
            path.write_text('{"unrelated": true}')
            with self.assertRaises(p.Problem):
                p.refresh(path, host="one", state=state, folder=source)

    def test_private_refresh(self):
        with tempfile.TemporaryDirectory() as tmp:
            d = Path(tmp).resolve()
            path = d / "metadata.json"
            with patch("recap_ledger.recaps.discover", return_value=self.raw):
                p.refresh(path, host="one", state=d)
                before = path.read_bytes()
                p.refresh(path, host="one", state=d)
            self.assertEqual(path.stat().st_mode & 0o777, 0o600)
            self.assertEqual(before, path.read_bytes())
            self.assertIn(self.row["id"], p.load(path))
