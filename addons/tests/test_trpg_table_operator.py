"""The table between observations (addons/trpg-table/flow.py): a campaign is
opened, a scene is narrated, seats declare, the operator's seat is asked, and
the dice are decided by the campaign, the round and the seat."""
from __future__ import annotations

import json
from pathlib import Path
import sys
import tempfile
import unittest

PACKAGE = Path(__file__).resolve().parents[1] / "trpg-table"
GOAL = "감옥에서 빠져나간다"
sys.path.insert(0, str(PACKAGE))
sys.path.insert(0, str(PACKAGE.parent))

import events as e  # noqa: E402
from campaign_folders import Campaigns  # noqa: E402
from endings import Then  # noqa: E402
from flow import Flow, Prompts, Refused, SKIPPED  # noqa: E402
from narrate import Fits, Draft, draft_of  # noqa: E402
from projection import TABLE, rows  # noqa: E402
from records import InvalidResult  # noqa: E402
from rules import Abilities, Member  # noqa: E402
from endings import Broken, Cause, PartyDown, StoppedByOperator  # noqa: E402
from table import Table  # noqa: E402

PROMPTS = Prompts("You are the game master.")
SCORES = Abilities.of(dict(str=15, dex=12, con=14, int=10, wis=8, cha=13))
BRIN, KIRI, ME = Member("brin", "브린", False, SCORES), Member("kiri", "키리", False, SCORES), \
    Member("me", "나", True, SCORES)
PARTY, KEEPERS = (BRIN, KIRI, ME), (BRIN, KIRI)
OPENING: dict[str, object] = {"narration": "지하 감옥", "situation": "잠긴 문", "dc": 12, "prompt": "무엇을 합니까",
                              "effects": []}
# The runtime slot an answered narration names, as the host delivers it.
SLOT = "local.narrator"


def always(_request: dict[str, object]) -> bool:
    return True


def payload_of(request: dict) -> dict:
    text = request["messages"][0]["text"]
    assert isinstance(text, str)
    return json.loads(text)


def answered(request_id: str, output: object) -> dict[str, object]:
    return {"status": "answered", "output": output, "slot": SLOT}


def chose(request_id: str, choice: str) -> dict[str, object]:
    return {"status": "answered", "responder": {"name": "operator"}, "answered_at": 3.0,
            "answers": [{"question_id": f"{request_id}-choice", "response": {"kind": "chose", "choice_ids": [choice]}}]}


def said(ask_id: str, responses: list[tuple[str, dict]]) -> dict[str, object]:
    return {"status": "answered", "responder": {"name": "operator"}, "answered_at": 3.0,
            "answers": [{"question_id": f"{ask_id}{suffix}", "response": response} for suffix, response in responses]}


class Harness:
    """A table driven the way the worker drives it."""

    def __init__(self, state: Path, party: tuple[Member, ...] = PARTY, fits: Fits = always):
        self.state = state
        self.party = party
        self.flow = Flow(Campaigns(state), PROMPTS, fits, lambda _lines: None)

    def open(self) -> None:
        outcome = self.flow.open("request-1", "두 도적이 감옥에서 깨어난다", GOAL, Then.STOP, "ko", self.party, 1.0)
        assert not isinstance(outcome, Refused), outcome
        self.flow.write(outcome)

    def table(self) -> Table:
        table = self.flow.table()
        assert table is not None
        return table

    def listed(self, kind: str) -> dict:
        return next(r for r in self.flow.listing() if r["kind"] == kind)

    def narrate(self, output: object) -> None:
        assert self.flow.deliver(self.listed("exact_output")["request_id"], answered("x", output), 2.0)

    def declare(self, seat: str, ability: str = "str", intent: str = "문을 찬다") -> e.Declared | Refused:
        outcome = self.flow.declare(seat, intent, ability, 4.0)
        if isinstance(outcome, Refused):
            return outcome
        self.flow.write(outcome)
        first = outcome[0]
        assert isinstance(first, e.Declared)
        return first


