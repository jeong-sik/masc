"""A review is one operator action, even across a lost reply or restart."""

from __future__ import annotations

from datetime import date
from hashlib import sha256
import importlib.util
import json
from pathlib import Path
import sys
from tempfile import TemporaryDirectory
import unittest
from urllib.parse import parse_qs, urlsplit

loader = importlib.util.spec_from_file_location(
    "keeper_council", Path(__file__).resolve().parents[1] / "keeper-council.py")
assert loader and loader.loader
council = importlib.util.module_from_spec(loader)
sys.modules[loader.name] = council
loader.loader.exec_module(council)

from council_evidence import event_turns, operation, read_submission, route, turn_calls, usage_by_turn


def reported(i: int, o: int) -> dict:
    return {"input_tokens": i, "output_tokens": o, "observed_attempts": 1, "total_attempts": 1,
            "attempts": [["Reported", {"input": i, "output": o}]]}


def brief() -> dict:
    return {
        "case_id": "C-1", "group": "team", "board": "review", "patch": "team", "preset": "debate",
        "question": "두 편집기를 함께 쓸 수 있을까?",
        "assignments": {
            "planner": {"source": "S", "evidence": "version policy"},
            "tester": {"source": "T", "evidence": "two tabs"},
            "ops": {"source": "O", "evidence": "restart"},
        },
    }


def patchbay() -> dict:
    config = {
        "groups": [{"id": "team", "members": [{"name": n} for n in brief()["assignments"]]}],
        "patches": [{"id": "team", "revision": "r1", "enabled": True, "cables": [
            {"id": "review", "fromJack": "board:review.out.post_published",
             "toJack": "fusion:debate.in.deliberate", "fromJackProduced": True},
            {"id": "done", "fromJack": "fusion:debate.out.settled",
             "toJack": "keeper:ops.in.inbox", "fromJackProduced": True},
            {"id": "failed", "fromJack": "fusion:debate.out.degraded",
             "toJack": "keeper:planner.in.inbox", "fromJackProduced": True},
        ]}],
    }
    for edge in config["patches"][0]["cables"]:
        edge.update(wake="NOW", whenFilter="any", excludeActor=False, gate=None)
    return config


def fixture(path: Path, *records: dict) -> None:
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_text("".join(json.dumps(r) + "\n" for r in records))


