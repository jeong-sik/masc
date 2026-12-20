"""The host's answers as the table reads them (addons/trpg-table/answers.py).
An answer is read for what the table uses, and under any other status nothing
came and the table goes on. An answer that lacks one of its parts is an
InvalidResult, and the table writes nothing."""
from __future__ import annotations

from pathlib import Path
import sys
import tempfile
import unittest

PACKAGE = Path(__file__).resolve().parents[1] / "trpg-table"
GOAL = "감옥에서 빠져나간다"
sys.path.insert(0, str(PACKAGE))
sys.path.insert(0, str(PACKAGE.parent))

from answers import (Answered, Chose, Output, Skipped, Unanswered, Wrote, ask_result_of,  # noqa: E402
                     output_result_of)
from campaign_folders import Campaigns  # noqa: E402
from endings import Broken, Cause, Then  # noqa: E402
import events as e  # noqa: E402
from flow import Flow, Prompts, SKIPPED  # noqa: E402
from records import InvalidResult  # noqa: E402
from rules import Abilities, Member  # noqa: E402
from table import Table  # noqa: E402
from trpg_table_scenes import DOOR, LOCK, written  # noqa: E402

SLOT = "local.narrator"
SCENE = written()
SCORES = Abilities.of(dict(str=15, dex=12, con=14, int=10, wis=8, cha=13))
PARTY = (Member("brin", "브린", False, SCORES), Member("kiri", "키리", False, SCORES),
         Member("me", "나", True, SCORES))
RESPONDER: dict[str, object] = {"surface": {"kind": "dashboard"}, "actor_id": None, "display_name": None}
# The reference the host sends for an answer too large for the frame.
RETAINED: dict[str, object] = {"status": "result_exceeds_frame", "original_request_id": "narrate-c-1-1",
                               "source_id": None, "retained_sha256": "ab" * 32, "bytes": 70000,
                               "encoding": "json-utf8", "complete": False}


def answered_ask(*answers: tuple[str, dict[str, object]], **more: object) -> dict[str, object]:
    return {"status": "answered", "responder": RESPONDER, "answered_at": 3.0,
            "answers": [{"question_id": question, "response": response} for question, response in answers], **more}


# What the host sends when it brings nothing, for a narration and for an ask, and
# how the log says it. The last status is one this package has no name for.
NARRATION_REFUSALS: tuple[tuple[dict[str, object], str], ...] = (
    ({"status": "invalid_output", "detail": "not json"}, "invalid_output: not json"),
    ({"status": "input_refused", "kind": "context_overflow"}, "input_refused: context_overflow"),
    ({"status": "output_limit_reached", "detail": "max tokens"}, "output_limit_reached: max tokens"),
    ({"status": "outcome_unknown"}, "outcome_unknown"),
    ({"status": "not_allowed", "reason": "lane off"}, "not_allowed: lane off"),
    ({"status": "not_allowed", "cause": "declaration_replaced"}, "not_allowed: declaration_replaced"),
    ({"status": "request_id_reused"}, "request_id_reused"),
    (RETAINED, "result_exceeds_frame"),
    ({"status": "postponed", "until": 9.0}, "postponed"),
)
ASK_REFUSALS: tuple[tuple[dict[str, object], str], ...] = (
    ({"status": "withdrawn", "reason": "gone", "withdrawn_at": 7.0}, "withdrawn: gone"),
    ({"status": "not_allowed", "reason": "lane off"}, "not_allowed: lane off"),
    ({"status": "request_id_reused"}, "request_id_reused"),
    (RETAINED, "result_exceeds_frame"),
    ({"status": "postponed", "until": 9.0}, "postponed"),
)


class Read(unittest.TestCase):
    def test_an_answer_is_read_for_what_the_table_uses(self):
        # The host says which slot answered and what it cost, and may say more one day.
        for more in ({}, {"usage": {"input_tokens": 9, "output_tokens": 4}}, {"elapsed_ms": 812}):
            with self.subTest(more=more):
                self.assertEqual(output_result_of({"status": "answered", "output": SCENE, "slot": SLOT, **more}),
                                 Output(SCENE))
        self.assertEqual(
            ask_result_of(answered_ask(("a", {"kind": "wrote", "text": "문을 찬다"}),
                                       ("b", {"kind": "chose", "choice_ids": ["str"]}),
                                       ("c", {"kind": "skipped"}), edited=True)),
            Answered({"a": Wrote("문을 찬다"), "b": Chose(("str",)), "c": Skipped()}, RESPONDER, 3.0))

    def test_any_other_status_is_said_with_the_words_the_host_sent(self):
        for read, refusals in ((output_result_of, NARRATION_REFUSALS), (ask_result_of, ASK_REFUSALS)):
            for shape, words in refusals:
                with self.subTest(read=read.__name__, shape=shape):
                    result = read(shape)
                    assert isinstance(result, Unanswered), result
                    self.assertEqual((result.status, str(result)), (shape["status"], words))

    def test_an_answer_without_one_of_its_parts_is_invalid(self):
        for shape in ("answered", {"output": SCENE}, {"status": ""}, {"status": "answered", "slot": SLOT}):
            with self.subTest(shape=shape), self.assertRaises(InvalidResult):
                output_result_of(shape)
        for shape in ({"status": "answered", "responder": RESPONDER, "answered_at": 3.0},
                      answered_ask(answered_at=True), answered_ask(responder="operator"),
                      answered_ask(("a", {"kind": "skipped"}), ("a", {"kind": "skipped"})),
                      answered_ask(("a", {"kind": "wrote"})), answered_ask(("a", {"kind": "chose"})),
                      answered_ask(("a", {"kind": "drew"})), answered_ask(answers=[{"response": {"kind": "skipped"}}])):
            with self.subTest(shape=shape), self.assertRaises(InvalidResult):
                ask_result_of(shape)


