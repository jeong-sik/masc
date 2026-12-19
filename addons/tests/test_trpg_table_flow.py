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
GOAL = "감옥에서 빠져나간다"
sys.path.insert(0, str(PACKAGE))
sys.path.insert(0, str(PACKAGE.parent))

import events as e  # noqa: E402
from campaign_folders import Campaigns  # noqa: E402
from endings import StoppedByOperator, Then  # noqa: E402
from flow import Flow, Prompts, Refused, SKIPPED, dealt  # noqa: E402
from narrate import Fits  # noqa: E402
from projection import rows  # noqa: E402
from rules import Abilities, Member, abilities_problem, max_hp  # noqa: E402
from rulesets import RULESETS  # noqa: E402
from table import Table  # noqa: E402
from themes import DEFAULT_THEME, THEMES  # noqa: E402

PROMPTS = Prompts("You are the game master.")
BASIC = RULESETS["basic"]
SCORES = Abilities.of(dict(str=15, dex=12, con=14, int=10, wis=8, cha=13))
BRIN, KIRI, ME = Member("brin", "브린", False, SCORES), Member("kiri", "키리", False, SCORES), \
    Member("me", "나", True, SCORES)
PARTY, KEEPERS = (BRIN, KIRI, ME), (BRIN, KIRI)
OPENING = {"narration": "지하 감옥", "situation": "잠긴 문", "dc": 12, "prompt": "무엇을 합니까", "effects": []}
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
        declared = next(line for line in outcome if isinstance(line, e.Declared))
        return declared

    def resolve(self, round_no: int | None = None) -> tuple[e.Event, ...] | Refused:
        outcome = self.flow.resolve(5.0, round_no)
        if not isinstance(outcome, Refused):
            self.flow.write(outcome)
        return outcome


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
        pending = table.table().pending
        assert pending is not None
        self.assertEqual(pending.round_no, 1)
        self.assertTrue(request["request_id"].endswith("-1-1"))

    def test_what_cannot_open_writes_nothing(self):
        weak = Member("brin", "브린", False, Abilities.of(dict(str=19, dex=12, con=14, int=10, wis=8, cha=13)))
        blank = Member("brin", "  ", False, SCORES)
        cases = [("two party members share a seat", (BRIN, BRIN), "premise", "ko"),
                 ("the operator takes one seat at most", (BRIN, ME, Member("guest", "손님", True, SCORES)), "premise",
                  "ko"),
                 ("brin: str is outside basic's scores 3..18", (weak,), "premise", "ko"),
                 ("each party member has a seat and a name", (blank,), "premise", "ko"),
                 ("a campaign opens with a premise", (BRIN,), "  ", "ko"),
                 ("a campaign opens in a language", (BRIN,), "premise", " ")]
        for reason, party, premise, language in cases:
            with self.subTest(reason=reason):
                outcome = Flow(Campaigns(self.state), PROMPTS, always, lambda _lines: None).open("r", premise, GOAL, Then.STOP, language, party, 1.0)
                self.assertEqual(outcome, Refused(reason))
        self.assertFalse((self.state / "trpg-table" / "campaigns" / "1" / "log.jsonl").exists())

    def test_a_table_is_opened_once(self):
        table = Harness(self.state)
        table.open()
        self.assertEqual(table.flow.open("request-2", "premise", GOAL, Then.STOP, "ko", PARTY, 5.0),
                         Refused("campaign 1 is being played: one campaign at a time"))


class Theme(unittest.TestCase):
    def setUp(self) -> None:
        self.temp = tempfile.TemporaryDirectory()
        self.addCleanup(self.temp.cleanup)
        self.state = Path(self.temp.name)

    def test_a_campaign_is_opened_under_a_theme_it_keeps(self):
        table = Harness(self.state)
        outcome = table.flow.open("request-1", "premise", GOAL, Then.STOP, "ko", PARTY, 1.0, theme="sea")
        assert not isinstance(outcome, Refused), outcome
        table.flow.write(outcome)
        first = table.flow.read_events()[0]
        assert isinstance(first, e.CampaignOpened)
        self.assertEqual((first.theme, table.table().theme), ("sea", "sea"))

    def test_a_campaign_that_names_no_theme_is_played_under_the_default_one(self):
        table = Harness(self.state)
        outcome = table.flow.open("request-1", "premise", GOAL, Then.STOP, "ko", PARTY, 1.0)
        assert not isinstance(outcome, Refused), outcome
        table.flow.write(outcome)
        self.assertEqual(table.table().theme, DEFAULT_THEME)

    def test_a_theme_the_package_does_not_have_opens_nothing(self):
        table = Harness(self.state)
        self.assertEqual(table.flow.open("request-1", "premise", GOAL, Then.STOP, "ko", PARTY, 1.0, theme="garden"),
                         Refused(f"the theme is one of {', '.join(THEMES)}"))
        self.assertFalse((self.state / "trpg-table" / "campaigns" / "1" / "log.jsonl").exists())