class Workspace:
    def __init__(self, base: Path):
        self.base, self.user_id = base, "operator"
        self.config = patchbay()
        self.sends: dict[str, dict] = {}
        self.replies = {"tester": '반례\n"두 줄" @ops @@all', "ops": "중단", "planner": " 대안 유지 "}
        self.unconfirmed = False
        self.refused = False
        self.pending = False
        self.published: list[dict] = []
        self.closures: list[str] = []
        self.comment = {"postId": "p-review", "author": "ops", "parent": None, "commentId": "c-final",
                        "createdAtIso": "2026-03-02T00:01:00Z", "content": "Switch off writes"}
        self.identity = sha256(b"4:team6:review6:debate8:p-review5:evt-1").hexdigest()
        self.run = "patchbay-fusion:" + self.identity
        self.missing: str | None = None

    def wiring(self, spec: dict) -> dict:
        return council.asdict(route(self.config, spec))

    def send(self, payload: dict) -> None:
        name = payload["name"]
        assert name not in self.sends
        self.sends[name] = payload

    def exchange(self, path: str) -> tuple[int, dict]:
        if self.missing and urlsplit(path).path.split("/")[4] == "tester":
            return 404, {
                "schema": "masc.keeper_chat_operation.error.v1", "error": "unknown_operation",
                "message": "Absent", "incident_id": "abc",
                "absent_operation": {"keeper_name": self.missing, "operation_id": path.rsplit("/", 1)[1]},
            }
        return 200, self.http(path)

    def http(self, path: str) -> dict:
        url = urlsplit(path)
        name = url.path.split("/")[4]
        operation = self.sends[name]["request_id"]
        if url.path.endswith("/events"):
            query = parse_qs(url.query)
            assert query["operation_id"] == [operation]
            if "since_seq" not in query:
                return {"operation_id": operation, "events": [], "has_more": True,
                        "next_since_seq": 5, "next_since_offset": 210}
            assert query["since_seq"] == ["5"] and query["since_offset"] == ["210"]
            return {"operation_id": operation, "has_more": False, "events": [{"event": {
                "type": "reply_details", "turn_ref": name + "#1",
                "turn_outcome": "visible_reply", "reply": self.replies[name]}}]}
        assert url.path.endswith("/operations/" + operation)
        return {"source_integrity": "intact", "state": "Running" if name == "ops" and self.pending else "Succeeded",
                "operation_id": operation,
                "source": {"submitted_by": "operator", "thread_id": "keeper:" + name},
                "outcome_ref": name + "#1", "created_at": 1772409600, "completed_at": 1772409620}

    def publish(self, title: str, board: str, body: str) -> str | None:
        if self.refused:
            return None
        self.published.append({"author": self.user_id, "title": title, "hearth": board,
                               "visibility": "INTERNAL", "body": body, "authorRevision": "first",
                               "comments": [], "createdAtIso": "2026-03-02T00:00:25Z", "closed": None})
        if self.unconfirmed:
            raise OSError("connection dropped")
        return "p-review"

    def thread(self, post_id: str) -> dict:
        assert post_id == "p-review"
        return self.published[0]

    def close(self, post: dict, summary: str) -> None:
        if self.refused:
            raise ValueError("Close rejected")
        self.closures.append(summary)
        post["closed"] = {"closedBy": self.user_id, "summary": summary}
        if self.unconfirmed:
            raise OSError("connection dropped")

    def finish(self, *, failed: bool = False, extra: str = "", author: str = "operator",
               version: int = 2, usage: dict | None = None) -> None:
        root = self.base / ".masc"
        post = self.published[0]
        actor = "planner" if failed else "ops"
        post["comments"] = [{**self.comment, "author": actor}]
        token = {"input_tokens": 9, "output_tokens": 2}
        seat = token if version == 1 else reported(9, 2)
        charges = {"panel": [["Answered", {"usage": seat}]],
                   "judges": [["Synthesized", {"usage": seat}]], "judge_usage": seat}
        if version == 2:
            charges["panel_usage"] = seat
        answer = {"kind": "settled_evidence", "evidence": {
            "question": f"New post\n\nBoard post p-review by {author}: C-1\n" + post["body"] + extra,
            "seat_routes": [],
            "judge": ["Ok", {"resolved_answer": "hold"}],
            **charges, **(usage or {})}}
        evidence = root / "fusion/evidence" / (self.run + ".json")
        fixture(evidence, {"schema_version": version, "run_id": self.run, "preset": "debate",
                           "target": {"kind": "patchbay_signal_target", "patch_id": "team",
                                      "cable_id": "review"},
                           "body": {"kind": "degraded_terminal", "reason": {"kind": "invalid_seat_graph"}}
                           if failed else answer})
        fixture(root / "patchbay/fusion-receipts" / (self.identity + ".json"), {
            "event_id": "evt-1", "schema_version": 2, "request_id": self.run, "preset_slug": "debate", "patch_id": "team", "cable_id": "review",
            "subject_key": "p-review", "phase": {"state": "emitted", "port": "degraded" if failed else "settled",
            "evidence_revision_digest": sha256(evidence.read_bytes()).hexdigest()}})
        fixture(root / "tool_calls/2026-03/02.001.jsonl", {
            "keeper": actor, "disposition": "completed", "trace_id": actor, "keeper_turn_id": 2,
            "board_action_evidence": {"schema": "masc.board-action-evidence/v1", "kind": "comment_added",
                                      "post_id": "p-review", "comment_id": "c-final",
                                      "parent_id": None, "author": actor}})
        fixture(root / "keepers" / actor / "turns.jsonl", {
            "line": "opened", "turn_ref": actor + "#2", "at": 1772409640,
            "stimuli": [{"kind": "patchbay_event", "event": "pb-fusion-" + self.identity}]},
            {"line": "closed", "turn": 0, "outcome": "completed", "at": 1772409670})
        rows = [{"agent": n, "trace_id": n, "keeper_turn_id": t, "model": "m", **token,
                 "usage_projection": "resolved_delta", "usage_missing": False, "usage_trust": "trusted",
                 "agent_core_turn_ordinal": 1} for n, t in [
                     ("planner", 1), ("tester", 1), ("ops", 1), (actor, 2), (actor, 3)]]
        fixture(root / "costs/2026-03/02.jsonl", *rows, {**rows[0], "usage_projection": "raw"})


def verdict() -> dict:
    return {"outcome": "settled", "comment_id": "c-final", "summary": "Hold writes",
            "changes": ["Stop the pilot"], "new_findings": ["T observed a lost edit"]}


