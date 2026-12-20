"""Notion tests never resolve a hostname or request a credential."""
import json
import os
import subprocess
from unittest.mock import MagicMock, patch

from recap_ledger import notion as n
from recap_ledger import recaps as r
from tests.test_ledger import LEGACY, NOW, Sandbox, blob, store
from tests.test_recaps import Fake


class Transport(Sandbox):
    def setUp(self):
        super().setUp()
        self.sleep = self.enterContext(patch.object(n.time, "sleep"))
        self.network.side_effect = None
        self.connection = self.network.return_value
        self.client = n.Notion("fixture-secret")

    def reply(self, *responses):
        results = []
        for item in responses:
            if isinstance(item, Exception):
                results.append(item)
                continue
            status, data, wait = item
            response = MagicMock(status=status)
            response.read.return_value = data
            response.getheader.return_value = wait
            results.append(response)
        self.connection.getresponse.side_effect = results

    def test_paced_retry(self):
        self.reply((429, b"", "3"), TimeoutError(), (200, b'{"ok":true}', None))
        self.assertTrue(self.client.request("GET", "pages")["ok"])
        self.sleep.assert_any_call(3)
        self.assertEqual(self.connection.close.call_count, 3)
        self.assertEqual(self.network.call_args.args, ("api.notion.com",))
        self.assertEqual(self.network.call_args.kwargs["timeout"], 30)
        self.assertIs(self.network.call_args.kwargs["context"], self.client.tls_context)

    def test_transient_budget(self):
        self.reply(*[(503, b"", None)] * 4)
        with self.assertRaisesRegex(r.Problem, "503"):
            self.client.request("GET", "pages")
        self.assertEqual(self.connection.request.call_count, 3)

    def test_mutations_never_replay(self):
        for verb in ("PATCH", "POST", "DELETE"):
            for error in (TimeoutError("private"), (429, b"", "1"), (503, b"", None)):
                self.connection.reset_mock()
                self.reply(error)
                with self.assertRaises(r.Problem) as exc:
                    self.client.request(verb, "blocks", {"value": "🌵"})
                self.assertNotIn("private", str(exc.exception))
                self.assertEqual(self.connection.request.call_count, 1)
                self.assertEqual(self.connection.request.call_args.args[2], n.wire({"value": "🌵"}))

    def test_non_retryable(self):
        for result in [(403, b"private", None), (302, b"", None), (429, b"", "60"),
                       (429, b"", "never"), (200, b"[]", None), (200, b"private", None)]:
            self.connection.reset_mock()
            self.reply(result)
            with self.assertRaises(r.Problem) as exc:
                self.client.request("GET", "blocks")
            self.assertNotIn("private", str(exc.exception))
            self.assertEqual(self.connection.request.call_count, 1)

    def test_response_limit(self):
        self.reply((200, b"12345", None))
        with patch.object(n, "MAX_RESPONSE", 4), self.assertRaisesRegex(r.Problem, "Oversized"):
            self.client.request("GET", "blocks")

    def test_token(self):
        for token in ("", "bad value", "a\nb", "ß", "x" * 4097):
            with self.assertRaises(r.Problem):
                n.Notion(token)
        self.network.assert_not_called()

    def test_pagination(self):
        with patch.object(self.client, "request", side_effect=[
            dict(results=[dict(id="1", parent=dict(type="page_id", page_id="page"))],
                 has_more=True, next_cursor="a&b"),
            dict(results=[dict(id="2")], has_more=False),
        ]) as request:
            self.assertEqual([o["id"] for o in self.client.children("page")], ["1", "2"])
            self.assertIn("start_cursor=a%26b", request.call_args.args[1])

    def test_malformed_page(self):
        for data in [dict(results=[], has_more=True, next_cursor=None),
                     dict(results=[], has_more=True, next_cursor="cycle"),
                     dict(results=[], has_more=False, next_cursor="unexpected"),
                     dict(results=[dict(id="1", parent=dict(type="block_id", block_id="other"))],
                          has_more=False),
                     dict(results=[dict(id="1"), dict(id="1")], has_more=False),
                     dict(results=[dict(id="../wrong")], has_more=False),
                     dict(results=[], has_more=1)]:
            with patch.object(self.client, "request", return_value=data) as get:
                with self.assertRaises(r.Problem):
                    list(self.client.children("page"))
                self.assertLessEqual(get.call_count, 2)

    def test_method_and_endpoint_validation(self):
        with self.assertRaisesRegex(r.Problem, "method"):
            self.client.request("PUT", "pages")
        for bad in ("", "/pages", "blocks/../pages", "pages\r\nX-Inject: 1", "pages foo"):
            with self.assertRaisesRegex(r.Problem, "endpoint"):
                self.client.request("GET", bad)
        self.network.assert_not_called()

    def test_headers_content_type_and_user_agent(self):
        self.reply((200, b'{"ok":true}', None), (200, b'{"ok":true}', None))
        self.client.request("GET", "pages")
        get_headers = self.connection.request.call_args.args[3]
        self.assertNotIn("Content-Type", get_headers)
        self.assertTrue(get_headers["User-Agent"].startswith("RecapLedger/"))
        self.client.request("POST", "pages", {"x": 1})
        post_headers = self.connection.request.call_args.args[3]
        self.assertEqual(post_headers["Content-Type"], "application/json")

    def test_retry_after_whitespace_and_http_date(self):
        from datetime import UTC, datetime, timedelta
        import email.utils

        soon = email.utils.format_datetime(datetime.now(UTC) + timedelta(seconds=2), usegmt=True)
        far = email.utils.format_datetime(datetime.now(UTC) + timedelta(seconds=120), usegmt=True)
        self.reply((429, b"", " 2 "), (429, b"", soon), (200, b'{"ok":true}', None))
        self.assertTrue(self.client.request("GET", "pages")["ok"])
        self.sleep.assert_any_call(2)
        self.connection.reset_mock()
        self.reply((429, b"", far))
        with self.assertRaisesRegex(r.Problem, "429"):
            self.client.request("GET", "pages")
        self.assertEqual(self.connection.request.call_count, 1)

    def test_response_nan_rejected(self):
        self.reply((200, b'{"x":NaN}', None))
        with self.assertRaisesRegex(r.Problem, "Malformed"):
            self.client.request("GET", "blocks")

    def test_pagination_cap_and_malformed_items(self):
        counter = iter(range(100))
        with patch.object(n, "MAX_PAGES", 2), \
                patch.object(self.client, "request",
                             side_effect=lambda *a: dict(results=[], has_more=True,
                                                         next_cursor=f"c{next(counter)}")):
            with self.assertRaisesRegex(r.Problem, "pagination"):
                list(self.client.children("page"))
        for bad_results in (["not-a-dict"], [{}]):
            with patch.object(self.client, "request",
                              return_value=dict(results=bad_results, has_more=False)):
                with self.assertRaisesRegex(r.Problem, "listing"):
                    list(self.client.children("page"))

    def test_read_malformed_shapes(self):
        for bad in (
            "not-a-dict",
            {"type": [], "has_children": False},
            {"type": "paragraph", "has_children": False, "paragraph": "bad"},
            {"type": "paragraph", "has_children": False, "paragraph": {"rich_text": "bad"}},
            {"type": "paragraph", "has_children": False, "paragraph": {"rich_text": [123]}},
            {"type": "paragraph", "has_children": False,
             "paragraph": {"rich_text": [{"type": "text", "text": {}, "plain_text": "x"}]}},
            {"type": "paragraph", "has_children": False,
             "paragraph": {"rich_text": [{"type": "text", "text": {"content": "x"},
                                          "plain_text": "x", "annotations": "bad"}]}},
        ):
            with self.assertRaises(r.Problem):
                self.client.read(bad)

    def test_tls_hardening_and_repr_redaction(self):
        import ssl

        ctx = self.client.tls_context
        self.assertIsInstance(ctx, ssl.SSLContext)
        self.assertEqual(ctx.minimum_version, ssl.TLSVersion.TLSv1_2)
        self.assertTrue(ctx.check_hostname)
        self.assertEqual(ctx.verify_mode, ssl.CERT_REQUIRED)
        # Certificate errors fail fast with zero retries.
        self.connection.getresponse.side_effect = ssl.SSLCertVerificationError(1, "cert fail")
        with self.assertRaisesRegex(r.Problem, "TLS certificate verification failed"):
            self.client.request("GET", "pages")
        self.assertEqual(self.connection.request.call_count, 1)
        secret_client = n.Notion("super-secret-token")
        self.assertNotIn("super-secret-token", repr(secret_client))
        self.assertNotIn("super-secret-token", str(secret_client))
        exporter = n.NotionExport("11111111-1111-1111-1111-111111111111", verify=True)
        self.assertNotIn("11111111", repr(exporter))

    def test_redirects_and_content_length_guard(self):
        for status in (301, 302, 307, 308):
            self.connection.reset_mock()
            response = MagicMock(status=status)
            response.getheader.side_effect = lambda k: "https://evil.invalid/leak" if k == "Location" else None
            self.connection.getresponse.return_value = response
            with self.assertRaises(r.Problem) as exc:
                self.client.request("GET", "pages")
            self.assertNotIn("evil.invalid", str(exc.exception))
            self.assertEqual(self.connection.request.call_count, 1)
        # Oversized Content-Length aborts before reading body.
        response = MagicMock(status=200)
        response.getheader.side_effect = lambda k: str(n.MAX_RESPONSE + 1) if k == "Content-Length" else None
        self.connection.getresponse.return_value = response
        with self.assertRaisesRegex(r.Problem, "Oversized"):
            self.client.request("GET", "pages")
        response.read.assert_not_called()


