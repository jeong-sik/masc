"""Run the declared observer through MCP stdio and inspect the named output."""

from copy import deepcopy
import json
from pathlib import Path
import subprocess
import sys
import tomllib
import unittest


PACKAGE = Path(__file__).resolve().parents[1] / "source-lineage"
MANIFEST = tomllib.loads((PACKAGE / "lane.toml").read_text())
DECLARATION = tomllib.loads((PACKAGE / "example.toml").read_text())
EXAMPLE = json.loads((PACKAGE / "example.json").read_text())


def observe(*exports, binding=DECLARATION["binding"]):
    args = [arg.replace("{max_reply_bytes}", str(MANIFEST["resources"]["max_reply_bytes"]))
            for arg in MANIFEST["command"][1:]]
    calls = [{"jsonrpc": "2.0", "id": n, "method": "tools/call",
              "params": {"name": "lane_observe", "arguments": {"binding": binding, "sources": [source]}}}
             for n, source in enumerate(exports)]
    run = subprocess.run([sys.executable, *args], cwd=PACKAGE, text=True, capture_output=True, check=True,
                         input="".join(json.dumps(call) + "\n" for call in calls), timeout=15)
    replies = {msg["id"]: msg["result"] for msg in map(json.loads, run.stdout.splitlines())}
    return [replies[n]["structuredContent"] for n in range(len(exports))]


def record(snapshot, key):
    return next(row["record"] for row in snapshot["observations"] if row["record"]["item_id"] == key)


def output(result):
    lanes = MANIFEST["world"]["outputs"]["lineage_state"]["lanes"]
    return [row for row in result["rows"] if row["lane_id"] in lanes]


def by_id(result):
    return {row["fields"]["item_id"]: row for row in output(result)}


def counts(result):
    summary, = [row for row in result["rows"] if row["lane_id"] == "register"]
    return summary["fields"]["counts"]


