import csv
import io
import json
import os
import stat
from html.parser import HTMLParser
from unittest.mock import patch

from recap_ledger import destinations as d
from recap_ledger import recaps as r
from tests.test_ledger import NOW, Sandbox, blob, store


class Tags(HTMLParser):
    def __init__(self):
        super().__init__()
        self.tags = []
        self.content = []

    def handle_starttag(self, tag, attrs):
        self.tags.append(tag)

    def handle_data(self, data):
        self.content.append(data)


class Formats(Sandbox):
    def setUp(self):
        super().setUp()
        r.initialize(self.db)

    def render(self, name):
        return "".join(r.FORMATS[name][1](r.records(self.db)))

    def load(self, *values):
        r.collect(self.db, [(v, 1, i, 1) for i, v in enumerate(values)], NOW)

    def test_jsonl(self):
        self.load(blob(2, "Last"), blob(1, 'A\n"b"\\✨'))
        lines = self.render("jsonl").split("\n")
        self.assertEqual(len(lines), 3)
        first, second = map(json.loads, lines[:2])
        self.assertEqual(first["title"], 'A\n"b"\\✨')
        self.assertEqual(first["local_start"], "2026-07-01T00:15:00+01:00")
        self.assertLess(first["id"], second["id"])
        self.assertEqual(first["sections"], [["Ideas", ["one"]]])
        self.assertEqual(first["points"], ["one", "two"])

    def test_unicode_lines(self):
        value = "one\x85two\u2028ATTENDEE:bad\u2029END:VEVENT"
        self.load(blob(title=value))
        lines = self.render("jsonl").splitlines()
        self.assertEqual(len(lines), 1)
        self.assertEqual(json.loads(lines[0])["title"], value)
        self.assertFalse(any(s.startswith("ATTENDEE:") for s in self.render("ics").splitlines()))

    def test_csv_injection(self):
        attacks = ["=1+1", "+1", "-2", "@cmd", "  \tfoo", "\rbar", "\n=1", "\u200b+1",
                   "\ufeff@danger", "\u00a0－1", "＝1", '="a",\r\n"=b"']
        self.load(*(blob(i, x, summary=x) for i, x in enumerate(attacks)))
        text = self.render("csv")
        rows = list(csv.DictReader(io.StringIO(text, newline="")))
        self.assertEqual([row["title"] for row in rows], ["'" + x for x in attacks])
        for row in rows:
            self.assertEqual(row["title"], row["summary"])
            self.assertEqual(json.loads(row["points_json"]), ["one", "two"])
            self.assertEqual(row["zone"], "BST")
            self.assertEqual(len(row), 9)
        self.assertTrue(text.endswith("\r\n"))
        self.assertEqual(d.cell('ordinary "quoted" text'), 'ordinary "quoted" text')

    def test_html(self):
        value = '"><script>alert(1)</script><img src="https://example.invalid"><a href="x">&'
        self.load(blob(title=value, summary=value, keypoints=[value],
                       keypointSections=[{"title": value, "keyPoints": [value]}]))
        text = self.render("html")
        parsed = Tags()
        parsed.feed(text)
        self.assertTrue(set(parsed.tags).isdisjoint({"a", "img", "script", "iframe"}))
        self.assertEqual(parsed.content.count(value), 4)
        self.assertIn("default-src 'none'", text)
        self.assertEqual(parsed.tags.count("li"), 1)

    def test_markdown(self):
        attack = "    ![[private]]\r\n---\n# tag\n[click](https://example.invalid)\n<img> `code`"
        self.load(blob(title=attack, summary=attack, keypoints=[attack]))
        text = self.render("markdown")
        for value in ["[[", "<img", "[click]", "---", "# tag", "https:", "`code`"]:
            self.assertNotIn(value, text)
        self.assertIn("## 2026-07-01\n", text)
        self.assertIn("### 00:15 BST · ", text)
        self.assertIn("<br>", text)
        self.assertEqual(text.count("- one\n"), 1)

    def test_calendar(self):
        attack = "🌲" * 300 + "\r\nEND:VEVENT\rATTENDEE:test;foo,bar\\etc"
        self.load(blob(title=attack, summary=attack))
        text = self.render("ics")
        self.assertTrue(text.endswith("END:VCALENDAR\r\n"))
        for line in text.split("\r\n"):
            self.assertLessEqual(len(line.encode()), 75)
        unfolded = text.replace("\r\n ", "")
        self.assertEqual(unfolded.count("\r\nEND:VEVENT"), 1)
        self.assertNotIn("\r\nATTENDEE", unfolded)
        self.assertIn(r"\nEND:VEVENT\nATTENDEE:test\;foo\,bar\\etc", unfolded)
        self.assertIn("🌲" * 300, unfolded)
        self.assertIn("DTSTART:20260630T231500Z\r\n", unfolded)
        self.assertIn("DURATION:PT10S\r\n", unfolded)
        self.assertIn("CLASS:PRIVATE\r\nTRANSP:TRANSPARENT", unfolded)

    def test_calendar_revisions(self):
        self.load(blob())
        before = self.render("ics")
        self.load(blob(), blob(title="Revised", captureInterval={"start": 0, "duration": 0}))
        after = self.render("ics")
        self.assertIn("SEQUENCE:0", before)
        self.assertIn("SEQUENCE:1", after)
        self.assertNotIn("DURATION", after)
        self.assertEqual([s for s in before.splitlines() if s.startswith("UID:")],
                         [s for s in after.splitlines() if s.startswith("UID:")])

    def test_empty(self):
        self.assertEqual(self.render("jsonl"), "")
        self.assertEqual(json.loads(self.render("json")), {"schema": 1, "captures": []})
        self.assertEqual(len(self.render("csv").splitlines()), 1)
        self.assertNotIn("BEGIN:VEVENT", self.render("ics"))
        self.assertIn("</html>", self.render("html"))
        self.assertIn("# Siri Recaps", self.render("markdown"))
        self.assertIn("Siri Recaps", self.render("text"))
        self.assertIn("#+TITLE: Siri Recaps", self.render("org"))

    def test_json_format(self):
        value = "line\x85break\u2028and\u2029more"
        self.load(blob(2, "Second"), blob(1, value, captureInterval={"start": 0, "duration": -0.0}))
        raw = self.render("json")
        self.assertEqual(len(raw.splitlines()), 1)
        doc = json.loads(raw)
        self.assertEqual(doc["schema"], 1)
        self.assertEqual(len(doc["captures"]), 2)
        self.assertEqual(doc["captures"][0]["title"], value)
        self.assertEqual(doc["captures"][0]["duration"], 0)
        self.assertFalse(str(doc["captures"][0]["duration"]).startswith("-"))

    def test_plain_text_format(self):
        self.load(blob(1, title="Morning\u2028Sync", summary="Line1\x85Line2",
                       keypointSections=[{"title": "Next", "keyPoints": ["Alpha\nBeta"]}],
                       keypoints=["Alpha\nBeta", "Gamma"]))
        text = self.render("text")
        self.assertIn("=== 2026-07-01 ===", text)
        self.assertIn("00:15 BST · Morning Sync (10s)", text)
        self.assertIn("Line1\nLine2", text)
        self.assertIn("  - Alpha\n    Beta\n", text)
        self.assertIn("  - Gamma\n", text)

    def test_org_overlapping_delimiters(self):
        payload = "[[[shell:example]] {{{{macro}}} <<<<radio>>>"
        self.load(blob(1, title=payload, summary=payload))
        text = self.render("org")
        for active in ("[[", "{{{", "<<<"):
            self.assertNotIn(active, text)
        self.assertIn(payload, text.replace("\u200b", ""))

    def test_org_format(self):
        self.load(blob(
            1, title="TODO Plan\n* Injected :work:tag:",
            summary=("* Fake heading\n#+INCLUDE: /etc/passwd\n# comment\n| a | b |\n"
                     ":PROPERTIES:\n[[shell:id]] [[elisp:(evil)]] src_sh{id} call_x()\n"
                     "{{{macro}}} <<<radio>>> <2026-07-01 Wed> Normal"),
            keypointSections=[
                {"title": "TODO Actions :secret:", "keyPoints": ["* Sub\n#+BEGIN_SRC sh"]},
                {"title": "COMMENT Hidden", "keyPoints": ["item"]},
            ],
            keypoints=[]))
        text = self.render("org")
        self.assertIn("#+TITLE: Siri Recaps\n", text)
        self.assertIn("#+PROPERTY: header-args :eval never\n", text)
        self.assertIn("* 2026-07-01\n", text)
        self.assertIn("** 00:15 BST · \u200bTODO Plan * Injected", text)
        self.assertIn(":DURATION: 10s\n", text)
        self.assertIn(",* Fake heading\n", text)
        self.assertIn(",#+INCLUDE: /etc/passwd\n", text)
        self.assertIn(",# comment\n", text)
        self.assertIn(",| a | b |\n", text)
        self.assertNotIn("\n* Fake heading\n", text)
        self.assertNotIn("\n#+INCLUDE:", text)
        for active in ("[[shell:", "[[elisp:", "src_sh", "call_x", "{{{macro}}}",
                       "<<<radio>>>", "<2026-07-01", "*** TODO", "*** COMMENT", ":work:tag:"):
            self.assertNotIn(active, text, active)
        plain = text.replace("\u200b", "")
        for original in ("[[shell:id]]", "src_sh{id}", "call_x()", "{{{macro}}}",
                         "<<<radio>>>", "<2026-07-01 Wed>", "TODO Actions", "COMMENT Hidden"):
            self.assertIn(original, plain, original)

    def test_markdown_list_heading_spacing(self):
        self.load(blob(1, keypointSections=[
            {"title": "First", "keyPoints": ["one"]},
            {"title": "Second", "keyPoints": ["two"]},
        ], keypoints=[]))
        text = self.render("markdown")
        self.assertIn("- one\n\n#### Second\n\n", text)

    def test_html_enrichment(self):
        self.load(blob(1, captureInterval={"start": 0, "duration": 3665}))
        text = self.render("html")
        self.assertIn('id="day-2001-01-01"', text)
        self.assertIn("@media print", text)
        self.assertIn("(1h 01m 05s)", text)
        self.assertIn("<ul>\n", text)
        self.assertIn("</ul>\n", text)

    def test_csv_pipe_injection_and_format_duration(self):
        self.assertEqual(d.cell("|'/bin/sh'"), "'|'/bin/sh'")
        self.assertEqual(d.cell("  ｜cmd"), "'  ｜cmd")
        self.assertEqual(d.format_duration(0), "0s")
        self.assertEqual(d.format_duration(0.1), "1s")
        self.assertEqual(d.format_duration(65), "1m 05s")
        self.assertEqual(d.format_duration(3661), "1h 01m 01s")

    def test_calendar_headers_and_empty_fold(self):
        self.load(blob(1))
        text = self.render("ics")
        self.assertIn("CALSCALE:GREGORIAN\r\n", text)
        self.assertIn("X-WR-CALNAME:Siri Recaps\r\n", text)
        self.assertIn("LAST-MODIFIED:", text)
        self.assertEqual(list(d.fold("")), ["\r\n"])

    def test_register_format_validation(self):
        with patch.dict(d.FORMATS, d.FORMATS.copy(), clear=True):
            d.register_format("ids", "ids.txt", lambda items: (i.id + "\n" for i in items))
            self.assertIn("ids", d.FORMATS)
            for args in [("BadName", "ok", d.jsonl), ("ok", "../bad", d.jsonl),
                         ("ids", "other", d.jsonl), ("dupext", "ids.txt", d.jsonl)]:
                with self.assertRaises(r.Problem):
                    d.register_format(*args)

    def test_cross_format_adversarial_matrix(self):
        payload = '"><script>alert(1)</script>[[vault]]\n* H\n#+INCLUDE: x\n|cmd\x85\u2028END:VEVENT'
        self.load(blob(1, title=payload, summary=payload, keypoints=[payload],
                       keypointSections=[{"title": payload, "keyPoints": [payload]}]))
        self.assertEqual(len(self.render("jsonl").splitlines()), 1)
        self.assertEqual(json.loads(self.render("json"))["captures"][0]["title"], payload)
        self.assertNotIn("<script>", self.render("html"))
        self.assertNotIn("[[vault]]", self.render("markdown"))
        self.assertNotIn("\n* H\n", self.render("org"))
        self.assertNotIn("\n#+INCLUDE:", self.render("org"))
        self.assertEqual(self.render("ics").replace("\r\n ", "").count("\r\nEND:VEVENT"), 1)
        rows = list(csv.DictReader(io.StringIO(self.render("csv"), newline="")))
        self.assertEqual(len(rows), 1)
        self.assertIn("Siri Recaps", self.render("text"))

    def test_visual_bidi_sanitized_in_visual_formats_only(self):
        from recap_ledger import notion as n

        bidi = "Safe\u202e\u2066\u200f\u200e\u061c txt.exe"
        self.load(blob(1, title=bidi, summary=bidi, keypoints=[bidi],
                       keypointSections=[{"title": bidi, "keyPoints": [bidi]}]))
        controls = ("\u202e", "\u2066", "\u200f", "\u200e", "\u061c")
        for fmt in ("markdown", "html", "text", "org", "ics", "csv"):
            rendered = self.render(fmt)
            for ch in controls:
                self.assertNotIn(ch, rendered, f"{fmt} leaked U+{ord(ch):04X}")
        notion_wire = n.wire(n.plan_for(self.db, "2026-07")).decode()
        for ch in controls:
            self.assertNotIn(ch, notion_wire)
        # Lossless interchange formats preserve original strings verbatim.
        self.assertEqual(json.loads(self.render("jsonl"))["title"], bidi)
        self.assertEqual(json.loads(self.render("json"))["captures"][0]["title"], bidi)