def opened(state: Path) -> Flow:
    flow = Flow(Campaigns(state), Prompts("You are the game master.", "Draw the scene."), lambda _request: True, lambda _lines: None)
    outcome = flow.open("request-1", "두 도적이 감옥에서 깨어난다", GOAL, Then.STOP, "ko", PARTY, 1.0)
    assert isinstance(outcome, tuple), outcome
    flow.write(outcome)
    return flow


def listed(flow: Flow, kind: str) -> str:
    request_id = next(r["request_id"] for r in flow.listing() if r["kind"] == kind)
    assert isinstance(request_id, str)
    return request_id


def current(flow: Flow) -> Table:
    table = flow.table()
    assert table is not None
    return table


def at_the_decision(flow: Flow) -> str:
    """A narration the table cannot use, so the operator is asked what follows."""
    flow.deliver(listed(flow, "exact_output"), {"status": "answered", "output": written(options=({**DOOR, "dc": 99}, LOCK)),
                                              "slot": SLOT},
                 2.0)
    return listed(flow, "ask")


def at_the_operator(flow: Flow) -> str:
    flow.deliver(listed(flow, "exact_output"), {"status": "answered", "output": SCENE, "slot": SLOT}, 2.0)
    for seat in ("brin", "kiri"):
        outcome = flow.declare(seat, 1, "문을 찬다", 3.0)
        assert isinstance(outcome, tuple), outcome
        flow.write(outcome)
    return listed(flow, "ask")


class AtTheTable(unittest.TestCase):
    """What the table does when the host brings nothing, and what its log says."""

    def flow(self) -> Flow:
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        return opened(Path(temp.name))

    def test_a_refused_narration_asks_the_operator_and_says_why(self):
        for shape, words in NARRATION_REFUSALS:
            with self.subTest(words=words):
                flow = self.flow()
                request_id = listed(flow, "exact_output")
                self.assertTrue(flow.deliver(request_id, shape, 2.0))
                stall = current(flow).stall
                assert stall is not None
                self.assertEqual(stall.reason, f"the host answered {words}")
                self.assertEqual(listed(flow, "ask"), f"decision-{request_id}")

    def test_a_refused_decision_ends_the_table_and_says_how(self):
        for shape, words in ASK_REFUSALS:
            with self.subTest(words=words):
                flow = self.flow()
                self.assertTrue(flow.deliver(at_the_decision(flow), shape, 3.0))
                self.assertEqual((current(flow).ended, flow.listing()), (Broken(Cause.DECISION_UNANSWERED), ()))
                # The end holds no words: the host's stay on the answer's line.
                answered = next(event for event in reversed(flow.read_events())
                                if isinstance(event, e.DecisionAnswered))
                kept = answered.responder
                self.assertEqual(f"{kept['status']}: {kept['words']}" if "words" in kept else kept["status"], words)

    def test_a_refused_operator_ask_holds_the_seat_back_and_says_why(self):
        for shape, words in ASK_REFUSALS:
            with self.subTest(words=words):
                flow = self.flow()
                self.assertTrue(flow.deliver(at_the_operator(flow), shape, 4.0))
                mine = next(d for d in current(flow).declarations if d.seat == "me")
                self.assertEqual((mine.intent, mine.roll), (f"{SKIPPED} ({words})", None))

    def test_an_answer_that_is_not_one_to_the_request_writes_nothing(self):
        skipped: dict[str, object] = {"kind": "skipped"}
        narration, decision, operator = self.flow(), self.flow(), self.flow()
        asked, asked_me = at_the_decision(decision), at_the_operator(operator)
        for flow, request_id, shape in (
                (narration, listed(narration, "exact_output"), {"status": "answered"}),
                # The decision has one question, and the operator's seat has two.
                (decision, asked, answered_ask((f"{asked}-choice", skipped), (f"{asked}-other", skipped))),
                (operator, asked_me, answered_ask((f"{asked_me}intent", {"kind": "wrote", "text": "문을 찬다"})))):
            with self.subTest(shape=shape):
                before = flow.read_events()
                with self.assertRaises(InvalidResult):
                    flow.deliver(request_id, shape, 5.0)
                self.assertEqual(flow.read_events(), before)


if __name__ == "__main__":
    unittest.main()
