"""Checks the rules that decide whether a rebuilt guide list may reach the apps. Run: python3 Tests/guide_list_test.py"""
import importlib.util
import json
import sys
import tempfile
import unittest
from pathlib import Path

sys.dont_write_bytecode = True
ROOT = Path(__file__).resolve().parent.parent
spec = importlib.util.spec_from_file_location("builder", ROOT / "scripts/build-guide-map.py")
builder = importlib.util.module_from_spec(spec)
spec.loader.exec_module(builder)


def row(channel, source="S", feed=None, method="name"):
    return {"iptvChannel": channel, "feed": feed, "source": source, "sourceChannel": channel, "method": method}


def scan(code, channels):
    if channels is None:
        return {"source": {"code": code}, "ok": False}
    return {"source": {"code": code}, "ok": True, "channels": [{"sourceChannel": c, "programCount": n} for c, n in channels.items()]}


class GuideList(unittest.TestCase):
    def test_a_guide_stays_while_its_source_still_carries_it(self):
        before = [row("quiet"), row("covered"), row("empty"), row("dropped"), row("moved", "gone"), row("outage", "down")]
        kept = builder.kept(before, [row("covered", "T")], [scan("S", {"quiet": 3, "covered": 9, "empty": 0}), scan("T", {}), scan("down", None)])
        self.assertEqual([r["iptvChannel"] for r in kept], ["quiet", "outage"])

    def test_a_worse_list_is_refused(self):
        old = {"sources": {"S": "x"}, "guides": [row(f"c{i}") for i in range(99)] + [row("checked", method="verified")]}
        self.assertEqual(builder.problems(old, old, 0), [])
        self.assertIn("only 100", builder.problems(old, old)[0])
        self.assertIn("only", builder.problems({**old, "guides": old["guides"][20:]}, old, 0)[0])
        self.assertIn("hand-checked", builder.problems({**old, "guides": old["guides"][:-1]}, old, 0)[0])
        self.assertIn("address", builder.problems({**old, "sources": {}}, old, 0)[0])

    def test_the_date_comes_first_and_the_file_reads_back(self):
        with tempfile.TemporaryDirectory() as folder:
            path = Path(folder) / "list.json"
            builder.write_mapping([row("c", "tvplus-x")], {"tvplus-x": "https://i.mjh.nz/x"}, "2027-01-04T05:17Z", path)
            self.assertIn('"generated": "2027-01-04T05:17Z"', path.read_text()[:200])
            self.assertEqual(builder.read_mapping(path)["guides"], [row("c", "tvplus-x")])
            path.write_text(json.dumps([row("old")]))
            self.assertEqual(builder.read_mapping(path), {"generated": "", "sources": {}, "guides": [row("old")]})


if __name__ == "__main__":
    unittest.main()