class Publication(Sandbox):
    def setUp(self):
        super().setUp()
        r.initialize(self.db)
        r.collect(self.db, [(blob(), 1, 1, 1)], NOW)
        self.folder = self.root / "files"
        self.path = self.folder / "Recaps.jsonl"
        self.export = r.FileExport(self.path, d.jsonl)

    def revise(self):
        r.collect(self.db, [(blob(title="Revised", date="2026-01-01T00:00:00Z"), 2, 1, 1)], NOW)

    def test_managed_update(self):
        self.assertTrue(self.export(self.db)["changed"])
        before = self.path.stat()
        self.assertFalse(self.export(self.db)["changed"])
        self.assertEqual(self.path.stat().st_ino, before.st_ino)
        self.assertEqual(self.path.stat().st_mtime_ns, before.st_mtime_ns)
        self.revise()
        self.assertTrue(self.export(self.db)["changed"])
        self.assertEqual(json.loads(self.path.read_bytes())["title"], "Revised")
        self.assertEqual(stat.S_IMODE(self.path.stat().st_mode), 0o600)
        self.assertEqual(stat.S_IMODE(self.folder.stat().st_mode), 0o700)
        self.path.unlink()
        self.assertTrue(self.export(self.db)["changed"])
        self.assertEqual(self.db.execute("SELECT pending FROM file_exports").fetchone(), (None,))

    def test_stop_at_unmanaged_or_edited(self):
        self.folder.mkdir(mode=0o700)
        self.path.touch(mode=0o600)
        for edited in (False, True):
            if edited:
                self.path.unlink()
                self.export(self.db)
            self.path.write_text("Leave alone")
            with self.assertRaisesRegex(r.Problem, "edited"):
                self.export(self.db)
            self.assertEqual(self.path.read_text(), "Leave alone")

    def test_symlink_and_modes(self):
        self.folder.mkdir(mode=0o700)
        self.path.symlink_to(self.root / "absent")
        with self.assertRaises(r.Problem):
            self.export(self.db)
        self.path.unlink()
        self.folder.chmod(0o755)
        with self.assertRaises(r.Problem):
            self.export(self.db)
        self.assertFalse(self.path.exists())

    def test_render_failure(self):
        self.export(self.db)
        before = self.path.read_bytes()

        def fail(items):
            yield "incomplete"
            raise ValueError

        with self.assertRaises(ValueError):
            r.FileExport(self.path, fail)(self.db)
        self.assertEqual(before, self.path.read_bytes())
        self.assertEqual(list(self.folder.iterdir()), [self.path])

    def test_rename_failure(self):
        self.export(self.db)
        before = self.path.read_bytes()
        self.revise()
        with patch.object(os, "replace", side_effect=OSError):
            with self.assertRaises(OSError):
                self.export(self.db)
        self.assertEqual(before, self.path.read_bytes())
        self.assertTrue(self.export(self.db)["changed"])
        self.assertEqual(list(self.folder.iterdir()), [self.path])

    def test_lost_acknowledgement(self):
        publish = d.publish

        def lost(*args):
            publish(*args)
            raise OSError

        with patch.object(d, "publish", lost):
            with self.assertRaises(OSError):
                self.export(self.db)
        self.assertIsNotNone(self.db.execute("SELECT pending FROM file_exports").fetchone()[0])
        self.assertFalse(self.export(self.db)["changed"])
        self.assertEqual(self.db.execute("SELECT pending FROM file_exports").fetchone(), (None,))

    def test_concurrent_edit(self):
        self.export(self.db)
        self.revise()

        def edit(items):
            self.path.write_text("Surprise")
            yield from d.jsonl(items)

        with self.assertRaisesRegex(r.Problem, "changed"):
            r.FileExport(self.path, edit)(self.db)
        self.assertEqual(self.path.read_text(), "Surprise")

    def test_cli_multi(self):
        store(self.source)
        flags = [arg for name in r.FORMATS for arg in ("--export", name)]
        code, report, _ = self.cli("--source", self.source, *flags, "--output", self.folder)
        self.assertIn(code, (0, 2))
        self.assertEqual(set(json.loads(report)["exports"]), set(r.FORMATS))
        before = (self.state / "status.json").read_bytes()
        self.path.write_text("changed")
        with patch.object(r, "discover", side_effect=AssertionError):
            code, report, _ = self.cli("--export-only", *flags, "--output", self.folder)
        self.assertEqual(code, 1)
        results = json.loads(report)["exports"]
        self.assertFalse(results["jsonl"]["ok"])
        self.assertTrue(results["html"]["ok"])
        self.assertFalse(results["csv"]["changed"])
        self.assertEqual((self.state / "status.json").read_bytes(), before)
        self.secret.assert_not_called()
        self.network.assert_not_called()

    def test_paused_archive(self):
        store(self.source, b"bad")
        self.assertEqual(self.cli("--source", self.source, "--export", "csv")[0], 1)
        code, out, _ = self.cli("--export-only", "--export", "csv")
        self.assertEqual(code, 1)
        self.assertIn("paused", out)
        self.assertFalse((self.state / "exports").exists())

    def test_extend_registry(self):
        def ids(items):
            for item in items:
                yield item.id + "\n"

        store(self.source)
        with patch.dict(r.FORMATS, {"ids": ("txt", ids)}):
            code, report, _ = self.cli("--source", self.source, "--export", "ids")
        self.assertIn(code, (0, 2))
        self.assertTrue(json.loads(report)["exports"]["ids"]["ok"])
        result = self.state / "exports" / "Recaps.txt"
        self.assertEqual(result.read_text(), r.uuid.UUID(int=1).hex + "\n")

    def test_reject_option_errors(self):
        for flags in [("--export-only",), ("--output", self.folder), ("--export", "all"),
                      ("--export", "csv", "--output", self.source, "--source", self.source),
                      ("--export", "csv", "--output", self.state), ("--search", "", "--export", "ics")]:
            self.assertEqual(self.cli(*flags)[0], 2)
        self.assertEqual(self.cli("--export-only", "--export", "jsonl")[0], 1)
        self.assertFalse(self.folder.exists())

    def test_dry_run_file_export(self):
        preview = self.export(self.db, dry_run=True)
        self.assertTrue(preview["dry_run"])
        self.assertTrue(preview["changed"])
        self.assertGreater(preview["bytes"], 0)
        self.assertFalse(self.folder.exists())
        self.assertEqual(self.db.execute("SELECT count(*) FROM file_exports").fetchone(), (0,))
        # After real export, dry-run reports unchanged.
        self.export(self.db)
        self.assertFalse(self.export(self.db, dry_run=True)["changed"])
        # Edited file is caught even during dry-run.
        self.path.write_text("manual edit")
        with self.assertRaisesRegex(r.Problem, "edited"):
            self.export(self.db, dry_run=True)

    def test_duplicate_output_filename(self):
        store(self.source)
        with patch.dict(r.FORMATS, {"dup": ("txt", d.plain_text)}):
            code, report, _ = self.cli("--source", self.source, "--export", "text", "--export", "dup")
        self.assertEqual(code, 1)
        self.assertIn("Duplicate export destination", report)

    def test_custom_output_staging_sweep(self):
        self.folder.mkdir(mode=0o700)
        orphan = self.folder / ".recaps-0123456789abcdef"
        orphan.write_text("partial")
        sentinel = self.root / "sentinel.txt"
        sentinel.write_text("keep")
        link = self.folder / ".recaps-link"
        link.symlink_to(sentinel)
        other_dir = self.folder / ".snapshot-unrelated"
        other_dir.mkdir(mode=0o700)
        # Dry run never removes staging files.
        self.export(self.db, dry_run=True)
        self.assertTrue(orphan.exists())
        # Real export sweeps orphan .recaps-* while preserving symlinks and unrelated dirs.
        self.assertTrue(self.export(self.db)["changed"])
        self.assertFalse(orphan.exists())
        self.assertTrue(link.is_symlink())
        self.assertEqual(sentinel.read_text(), "keep")
        self.assertTrue(other_dir.is_dir())

    def test_apfs_normalized_receipt_keys(self):
        import sys
        if sys.platform != "darwin":
            return
        nfc_dir = self.root / "Caf\u00e9"
        nfd_dir = self.root / "Cafe\u0301"
        upper_dir = self.root / "CAF\u00c9"
        first = r.FileExport(nfc_dir / "Recaps.jsonl", d.jsonl)
        self.assertTrue(first(self.db)["changed"])
        self.assertFalse(r.FileExport(nfd_dir / "Recaps.jsonl", d.jsonl)(self.db)["changed"])
        if upper_dir.exists() and os.path.samestat(nfc_dir.stat(), upper_dir.stat()):
            self.assertFalse(r.FileExport(upper_dir / "Recaps.jsonl", d.jsonl)(self.db)["changed"])


