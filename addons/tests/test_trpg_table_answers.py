"""The host's answers as the table reads them (addons/trpg-table/answers.py).
Every shape the host sends for a narration or an ask is read into one typed
value. Any other shape is an InvalidResult, and the table writes nothing."""
from __future__ import annotations

from collections.abc import Callable
from pathlib import Path
import sys
import tempfile
import unittest

PACKAGE = Path(__file__).resolve().parents[1] / "trpg-table"
sys.path.insert(0, str(PACKAGE))
sys.path.insert(0, str(PACKAGE.parent))

from answers import (Answered, Chose, DeclarationReplaced, Exceeded, InputRefusal, InputRefused,  # noqa: E402
                     InvalidOutput, Narrated, NotAllowed, OutcomeUnknown, OutputLimitReached, RequestIdReused,
                     Skipped, Withdrawn, Wrote, ask_result_of, narration_result_of)
from flow import Flow, Prompts, SKIPPED  # noqa: E402
from records import InvalidResult  # noqa: E402
from rules import Abilities, Ability, Member  # noqa: E402
from table import Log, Table  # noqa: E402

REQUEST = "narrate-c-1-1"
SLOT = "local.narrator"
SCENE: dict[str, object] = {"narration": "지하 감옥", "situation": "잠긴 문", "dc": 12, "prompt": "무엇을 합니까",
                            "effects": [], "ended": False}
SCORES = Abilities(str=15, dex=12, con=14, int=10, wis=8, cha=13)
PARTY = (Member("brin", "브린", False, SCORES), Member("kiri", "키리", False, SCORES),
         Member("me", "나", True, SCORES))
RESPONDER: dict[str, object] = {"surface": {"kind": "dashboard"}, "actor_id": None, "display_name": None}


def retained(request_id: str) -> dict[str, object]:
    """The reference the host sends for an answer too large for the frame."""
    return {"status": "result_exceeds_frame", "original_request_id": request_id, "source_id": None,
            "retained_sha256": "ab" * 32, "bytes": 70000, "encoding": "json-utf8", "complete": False}


def answered_ask(answers: list[tuple[str, dict[str, object]]]) -> dict[str, object]:
    return {"status": "answered", "responder": RESPONDER, "answered_at": 3.0,
            "answers": [{"question_id": question, "response": response} for question, response in answers]}


# What the host sends for a narration, read into the value the table keeps.
NARRATIONS: tuple[tuple[dict[str, object], object], ...] = (
    ({"status": "answered", "output": SCENE, "slot": SLOT}, Narrated(SCENE)),
    ({"status": "answered", "output": SCENE, "slot": SLOT, "usage": {"input_tokens": 9, "output_tokens": 4}},
     Narrated(SCENE)),
    ({"status": "invalid_output", "detail": "not json"}, InvalidOutput("not json")),
    *(({"status": "input_refused", "kind": kind.value}, InputRefused(kind)) for kind in InputRefusal),
    ({"status": "output_limit_reached", "detail": "max tokens"}, OutputLimitReached("max tokens")),
    ({"status": "outcome_unknown"}, OutcomeUnknown()),
    ({"status": "not_allowed", "reason": "lane off"}, NotAllowed("lane off")),
    ({"status": "not_allowed", "cause": "declaration_replaced"}, DeclarationReplaced()),
    ({"status": "request_id_reused"}, RequestIdReused()),
    (retained(REQUEST), Exceeded()),
)

# Shapes the host never sends for a narration.
NOT_NARRATIONS: tuple[object, ...] = (
    "answered",
    {"output": SCENE, "slot": SLOT},
    {"status": "lost"},
    {"status": "answered", "output": SCENE},
    {"status": "answered", "output": SCENE, "slot": SLOT, "detail": "extra"},
    {"status": "answered", "output": SCENE, "slot": SLOT, "usage": {"input_tokens": 9}},
    {"status": "answered", "output": SCENE, "slot": SLOT, "usage": {"input_tokens": 9, "output_tokens": -1}},
    {"status": "invalid_output"},
    {"status": "input_refused", "kind": "too_long"},
    # The host keeps a cause for an unknown outcome and delivers it without one.
    {"status": "outcome_unknown", "cause": "interrupted"},
    {"status": "not_allowed", "cause": "lane off"},
    {"status": "not_allowed", "reason": "lane off", "cause": "declaration_replaced"},
    {"status": "withdrawn", "reason": "gone", "withdrawn_at": 7.0},
    retained("narrate-c-1-2"),
    {**retained(REQUEST), "source_id": "github"},
    {**retained(REQUEST), "next_cursor": "c"},
    {**retained(REQUEST), "complete": True},
)

