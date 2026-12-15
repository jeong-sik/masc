"""The table between observations (addons/trpg-table/flow.py): a campaign is
opened, a scene is narrated, seats declare, the operator's seat is asked, and
the dice are decided by the campaign, the round and the seat."""
from __future__ import annotations

import json
from pathlib import Path
import random
import sys
import tempfile
import unittest

PACKAGE = Path(__file__).resolve().parents[1] / "trpg-table"
sys.path.insert(0, str(PACKAGE))
sys.path.insert(0, str(PACKAGE.parent))

import events as e  # noqa: E402
from flow import Flow, Prompts, Refused, SKIPPED  # noqa: E402
from narrate import Fits  # noqa: E402
from rules import Ability, Abilities, Member  # noqa: E402
from table import Log, Table  # noqa: E402

PROMPTS = Prompts("You are the game master.")
SCORES = Abilities(str=15, dex=12, con=14, int=10, wis=8, cha=13)
BRIN, KIRI, ME = Member("brin", "브린", False, SCORES), Member("kiri", "키리", False, SCORES), \
    Member("me", "나", True, SCORES)
PARTY, KEEPERS = (BRIN, KIRI, ME), (BRIN, KIRI)
OPENING = {"narration": "지하 감옥", "situation": "잠긴 문", "dc": 12, "prompt": "무엇을 합니까", "effects": [],
           "ended": False}


def always(_request: dict[str, object]) -> bool:
    return True


def payload_of(request: dict) -> dict:
    text = request["messages"][0]["text"]
    assert isinstance(text, str)
    return json.loads(text)


def answered(request_id: str, output: object) -> dict[str, object]:
    return {"status": "answered", "output": output}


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
        self.flow = Flow(Log(state), PROMPTS, fits)

    def open(self) -> None:
        outcome = self.flow.open("request-1", "두 도적이 감옥에서 깨어난다", "ko", self.party, 1.0)
        assert not isinstance(outcome, Refused), outcome
        self.flow.log.append(list(outcome))

    def table(self) -> Table:
        table = self.flow.table()
        assert table is not None
        return table

    def listed(self, kind: str) -> dict:
        return next(r for r in self.flow.listing() if r["kind"] == kind)

    def narrate(self, output: object) -> None:
        assert self.flow.deliver(self.listed("exact_output")["request_id"], answered("x", output), 2.0)

    def declare(self, seat: str, ability: Ability = Ability.STR, intent: str = "문을 찬다") -> e.Declared | Refused:
        outcome = self.flow.declare(seat, intent, ability, 4.0)
        if isinstance(outcome, Refused):
            return outcome
        self.flow.log.append(list(outcome))
        first = outcome[0]
        assert isinstance(first, e.Declared)
        return first


class Open(unittest.TestCase):
    def setUp(self) -> None:
        self.temp = tempfile.TemporaryDirectory()
        self.addCleanup(self.temp.cleanup)
        self.state = Path(self.temp.name)

    def test_opening_asks_for_the_first_scene(self):
        table = Harness(self.state)
        self.assertEqual(table.flow.listing(), ())
        table.open()
        request = table.listed("exact_output")
        self.assertEqual((request["kind"], request["output"], request["system"]),
                         ("exact_output", "narrate", PROMPTS.narrate))
        payload = payload_of(request)
        self.assertEqual((payload["round"], payload["declarations"], payload["last_scene"], payload["refused"]),
                         (1, [], None, None))
        self.assertEqual([c["seat"] for c in payload["party"]], ["brin", "kiri", "me"])
        self.assertEqual(table.table().pending.round_no, 1)
        self.assertTrue(request["request_id"].endswith("-1-1"))

    def test_what_cannot_open_writes_nothing(self):
        weak = Member("brin", "브린", False, Abilities(str=19, dex=12, con=14, int=10, wis=8, cha=13))
        blank = Member("brin", "  ", False, SCORES)
        cases = [("a party has at least one seat", (), "premise"),
                 ("two party members share a seat", (BRIN, BRIN), "premise"),
                 ("the operator takes one seat at most", (BRIN, ME, Member("guest", "손님", True, SCORES)), "premise"),
                 ("brin: str is outside 3..18", (weak,), "premise"),
                 ("each party member has a seat and a name", (blank,), "premise"),
                 ("a campaign opens with a premise", (BRIN,), "  ")]
        for reason, party, premise in cases:
            with self.subTest(reason=reason):
                outcome = Flow(Log(self.state), PROMPTS, always).open("r", premise, "ko", party, 1.0)
                self.assertEqual(outcome, Refused(reason))
        self.assertFalse((self.state / "trpg-table" / "log.jsonl").exists())

    def test_a_table_is_opened_once(self):
        table = Harness(self.state)
        table.open()
        self.assertEqual(table.flow.open("request-2", "premise", "ko", PARTY, 5.0),
                         Refused("a campaign is already open at this table"))


