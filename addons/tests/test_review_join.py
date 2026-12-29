"""Exercise the review output through the actual command and stdio framing."""

from copy import deepcopy
import json
from pathlib import Path
import subprocess
import sys
import tomllib
import unittest


PACKAGE = Path(__file__).resolve().parents[1] / "review-join"
MANIFEST = tomllib.loads((PACKAGE / "lane.toml").read_text())
DECLARATION = tomllib.loads((PACKAGE / "example.toml").read_text())
REGISTER = json.loads((PACKAGE / "example.json").read_text())


def exchange(calls):
    command = [sys.executable] + [arg.replace("{max_reply_bytes}", str(MANIFEST["resources"]["max_reply_bytes"]))
                                  for arg in MANIFEST["command"][1:]]
    worker = subprocess.run(command, input="".join(json.dumps(call) + "\n" for call in calls),
                            text=True, capture_output=True, check=True, cwd=PACKAGE, timeout=10)
    return {msg["id"]: msg["result"] for msg in map(json.loads, worker.stdout.splitlines())}


def read(*sources, binding=DECLARATION["binding"]):
    calls = [{"jsonrpc": "2.0", "id": i, "method": "tools/call",
              "params": {"name": "lane_observe", "arguments": {"binding": binding, "sources": [source]}}}
             for i, source in enumerate(sources)]
    replies = exchange(calls)
    return [replies[i]["structuredContent"] for i in range(len(sources))]


def changed(**fields):
    register = deepcopy(REGISTER)
    register["observations"][-1]["record"].update(fields)
    return register


def reviews(result):
    lanes = MANIFEST["world"]["outputs"]["review_state"]["lanes"]
    return [row for row in result["rows"] if row["lane_id"] in lanes]


def totals(result):
    row, = [row for row in result["rows"] if row["lane_id"] == "register"]
    return row["fields"]["counts"]


def state(result):
    row, = reviews(result)
    return row["fields"]