ASK = "ask-c-1"
ASKS: tuple[tuple[dict[str, object], object], ...] = (
    (answered_ask([(ASK + "intent", {"kind": "wrote", "text": "문을 찬다"}),
                   (ASK + "ability", {"kind": "chose", "choice_ids": ["str"]})]),
     Answered({ASK + "intent": Wrote("문을 찬다"), ASK + "ability": Chose(("str",))}, RESPONDER, 3.0)),
    (answered_ask([(ASK + "intent", {"kind": "skipped"})]), Answered({ASK + "intent": Skipped()}, RESPONDER, 3.0)),
    ({"status": "withdrawn", "reason": "gone", "withdrawn_at": 7.0}, Withdrawn("gone")),
    ({"status": "not_allowed", "reason": "lane off"}, NotAllowed("lane off")),
    ({"status": "request_id_reused"}, RequestIdReused()),
    (retained(ASK), Exceeded()),
)

# Shapes the host never sends for an ask: what it sends for a withdraw_ask,
# what it sends for a narration, and answers that are not answers.
NOT_ASKS: tuple[object, ...] = (
    {"status": "withdrawn"},
    {"status": "already_answered"},
    {"status": "outcome_unknown"},
    {"status": "not_allowed", "cause": "declaration_replaced"},
    {"status": "withdrawn", "reason": "gone"},
    {**answered_ask([]), "slot": SLOT},
    {**answered_ask([]), "answered_at": True},
    {**answered_ask([]), "responder": "operator"},
    answered_ask([(ASK + "intent", {"kind": "skipped"}), (ASK + "intent", {"kind": "skipped"})]),
    {**answered_ask([]), "answers": [{"question_id": ASK + "intent", "response": {"kind": "skipped"}, "at": 1}]},
    answered_ask([(ASK + "intent", {"kind": "skipped", "text": "x"})]),
)


class Shapes(unittest.TestCase):
    def test_every_shape_the_host_sends_for_a_narration_is_read(self):
        for shape, expected in NARRATIONS:
            with self.subTest(shape=shape):
                self.assertEqual(narration_result_of(shape, REQUEST), expected)

    def test_any_other_shape_for_a_narration_is_invalid(self):
        for shape in NOT_NARRATIONS:
            with self.subTest(shape=shape), self.assertRaises(InvalidResult):
                narration_result_of(shape, REQUEST)

    def test_every_shape_the_host_sends_for_an_ask_is_read(self):
        for shape, expected in ASKS:
            with self.subTest(shape=shape):
                self.assertEqual(ask_result_of(shape, ASK), expected)

    def test_any_other_shape_for_an_ask_is_invalid(self):
        for shape in NOT_ASKS:
            with self.subTest(shape=shape), self.assertRaises(InvalidResult):
                ask_result_of(shape, ASK)


def opened(state: Path) -> Flow:
    flow = Flow(Log(state), Prompts("You are the game master."), lambda _request: True)
    outcome = flow.open("request-1", "두 도적이 감옥에서 깨어난다", "ko", PARTY, 1.0)
    assert isinstance(outcome, tuple), outcome
    flow.log.append(list(outcome))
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
    flow.deliver(listed(flow, "exact_output"), {"status": "answered", "output": {**SCENE, "dc": 99}, "slot": SLOT},
                 2.0)
    return listed(flow, "ask")


def at_the_operator(flow: Flow) -> str:
    flow.deliver(listed(flow, "exact_output"), {"status": "answered", "output": SCENE, "slot": SLOT}, 2.0)
    for seat in ("brin", "kiri"):
        outcome = flow.declare(seat, "문을 찬다", Ability.STR, 3.0)
        assert isinstance(outcome, tuple), outcome
        flow.log.append(list(outcome))
    return listed(flow, "ask")