class WithoutOperator(unittest.TestCase):
    """Two keepers and nobody else: the round closes with the last declaration."""

    FRAIL = Abilities.of(dict(str=10, dex=10, con=3, int=10, wis=10, cha=10))

    def setUp(self) -> None:
        self.temp = tempfile.TemporaryDirectory()
        self.addCleanup(self.temp.cleanup)
        self.table = Harness(Path(self.temp.name), (Member("brin", "브린", False, self.FRAIL),
                                                    Member("kiri", "키리", False, self.FRAIL)))
        self.table.open()
        self.assertEqual([c["hp"] for c in payload_of(self.table.listed("exact_output"))["party"]], [6, 6])
        self.table.narrate(OPENING)
        self.table.declare("brin")
        self.table.declare("kiri")

    def test_the_round_closes_with_the_last_keeper(self):
        self.assertEqual([r["kind"] for r in self.table.flow.listing()], ["exact_output"])

    def test_a_seat_at_zero_hit_points_is_not_expected_and_cannot_act(self):
        self.table.narrate({**OPENING, "narration": "문이 반쯤 열린다",
                            "effects": [{"seat": "brin", "hp_delta": -6, "item": "rope"}]})
        self.assertEqual(self.table.table().expected_seats(), ("kiri",))
        self.assertEqual(self.table.declare("brin"), Refused("brin is down and cannot act"))
        self.assertIsNone(self.table.table().ended)
        self.table.declare("kiri")
        self.assertTrue(self.table.listed("exact_output")["request_id"].endswith("-3-1"))
        self.assertEqual([c["hp"] for c in payload_of(self.table.listed("exact_output"))["party"]], [0, 6])

    def test_a_party_at_zero_hit_points_ends_the_campaign(self):
        self.table.narrate({**OPENING, "effects": [{"seat": "brin", "hp_delta": -6}, {"seat": "kiri", "hp_delta": -6}]})
        self.assertEqual((self.table.table().ended, self.table.flow.listing()), (PartyDown(), ()))

    def test_a_scene_cannot_cost_more_than_a_scene_may(self):
        self.table.narrate({**OPENING, "effects": [{"seat": "brin", "hp_delta": -12}]})
        self.assertEqual(self.table.table().stall.reason, "brin loses -12, outside -10..0")
        self.assertEqual([c.hp for c in self.table.table().characters], [6, 6])

    def test_an_ended_campaign_takes_no_declaration_and_says_how_it_ended(self):
        self.table.narrate({**OPENING, "effects": [{"seat": "brin", "hp_delta": -6}, {"seat": "kiri", "hp_delta": -6}]})
        self.assertEqual(self.table.declare("brin"), Refused("campaign 1 ended as party down"))
        status = next(r for r in rows(self.table.table()) if r["lane_id"] == TABLE)
        self.assertEqual((status["fields"]["ended"], status["fields"]["waiting_for"]), ({"ending": "party_down"}, []))

    def test_an_operator_only_party_at_zero_hit_points_ends_the_campaign(self):
        with tempfile.TemporaryDirectory() as state:
            table = Harness(Path(state), (Member("me", "나", True, self.FRAIL),))
            table.open()
            table.narrate(OPENING)
            ask_id = table.listed("ask")["request_id"]
            assert table.flow.deliver(ask_id, said(ask_id, [("intent", {"kind": "wrote", "text": "문을 찬다"}),
                                                           ("ability", {"kind": "chose", "choice_ids": ["str"]})]), 3.0)
            self.assertEqual([r["kind"] for r in table.flow.listing()], ["exact_output"])
            table.narrate({**OPENING, "effects": [{"seat": "me", "hp_delta": -6}]})
            self.assertEqual((table.table().ended, table.flow.listing()), (PartyDown(), ()))

    def test_a_narration_that_cannot_fit_the_frame_ends_the_campaign(self):
        def never(_request: dict[str, object]) -> bool:
            return False
        with tempfile.TemporaryDirectory() as state:
            table = Harness(Path(state), KEEPERS, never)
            table.open()
            self.assertEqual((table.table().ended, table.flow.listing()),
                             (Broken(Cause.NARRATION_REQUEST_UNFIT, "the narration request does not fit the frame"), ()))