class TakingSeats(unittest.TestCase):
    """A campaign opened with nobody: whoever declares first takes a seat, and
    a round closes when it is told to."""

    def setUp(self) -> None:
        self.temp = tempfile.TemporaryDirectory()
        self.addCleanup(self.temp.cleanup)
        self.table = Harness(Path(self.temp.name), ())
        self.table.open()
        self.assertEqual(payload_of(self.table.listed("exact_output"))["party"], [])
        self.table.narrate(OPENING)

    def test_nobody_is_asked_and_no_round_closes_on_its_own(self):
        self.assertEqual(self.table.flow.listing(), ())
        self.table.declare("brin")
        self.table.declare("kiri")
        # Two players are at the table and the table cannot know whether a third is on the way.
        self.assertEqual(self.table.flow.listing(), ())
        self.assertEqual(self.table.resolve(), (e.RoundClosed(1, 5.0), e.NarrationRequested(
            f"narrate-{self.table.table().campaign_id}-2-1", 2, 5.0)))
        self.assertEqual([r["kind"] for r in self.table.flow.listing()], ["exact_output"])

    def test_the_first_declaration_seats_the_keeper_with_the_scores_it_was_dealt(self):
        outcome = self.table.flow.declare("brin", "문을 찬다", "str", 4.0)
        assert not isinstance(outcome, Refused), outcome
        # One line holds the seat and the declaration, each once: two rows of one identity
        # would make the host refuse every later observation of the table.
        self.assertEqual([type(line).__name__ for line in outcome], ["SeatJoined", "Declared"])
        self.table.flow.write(outcome)
        seed = self.table.table().seed
        scores = dealt(BASIC, seed, "brin")
        self.assertEqual(len(self.table.table().characters), 1)
        rows_of = [row for row in rows(self.table.table()) if row["lane_id"] == "trpg/characters"]
        self.assertEqual([row["subject_id"] for row in rows_of], [f"{self.table.table().campaign_id}/brin"])
        brin = self.table.table().member("brin")
        assert brin is not None
        self.assertEqual((brin.name, brin.operator, brin.abilities, brin.hp, brin.items),
                         ("brin", False, scores, max_hp(BASIC, scores), ()))
        # The same campaign and seat are always dealt the same scores, each from four dice with one left out.
        self.assertEqual(dealt(BASIC, seed, "brin"), scores)
        self.assertNotEqual(dealt(BASIC, seed, "kiri"), scores)

    def test_every_seat_of_every_campaign_is_dealt_scores_it_could_have_brought_to_the_open(self):
        dealt_scores = [score for seed in range(300) for seat in ("brin", "kiri", "trpg-kiri", "me.2")
                        for score in dealt(BASIC, seed, seat).to_json().values()]
        # The three highest d6 rolls sum to at least 3 and at most 18.
        self.assertEqual((min(dealt_scores), max(dealt_scores)), (3, 18))
        for seed in range(300):
            for seat in ("brin", "kiri", "trpg-kiri"):
                self.assertIsNone(abilities_problem(BASIC, dealt(BASIC, seed, seat)), (seed, seat))

    def test_the_first_turn_joins_once_in_the_log_and_the_next_scene(self):
        self.table.declare("brin")
        self.table.declare("kiri")
        again = Harness(self.table.state, ())
        self.assertEqual([line.seat for line in again.flow.read_events() if isinstance(line, e.SeatJoined)],
                         ["brin", "kiri"])
        again.resolve()
        party = payload_of(again.listed("exact_output"))["party"]
        self.assertEqual([character["seat"] for character in party], ["brin", "kiri"])

    def test_each_score_drops_the_lowest_of_four_six_sided_rolls(self):
        # Brin's strength rolls for campaign seed 0 are 1, 1, 6, 5.
        # Drop just one 1. Restarting the generator on every roll gives 3.
        self.assertEqual(dealt(BASIC, 0, "brin").score("str"), 12)

    def test_a_table_opened_with_its_party_seats_nobody_else(self):
        with tempfile.TemporaryDirectory() as state:
            closed = Harness(Path(state))
            closed.open()
            closed.narrate(OPENING)
            self.assertEqual(closed.declare("stranger"), Refused("stranger is not at the table"))
            self.assertIsNone(closed.table().member("stranger"))

    def test_what_resolve_refuses(self):
        with tempfile.TemporaryDirectory() as state:
            self.assertEqual(Harness(Path(state), ()).resolve(), Refused("no campaign is open at this table"))
            before = Harness(Path(state), ())
            before.open()
            self.assertEqual(before.resolve(), Refused("no scene has been narrated yet"))
        self.assertEqual(self.table.resolve(2), Refused("the table is at round 1, not 2"))
        self.table.declare("brin")
        assert isinstance(self.table.resolve(1), tuple)
        self.assertEqual(self.table.resolve(), Refused("the next scene is already being asked for"))
        self.assertEqual(self.table.declare("kiri"), Refused("round 1 is closed: declare in the next scene"))
        self.table.flow.write((e.Ended(StoppedByOperator(), 6.0),))
        self.assertEqual(self.table.resolve(), Refused("campaign 1 ended as stopped by operator"))

    def test_sitting_during_narration_keeps_the_request_stable_across_restart(self):
        for opening in (True, False):
            with self.subTest(opening=opening), tempfile.TemporaryDirectory() as state:
                game = Harness(Path(state), ())
                game.open()
                if not opening:
                    game.narrate(OPENING)
                    game.declare("brin")
                    game.resolve()
                request = game.listed("exact_output")
                lines = game.flow.sit("me", "나", SCORES, 5.5)
                assert not isinstance(lines, Refused)
                game.flow.write(lines)
                again = Harness(Path(state), ())
                self.assertEqual(again.listed("exact_output"), request)
                again.narrate(OPENING)
                self.assertEqual(again.listed("ask")["questions"][0]["header"], "나")

    def test_the_operator_takes_a_seat_at_a_table_opened_with_nobody(self):
        campaign = self.table.table().campaign_id
        lines = self.table.flow.sit("me", " 나 ", SCORES, 3.0)
        self.assertEqual(lines, (e.SeatJoined(1, "me", "나", True, SCORES, 3.0),
                                 e.OperatorAsked(f"ask-{campaign}-1", 1, 3.0)))
        assert not isinstance(lines, Refused), lines
        self.table.flow.write(lines)
        mine = self.table.table().member("me")
        assert mine is not None
        self.assertEqual((mine.name, mine.operator), ("나", True))
        self.assertEqual(self.table.listed("ask")["request_id"], f"ask-{campaign}-1")
        self.assertEqual(self.table.flow.sit("guest", "손님", SCORES, 3.5),
                         Refused("the operator takes one seat at most"))
        self.assertEqual(self.table.declare("me"), Refused("the operator's seat declares by answering its question"))

    def test_a_round_a_keeper_closed_waits_for_the_operator_and_then_goes_on(self):
        lines = self.table.flow.sit("me", "나", SCORES, 3.0)
        assert not isinstance(lines, Refused), lines
        self.table.flow.write(lines)
        self.table.declare("brin")
        # The operator's seat owes a declaration, so the round closes and the scene waits.
        self.assertEqual(self.table.resolve(), (e.RoundClosed(1, 5.0),))
        self.assertEqual(self.table.resolve(), Refused("round 1 is closed: the operator's seat has not declared"))
        ask_id = self.table.listed("ask")["request_id"]
        assert self.table.flow.deliver(ask_id, said(ask_id, [("intent", {"kind": "wrote", "text": "자물쇠를 뜯어연다"}),
                                                            ("ability", {"kind": "chose", "choice_ids": ["dex"]})]), 6.0)
        request = self.table.listed("exact_output")
        self.assertEqual(request["request_id"], f"narrate-{self.table.table().campaign_id}-2-1")
        self.assertEqual([d["seat"] for d in payload_of(request)["declarations"]], ["brin", "me"])
        # The round was written as closed once, when it was told to, and not again with the answer.
        self.assertEqual([type(line).__name__ for line in self.table.flow.read_events()[-1:]],
                         ["NarrationRequested"])