class SourceLineage(unittest.TestCase):
    def test_new_revision_only_affects_items_using_it_and_their_dependents(self):
        revised = deepcopy(EXAMPLE)
        guide = record(revised, "guide")
        guide["revision"] = "4"
        guide["inputs"][0]["revision"] = "7"
        decided = deepcopy(revised)
        record(decided, "case-12")["inputs"][0]["revision"] = "4"
        record(decided, "case-12")["revision"] = "2"
        before, middle, after = observe(EXAMPLE, revised, decided)
        self.assertEqual(counts(before), {"review": 2, "missing": 0, "mixed": 0, "aligned": 2})
        initial = by_id(before)
        self.assertEqual(initial["guide"]["fields"]["inputs"], [
            {"item_id": "travel", "cited": "6", "current": "7", "state": "review"}])
        self.assertEqual(initial["case-12"]["fields"]["inputs"], [
            {"item_id": "guide", "cited": "3", "current": "3", "state": "review"}])
        self.assertEqual(by_id(middle)["guide"]["fields"]["state"], "aligned")
        self.assertEqual(by_id(middle)["case-12"]["fields"]["state"], "review")
        self.assertEqual(counts(after)["aligned"], 4)
        self.assertEqual(initial["faq"]["id"], by_id(after)["faq"]["id"])
        self.assertEqual(initial["guide"]["subject_id"], by_id(after)["guide"]["subject_id"])
        self.assertNotEqual(initial["guide"]["id"], by_id(after)["guide"]["id"])

    def test_missing_is_independent_of_changed_and_never_follows_an_uncited_revision(self):
        mixed = deepcopy(EXAMPLE)
        record(mixed, "guide")["inputs"].append({"item_id": "appendix", "revision": "A"})
        unknown = deepcopy(mixed)
        record(unknown, "guide")["inputs"].pop(0)
        past = deepcopy(unknown)
        record(past, "case-12")["inputs"][0]["revision"] = "2"
        both, absent, old = observe(mixed, unknown, past)
        for result, state in [(both, "mixed"), (absent, "missing")]:
            self.assertTrue(result["coverage"][0]["complete"])
            self.assertEqual(counts(result)[state], 2)
            self.assertEqual(by_id(result)["case-12"]["fields"]["state"], state)
        self.assertEqual(by_id(old)["case-12"]["fields"]["state"], "review")
        self.assertEqual(by_id(old)["guide"]["fields"]["state"], "missing")

    def test_identical_citations_and_reordered_exports_do_not_ring_again(self):
        copy = deepcopy(EXAMPLE)
        record(copy, "case-12")["inputs"].append({"item_id": "faq", "revision": "2"})
        reordered = deepcopy(copy)
        reordered["observations"].reverse()
        reordered["observations"].append(deepcopy(reordered["observations"][0]))
        refs = record(reordered, "case-12")["inputs"]
        refs.append(refs[0])
        refs.reverse()
        earlier, later = observe(copy, reordered)
        self.assertEqual([row["id"] for row in output(earlier)], [row["id"] for row in output(later)])
        self.assertEqual(counts(earlier), counts(later))

    def test_conflicting_scope_bad_refs_and_cycles_remove_all_previous_results_until_recovery(self):
        wrong = deepcopy(EXAMPLE)
        record(wrong, "guide")["scope"] = "other"
        conflict = deepcopy(EXAMPLE)
        conflict["observations"].append({"record": dict(record(conflict, "travel"), revision="8")})
        cycle = deepcopy(EXAMPLE)
        record(cycle, "guide")["inputs"] = [{"item_id": "case-12", "revision": "1"}]
        extra = deepcopy(EXAMPLE)
        record(extra, "faq")["body"] = "private text"
        invalid = [wrong, conflict, cycle, extra, dict(EXAMPLE, complete=False), dict(EXAMPLE, source_id="other")]
        for changes in ({"inputs": []}, {"inputs": [{"item_id": "travel"}]}, {"kind": "source"},
                        {"revision": " "}, {"revision": 7}, {"kind": "other"}):
            source = deepcopy(EXAMPLE)
            record(source, "guide").update(changes)
            invalid.append(source)
        first, *lost, fresh, empty = observe(EXAMPLE, *invalid, EXAMPLE, dict(EXAMPLE, observations=[]))
        for result in lost:
            self.assertFalse(result["coverage"][0]["complete"])
            self.assertIsNone(counts(result))
            row, = output(result)
            self.assertEqual(row["fields"]["state"], "unavailable")
            self.assertNotIn("private text", json.dumps(result))
        self.assertEqual(counts(first), counts(fresh))
        self.assertTrue(empty["coverage"][0]["complete"])
        self.assertEqual(output(empty), [])
        self.assertEqual(sum(counts(empty).values()), 0)

    def test_deep_chain_and_wide_fanout_respect_the_real_reply_envelope(self):
        chain = deepcopy(EXAMPLE)
        previous = "case-12"
        for number in range(sys.getrecursionlimit() + 1):
            item = {"item_id": f"note-{number}", "revision": "1", "kind": "summary", "scope": "kr-policy",
                    "inputs": [{"item_id": previous, "revision": "1"}]}
            chain["observations"].append({"record": item})
            previous = item["item_id"]
        wide = deepcopy(EXAMPLE)
        limit = MANIFEST["resources"]["max_reply_bytes"]
        record(wide, "travel")["revision"] = "v" * (limit // 64 + 1)
        for number in range(64):
            wide["observations"].append({"record": dict(record(wide, "guide"), item_id=f"summary-{number}")})
        self.assertLess(len(json.dumps(wide).encode()), limit)
        long, overflow, next_read = observe(chain, wide, EXAMPLE)
        self.assertEqual(by_id(long)[previous]["fields"]["state"], "review")
        self.assertIsNone(counts(overflow))
        self.assertFalse(overflow["coverage"][0]["complete"])
        self.assertEqual([r["fields"]["state"] for r in output(overflow)], ["unavailable"])
        self.assertEqual(counts(next_read)["review"], 2)

    def test_only_bound_completed_output_contributes_and_only_the_register_keeps_evidence(self):
        spec = {"source_id": "kr-policy", "kind": "lane_output", "selection": "latest_completed",
                "installation_id": "docs", "output_id": "citations"}
        producer = {"installation_id": "docs", "instance_id": "export", "output_id": "citations"}
        reference = {"uri": "lane-evidence:" + "a" * 64, "sha256": "a" * 64}
        rows = [{"fields": item["record"]} for item in EXAMPLE["observations"]]
        envelope = {"kind": "lane_output", "producer": producer, "output": {"rows": rows}, "evidence": [reference]}
        upstream = dict(EXAMPLE, incarnation="export", observations=[envelope])
        bad = [dict(upstream, observations=[dict(envelope, producer=dict(producer, **{key: "other"}))])
               for key in producer]
        good, *lost = observe(upstream, *bad, binding={"sources": [spec]})
        snap, = observe(dict(EXAMPLE, snapshot_evidence=reference))
        self.assertEqual(counts(snap), counts(good))
        for result in (snap, good):
            self.assertEqual([ref for row in result["rows"] for ref in row["evidence"]], [reference])
            self.assertFalse(any(row["evidence"] for row in output(result)))
        for result in lost:
            self.assertFalse(result["coverage"][0]["complete"])
            self.assertFalse(any(row["evidence"] for row in result["rows"]))


if __name__ == "__main__":
    unittest.main()