class Refusal(unittest.TestCase):
    def setUp(self) -> None:
        self.temp = tempfile.TemporaryDirectory()
        self.addCleanup(self.temp.cleanup)
        self.table = Harness(Path(self.temp.name))
        self.table.open()

    def refused(self, result: object) -> str:
        request_id = self.table.listed("exact_output")["request_id"]
        assert self.table.flow.deliver(request_id, result, 2.0)
        return request_id

    def test_a_scene_that_cannot_be_applied_goes_to_the_operator(self):
        first = self.refused(answered("x", {**OPENING, "dc": 99}))
        self.assertIsNone(self.table.table().pending)
        decision = self.table.listed("ask")
        self.assertEqual(decision["request_id"], f"decision-{first}")
        self.assertEqual([c["choice_id"] for c in decision["questions"][0]["choices"]], ["retry", "end"])
        self.assertEqual(decision["questions"][0]["prompt"], "dc is an integer in 5..30")
        assert self.table.flow.deliver(decision["request_id"], chose(decision["request_id"], "retry"), 3.0)
        again = self.table.listed("exact_output")
        self.assertTrue(again["request_id"].endswith("-1-2"))
        self.assertEqual(payload_of(again)["refused"], "dc is an integer in 5..30")
        self.assertIsNone(self.table.table().decision)
        self.assertEqual([r["kind"] for r in self.table.flow.listing()], ["exact_output"])

    def test_words_in_place_of_a_choice_ask_again_and_the_model_reads_them(self):
        refused = answered("x", {**OPENING, "dc": 99})
        self.refused(refused)
        decision = self.table.listed("ask")["request_id"]
        wrote = said(decision, [("-choice", {"kind": "wrote", "text": "더 짧게 써 주세요"})])
        assert self.table.flow.deliver(decision, wrote, 3.0)
        again = self.table.listed("exact_output")
        self.assertTrue(again["request_id"].endswith("-1-2"))
        self.assertEqual([payload_of(again)[name] for name in ("refused", "operator_words")],
                         ["dc is an integer in 5..30", "더 짧게 써 주세요"])
        # The log holds the words, so a restarted worker asks for the same scene.
        self.assertEqual(Flow(Campaigns(self.table.state), PROMPTS, always, lambda _lines: None).listing(), self.table.flow.listing())
        # They stand while the scene has not come, and go with it.
        self.refused(refused)
        decision = self.table.listed("ask")["request_id"]
        assert self.table.flow.deliver(decision, chose(decision, "retry"), 3.0)
        self.assertEqual(payload_of(self.table.listed("exact_output"))["operator_words"], "더 짧게 써 주세요")
        self.table.narrate(OPENING)
        self.assertIsNone(self.table.table().stall)

    def test_an_effect_on_an_unknown_seat_or_on_the_opening_is_refused(self):
        self.assertEqual(payload_of(self.table.listed("exact_output"))["declarations"], [])
        self.refused(answered("x", {**OPENING, "effects": [{"seat": "brin", "hp_delta": -1}]}))
        self.assertIn("an opening scene has no effects", self.table.listed("ask")["questions"][0]["prompt"])
        self.assertEqual(draft_of({**OPENING, "prompt": " "}, self.table.table()),
                         "narration, situation and prompt are non-blank text")
        self.assertEqual(draft_of({**OPENING, "effects": [{"seat": "nope", "hp_delta": -1}]}, self.table.table()),
                         "effect names nope, which is not at the table")
        self.assertEqual(draft_of({**OPENING, "extra": 1}, self.table.table()),
                         "the scene has exactly the fields ['dc', 'effects', 'narration', 'prompt', 'situation']")
        self.assertEqual(draft_of({**OPENING, "effects": [{"seat": "brin", "hp": -1}]}, self.table.table()),
                         "effect fields must be exactly ['seat'], ['hp_delta', 'seat'], ['item', 'seat'] or "
                         "['hp_delta', 'item', 'seat']")
        self.assertEqual(draft_of({**OPENING, "effects": "none"}, self.table.table()), "effects is an array")
        self.assertIsInstance(draft_of(dict(OPENING), self.table.table()), Draft)

    def test_a_seat_that_only_gains_an_item_names_no_hit_points(self):
        # The production model wrote a scene this way and lost it to the schema.
        gift = {"seat": "brin", "item": "떨어져 나온 자물쇠 핀"}
        self.table.narrate(OPENING)
        brin = self.table.table().member("brin")
        assert brin is not None
        self.table.declare("brin")
        self.table.declare("kiri", "int")
        ask_id = self.table.listed("ask")["request_id"]
        assert self.table.flow.deliver(ask_id, said(ask_id, [
            ("intent", {"kind": "wrote", "text": "자물쇠를 뜯어연다"}),
            ("ability", {"kind": "chose", "choice_ids": ["dex"]})]), 3.0)
        self.table.narrate({**OPENING, "effects": [gift, {"seat": "kiri", "hp_delta": -2, "item": None}]})
        after = self.table.table()
        self.assertIsNone(after.stall, after.stall.reason if after.stall else None)
        brin_after, kiri_after = after.member("brin"), after.member("kiri")
        assert brin_after is not None and kiri_after is not None
        self.assertEqual((brin_after.hp, brin_after.items), (brin.hp, ("떨어져 나온 자물쇠 핀",)))
        self.assertEqual((kiri_after.hp, kiri_after.items), (brin.hp - 2, ()))
        # The schema lets a seat the scene left as it was name neither, so that scene stands too.
        unchanged = draft_of({**OPENING, "effects": [{"seat": "brin"}]}, after)
        assert isinstance(unchanged, Draft), unchanged
        self.assertEqual(unchanged.effects, (e.Effect(seat="brin", hp_delta=e.NO_LOSS, item=None),))
        # An item the schema names is a nonempty string.
        self.assertEqual(draft_of({**OPENING, "effects": [{"seat": "brin", "item": None}]}, after),
                         "effect.item must be a nonempty string")

    def test_the_operator_ends_a_stalled_table(self):
        self.refused(answered("x", {**OPENING, "narration": " "}))
        decision = self.table.listed("ask")
        assert self.table.flow.deliver(decision["request_id"], chose(decision["request_id"], "end"), 3.0)
        self.assertEqual((self.table.table().ended, self.table.flow.listing()), (StoppedByOperator(), ()))

    def test_a_skipped_decision_ends_the_table(self):
        self.refused(answered("x", {**OPENING, "narration": " "}))
        decision = self.table.listed("ask")["request_id"]
        assert self.table.flow.deliver(decision, said(decision, [("-choice", {"kind": "skipped"})]), 3.0)
        self.assertEqual((self.table.table().ended, self.table.flow.listing()), (StoppedByOperator(), ()))

    def test_a_decision_the_host_brought_no_answer_to_ends_the_table_and_says_how(self):
        self.refused(answered("x", {**OPENING, "narration": " "}))
        decision = self.table.listed("ask")["request_id"]
        assert self.table.flow.deliver(decision, {"status": "not_allowed", "reason": "lane off"}, 3.0)
        self.assertEqual((self.table.table().ended, self.table.flow.listing()),
                         (Broken(Cause.DECISION_UNANSWERED, "the decision ended as not_allowed: lane off"), ()))

    def test_a_narration_the_log_cannot_keep_goes_to_the_operator(self):
        request_id = self.table.listed("exact_output")["request_id"]
        bad = {**OPENING, "narration": "축축한 \ud800 감옥"}
        assert self.table.flow.deliver(request_id, answered("x", bad), 2.0)
        self.assertEqual([type(event) for event in self.table.flow.read_events()][-2:],
                         [e.NarrationRefused, e.DecisionAsked])
        stall = self.table.table().stall
        assert stall is not None
        self.assertIn("the answer holds text the log cannot keep", stall.reason)
        self.assertEqual([r["kind"] for r in self.table.flow.listing()], ["ask"])
        # The operator asks again; the second answer is kept and the table goes on.
        assert self.table.flow.deliver(f"decision-{request_id}", chose(f"decision-{request_id}", "retry"), 3.0)
        assert self.table.flow.deliver(self.table.listed("exact_output")["request_id"], answered("x", OPENING), 4.0)
        self.assertEqual(self.table.table().scene.round_no, 1)

    def test_an_operators_words_the_log_cannot_keep_hold_back_with_the_reason(self):
        self.table.narrate(OPENING)
        self.table.declare("brin")
        self.table.declare("kiri")
        ask_id = self.table.listed("ask")["request_id"]
        assert self.table.flow.deliver(ask_id, said(ask_id, [("intent", {"kind": "wrote", "text": "\ud800"}),
                                                            ("ability", {"kind": "chose", "choice_ids": ["dex"]})]), 3.0)
        mine = next(d for d in self.table.table().declarations if d.seat == "me")
        self.assertTrue(mine.intent.startswith(f"{SKIPPED} (unkeepable"), mine.intent)
        self.assertIsNone(mine.roll)
        self.assertEqual([r["kind"] for r in self.table.flow.listing()], ["exact_output"])

    def test_a_host_failure_is_a_refusal(self):
        first = self.refused({"status": "outcome_unknown"})
        self.assertEqual(self.table.table().stall.reason, "the host answered outcome_unknown")
        assert self.table.flow.deliver(f"decision-{first}", chose(f"decision-{first}", "retry"), 3.0)
        self.refused({"status": "not_allowed", "reason": "lane off"})
        self.assertEqual(self.table.table().stall.reason, "the host answered not_allowed: lane off")

    def test_an_unknown_request_is_not_consumed_and_a_malformed_result_is_refused(self):
        self.assertFalse(self.table.flow.deliver("narrate-nobody-1-1", answered("x", OPENING), 3.0))
        with self.assertRaises(InvalidResult):
            self.table.flow.deliver(self.table.listed("exact_output")["request_id"], "answered", 3.0)
        with self.assertRaises(InvalidResult):
            self.table.flow.deliver(self.table.listed("exact_output")["request_id"], {"status": "answered"}, 3.0)
        self.refused(answered("x", {**OPENING, "dc": 99}))
        decision = self.table.listed("ask")["request_id"]
        with self.assertRaises(InvalidResult):
            self.table.flow.deliver(decision, {"status": "answered"}, 3.0)
        with self.assertRaises(InvalidResult):
            self.table.flow.deliver(decision, chose(decision, "something-else"), 3.0)

if __name__ == "__main__":
    unittest.main()