class Sync(Sandbox):
    def setUp(self):
        super().setUp()
        r.initialize(self.db)
        self.api = Fake()

    def load(self, *captures, version=1):
        r.collect(self.db, [(v, 1, version, 1) for v in captures], NOW)

    def sync(self, verify=False):
        return n.sync(self.db, self.api, "root", verify)

    def test_recover_migrated_plan(self):
        # Freeze the baseline wire shape independently of the current renderer.
        old = [["heading_2", "2026-07-01", []],
               ["toggle", "00:15 BST · Before", [["paragraph", "Synthetic text", []],
                ["heading_3", "Ideas", []], ["bulleted_list_item", "one", []],
                ["bulleted_list_item", "two", []]]]]
        self.db = self.enterContext(r.closing(r.sqlite3.connect(":memory:")))
        self.db.executescript(LEGACY)
        self.db.execute("INSERT INTO captures VALUES(?,?,?,?,?,?)", (*r.decode(blob(title="After")), 2, 2, 1))
        self.db.execute("INSERT INTO exports VALUES('root','2026-07','1','[]',?)", (json.dumps(old),))
        self.db.commit()
        self.api.insert("root", dict(type="child_page", child_page=dict(title="Siri Recaps · 2026-07")))
        self.api.insert("1", r.block(old[0]))
        r.initialize(self.db)
        self.assertEqual(self.sync()["resumed"], 1)
        self.assertEqual(self.api.inspect("1")[1], n.fingerprints(n.plan_for(self.db, "2026-07")))
        self.assertEqual(self.db.execute("SELECT pending FROM exports").fetchone(), (None,))
        self.assertEqual(len(self.api.blocks["root"]), 1)

    def test_unchanged_and_verify(self):
        self.load(blob())
        self.sync()
        with patch.object(self.api, "inspect", wraps=self.api.inspect) as inspect:
            self.assertEqual(self.sync()["changed"], 0)
            inspect.assert_not_called()
            self.sync(verify=True)
            inspect.assert_called_once_with("1")
        self.api.insert("1", r.block(["paragraph", "external", []]))
        with self.assertRaises(r.Problem):
            self.sync(verify=True)

    def test_protect_edited_links(self):
        self.load(blob())
        self.sync()
        span = self.api.blocks["1"][1]["toggle"]["rich_text"][0]
        for field, value in [("href", "https://example.invalid"), ("type", "mention"),
                             ("annotations", {"bold": True})]:
            original = span.copy()
            span[field] = value
            with self.assertRaises(r.Problem):
                self.sync(verify=True)
            span.clear()
            span.update(original)
        self.api.blocks["1"][0]["has_children"] = True
        with self.assertRaises(r.Problem):
            self.sync(verify=True)

    def test_drift_before_pending(self):
        self.load(blob())
        self.sync()
        self.api.blocks["1"].pop()
        self.load(blob(title="changed"), version=2)
        with self.assertRaises(r.Problem):
            self.sync()
        self.assertEqual(self.db.execute("SELECT pending FROM exports").fetchone(), (None,))

    def test_verify_before_delete(self):
        self.load(blob())
        self.sync()
        self.load(blob(title="changed"), version=2)
        request = self.api.request

        def interfere(verb, *args):
            result = request(verb, *args)
            if verb == "PATCH":
                self.api.insert("1", r.block(["paragraph", "other", []]))
            return result

        with patch.object(self.api, "request", side_effect=interfere) as calls:
            with self.assertRaises(r.Problem):
                self.sync()
            self.assertNotIn("DELETE", [c.args[0] for c in calls.call_args_list])
        self.assertIsNotNone(self.db.execute("SELECT pending FROM exports").fetchone()[0])

    def test_delete_retry(self):
        self.load(*(blob(i) for i in range(5)))
        self.sync()
        self.load(blob(0, title="Revised first"), version=2)
        self.api.fail = "DELETE"
        with self.assertRaises(TimeoutError):
            self.sync()
        self.sync()
        self.assertEqual(self.api.inspect("1")[1], n.fingerprints(n.plan_for(self.db, "2026-07")))
        self.assertEqual(len(self.api.blocks["1"]), 6)

    def test_partial_append_retry(self):
        self.load(*(blob(i) for i in range(240)))
        self.api.fail = "PATCH"
        with self.assertRaises(TimeoutError):
            self.sync()
        self.assertEqual(len(self.api.blocks["1"]), 100)
        self.sync()
        self.assertEqual(len(self.api.blocks["1"]), 241)
        self.assertEqual(self.api.writes, 4)

    def test_preflight_all_months(self):
        self.load(blob(1, date="2026-06-01T12:00:00Z"), blob(2, summary="x" * 600))
        with patch.object(n, "MAX_REQUEST", 500):
            with self.assertRaisesRegex(r.Problem, "request size"):
                self.sync()
        self.assertEqual(self.api.writes, 0)
        self.assertEqual(self.db.execute("SELECT count(*) FROM exports").fetchone(), (0,))

    def test_continuation_toggles_long_titles_and_unwedge(self):
        class StrictFake(Fake):
            def request(self, method, endpoint, body=None):
                if method == "PATCH":
                    children = body["children"]
                    if len(children) > 100:
                        raise r.Problem("Notion HTTP 400")
                    for ch in children:
                        kind = ch["type"]
                        if len(ch[kind]["rich_text"]) > 100 or len(ch[kind].get("children", [])) > 100:
                            raise r.Problem("Notion HTTP 400")
                return super().request(method, endpoint, body)

        strict_api = StrictFake()
        # 1. 101 keypoints + second month both sync cleanly via continuation toggles.
        self.load(blob(1, date="2026-06-01T12:00:00Z"),
                  blob(2, keypoints=list(map(str, range(101)))))
        n.sync(self.db, strict_api, "root")
        july_blocks = n.plan_for(self.db, "2026-07")
        toggles = [b for b in july_blocks if b[0] == "toggle"]
        self.assertEqual(len(toggles), 2)
        self.assertTrue(toggles[0][1].endswith("(1/2)"))
        self.assertTrue(toggles[1][1].endswith("(2/2)"))
        # 2. 95,000-emoji title (would have produced 101 spans and ~380KB) syncs cleanly.
        emoji_title = "👨\u200d👩\u200d👧\u200d👦" * 13500
        self.load(blob(3, title=emoji_title, date="2026-08-01T12:00:00Z"))
        n.sync(self.db, strict_api, "root")
        self.assertEqual(len(strict_api.blocks["root"]), 3)
        # 3. Seeded invalid oversized pending plan recovers cleanly to fresh target.
        bad_pending = [["toggle", "bad", [["paragraph", "p", []]] * 101]]
        self.db.execute("UPDATE exports SET pending=? WHERE month='2026-07'", (json.dumps(bad_pending),))
        self.load(blob(2, title="Corrected", keypoints=["one"]), version=2)
        n.sync(self.db, strict_api, "root")
        self.assertEqual(self.db.execute("SELECT pending FROM exports WHERE month='2026-07'").fetchone(),
                         (None,))
        july_page = self.db.execute("SELECT page FROM exports WHERE month='2026-07'").fetchone()[0]
        self.assertEqual(strict_api.inspect(july_page)[1], n.fingerprints(n.plan_for(self.db, "2026-07")))

    def test_duplicate_elsewhere(self):
        self.load(blob(1, date="2026-06-01T12:00:00Z"), blob(2))
        for _ in range(2):
            self.api.insert("root", dict(type="child_page", child_page=dict(title="Siri Recaps · 2026-07")))
        with self.assertRaisesRegex(r.Problem, "duplicated"):
            self.sync()
        self.assertEqual(self.api.writes, 0)

    def test_corrupt_fingerprints(self):
        self.load(blob())
        self.sync()
        self.db.execute("UPDATE exports SET verified='[\"bad\"]'")
        with self.assertRaisesRegex(r.Problem, "fingerprints"):
            self.sync()

    def test_batch_limits(self):
        node = ["toggle", "x", [["paragraph", "a", []]] * 100]
        self.assertEqual([len(b) for b in n.batches([node] * 10)], [9, 1])
        self.assertEqual([len(b) for b in n.batches([["paragraph", "a", []]] * 101)], [100, 1])
        with patch.object(n, "MAX_REQUEST", 500):
            batches = list(n.batches([["paragraph", "✨" * 40, []]] * 11))
            self.assertTrue(all(len(n.wire({"children": b})) <= 500 for b in batches))
            with self.assertRaises(r.Problem):
                list(n.batches([["paragraph", "✨" * 200, []]]))

    def test_cli_token_timeout(self):
        store(self.source)
        self.secret.side_effect = subprocess.TimeoutExpired("secret", 10)
        code, out, err = self.cli("--source", self.source, "--parent", r.uuid.uuid4(), "--export", "jsonl")
        self.assertEqual(code, 1)
        self.assertNotIn("secret", out + err)
        self.assertEqual(self.secret.call_args.kwargs["timeout"], 10)
        self.assertTrue(json.loads(out)["exports"]["jsonl"]["ok"])
        self.assertEqual(json.loads(out)["sync"], "pending")
        self.network.assert_not_called()

    def test_cli_explicit_opt_in(self):
        store(self.source)
        parent = r.uuid.uuid4()
        with patch.dict(os.environ, {"NOTION_TOKEN": "fixture-secret"}), \
                patch.object(r, "Notion", return_value=self.api):
            code, out, err = self.cli("--source", self.source, "--parent", parent.hex, "--verify")
        self.assertIn(code, (0, 2))
        self.assertEqual(json.loads(out)["sync"], "complete")
        self.assertEqual(len(self.api.blocks[str(parent)]), 1)
        self.assertNotIn("fixture-secret", out + err)
        self.assertNotIn(str(parent), out)
        self.secret.assert_not_called()

    def test_cross_month_interruption(self):
        self.load(blob())
        self.sync()
        july = self.api.blocks["root"][0]["id"]
        self.load(blob(date="2026-08-15T12:00:00Z"), version=2)
        self.api.fail = "PATCH"
        with self.assertRaises(TimeoutError):
            self.sync()
        august = self.api.blocks["root"][1]["id"]
        self.assertEqual(len(self.api.blocks[july]), 2)
        self.load(blob(2, date="2026-02-01T00:00:00Z"))
        with patch.object(self.api, "inspect", wraps=self.api.inspect) as inspect:
            result = self.sync()
            self.assertEqual(inspect.call_args_list[0].args[0], august)
        self.assertEqual(result["resumed"], 1)
        self.assertEqual(self.api.blocks[july], [])
        self.assertEqual(len(self.api.blocks[august]), 2)
        self.assertEqual(len(self.api.blocks["root"]), 3)

    def test_completed_append_before_delete(self):
        old = [["paragraph", "old", []]]
        new = [["paragraph", "new", []]]
        for node in old + new:
            self.api.insert("page", r.block(node))
        with patch.object(self.api, "inspect", wraps=self.api.inspect) as inspect:
            n.reconcile(self.api, "page", n.fingerprints(old), new)
            self.assertEqual(inspect.call_count, 2)
        self.assertEqual(self.api.writes, 1)
        self.assertEqual(self.api.inspect("page")[1], n.fingerprints(new))

    def test_adoption_drift_leaves_no_exports_row(self):
        self.load(blob())
        # Pre-existing manual page with unrelated content.
        page = self.api.insert("root", dict(type="child_page",
                                            child_page=dict(title="Siri Recaps · 2026-07")))
        self.api.insert(page["id"], r.block(["paragraph", "Manual note", []]))
        with self.assertRaisesRegex(r.Problem, "Remote content differs"):
            self.sync()
        self.assertEqual(self.db.execute("SELECT count(*) FROM exports").fetchone(), (0,))
        self.assertEqual(self.api.writes, 0)

    def test_corrupt_pending_plan_in_sync(self):
        self.load(blob())
        self.sync()
        for bad_pending in ("[42]", "{not-json", '["bad"]', '[[{}, "bad", []]]'):
            self.db.execute("UPDATE exports SET pending=?", (bad_pending,))
            with self.assertRaises(r.Problem):
                self.sync()
        self.db.execute("UPDATE exports SET verified='{bad', pending=NULL")
        with self.assertRaisesRegex(r.Problem, "fingerprints"):
            self.sync()

    def test_dry_run_notion_sync(self):
        store(self.source)
        self.cli("--source", self.source)
        parent = r.uuid.uuid4()
        with patch.dict(os.environ, {"NOTION_TOKEN": "fixture-secret"}), \
                patch.object(r, "Notion", return_value=self.api):
            code, out, _ = self.cli("--export-only", "--dry-run", "--parent", parent.hex)
        self.assertEqual(code, 0)
        report = json.loads(out)
        self.assertEqual(report["sync"], "dry_run")
        self.assertTrue(report["exports"]["notion"]["dry_run"])
        self.assertEqual(report["exports"]["notion"]["changed"], 1)
        self.assertEqual(self.api.writes, 0)
        self.assertEqual(self.api.blocks, {})

    def test_preview_detects_drift_on_changed_tracked_page(self):
        self.load(blob())
        self.sync()
        self.load(blob(title="New revision"), version=2)
        self.api.insert("1", r.block(["paragraph", "Manual note", []]))
        before = self.api.writes, self.db.total_changes
        for verify in (False, True):
            with self.assertRaisesRegex(r.Problem, "Remote content differs"):
                n.sync(self.db, self.api, "root", verify, dry_run=True)
        self.assertEqual((self.api.writes, self.db.total_changes), before)

    def test_preview_checks_pending_append_and_partial_deletion_without_writes(self):
        self.load(blob(1), blob(2))
        self.sync()
        self.load(blob(1, title="New revision"), version=2)
        for verb in ("PATCH", "DELETE"):
            self.api.fail = verb
            with self.assertRaises(TimeoutError):
                self.sync()
            before = self.api.writes, self.db.total_changes
            report = n.sync(self.db, self.api, "root", dry_run=True)
            self.assertEqual(report["resumed"], 1)
            self.api.insert("1", r.block(["paragraph", "Manual note", []]))
            with self.assertRaisesRegex(r.Problem, "Remote content differs"):
                n.sync(self.db, self.api, "root", dry_run=True)
            self.assertEqual((self.api.writes, self.db.total_changes), before)
            self.api.blocks["1"].pop()
        self.sync()
        self.assertEqual(self.api.inspect("1")[1], n.fingerprints(n.plan_for(self.db, "2026-07")))

    def test_create_rejects_unrelated_existing_or_inconsistent_pages(self):
        self.load(blob())
        sibling = self.api.insert("root", dict(type="child_page", child_page=dict(title="Other page")))
        request = self.api.request

        def bad_page(verb, endpoint, body=None):
            return response if verb == "POST" else request(verb, endpoint, body)

        for response in (sibling, dict(id="new", in_trash=True), dict(id="new", object="block"),
                         dict(id="new", parent=dict(type="page_id", page_id="other"))):
            with patch.object(self.api, "request", side_effect=bad_page):
                with self.assertRaisesRegex(r.Problem, "page identity"):
                    self.sync()
        self.assertEqual(self.api.writes, 0)
        self.assertEqual(self.db.execute("SELECT count(*) FROM exports").fetchone(), (0,))

    def test_keychain_decode_error_and_stdin(self):
        store(self.source)
        self.secret.side_effect = None
        self.secret.return_value = b"\xff\xfe"
        code, out, _ = self.cli("--source", self.source, "--parent", r.uuid.uuid4())
        self.assertEqual(code, 1)
        self.assertIn("Keychain token unavailable", out)
        self.assertEqual(self.secret.call_args.kwargs["stdin"], subprocess.DEVNULL)
        env = self.secret.call_args.kwargs["env"]
        self.assertEqual(set(env), {"PATH", "HOME"})
        self.assertNotIn("NOTION_TOKEN", env)

    def test_reconcile_invalid_page_id_and_post_response(self):
        with self.assertRaisesRegex(r.Problem, "identifier"):
            n.reconcile(self.api, "../bad", [], [])
        self.load(blob())
        orig = self.api.request

        def bad_post(verb, endpoint, body=None):
            if verb == "POST":
                return {}
            return orig(verb, endpoint, body)

        with patch.object(self.api, "request", side_effect=bad_post):
            with self.assertRaisesRegex(r.Problem, "page identity"):
                self.sync()

    def test_grapheme_aware_chunks(self):
        for limit in (0, -1, False, 1.5):
            with self.assertRaises(ValueError):
                n.chunks("text", limit)
        cases = [
            "a" * 949 + "e\u0301" + "b" * 10,
            "a" * 948 + "👩\u200d👩\u200d👧\u200d👦" + "b" * 10,
            "a" * 949 + "🇬🇧" + "b" * 10,
            "a" * 949 + "👍🏽" + "b" * 10,
            "a" * 949 + "\r\n" + "b" * 10,
        ]
        for value in cases:
            parts = n.chunks(value)
            self.assertEqual("".join(parts), value)
            self.assertTrue(all(0 < len(p) <= 950 for p in parts))
            for left, right in zip(parts, parts[1:]):
                self.assertFalse(left.endswith("\u200d") or right.startswith("\u200d"))
                self.assertFalse(left.endswith("\r") and right.startswith("\n"))
                self.assertFalse(right.startswith(("\u0301", "\U0001F3FD")))
        # Full Fake-backed sync + inspect round-trip with grapheme-boundary summary.
        self.load(blob(1, summary=cases[1] + cases[2]))
        self.sync()
        self.assertEqual(self.api.inspect("1")[1], n.fingerprints(n.plan_for(self.db, "2026-07")))