# Each refusal of an ask, and how the log says it.
ASK_REFUSALS: tuple[tuple[Callable[[str], dict[str, object]], str], ...] = (
    (lambda _: {"status": "withdrawn", "reason": "gone", "withdrawn_at": 7.0}, "withdrawn: gone"),
    (lambda _: {"status": "not_allowed", "reason": "lane off"}, "not_allowed: lane off"),
    (lambda _: {"status": "request_id_reused"}, "request_id_reused"),
    (retained, "result_exceeds_frame"),
)


class AtTheTable(unittest.TestCase):
    """What the table writes for each refusal is what it wrote before the
    results were typed: the status, then what the host said with it."""

    def flow(self) -> Flow:
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        return opened(Path(temp.name))

    def test_a_refused_narration_asks_the_operator_and_says_why(self):
        said = ("invalid_output: not json", "input_refused: input_capacity", "input_refused: context_overflow",
                "input_refused: invalid_request", "input_refused: request_body_refused",
                "output_limit_reached: max tokens", "outcome_unknown", "not_allowed: lane off",
                "not_allowed: declaration_replaced", "request_id_reused", "result_exceeds_frame")
        refusals = [shape for shape, value in NARRATIONS if not isinstance(value, Narrated)]
        self.assertEqual(len(refusals), len(said))
        for shape, words in zip(refusals, said):
            with self.subTest(shape=shape):
                flow = self.flow()
                request_id = listed(flow, "exact_output")
                if shape["status"] == "result_exceeds_frame":
                    shape = retained(request_id)
                self.assertTrue(flow.deliver(request_id, shape, 2.0))
                stall = current(flow).stall
                assert stall is not None
                self.assertEqual(stall.reason, f"the host answered {words}")
                self.assertEqual(listed(flow, "ask"), f"decision-{request_id}")

    def test_a_refused_decision_ends_the_table_and_says_how(self):
        for shape, words in ASK_REFUSALS:
            with self.subTest(words=words):
                flow = self.flow()
                decision = at_the_decision(flow)
                self.assertTrue(flow.deliver(decision, shape(decision), 3.0))
                self.assertEqual((current(flow).ended, flow.listing()), (f"the decision ended as {words}", ()))

    def test_a_refused_operator_ask_holds_the_seat_back_and_says_why(self):
        for shape, words in ASK_REFUSALS:
            with self.subTest(words=words):
                flow = self.flow()
                ask = at_the_operator(flow)
                self.assertTrue(flow.deliver(ask, shape(ask), 4.0))
                mine = next(d for d in current(flow).declarations if d.seat == "me")
                self.assertEqual((mine.intent, mine.roll), (f"{SKIPPED} ({words})", None))

    def test_an_unknown_status_or_an_extra_field_writes_nothing(self):
        flow = self.flow()
        narration = listed(flow, "exact_output")
        decision_flow = self.flow()
        decision = at_the_decision(decision_flow)
        operator_flow = self.flow()
        ask = at_the_operator(operator_flow)
        cases = ((flow, narration, {"status": "lost"}),
                 (flow, narration, {"status": "outcome_unknown", "detail": "extra"}),
                 (decision_flow, decision, {"status": "lost"}),
                 (decision_flow, decision, {"status": "request_id_reused", "reason": "extra"}),
                 # The decision has one question; an answer to another is not its answer.
                 (decision_flow, decision, answered_ask([(decision + "-choice", {"kind": "skipped"}),
                                                         (decision + "-other", {"kind": "skipped"})])),
                 (operator_flow, ask, {"status": "lost"}),
                 (operator_flow, ask, answered_ask([(ask + "intent", {"kind": "wrote", "text": "문을 찬다"})])))
        for table, request_id, shape in cases:
            with self.subTest(shape=shape):
                before = table.read_events()
                with self.assertRaises(InvalidResult):
                    table.deliver(request_id, shape, 5.0)
                self.assertEqual(table.read_events(), before)


if __name__ == "__main__":
    unittest.main()