class Round(unittest.TestCase):
    def setUp(self) -> None:
        self.temp = tempfile.TemporaryDirectory()
        self.addCleanup(self.temp.cleanup)
        self.state = Path(self.temp.name)
        self.table = Harness(self.state)
        self.table.open()
        self.table.narrate(OPENING)

    def test_a_scene_is_followed_by_the_operator_question(self):
        scene = self.table.table().scene
        assert scene is not None
        self.assertEqual(scene.round_no, 1)
        self.assertIsNone(self.table.table().pending)
        ask = self.table.listed("ask")
        self.assertEqual(ask["request_id"], f"ask-{self.table.table().campaign_id}-1")
        questions = ask["questions"]
        self.assertEqual([q["mode"] for q in questions], ["single", "single"])
        self.assertEqual([q["free_text"] for q in questions], [{"kind": "allowed", "hint": None},
                                                                {"kind": "choices_only"}])
        self.assertEqual([c["choice_id"] for c in questions[1]["choices"]], [a.id for a in BASIC.abilities])
        self.assertEqual(questions[0]["prompt"], "무엇을 합니까\n\n잠긴 문")
        self.assertEqual(questions[1]["choices"][1]["label"], "민첩 (dex)")

    def test_the_die_is_decided_by_the_campaign_the_round_and_the_seat(self):
        declared = self.table.declare("brin", "dex")
        assert isinstance(declared, e.Declared) and declared.roll is not None
        die = random.Random(f"{self.table.table().seed}:1:brin").randrange(1, 21)
        self.assertEqual(declared.roll.dice, (die,))
        self.assertTrue(1 <= die <= 20)
        self.assertEqual((declared.roll.modifier, declared.roll.dc), (1, 12))
        # The same seat rolls the same die whatever ability it names, and a
        # worker restarted on the same log rolls it again the same way.
        with tempfile.TemporaryDirectory() as state:
            other = Harness(Path(state))
            other.open()
            other.narrate(OPENING)
            again = other.declare("brin", "int")
            assert isinstance(again, e.Declared) and again.roll is not None
            self.assertEqual((again.roll.dice, again.roll.modifier), ((die,), 0))
            brin = other.table().member("brin")
            assert brin is not None
            self.assertEqual(Flow(Campaigns(Path(state)), PROMPTS, always, lambda _lines: None).roll(other.table(), brin, "cha", 12).dice, (die,))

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
        self.table.declare("kiri", "int")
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

    def answer(self) -> None:
        ask_id = self.table.listed("ask")["request_id"]
        assert self.table.flow.deliver(ask_id, said(ask_id, [("intent", {"kind": "wrote", "text": "자물쇠를 뜯어연다"}),
                                                            ("ability", {"kind": "chose", "choice_ids": ["dex"]})]), 3.0)

    def test_a_closed_round_takes_no_declaration(self):
        self.table.declare("brin")
        self.table.declare("kiri")
        self.answer()
        # One line holds the operator's answer, her declaration, the close and the request together.
        self.assertEqual([type(line).__name__ for line in self.table.flow.read_events()][-4:],
                         ["OperatorAnswered", "Declared", "RoundClosed", "NarrationRequested"])
        self.assertEqual(self.table.declare("brin"), Refused("round 1 is closed: declare in the next scene"))

    def test_a_keeper_may_close_a_round_before_every_seat_has_declared(self):
        self.table.declare("brin")
        self.assertEqual(self.table.resolve(), (e.RoundClosed(1, 5.0),))
        # The operator's seat still owes a declaration: the scene waits for it.
        self.answer()
        self.assertTrue(self.table.listed("exact_output")["request_id"].endswith("-2-1"))

    def test_a_round_nobody_owes_goes_on_as_soon_as_it_is_closed(self):
        with tempfile.TemporaryDirectory() as state:
            table = Harness(Path(state), KEEPERS)
            table.open()
            table.narrate(OPENING)
            table.declare("brin")
            outcome = table.resolve()
            assert isinstance(outcome, tuple)
            self.assertEqual([type(line).__name__ for line in outcome], ["RoundClosed", "NarrationRequested"])
            self.assertEqual([d["seat"] for d in payload_of(table.listed("exact_output"))["declarations"]], ["brin"])

if __name__ == "__main__":
    unittest.main()
