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


def read(*sources, binding=DECLARATION["binding"]):
    calls = [{"jsonrpc": "2.0", "id": i, "method": "tools/call",
              "params": {"name": "lane_observe", "arguments": {"binding": binding, "sources": [source]}}}
             for i, source in enumerate(sources)]
    command = [sys.executable] + [arg.replace("{max_reply_bytes}", str(MANIFEST["resources"]["max_reply_bytes"]))
                                  for arg in MANIFEST["command"][1:]]
    worker = subprocess.run(command, input="".join(json.dumps(call) + "\n" for call in calls),
                            text=True, capture_output=True, check=True, cwd=PACKAGE, timeout=10)
    replies = {msg["id"]: msg["result"]["structuredContent"]
               for msg in map(json.loads, worker.stdout.splitlines())}
    return [replies[i] for i in range(len(sources))]


def changed(**fields):
    register = deepcopy(REGISTER)
    register["observations"][-1]["record"].update(fields)
    return register


def state(result):
    row, = result["rows"]
    if row["lane_id"] not in MANIFEST["world"]["outputs"]["review_state"]["lanes"]:
        raise AssertionError("result is not wired to the review port")
    return row["fields"]


class JointReview(unittest.TestCase):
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
        self.assertEqual(regular["rows"][0]["id"], same["rows"][0]["id"])
        self.assertEqual(state(regular), state(same))
        for result in (invalid, self_review, same_person):
            self.assertEqual(state(result)["state"], "invalid")
        self.assertFalse(broken["coverage"][0]["complete"])
        self.assertEqual(state(broken)["state"], "unavailable")

    def test_source_loss_replaces_the_previous_ready_view_and_recovers(self):
        incomplete = dict(REGISTER, complete=False, detail="upstream offline")
        ambiguous = deepcopy(REGISTER)
        other = deepcopy(ambiguous["observations"][0])
        other["record"]["revision"] = "6"
        ambiguous["observations"].append(other)
        first, *lost, again = read(REGISTER, incomplete, changed(decision="unknown"),
                                  ambiguous, changed(role=" "), dict(REGISTER, source_id="another"), REGISTER)
        for result in lost:
            self.assertFalse(result["coverage"][0]["complete"])
            self.assertEqual(state(result)["state"], "unavailable")
        self.assertEqual(state(again)["state"], "ready")
        self.assertEqual(state(again), state(first))

    def test_two_tenants_can_share_case_and_receipt_numbers(self):
        register = deepcopy(REGISTER)
        other = changed(decision="reject")
        for item in other["observations"]:
            item["record"]["tenant"] = "west"
        register["observations"].extend(other["observations"])
        result, = read(register)
        self.assertEqual({r["fields"]["tenant"]: r["fields"]["state"] for r in result["rows"]},
                         {"north": "ready", "west": "rejected"})

    def test_lane_output_must_be_the_bound_selection(self):
        spec = {"source_id": "contracts", "kind": "lane_output", "selection": "latest_completed",
                "installation_id": "erp", "output_id": "register"}
        producer = {"installation_id": "erp", "instance_id": "export", "output_id": "register"}
        rows = [{"fields": item["record"]} for item in REGISTER["observations"]]
        source = dict(REGISTER, incarnation="export", observations=[{
            "kind": "lane_output", "producer": producer, "output": {"rows": rows},
        }])
        other = deepcopy(source)
        other["observations"][0]["producer"]["output_id"] = "different"
        good, bad = read(source, other, binding={"sources": [spec]})
        self.assertEqual(state(good)["state"], "ready")
        self.assertEqual(state(bad)["state"], "unavailable")


if __name__ == "__main__":
    unittest.main()