class Round(unittest.TestCase):
    def setUp(self) -> None:
        self.temp = tempfile.TemporaryDirectory()
        self.addCleanup(self.temp.cleanup)
        self.state = Path(self.temp.name)
        self.table = Harness(self.state)
        self.table.open()
        self.table.narrate(OPENING)

    def test_a_scene_is_followed_by_the_operator_question(self):
        self.assertEqual(self.table.table().scene.round_no, 1)
        self.assertIsNone(self.table.table().pending)
        ask = self.table.listed("ask")
        self.assertEqual(ask["request_id"], f"ask-{self.table.table().campaign_id}-1")
        questions = ask["questions"]
        self.assertEqual([q["mode"] for q in questions], ["single", "single"])
        self.assertEqual([q["free_text"] for q in questions], [{"kind": "allowed", "hint": None},
                                                                {"kind": "choices_only"}])
        self.assertEqual([c["choice_id"] for c in questions[1]["choices"]], [a.value for a in Ability])
        self.assertEqual(questions[0]["prompt"], "무엇을 합니까\n\n잠긴 문")
        self.assertEqual(questions[1]["choices"][1]["label"], "민첩 (dex)")

    def test_the_die_is_decided_by_the_campaign_the_round_and_the_seat(self):
        declared = self.table.declare("brin", Ability.DEX)
        assert isinstance(declared, e.Declared) and declared.roll is not None
        die = random.Random(f"{self.table.table().seed}:1:brin").randrange(1, 21)
        self.assertEqual(declared.roll.die, die)
        self.assertTrue(1 <= die <= 20)
        self.assertEqual((declared.roll.modifier, declared.roll.dc), (1, 12))
        # The same seat rolls the same die whatever ability it names, and a
        # worker restarted on the same log rolls it again the same way.
        with tempfile.TemporaryDirectory() as state:
            other = Harness(Path(state))
            other.open()
            other.narrate(OPENING)
            again = other.declare("brin", Ability.INT)
            assert isinstance(again, e.Declared) and again.roll is not None
            self.assertEqual((again.roll.die, again.roll.modifier), (die, 0))
            brin = other.table().member("brin")
            assert brin is not None
            self.assertEqual(Flow(Log(Path(state)), PROMPTS, always).roll(other.table(), brin, Ability.CHA, 12).die, die)

    def test_a_seat_declares_once_a_round_and_the_operator_by_question_only(self):
        self.assertEqual(self.table.declare("no-one"), Refused("no-one is not at the table"))
        self.assertEqual(self.table.declare("me"), Refused("the operator's seat declares by answering its question"))
        self.assertEqual(self.table.declare("brin", intent="  "),
                         Refused("a declaration says what the character sets out to do"))
        assert isinstance(self.table.declare("brin"), e.Declared)
        self.assertEqual(self.table.declare("brin"), Refused("brin already declared this round"))

    def test_before_any_scene_nothing_can_be_declared(self):
        with tempfile.TemporaryDirectory() as state:
            fresh = Harness(Path(state))
            self.assertEqual(fresh.declare("brin"), Refused("no campaign is open at this table"))
            fresh.open()
            self.assertEqual(fresh.declare("brin"), Refused("no scene has been narrated yet"))

    def test_the_round_closes_when_the_operator_has_answered(self):
        self.table.declare("brin")
        self.table.declare("kiri", Ability.INT)
        self.assertEqual([r["kind"] for r in self.table.flow.listing()], ["ask"])
        assert self.table.flow.deliver(self.table.listed("ask")["request_id"],
                                       said(self.table.listed("ask")["request_id"],
                                            [("intent", {"kind": "wrote", "text": "자물쇠를 뜯어연다"}),
                                             ("ability", {"kind": "chose", "choice_ids": ["dex"]})]), 3.0)
        request = self.table.listed("exact_output")
        payload = payload_of(request)
        self.assertEqual((payload["round"], payload["last_scene"]["narration"]), (2, "지하 감옥"))
        self.assertEqual([(d["seat"], d["ability"]) for d in payload["declarations"]],
                         [("brin", "str"), ("kiri", "int"), ("me", "dex")])
        self.assertEqual([d["success"] for d in payload["declarations"]],
                         [d.roll.success if d.roll else None
                          for d in self.table.table().declarations])
        self.assertTrue(request["request_id"].endswith("-2-1"))

    def test_the_operator_may_hold_back(self):
        self.table.declare("brin")
        self.table.declare("kiri")
        ask_id = self.table.listed("ask")["request_id"]
        assert self.table.flow.deliver(ask_id, said(ask_id, [("intent", {"kind": "skipped"}),
                                                            ("ability", {"kind": "skipped"})]), 3.0)
        self.assertEqual([(d.intent, d.ability, d.roll) for d in self.table.table().declarations if d.seat == "me"],
                         [(SKIPPED, None, None)])
        self.assertEqual([r["kind"] for r in self.table.flow.listing()], ["exact_output"])

    def test_an_answer_with_half_a_declaration_holds_back_and_says_why(self):
        self.table.declare("brin")
        self.table.declare("kiri")
        ask_id = self.table.listed("ask")["request_id"]
        assert self.table.flow.deliver(ask_id, said(ask_id, [("intent", {"kind": "wrote", "text": "자물쇠를 뜯어연다"}),
                                                            ("ability", {"kind": "skipped"})]), 3.0)
        mine = next(d for d in self.table.table().declarations if d.seat == "me")
        self.assertEqual((mine.intent, mine.ability, mine.roll),
                         (f"{SKIPPED}: the answer named no ability of the table", None, None))
        self.assertEqual([r["kind"] for r in self.table.flow.listing()], ["exact_output"])

    def test_an_ability_without_words_holds_back_and_says_why(self):
        self.table.declare("brin")
        self.table.declare("kiri")
        ask_id = self.table.listed("ask")["request_id"]
        assert self.table.flow.deliver(ask_id, said(ask_id, [("intent", {"kind": "wrote", "text": "  "}),
                                                            ("ability", {"kind": "chose", "choice_ids": ["dex"]})]), 3.0)
        mine = next(d for d in self.table.table().declarations if d.seat == "me")
        self.assertEqual((mine.intent, mine.roll),
                         (f"{SKIPPED}: the answer named an ability but not what to do", None))

    def test_a_question_the_host_brought_no_answer_to_holds_back_and_says_why(self):
        self.table.declare("brin")
        self.table.declare("kiri")
        ask_id = self.table.listed("ask")["request_id"]
        assert self.table.flow.deliver(ask_id, {"status": "not_allowed", "reason": "lane off"}, 3.0)
        mine = next(d for d in self.table.table().declarations if d.seat == "me")
        self.assertEqual((mine.intent, mine.roll), (f"{SKIPPED} (not_allowed: lane off)", None))

if __name__ == "__main__":
    unittest.main()