class Scale(Sandbox):
    def assert_streaming(self, name, count, min_bytes):
        import tracemalloc

        tracing = tracemalloc.is_tracing()
        if not tracing:
            tracemalloc.start()
        try:
            size = sum(len(chunk.encode()) for chunk in r.FORMATS[name][1](r.records(self.db)))
            peak = tracemalloc.get_traced_memory()[1]
        finally:
            if not tracing:
                tracemalloc.stop()
        self.assertGreater(size, min_bytes, name)
        if not tracing:
            self.assertLess(peak, size // 4, name)

    def test_streaming_jsonl(self):
        r.initialize(self.db)
        _, start, body = r.decode(blob(summary="x" * 1024))
        self.db.executemany("INSERT INTO captures VALUES(?,?,?,1,1,1,'2026-07',0)",
                            ((r.uuid.UUID(int=i).hex, start, body) for i in range(4096)))
        self.assert_streaming("jsonl", 4096, 4 * 1024 * 1024)

    def test_streaming_new_formats(self):
        r.initialize(self.db)
        _, start, body = r.decode(blob(summary="y" * 1024))
        self.db.executemany("INSERT INTO captures VALUES(?,?,?,1,1,1,'2026-07',0)",
                            ((r.uuid.UUID(int=i).hex, start, body) for i in range(2048)))
        for name in ("json", "text", "org"):
            self.assert_streaming(name, 2048, 2 * 1024 * 1024)