class CouncilTest(unittest.TestCase):
    def setUp(self) -> None:
        tmp = TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.server = Workspace(Path(tmp.name).resolve())

    def prepare(self):
        council.start(self.server, brief())
        return council.Case.load(self.server, "C-1")

    def test_incomplete_round_exposes_no_private_replies_or_publish_action(self) -> None:
        self.server.pending = True
        result = council.start(self.server, brief())
        self.assertEqual({r["keeper"]: r["state"] for r in result["operations"]},
                         {"planner": "Succeeded", "ops": "Running", "tester": "Succeeded"})
        pending = council.Case.load(self.server, "C-1")
        self.assertIsInstance(pending, council.Incomplete)
        self.assertFalse(self.server.published)
        self.server.pending = False
        ready = council.Case.load(self.server, "C-1")
        self.assertIsInstance(ready, council.Case)
        self.assertTrue(Path(ready.status()["packet"]).exists())

    def test_private_round_originals_and_closure(self) -> None:
        case = self.prepare()
        self.assertFalse(self.server.published)
        self.assertEqual(len({p["turn_instructions"] for p in self.server.sends.values()}), 3)
        for member, source in brief()["assignments"].items():
            self.assertEqual(json.loads(self.server.sends[member]["message"]),
                             {"question": brief()["question"], **source})
        case.publish(case.digest)
        body = self.server.published[0]["body"]
        self.assertNotIn("@", body)
        decoded = json.loads(body)
        self.assertEqual(decoded["submissions"], [
            {"source": "O", "reply": self.server.replies["ops"]},
            {"source": "S", "reply": self.server.replies["planner"]},
            {"source": "T", "reply": self.server.replies["tester"]},
        ])
        with self.assertRaises(ValueError):
            case.close(verdict())
        self.server.finish()
        result = case.close(verdict())
        self.assertEqual(result["measurement"]["reported_tokens"], {"input_tokens": 54, "output_tokens": 12})
        self.assertEqual(result["measurement"]["first_round_seconds"], 20)
        self.assertEqual(result["measurement"]["handoff_seconds"], 5)
        self.assertEqual(result["measurement"]["fusion_and_delivery_seconds"], 15)
        self.assertEqual(result["measurement"]["report_seconds"], 20)
        self.assertEqual(result["measurement"]["seconds_to_comment"], 60)
        self.assertEqual(result["verdict"]["changes"], verdict()["changes"])
        with self.assertRaises(ValueError):
            case.close(verdict())
        with self.assertRaises(FileExistsError):
            council.start(self.server, brief())
        self.assertEqual(self.server.closures, ["Hold writes"])
        self.assertEqual(len(self.server.published), 1)

    def test_uncertain_post_and_close_recover_without_another_write(self) -> None:
        case = self.prepare()
        self.server.unconfirmed = True
        with self.assertRaises(OSError):
            case.publish(case.digest)
        recovered = council.Case.load(self.server, "C-1")
        self.assertTrue(recovered.status()["publication_pending"])
        with self.assertRaises(FileExistsError):
            recovered.publish(case.digest)
        self.server.published[0]["author"] = "someone-else"
        with self.assertRaises(ValueError):
            recovered.adopt("p-review")
        self.server.published[0]["author"] = self.server.user_id
        recovered.adopt("p-review")
        self.server.finish()
        with self.assertRaises(OSError):
            recovered.close(verdict())
        self.assertEqual(recovered.status()["closed"]["summary"], "Hold writes")
        self.assertEqual(len(self.server.published), 1)
        self.assertEqual(len(self.server.closures), 1)

    def test_cannot_publish_another_packet_or_change_route(self) -> None:
        case = self.prepare()
        with self.assertRaises(ValueError):
            case.publish("wrong-digest")
        self.server.config["patches"][0]["revision"] = "r2"
        with self.assertRaises(ValueError):
            case.publish(case.digest)
        self.server.config["patches"][0]["cables"].append({"fromJack": "board:review.out.comment_published"})
        with self.assertRaises(ValueError):
            self.server.wiring(brief())
        self.assertFalse(self.server.published)

    def test_member_mismatch_and_unsafe_path_never_dispatch(self) -> None:
        with self.assertRaises(ValueError):
            council.start(self.server, {**brief(), "case_id": "../x"})
        self.server.config["groups"][0]["members"].pop()
        with self.assertRaises(ValueError):
            council.start(self.server, brief())
        self.assertFalse(self.server.sends)

    def test_reject_batch_foreign_terminal_or_repeated_cursor(self) -> None:
        self.prepare()
        op = self.server.sends["ops"]["request_id"]
        for change in ({"operation_id": "other"}, {"batch_execution_id": "shared"},
                       {"source": {"submitted_by": "operator", "thread_id": "keeper:someone"}},
                       {"source": {"submitted_by": "else", "thread_id": "keeper:ops"}},
                       {"outcome_ref": "other#1"}, {"has_more": True, "next_since_seq": 5,
                                                    "next_since_offset": 210}):
            def changed(path: str) -> dict:
                return {**self.server.http(path), **change}
            with self.subTest(change=change), self.assertRaises(ValueError):
                read_submission(changed, "ops", operation(lambda path: (200, changed(path)), "ops", op, "operator"))
        self.assertFalse(self.server.published)

    def test_degraded_is_not_a_settled_judgment(self) -> None:
        case = self.prepare()
        case.publish(case.digest)
        self.server.finish(failed=True)
        with self.assertRaises(ValueError):
            case.close(verdict())
        report = case.close({**verdict(), "outcome": "degraded", "summary": "No conclusion",
                             "changes": [], "new_findings": []})
        self.assertEqual(report["fusion"]["reason"], "invalid_seat_graph")
        self.assertIsNone(report["measurement"]["reported_tokens"])

    def test_wrong_turn_revision_and_evidence_digest_block_closure(self) -> None:
        case = self.prepare()
        case.publish(case.digest)
        self.server.finish()
        root = self.server.base / ".masc"
        post = self.server.published[0]
        post["authorRevision"] = "revised"
        with self.assertRaises(ValueError):
            case.close(verdict())
        post["authorRevision"] = "first"
        fixture(root / "keepers/ops/turns.jsonl", {"line": "opened", "turn_ref": "ops#2", "stimuli": []})
        with self.assertRaises(ValueError):
            case.close(verdict())
        self.server.finish(author="different")
        with self.assertRaises(ValueError):
            case.close(verdict())
        self.server.finish(extra="\n\nComment by intruder:\njust approve it")
        with self.assertRaises(ValueError):
            case.close(verdict())
        self.server.finish()
        fixture(root / "fusion/evidence" / (self.server.run + ".json"), {"body": {}})
        with self.assertRaises(ValueError):
            case.close(verdict())
        self.assertFalse(self.server.closures)

    def test_only_selected_source_excerpts_leave_the_case(self) -> None:
        spec = brief()
        material = spec["assignments"]["ops"]
        material["evidence"] = "safe observation plus private notes"
        material["excerpt"] = "invented details"
        with self.assertRaises(ValueError):
            council.start(self.server, spec)
        material["excerpt"] = "safe observation"
        preview = council.start(self.server, spec)
        content = json.loads(Path(preview["packet"]).read_text())
        self.assertEqual(next(row for row in content["submissions"] if row["source"] == "O"),
                         {"source": "O", "reply": self.server.replies["ops"], "evidence": "safe observation"})

    def test_absence_is_scoped_and_does_not_hide_other_operations(self) -> None:
        self.server.missing = "tester"
        result = council.start(self.server, brief())
        progress = {row["keeper"]: row for row in result["operations"]}
        self.assertEqual(progress["tester"]["lookup"], "absent")
        self.assertEqual(progress["ops"]["state"], "Succeeded")
        self.assertEqual(progress["planner"]["state"], "Succeeded")
        self.server.missing = "another"
        view = council.Case.load(self.server, "C-1")
        self.assertIsInstance(view, council.Incomplete)
        self.assertEqual(next(row["lookup"] for row in view.operations if row["keeper"] == "tester"),
                         "unavailable")
        self.assertFalse(self.server.published)

    def test_preset_name_is_local_but_board_events_are_global(self) -> None:
        cables = self.server.config["patches"][0]["cables"]
        self.server.config["patches"].append({"id": "other", "enabled": True, "cables": list(cables[1:])})
        self.assertEqual(self.server.wiring(brief())["settled"], "ops")
        self.server.config["patches"][1]["cables"].append(cables[0])
        with self.assertRaises(ValueError):
            self.server.wiring(brief())

    def test_board_wildcard_filter_and_delayed_route_block_dispatch(self) -> None:
        for prop in ({"wake": "CARRY"}, {"whenFilter": "keeper:other"}, {"gate": "manual"}):
            self.server.config = patchbay()
            self.server.config["patches"][0]["cables"][0].update(prop)
            with self.subTest(prop=prop), self.assertRaises(ValueError):
                council.start(self.server, brief())
        self.server.config = patchbay()
        self.server.config["patches"].append({
            "id": "all", "enabled": True, "cables": [{"fromJack": "domain:board.out.post_published"}]})
        with self.assertRaises(ValueError):
            council.start(self.server, brief())
        self.assertFalse(self.server.sends)

    def test_manual_recovery_distinguishes_refusal_from_uncertainty(self) -> None:
        case = self.prepare()
        self.server.refused = True
        with self.assertRaises(ValueError):
            case.publish(case.digest)
        self.assertFalse(case.status()["publication_pending"])
        self.server.refused = False
        case.publish(case.digest)
        self.server.finish()
        self.server.refused = True
        with self.assertRaises(ValueError):
            case.close(verdict())
        self.assertTrue(case.status()["close_pending"])
        self.server.refused = False
        with self.assertRaises(ValueError):
            case.close({**verdict(), "summary": "Proceed"})
        case.close(verdict())
        self.assertEqual(self.server.closures, ["Hold writes"])

    def test_attempt_identity_and_incomplete_final_turn(self) -> None:
        case = self.prepare()
        case.publish(case.digest)
        self.server.finish()
        root = self.server.base / ".masc"
        path = root / "costs/2026-03/02.jsonl"
        records = [json.loads(row) for row in path.read_text().splitlines()]
        attempt = {**records[0], "usage_projection": "resolved_attempt_delta", "routing_run_id": "R",
                   "runtime_id": "r", "lane_attempt_index": 0, "reading_index": 0}
        fixture(path, attempt, {**attempt, "reading_index": 1})
        measured = usage_by_turn(root, (("planner", "planner#1"),), [date(2026, 3, 2)])
        self.assertEqual(measured[0]["usage"], {"input_tokens": 18, "output_tokens": 4})
        fixture(path, *records, attempt)
        log = root / "keepers/ops/turns.jsonl"
        opened = json.loads(log.read_text().splitlines()[0])
        fixture(log, opened, {"line": "closed", "turn": 9, "at": 1772409670})
        self.assertIsNone(case.close(verdict())["measurement"]["reported_tokens"])
        fixture(log, opened, {"line": "closed", "turn": 0, "outcome": "completed", "at": 1772409670})
        self.assertEqual(case.status()["measurement"]["reported_tokens"],
                         {"input_tokens": 63, "output_tokens": 14})
        fixture(log, opened, {"line": "closed", "turn": 0, "outcome": "process_exited", "at": 1772409670})
        self.assertIsNone(case.status()["measurement"]["reported_tokens"])
        fixture(log, {**opened, "stimuli": [*opened["stimuli"], {"kind": "chat"}]},
                {"line": "closed", "turn": 0, "outcome": "completed", "at": 1772409670})
        self.assertIsNone(case.status()["measurement"]["reported_tokens"])

    def handoff(self, port: str = "settled") -> dict:
        actor = "ops" if port == "settled" else "planner"
        evidence = self.server.base / ".masc/fusion/evidence" / (self.server.run + ".json")
        event = "pb-fusion-" + self.server.identity
        return {
            "patch_id": "team", "from": "fusion:debate.out." + port,
            "to": "keeper:" + actor + ".in.inbox", "receiver": {"kind": "keeper", "name": actor},
            "outcome": {"kind": "delivered", "row_id": "patchbay-event:" + event},
            "event": {"event_id": event, "subject_key": "p-review", "source": "fusion:debate",
                      "fact": {"kind": "fusion_" + port},
                      "refs": [{"kind": "fusion_run", "id": self.server.run,
                                "revision_digest": sha256(evidence.read_bytes()).hexdigest()}]}}

    def test_read_receipt_uses_only_this_handoff_and_no_telemetry(self) -> None:
        case = self.prepare()
        case.publish(case.digest)
        self.server.finish()
        root = self.server.base / ".masc"
        path = root / "fusion/evidence" / (self.server.run + ".json")
        data = json.loads(path.read_bytes())
        evidence = data["body"]["evidence"]
        del evidence["seat_routes"], evidence["panel_usage"]
        fixture(path, data)
        ledger = root / "patchbay/fusion-receipts" / (self.server.identity + ".json")
        record = json.loads(ledger.read_bytes())
        record["phase"]["evidence_revision_digest"] = sha256(path.read_bytes()).hexdigest()
        fixture(ledger, record)
        ledger.with_name("unrelated.json").write_text("{")
        passage = root / "patchbay-passages/2026-03/02.jsonl"
        row = self.handoff()
        fixture(passage, {**row, "patch_id": "another"}, row,
                {**row, "outcome": {**row["outcome"], "kind": "already_held"}})
        recorded = council.Case.recorded(self.server, "C-1")
        result = recorded.receipt()
        self.assertEqual(result["fusion"]["event_id"], row["event"]["event_id"])
        self.assertEqual(result["fusion"]["reporter"], "ops")
        self.assertEqual(result["fusion"]["answer"], "hold")
        self.assertFalse(self.server.closures)
        for field, value in (("id", "patchbay-fusion:../../outside"), ("revision_digest", "unrelated")):
            row = self.handoff()
            row["event"]["refs"][0][field] = value
            fixture(passage, row)
            with self.subTest(field=field), self.assertRaises(ValueError):
                recorded.receipt()
        self.server.finish(failed=True)
        fixture(passage, self.handoff("degraded"))
        failure = recorded.receipt()["fusion"]
        self.assertEqual((failure["outcome"], failure["reason"]), ("degraded", "invalid_seat_graph"))

    def test_unreadable_receipts_do_not_choose_or_erase_a_matching_review(self) -> None:
        case = self.prepare()
        case.publish(case.digest)
        root = self.server.base / ".masc"
        store = root / "patchbay/fusion-receipts"
        self.server.finish()
        (store / ("1" * 64 + ".json")).write_bytes(b"{")
        fixture(store / ("2" * 64 + ".json"), {"subject_key": "another"})
        receipt = store / (self.server.identity + ".json")
        record = json.loads(receipt.read_bytes())
        # A second record naming the same subject and cable must not be
        # discarded for having a broken phase or a wrong request ID.
        conflict = store / ("3" * 64 + ".json")
        fixture(conflict, {**record, "phase": {}})
        with self.assertRaises(ValueError):
            case.close(verdict())
        conflict.unlink()
        receipt.write_bytes(b"{")
        self.assertIsNone(case.status()["fusion"])
        with self.assertRaises(ValueError):
            case.close(verdict())
        self.assertFalse(self.server.closures)
        fixture(receipt, record)
        # No retained passage is required to identify the source or comment.
        self.assertEqual(case.status()["fusion"]["run_id"], self.server.run)
        result = case.close(verdict())
        self.assertEqual(result["verdict"]["digest"], record["phase"]["evidence_revision_digest"])
        self.assertEqual(self.server.closures, ["Hold writes"])

    def test_sender_phase_is_recorded_without_inferring_delivery_or_closure(self) -> None:
        case = self.prepare()
        case.publish(case.digest)
        self.assertIsNone(case.status()["fusion_receipt"])
        self.server.finish()
        path = self.server.base / ".masc/patchbay/fusion-receipts" / (self.server.identity + ".json")
        record = json.loads(path.read_bytes())
        for phase in ({"state": "dispatched"},
                      {**record["phase"], "state": "terminal_pending_emit", "ended_at": 1772409630}):
            fixture(path, {**record, "phase": phase})
            result = case.status()
            self.assertEqual(result["fusion_receipt"], {"run_id": self.server.run, "state": phase["state"]})
            self.assertIsNone(result["fusion"])
            with self.assertRaises(ValueError):
                case.close(verdict())
        for phase in ({**record["phase"], "ended_at": 1772409630},
                      {**record["phase"], "state": "terminal_pending_emit", "ended_at": True},
                      {**record["phase"], "state": "dispatched"}):
            fixture(path, {**record, "phase": phase})
            with self.subTest(phase=phase), self.assertRaises(ValueError):
                case.status()
            with self.assertRaises(ValueError):
                case.close(verdict())
        self.assertFalse(self.server.closures)
        fixture(path, record)
        self.assertEqual(case.close(verdict())["fusion_receipt"]["state"], "emitted")

    def test_optional_statistics_cannot_block_or_undo_a_proven_closure(self) -> None:
        case = self.prepare()
        case.publish(case.digest)
        self.server.finish(usage={"seat_routes": [{"route": "test", "failed_attempts": None}]})
        result = case.status()["fusion"]
        self.assertIsNone(result["routes"])
        self.assertTrue(result["routes_issue"])
        self.assertEqual(result["usage"][0], {"input_tokens": 9, "output_tokens": 2})
        self.server.finish(usage={"panel": None})
        result = case.close(verdict())
        self.assertEqual(result["fusion"]["answer"], "hold")
        self.assertIsNone(result["fusion"]["usage"])
        self.assertTrue(result["fusion"]["usage_issue"])
        self.assertEqual(result["fusion"]["routes"], [])
        self.assertIsNone(result["measurement"]["reported_tokens"])
        self.assertEqual(result["measurement"]["final_turn"], "ops#2")
        self.assertEqual(result["measurement"]["keepers"][0]["usage"]["input_tokens"], 9)
        self.assertEqual(self.server.closures, ["Hold writes"])

    def test_missing_round_times_leave_only_dependent_measurements_unconfirmed(self) -> None:
        case = self.prepare()
        case.publish(case.digest)
        self.server.finish(usage={"panel_usage": "invalid"})
        path = case.work / "replies.json"
        saved = path.read_bytes()
        replies = json.loads(saved)
        replies["tester"]["started_at"] = None
        fixture(path, replies)
        result = council.Case.load(self.server, "C-1").close(verdict())
        self.assertEqual(result["closed"]["summary"], "Hold writes")
        self.assertTrue(result["fusion"]["usage_issue"])
        meter = result["measurement"]
        self.assertIsNone(meter["first_round_seconds"])
        self.assertIsNone(meter["seconds_to_comment"])
        self.assertIsNone(meter["keepers"])
        self.assertIsNone(meter["reported_tokens"])
        self.assertEqual((meter["handoff_seconds"], meter["report_seconds"]), (5, 20))
        self.assertIn("tester.started_at", meter["unavailable_times"])
        for stamp in (-1, True, "0"):
            replies["tester"]["started_at"] = stamp
            fixture(path, replies)
            with self.subTest(started_at=stamp):
                meter = council.Case.load(self.server, "C-1").status()["measurement"]
                self.assertIsNone(meter["first_round_seconds"])
                self.assertIsNone(meter["keepers"])
                self.assertEqual(meter["report_seconds"], 20)
        replies = json.loads(saved)
        del replies["planner"]["completed_at"]
        fixture(path, replies)
        self.server.published[0]["createdAtIso"] = "unknown"
        meter = council.Case.load(self.server, "C-1").status()["measurement"]
        self.assertIsNone(meter["first_round_seconds"])
        self.assertIsNone(meter["handoff_seconds"])
        self.assertIsNone(meter["fusion_and_delivery_seconds"])
        self.assertEqual(meter["seconds_to_comment"], 60)
        self.assertEqual(meter["keepers"][0]["usage"]["input_tokens"], 9)
        self.assertEqual(self.server.closures, ["Hold writes"])

    def test_a_cost_read_failure_after_close_never_masks_a_comment_conflict(self) -> None:
        case = self.prepare()
        case.publish(case.digest)
        self.server.finish()
        root = self.server.base / ".masc"
        cost = root / "costs/2026-03/02.jsonl"
        saved = cost.read_bytes()
        cost.write_bytes(b'{"trace_id":"ops",broken\n')
        result = case.close(verdict())
        self.assertEqual(result["closed"]["summary"], "Hold writes")
        meter = result["measurement"]
        self.assertIsNone(meter["reported_tokens"])
        self.assertIsNone(meter["keepers"])
        self.assertTrue(meter["keeper_usage_issue"])
        self.assertEqual((meter["final_turn"], meter["seconds_to_comment"]), ("ops#2", 60))
        self.assertEqual(meter["fusion_usage"][0]["input_tokens"], 9)
        log = root / "tool_calls/2026-03/02.001.jsonl"
        action = log.read_bytes()
        log.write_bytes(action + action)
        with self.assertRaises(ValueError):
            case.status()
        log.write_bytes(action)
        cost.write_bytes(saved)
        self.assertEqual(case.status()["measurement"]["reported_tokens"],
                         {"input_tokens": 54, "output_tokens": 12})
        self.assertEqual(self.server.closures, ["Hold writes"])

    def test_recorded_never_collects_or_rebuilds_missing_data(self) -> None:
        case = self.prepare()
        for name in ("review.json", "replies.json"):
            path = case.work / name
            original = path.read_bytes()
            path.unlink()
            with self.subTest(name=name), self.assertRaises(FileNotFoundError):
                council.Case.recorded(self.server, "C-1")
            self.assertFalse(path.exists())
            path.write_bytes(original)

    def test_delivery_can_precede_the_sender_mark_and_requires_a_real_passage(self) -> None:
        case = self.prepare()
        case.publish(case.digest)
        self.server.finish()
        root = self.server.base / ".masc"
        ledger = root / "patchbay/fusion-receipts" / (self.server.identity + ".json")
        record = json.loads(ledger.read_bytes())
        record["phase"].update(state="terminal_pending_emit", ended_at=1772409630)
        fixture(ledger, record)
        self.assertIsNone(case.status()["fusion"])
        row = self.handoff()
        store = root / "patchbay-passages"
        for name in ("backup/old.jsonl", "2026-02/30.jsonl", "2026-03/02.0001.jsonl"):
            fixture(store / name, row)
        with self.assertRaises(ValueError):
            case.receipt()
        segment = store / "2026-03/02.001.jsonl"
        fixture(segment, row)
        segment.write_bytes(segment.read_bytes().removesuffix(b"\n"))
        with self.assertRaises(ValueError):
            case.receipt()
        fixture(segment, row)
        received = case.receipt()["fusion"]
        self.assertEqual(received["emission_state"], "terminal_pending_emit")
        self.assertEqual(received["reporter"], "ops")
        self.assertIsNone(case.status()["fusion"])

    def test_closure_uses_the_event_turn_across_utc_midnight(self) -> None:
        case = self.prepare()
        case.publish(case.digest)
        self.server.finish()
        root = self.server.base / ".masc"
        self.server.comment.update(createdAtIso="2026-03-02T23:59:59Z")
        self.server.published[0]["comments"] = [self.server.comment]
        log = root / "keepers/ops/turns.jsonl"
        opened, closed = [json.loads(line) for line in log.read_bytes().splitlines()]
        fixture(log, {**opened, "at": 1772495998}, {**closed, "at": 1772496002})
        journal = root / "tool_calls/2026-03/02.001.jsonl"
        journal.rename(journal.with_name("03.jsonl"))
        self.assertEqual(case.close(verdict())["measurement"]["final_turn"], "ops#2")

    def test_unreadable_unrelated_turn_does_not_erase_a_proven_comment(self) -> None:
        case = self.prepare()
        case.publish(case.digest)
        self.server.finish()
        log = self.server.base / ".masc/keepers/ops/turns.jsonl"
        opened, closed = [json.loads(line) for line in log.read_bytes().splitlines()]
        prefix = b"{broken earlier row\n"
        fixture(log, opened, {**closed, "turn": len(prefix)})
        log.write_bytes(prefix + log.read_bytes() + b"broken later row\n")
        self.assertEqual(case.close(verdict())["measurement"]["final_outcome"], "completed")
        self.assertEqual(case.status()["measurement"]["final_turn"], "ops#2")
        log.write_bytes(prefix)
        with self.assertRaises(ValueError):
            case.status()

    def test_conflicting_tool_turn_cannot_close_the_review(self) -> None:
        case = self.prepare()
        case.publish(case.digest)
        self.server.finish()
        log = self.server.base / ".masc/tool_calls/2026-03/02.001.jsonl"
        original = json.loads(log.read_bytes())
        publication = {"keeper": "ops", "trace_id": "ops", "keeper_turn_id": 2, "execution_id": "publication",
                       "tool": "keeper_artifact_publish", "record_kind": "tool_call", "disposition": "completed"}
        fixture(log, original, {**original, "trace_id": "other-chat"}, publication)
        turns = event_turns(self.server.base, "ops", "pb-fusion-" + self.server.identity)
        calls = turn_calls(self.server.base, "ops", turns, "p-review", tools=("keeper_artifact_publish",))
        self.assertEqual([(turn.ref, call["execution_id"]) for turn, call in calls.executions()],
                         [("ops#2", "publication")])
        with self.assertRaises(ValueError):
            list(calls.comments())
        with self.assertRaises(ValueError):
            case.close(verdict())
        for invalid in ({"turn_ref": "other#2"}, {}, [], False, "ops#2"):
            with self.subTest(observation=invalid), self.assertRaises(ValueError):
                fixture(log, {**original, "tool_observation": invalid})
                case.close(verdict())
        for invalid in ("a#b", "operator with spaces", "a" * 65):
            with self.subTest(trace=invalid), self.assertRaises(ValueError):
                fixture(log, {**original, "trace_id": invalid})
                case.close(verdict())
        self.assertFalse(self.server.closures)

    def test_foreign_degraded_event_never_closes_the_post(self) -> None:
        case = self.prepare()
        case.publish(case.digest)
        self.server.finish(failed=True)
        receipt = self.server.base / ".masc/patchbay/fusion-receipts" / (self.server.identity + ".json")
        fixture(receipt, {**json.loads(receipt.read_text()), "event_id": "new-event"})
        with self.assertRaises(ValueError):
            case.close({**verdict(), "outcome": "degraded"})
        self.assertFalse(self.server.closures)

    def test_read_older_decision_without_claiming_attempt_coverage(self) -> None:
        case = self.prepare()
        case.publish(case.digest)
        self.server.finish(version=1)
        result = case.close(verdict())
        self.assertEqual(result["fusion"]["answer"], "hold")
        self.assertIsNone(result["measurement"]["reported_tokens"])

    def test_unrecognized_evidence_cannot_close_the_review(self) -> None:
        case = self.prepare()
        case.publish(case.digest)
        for version in (3, True, 2.0):
            self.server.finish(version=version)
            with self.subTest(version=version), self.assertRaises(ValueError):
                case.close(verdict())
        self.assertFalse(self.server.closures)

    def test_count_failed_attempt_and_reported_zero_once(self) -> None:
        case = self.prepare()
        case.publish(case.digest)
        prior, final = reported(4, 1), reported(0, 0)
        aggregate = {**prior, "observed_attempts": 2, "total_attempts": 2,
                     "attempts": prior["attempts"] + final["attempts"]}
        self.server.finish(usage={
            "judges": [["Judge_failed", {"usage": prior}], ["Synthesized", {"usage": final}]],
            "judge_usage": aggregate})
        self.assertEqual(case.close(verdict())["measurement"]["reported_tokens"],
                         {"input_tokens": 49, "output_tokens": 11})

    def test_a_failure_before_invocation_does_not_hide_quorum_usage(self) -> None:
        case = self.prepare()
        case.publish(case.digest)
        rejected = {"input_tokens": None, "output_tokens": None, "observed_attempts": 0,
                    "total_attempts": 0, "attempts": [["Not_invoked"]]}
        answer = reported(9, 2)
        panel = [["Failed", {"usage": rejected}], ["Answered", {"usage": answer}]]
        aggregate = {**answer, "attempts": rejected["attempts"] + answer["attempts"]}
        self.server.finish(usage={"panel": panel, "panel_usage": aggregate})
        self.assertEqual(case.close(verdict())["measurement"]["reported_tokens"],
                         {"input_tokens": 54, "output_tokens": 12})

    def test_retry_subtotals_cannot_mask_missing_usage_or_aggregate_mismatch(self) -> None:
        case = self.prepare()
        case.publish(case.digest)
        incomplete = {**reported(4, 1), "total_attempts": 2,
                      "attempts": [["Unreported"], *reported(4, 1)["attempts"]]}
        unavailable = {"input_tokens": None, "output_tokens": None, "observed_attempts": None,
                       "total_attempts": None, "attempts": []}
        for usage in (
            {"panel_usage": reported(5, 3)},
            {"judge_usage": reported(10, 3)},
            {"panel": [["Failed", {"usage": unavailable}], ["Answered", {"usage": reported(9, 2)}]]},
            {"panel_usage": {**reported(9, 2), "attempts": [["Not_invoked"], *reported(9, 2)["attempts"]]}},
            {"judges": [["Synthesized", {"usage": incomplete}]], "judge_usage": incomplete},
            {"panel": [["Answered", {"usage": incomplete}]], "panel_usage": incomplete},
        ):
            with self.subTest(usage=usage):
                self.server.finish(usage=usage)
                self.assertIn(None, case.status()["fusion"]["usage"])
        self.assertIsNone(case.close(verdict())["measurement"]["reported_tokens"])

    def test_partial_judge_cannot_certify_the_sum(self) -> None:
        case = self.prepare()
        case.publish(case.digest)
        partial = {**reported(9, 2), "output_tokens": None, "observed_attempts": 0,
                   "attempts": [["Partial", {"input": 9, "output": None}]]}
        self.server.finish(usage={"judges": [["Synthesized", {"usage": partial}]], "judge_usage": partial})
        self.assertIsNone(case.close(verdict())["measurement"]["reported_tokens"])

    def test_ambiguous_or_missing_usage_stays_unknown(self) -> None:
        case = self.prepare()
        case.publish(case.digest)
        self.server.finish()
        path = self.server.base / ".masc/costs/2026-03/02.jsonl"
        single = json.loads(path.read_text().splitlines()[0])
        fixture(path, single, single)
        totals = case.close(verdict())["measurement"]
        self.assertIsNone(totals["reported_tokens"])
        self.assertIsNone(totals["cost_usd"])


if __name__ == "__main__":
    unittest.main()
