import copy
import unittest
from unittest.mock import patch
from recap_ledger import recaps as r
from recap_ledger import schedule


def capture(title="Example", date="2026-06-30T23:15:00+00:00"):
    obj = dict(identifier=r.uuid.UUID(int=1).hex, resultType="success",
               title=title, summary="Synthetic text", keypoints=["one", "two"],
               keypointSections=[dict(title="Ideas", keyPoints=["one"])],
               captureInterval=dict(duration=10, start=(
                   r.datetime.fromisoformat(date)-r.EPOCH).total_seconds()))
    value = r.base64.b64encode(r.json.dumps(obj).encode()).decode()
    return b"\x01" + r.json.dumps({"data": {"_0": value}}).encode()


class Fake(r.Notion):
    def __init__(self):
        self.blocks = {}
        self.serial = 0
        self.fail = None
        self.writes = 0

    def insert(self, parent, obj):
        obj = copy.deepcopy(obj)
        data = obj[obj["type"]]
        for span in data.get("rich_text", []):
            span["plain_text"] = span["text"]["content"]
        self.serial += 1
        key = str(self.serial)
        kids = data.pop("children", [])
        obj.update(id=key, has_children=bool(kids))
        self.blocks.setdefault(parent, []).append(obj)
        for child in kids:
            self.insert(key, child)
        return obj

    def request(self, method, endpoint, body=None):
        if method == "GET":
            key = endpoint.split("/")[1]
            return dict(results=self.blocks.get(key, []), has_more=False)
        result = {}
        if method == "POST":
            name = body["properties"]["title"]["title"][0]["text"]["content"]
            result = self.insert(body["parent"]["page_id"],
                                 dict(type="child_page", child_page=dict(title=name)))
        elif method == "PATCH":
            for child in body["children"]:
                self.insert(endpoint.split("/")[1], child)
        elif method == "DELETE":
            for group in self.blocks.values():
                group[:] = [x for x in group if x["id"] != endpoint.split("/")[1]]
        else:
            raise AssertionError
        self.writes += 1
        if self.fail == method:
            self.fail = None
            raise TimeoutError
        return result


class Tests(unittest.TestCase):
    def setUp(self):
        directory = r.tempfile.TemporaryDirectory()
        self.addCleanup(directory.cleanup)
        self.root = r.Path(directory.name).resolve()
        state = patch.object(r, "STATE", self.root)
        state.start()
        self.addCleanup(state.stop)
        self.db = r.sqlite3.connect(":memory:")
        self.addCleanup(self.db.close)
        r.initialize(self.db)
        self.api = Fake()
        self.now = r.datetime(2026, 7, 1, tzinfo=r.UTC)

    def load(self, title="Example", version=1, date=None):
        blob = capture(title, date) if date else capture(title)
        return r.collect(self.db, [(blob, 1, version, 1)], self.now)

    def test_snapshot(self):
        path = self.root / "AgentSessionStore.sqlite"
        with r.closing(r.sqlite3.connect(path)) as source:
            source.executescript("""
            PRAGMA journal_mode=WAL;
            CREATE TABLE ZAGENTSESSIONRECORDENTITY(Z_PK,ZLASTMODIFIEDDATE,ZSOURCEBUNDLEID);
            INSERT INTO ZAGENTSESSIONRECORDENTITY VALUES(1,1,'com.apple.MindPalace');
            CREATE TABLE ZARTIFACTENTITY(Z_PK,ZVERSIONNUMBER,ZSESSION,ZCONTENTTYPE,ZCONTENTDATA);
            INSERT INTO ZARTIFACTENTITY VALUES(2,2,1,'other',NULL);
            """)
            source.execute("INSERT INTO ZARTIFACTENTITY VALUES(1,1,1,?,?)",
                           ("com.apple.mindpalace.capture", capture()))
            source.commit()
            def contents():
                return {p.name:p.read_bytes() for p in self.root.iterdir()}
            before = contents()
            self.assertEqual(list(r.discover(self.root)), [(capture(),1,1,1)])
            self.assertEqual(contents(), before)

    def test_invalid(self):
        with self.assertRaises(r.Problem):
            list(r.discover(self.root))
        rows = [(x,1,1,1) for x in (None,b"bad",b"\x01{}")]
        report = r.collect(self.db, rows, self.now)
        self.assertTrue(report["stale"])
        self.assertEqual(report["counts"]["invalid"], 2)
        self.assertEqual(report["counts"]["pending"], 1)

    def test_revision(self):
        self.assertFalse(self.load()["stale"])
        self.load("Updated", 3)
        self.assertEqual(self.load("Older", 2)["counts"]["updates"], 0)
        self.assertEqual(next(r.search(self.db,"SYNTHETIC"))["title"], "Updated")
        self.assertTrue(self.load("Later", 4, "2026-01-01T00:00:00Z")["stale"])

    def test_london(self):
        self.load()
        heading, toggle = r.months(self.db)["2026-07"]
        self.assertEqual(heading[1], "2026-07-01")
        self.assertEqual(toggle[:2], ["toggle","00:15 BST · Example"])
        self.assertEqual([x[1] for x in toggle[2]], ["Synthetic text","Ideas","one","two"])

    def sync(self):
        r.sync(self.db, self.api, "root")

    def test_resume(self):
        self.load()
        for verb in ("POST", "PATCH"):
            self.api.fail = verb
            with self.assertRaises(TimeoutError):
                self.sync()
        self.load("Revised", 2)
        self.sync()
        writes = self.api.writes
        self.sync()
        self.assertEqual(self.api.writes, writes)
        self.assertEqual(len(self.api.blocks["root"]), 1)
        self.assertEqual(self.api.inspect("1")[1], r.fingerprints(r.months(self.db)["2026-07"]))
        self.load("Moved", 3, "2026-01-01T12:00:00Z")
        self.api.fail = "DELETE"
        with self.assertRaises(TimeoutError):
            self.sync()
        self.sync()
        self.assertEqual(self.api.inspect("1")[1], [])
        self.assertEqual(len(self.api.blocks["root"]), 2)

    def test_external_edit(self):
        self.load()
        self.sync()
        self.api.insert("1", r.block(["paragraph","Keep",[]]))
        self.load("Changed", 2)
        with self.assertRaises(r.Problem):
            self.sync()
        self.assertEqual(len(self.api.blocks["1"]), 3)

    def test_denied(self):
        with patch.object(r.sys, "argv", ["recaps.py"]), patch("builtins.print"), \
                patch.object(r, "discover", side_effect=PermissionError("private")):
            self.assertEqual(r.main(), 1)
        report = (self.root / "status.json").read_text()
        self.assertIn("Access denied", report)
        self.assertNotIn("private", report)

    def test_batches(self):
        nodes = [["paragraph", str(i), []] for i in range(22)]
        self.api.fail = "PATCH"
        with self.assertRaises(TimeoutError):
            r.reconcile(self.api, "page", [], nodes)
        r.reconcile(self.api, "page", [], nodes)
        self.assertEqual(self.api.inspect("page")[1], r.fingerprints(nodes))

    def test_schedule(self):
        spec = schedule.config()
        self.assertEqual(spec["StartInterval"], 1800)
        self.assertNotIn("--parent", spec["ProgramArguments"])


if __name__ == "__main__":
    unittest.main()
