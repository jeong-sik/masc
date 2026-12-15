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
from narrate import Fits, Draft, draft_of  # noqa: E402
from projection import CHARACTERS, DECLARATIONS, SCENES, rows  # noqa: E402
from records import InvalidResult, LogError  # noqa: E402
from rules import Ability, Abilities, Member  # noqa: E402
from table import OPERATOR_ENDED, PARTY_DOWN, STORY_CONCLUDED, Log, Table, fold  # noqa: E402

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


class WithoutOperator(unittest.TestCase):
    """Two keepers and nobody else: the round closes with the last declaration."""

    FRAIL = Abilities(str=10, dex=10, con=3, int=10, wis=10, cha=10)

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
        self.assertEqual((self.table.table().ended, self.table.flow.listing()), (PARTY_DOWN, ()))

    def test_a_scene_cannot_cost_more_than_a_scene_may(self):
        self.table.narrate({**OPENING, "effects": [{"seat": "brin", "hp_delta": -12}]})
        self.assertEqual(self.table.table().stall.reason, "brin loses -12, outside -10..0")
        self.assertEqual([c.hp for c in self.table.table().characters], [6, 6])

    def test_the_last_scene_ends_the_story(self):
        self.table.narrate({**OPENING, "ended": True})
        self.assertEqual((self.table.table().ended, self.table.flow.listing()), (STORY_CONCLUDED, ()))
        self.assertEqual(self.table.declare("brin"), Refused("the campaign ended: story_concluded"))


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

    def test_an_effect_on_an_unknown_seat_or_on_the_opening_is_refused(self):
        self.assertEqual(payload_of(self.table.listed("exact_output"))["declarations"], [])
        self.refused(answered("x", {**OPENING, "effects": [{"seat": "brin", "hp_delta": -1}]}))
        self.assertIn("an opening scene has no effects", self.table.listed("ask")["questions"][0]["prompt"])
        self.assertEqual(draft_of({**OPENING, "prompt": " "}, self.table.table()),
                         "narration, situation and prompt are non-blank text")
        self.assertEqual(draft_of({**OPENING, "effects": [{"seat": "nope", "hp_delta": -1}]}, self.table.table()),
                         "effect names nope, which is not at the table")
        self.assertEqual(draft_of({**OPENING, "extra": 1}, self.table.table()),
                         "the scene has exactly the fields ['dc', 'effects', 'ended', 'narration', 'prompt', "
                         "'situation']")
        self.assertIsInstance(draft_of(dict(OPENING), self.table.table()), Draft)

    def test_the_operator_ends_a_stalled_table(self):
        self.refused(answered("x", {**OPENING, "narration": " "}))
        decision = self.table.listed("ask")
        assert self.table.flow.deliver(decision["request_id"], chose(decision["request_id"], "end"), 3.0)
        self.assertEqual((self.table.table().ended, self.table.flow.listing()), (OPERATOR_ENDED, ()))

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


class Lasting(unittest.TestCase):
    def setUp(self) -> None:
        self.temp = tempfile.TemporaryDirectory()
        self.addCleanup(self.temp.cleanup)
        self.state = Path(self.temp.name)

    def test_a_restarted_worker_lists_the_same_request(self):
        table = Harness(self.state)
        table.open()
        table.narrate(OPENING)
        table.declare("brin")
        before = table.flow.listing()
        self.assertEqual(Flow(Log(self.state), PROMPTS, always).listing(), before)
        self.assertEqual([r["kind"] for r in before], ["ask"])

    def test_an_unfinished_write_is_cut_off_at_the_next_append(self):
        table = Harness(self.state)
        table.open()
        path = self.state / "trpg-table" / "log.jsonl"
        lines = path.read_text(encoding="utf-8").split("\n")
        path.write_text(lines[0] + "\n" + lines[1][:20], encoding="utf-8")
        self.assertEqual(len(Log(self.state).read()), 1)
        Harness(self.state).flow.log.append([e.NarrationRequested("narrate-c-1-1-1", 1, 1.0)])
        self.assertEqual([type(event) for event in Log(self.state).read()],
                         [e.CampaignOpened, e.NarrationRequested])

    def test_a_log_that_does_not_open_a_campaign_is_an_error(self):
        (self.state / "trpg-table").mkdir()
        (self.state / "trpg-table" / "log.jsonl").write_text('{"kind": "ended", "reason": "x", "at": 1.0}\n',
                                                               encoding="utf-8")
        with self.assertRaises(LogError):
            fold(Log(self.state).read())
        self.assertIsNone(fold(()))

    def test_scene_rows_change_once_a_round(self):
        table = Harness(self.state)
        table.open()
        table.narrate(OPENING)
        before = [r for r in rows(table.table()) if r["lane_id"] == SCENES]
        table.declare("brin")
        self.assertEqual([r for r in rows(table.table()) if r["lane_id"] == SCENES], before)
        self.assertEqual(sorted({r["lane_id"] for r in rows(table.table())}),
                         sorted((SCENES, CHARACTERS, DECLARATIONS)))
        table.declare("kiri")
        assert table.flow.deliver(table.listed("ask")["request_id"],
                                  said(table.listed("ask")["request_id"],
                                      [("intent", {"kind": "wrote", "text": "기다린다"}),
                                       ("ability", {"kind": "chose", "choice_ids": ["wis"]})]), 3.0)
        table.narrate({**OPENING, "narration": "문이 열린다",
                       "effects": [{"seat": "kiri", "hp_delta": -2, "item": "rope"}]})
        self.assertEqual([r["fields"]["round"] for r in rows(table.table()) if r["lane_id"] == SCENES], [1, 2])
        kiri = next(r for r in rows(table.table())
                    if r["lane_id"] == CHARACTERS and r["fields"]["seat"] == "kiri")
        self.assertEqual((kiri["fields"]["hp"], kiri["fields"]["items"]), (10, ["rope"]))

    def test_history_is_cut_oldest_first_until_the_request_fits(self):
        table = Harness(self.state, KEEPERS)
        table.open()
        table.narrate(OPENING)
        table.declare("brin")
        table.declare("kiri")
        table.narrate(OPENING)
        table.declare("brin")
        table.declare("kiri")
        full = table.listed("exact_output")
        self.assertEqual([r["round"] for r in payload_of(full)["history"]], [1])
        shortest = {**full, "messages": [{
            "role": "user", "text": json.dumps({**payload_of(full), "history": []}, ensure_ascii=False, sort_keys=True,
                                               separators=(",", ":"))}]}
        limit = len(json.dumps(shortest, ensure_ascii=False)) + 1

        def narrow(request: dict[str, object]) -> bool:
            return len(json.dumps(request, ensure_ascii=False)) < limit
        cut = next(r for r in Flow(Log(self.state), PROMPTS, narrow).listing() if r["kind"] == "exact_output")
        self.assertEqual(payload_of(cut)["history"], [])
        self.assertEqual(cut["request_id"], full["request_id"])
        self.assertFalse(narrow(full))


if __name__ == "__main__":
    unittest.main()