class JointReview(unittest.TestCase):
    def test_installed_command_identifies_the_read_only_observer(self):
        replies = exchange([
            {"jsonrpc": "2.0", "id": 1, "method": "initialize",
             "params": {"protocolVersion": "2025-06-18", "capabilities": {},
                        "clientInfo": {"name": "test", "version": "1"}}},
            {"jsonrpc": "2.0", "method": "notifications/initialized"},
            {"jsonrpc": "2.0", "id": 2, "method": "tools/list"},
        ])
        self.assertEqual(replies[1]["serverInfo"], {"name": MANIFEST["id"], "version": MANIFEST["revision"]})
        observer, = replies[2]["tools"]
        self.assertEqual(observer["name"], "lane_observe")
        self.assertTrue(observer["annotations"]["readOnlyHint"])
        self.assertTrue(observer["annotations"]["idempotentHint"])

    def test_wait_for_the_requested_revision_and_withdraw_after_agreement(self):
        wrong = [changed(**{key: "other"}) for key in (
            "revision", "tenant", "case_id", "action", "policy", "request_id")]
        *waiting, complete, withdrawn, rejected = read(
            *wrong, REGISTER, changed(decision="withdraw"), changed(decision="reject"))
        for result in [*waiting, withdrawn]:
            self.assertEqual(state(result)["state"], "waiting")
            self.assertEqual(state(result)["missing"], ["finance"])
        self.assertEqual(state(complete)["state"], "ready")
        self.assertEqual(state(complete)["receipts"], ["F7", "L7"])
        self.assertEqual(state(rejected)["state"], "rejected")
        self.assertEqual(state(rejected)["rejected"], ["finance"])

    def test_replay_is_stable_but_conflicts_and_self_review_are_not_ready(self):
        replay = deepcopy(REGISTER)
        replay["observations"].reverse()
        replay["observations"].append(replay["observations"][0])
        duplicate_role = deepcopy(REGISTER)
        duplicate_role["observations"].append(changed(receipt="new")["observations"][-1])
        conflict = deepcopy(REGISTER)
        conflict["observations"].append(changed(decision="reject")["observations"][-1])
        regular, same, invalid, self_review, same_person, broken = read(
            REGISTER, replay, duplicate_role, changed(actor="a"), changed(actor="b"), conflict)
        self.assertEqual(reviews(regular)[0]["id"], reviews(same)[0]["id"])
        self.assertEqual(state(regular), state(same))
        for result in (invalid, self_review, same_person):
            self.assertEqual(state(result)["state"], "invalid")
        self.assertFalse(broken["coverage"][0]["complete"])
        self.assertEqual(state(broken)["state"], "unavailable")

    def test_conflicting_role_replays_do_not_change_the_reported_review(self):
        cases = [
            ("agree", "withdraw", [], []),
            ("reject", "withdraw", [], ["finance"]),
            ("reject", "reject", [], ["finance"]),
            ("withdraw", "withdraw", ["finance"], []),
        ]
        sources = []
        for first, second, _, _ in cases:
            register = changed(decision=first)
            extra = changed(decision=second, actor="d", receipt="F8")["observations"][-1]
            register["observations"].append(extra)
            sources.extend((register, dict(register, observations=register["observations"][::-1])))
        results = iter(read(*sources, REGISTER))
        for first, second, missing, rejected in cases:
            original, reordered = next(results), next(results)
            with self.subTest(decisions=(first, second)):
                for result in (original, reordered):
                    self.assertTrue(result["coverage"][0]["complete"])
                    self.assertEqual(state(result)["state"], "invalid")
                    self.assertEqual(totals(result)["invalid"], 1)
                    self.assertEqual(state(result)["missing"], missing)
                    self.assertEqual(state(result)["rejected"], rejected)
                    self.assertEqual(state(result)["receipts"], ["F7", "F8", "L7"])
                self.assertEqual(reviews(original)[0]["id"], reviews(reordered)[0]["id"])
        self.assertEqual(state(next(results))["state"], "ready")

    def test_source_loss_replaces_the_previous_ready_view_and_recovers(self):
        incomplete = dict(REGISTER, complete=False, detail="upstream offline")
        ambiguous = deepcopy(REGISTER)
        other = deepcopy(ambiguous["observations"][0])
        other["record"]["revision"] = "6"
        ambiguous["observations"].append(other)
        first, *lost, again, empty = read(REGISTER, incomplete, changed(decision="unknown"),
                                         ambiguous, changed(role=" "), dict(REGISTER, source_id="another"),
                                         REGISTER, dict(REGISTER, observations=[]))
        for result in lost:
            self.assertFalse(result["coverage"][0]["complete"])
            self.assertEqual(state(result)["state"], "unavailable")
            self.assertIsNone(totals(result))
        self.assertEqual(state(again)["state"], "ready")
        self.assertEqual(state(again), state(first))
        self.assertEqual(reviews(empty), [])
        self.assertEqual(sum(totals(empty).values()), 0)

    def test_two_tenants_can_share_case_and_receipt_numbers(self):
        register = deepcopy(REGISTER)
        other = changed(decision="reject")
        for item in other["observations"]:
            item["record"]["tenant"] = "west"
        register["observations"].extend(other["observations"])
        exchanged = deepcopy(register)
        north, west = [r["record"] for r in exchanged["observations"] if r["record"].get("role") == "finance"]
        north["decision"], west["decision"] = west["decision"], north["decision"]
        result, next_result = read(register, exchanged)
        self.assertEqual(totals(result), {"ready": 1, "rejected": 1, "waiting": 0, "invalid": 0})
        self.assertEqual(totals(next_result), totals(result))
        before = {r["fields"]["tenant"]: r for r in reviews(result)}
        after = {r["fields"]["tenant"]: r for r in reviews(next_result)}
        self.assertNotEqual(before["north"]["subject_id"], before["west"]["subject_id"])
        for tenant, prior, current in [("north", "ready", "rejected"), ("west", "rejected", "ready")]:
            self.assertEqual(before[tenant]["subject_id"], after[tenant]["subject_id"])
            self.assertEqual(before[tenant]["fields"]["state"], prior)
            self.assertEqual(after[tenant]["fields"]["state"], current)
            self.assertNotEqual(before[tenant]["id"], after[tenant]["id"])

    def test_lane_output_must_be_the_bound_selection(self):
        spec = {"source_id": "contracts", "kind": "lane_output", "selection": "latest_completed",
                "installation_id": "erp", "output_id": "register"}
        producer = {"installation_id": "erp", "instance_id": "export", "output_id": "register"}
        rows = [{"fields": item["record"]} for item in REGISTER["observations"]]
        reference = {"uri": "lane-evidence:" + "a" * 64, "sha256": "a" * 64}
        source = dict(REGISTER, incarnation="export", observations=[{
            "kind": "lane_output", "producer": producer, "output": {"rows": rows}, "evidence": [reference],
        }])
        other = deepcopy(source)
        other["observations"][0]["producer"]["output_id"] = "different"
        good, bad = read(source, other, binding={"sources": [spec]})
        self.assertEqual(state(good)["state"], "ready")
        self.assertEqual([ref for row in good["rows"] for ref in row["evidence"]], [reference])
        self.assertEqual(state(bad)["state"], "unavailable")
        self.assertFalse(any(row["evidence"] for row in bad["rows"]))

    def test_only_the_register_carries_the_hosts_snapshot_reference(self):
        reference = {"uri": "lane-evidence:" + "b" * 64, "sha256": "b" * 64}
        register = deepcopy(REGISTER)
        register["snapshot_evidence"] = reference
        register["observations"][0]["evidence"] = [{"uri": "exporter:unverified", "sha256": None}]
        earlier, current = read(REGISTER, register)
        overview, = [r for r in current["rows"] if r["lane_id"] == "register"]
        self.assertEqual(overview["evidence"], [reference])
        self.assertEqual(overview["fields"]["reference"], reference["uri"])
        prior, = reviews(earlier)
        review, = reviews(current)
        self.assertEqual(review["evidence"], [])
        self.assertEqual(prior["id"], review["id"])
        self.assertEqual(prior["fields"], review["fields"])


if __name__ == "__main__":
    unittest.main()
