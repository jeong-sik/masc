"""The table between observations (addons/trpg-table/flow.py): a campaign is
opened, a scene is narrated, seats declare, the operator's seat is asked, and
the dice are decided by the campaign, the round and the seat."""
from __future__ import annotations

import dataclasses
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
from designs import ProposalId  # noqa: E402
from endings import (Broken, Cause, GoalMet, GoalMissed, PartyDown, StoppedByOperator, Then,  # noqa: E402
                     ending_of_json)
from flow import Flow, Prompts, Refused, SKIPPED  # noqa: E402
from narrate import Fits  # noqa: E402
from pictures import Ellipse, Line, Polygon, Polyline, Rect  # noqa: E402
from projection import CHARACTERS, DECLARATIONS, SCENES, TABLE, rows  # noqa: E402
from records import LogError  # noqa: E402
from rules import Abilities, Check, Dice, Member, character  # noqa: E402
from rulesets import RULESETS  # noqa: E402
from table import Log, Table, fold  # noqa: E402
from trpg_table_scenes import DOOR, LOCK, scene, written  # noqa: E402

PROMPTS = Prompts("You are the game master.", "Draw the scene.")
BASIC = RULESETS["basic"]
# The runtime slot an answered narration names, as the host delivers it.
SLOT = "local.narrator"
SCORES = Abilities.of(dict(str=15, dex=12, con=14, int=10, wis=8, cha=13))
BRIN, KIRI, ME = Member("brin", "브린", False, SCORES), Member("kiri", "키리", False, SCORES), \
    Member("me", "나", True, SCORES)
PARTY, KEEPERS = (BRIN, KIRI, ME), (BRIN, KIRI)
OPENING = written()


def one_a_line(events: list[e.Event]) -> list[tuple[e.Event, ...]]:
    """A log that writes each of [events] on its own line."""
    return [(event,) for event in events]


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

    def declare(self, seat: str, option: int = 1, intent: str = "문을 찬다") -> e.Declared | Refused:
        outcome = self.flow.declare(seat, option, intent, 4.0)
        if isinstance(outcome, Refused):
            return outcome
        self.flow.write(outcome)
        first = outcome[0]
        assert isinstance(first, e.Declared)
        return first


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
        self.assertEqual(Flow(Campaigns(self.state), PROMPTS, always, lambda _lines: None).listing(), before)
        self.assertEqual([r["kind"] for r in before], ["ask"])

    def test_a_restarted_worker_lists_the_same_narration_request(self):
        """The host keeps a result by request id and refuses a changed body: the
        narration request must read the same on every listing and after a restart."""
        table = Harness(self.state, KEEPERS)
        table.open()
        table.narrate(OPENING)
        table.declare("brin")
        table.declare("kiri")
        before = table.listed("exact_output")
        self.assertEqual([r["kind"] for r in table.flow.listing()], ["exact_output"])
        self.assertEqual(table.flow.listing()[0], before)
        self.assertEqual(Flow(Campaigns(self.state), PROMPTS, always, lambda _lines: None).listing()[0], before)
        self.assertIn('"refused":null', before["messages"][0]["text"])

    def test_the_events_of_one_write_are_all_there_or_none_is(self):
        """A crash can cut the log anywhere. A line holds every event of one
        write, so no cut leaves half of a write behind: the table is either
        not open, or waiting for something the host or the operator will bring."""
        table = Harness(self.state)
        table.open()
        table.narrate(OPENING)
        table.declare("brin")
        path = self.state / "trpg-table" / "campaigns" / "1" / "log.jsonl"
        raw = path.read_bytes()
        # the open with its request, the scene with its question, the declaration
        self.assertEqual([len(json.loads(line)["events"]) for line in raw.split(b"\n") if line], [2, 2, 1])
        for cut in range(len(raw)):
            path.write_bytes(raw[:cut])
            fresh = Flow(Campaigns(self.state), PROMPTS, always, lambda _lines: None)
            current = fresh.table()
            stuck = current is not None and current.ended is None and fresh.listing() == ()
            self.assertFalse(stuck, f"the log cut after {cut} bytes leaves the table waiting for nothing")
        # A line without its end is not read, and the next write cuts it off.
        path.write_bytes(raw[:-10])
        self.assertEqual([type(event) for event in Campaigns(self.state).log(1).read()][-1], e.OperatorAsked)
        Harness(self.state).declare("kiri")
        self.assertEqual([len(json.loads(line)["events"]) for line in path.read_bytes().split(b"\n") if line],
                         [2, 2, 1])

    def test_a_log_written_before_rulesets_is_refused_by_the_line_it_has_in_the_old_shape(self):
        """No reader of the old shape is kept: the package stops on the first
        line of it and names that line's kind."""
        opened = e.event_to_json(e.CampaignOpened("c-1", "premise", GOAL, Then.STOP, "ko", 7, BASIC, "dungeon", (), 1.0))
        old_open = {key: value for key, value in opened.items() if key not in ("ruleset", "theme")}
        # The shape before campaigns had a goal and what follows them.
        aimless = {key: value for key, value in opened.items() if key not in ("goal", "then")}
        old_roll = {"kind": "declared", "round_no": 1, "seat": "brin", "intent": "문을 찬다", "ability": "str",
                    "roll": {"dice": [10], "modifier": 2, "dc": 12}, "at": 3.0}
        # The shape before choices: one check for the whole scene, and the effects the model wrote.
        one_check = {"kind": "scene_narrated", "round_no": 1, "narration": "n", "situation": "s", "dc": 12,
                     "prompt": "p", "effects": [], "at": 2.0}
        for line, message in (
            (old_open, r"campaign_opened fields must be exactly \['at', 'campaign_id', 'characters', 'goal', 'kind', "
                       r"'language', 'premise', 'ruleset', 'seed', 'theme', 'then'\]"),
            (aimless, r"campaign_opened fields must be exactly \[.*'goal'.*'then'\]"),
            (one_check, r"event fields must be exactly \['at', 'kind', 'narration', 'options', 'round_no', 'situation'\]"),
            (old_roll, r"declared fields must be exactly \['at', 'intent', 'kind', 'round_no', 'seat', 'taken'\]"),
            ({**e.event_to_json(scene(1, 2.0)), "options": [{**DOOR, "item": None, "prompt": "p"}]},
             "fields must be exactly"),
            ({"kind": "theme_chosen", "theme": "sea", "at": 3.0}, "theme_chosen"),
            # The log keeps only a theme the package knows, so a restarted worker reads what it wrote.
            ({**opened, "theme": "garden"}, "theme must be one of"),
        ):
            with self.subTest(kind=line["kind"]), self.assertRaisesRegex(LogError, message):
                e.event_of_json(line)

    def test_a_campaign_keeps_the_ruleset_it_opened_with(self):
        """The log holds the ruleset whole: a campaign opened by rules the
        package no longer has is played by them still."""
        other = dataclasses.replace(BASIC, name="gone", dice=Dice(2, 6))
        line = e.event_to_json(e.CampaignOpened("c-1", "premise", GOAL, Then.STOP, "ko", 7, other, "dungeon", (), 1.0))
        read = e.event_of_json(json.loads(json.dumps(line)))
        assert isinstance(read, e.CampaignOpened)
        self.assertEqual(read.ruleset, other)
        table = fold([(read,)])
        assert table is not None
        self.assertEqual((table.ruleset.name, table.ruleset.dice), ("gone", Dice(2, 6)))
        # The ruleset in the log is read as a package file is: one the package would refuse is refused.
        broken = json.loads(json.dumps(line))
        broken["ruleset"]["file"]["dice"]["count"] = 0
        with self.assertRaisesRegex(LogError, "gone.dice rolls one die of 2 sides at least"):
            e.event_of_json(broken)
        # The host checks a scene against narrate.json whatever the log's ruleset allows, so a logged
        # ruleset reaching past its ranges is refused as the package would refuse that file.
        wide = json.loads(json.dumps(line))
        wide["ruleset"]["file"]["dc"] = {"low": 1, "high": 40}
        with self.assertRaisesRegex(LogError, r"gone.dc 1..40 reaches past narrate.json's 5..30"):
            e.event_of_json(wide)
        blank = json.loads(json.dumps(line))
        blank["ruleset"]["name"] = " "
        with self.assertRaisesRegex(LogError, "a ruleset's name must not be blank"):
            e.event_of_json(blank)

    def test_a_log_whose_seats_or_declarations_the_ruleset_cannot_play_is_refused(self):
        brin = character(BASIC, "brin", "브린", False, SCORES)
        opened = [e.CampaignOpened("c-1", "premise", GOAL, Then.STOP, "ko", 7, BASIC, "dungeon", (brin,), 1.0),
                  scene(1, 2.0)]
        self.assertIsNotNone(fold(one_a_line(opened)))
        lucky = Abilities.of(dict(str=15, dex=12, con=14, int=10, wis=8, luck=13))
        for broken, message in (
            ([e.CampaignOpened("c-1", "premise", GOAL, Then.STOP, "ko", 7, BASIC, "dungeon",
                               (character(BASIC, "brin", "브린", False, lucky),), 1.0)],
             "brin: the scores name con, dex, int, luck, str, wis; basic scores str, dex, con, int, wis, cha"),
            ([*opened, e.SeatJoined(1, "kiri", "kiri", False, Abilities.of({**SCORES.to_json(), "str": 19}), 3.0)],
             "kiri: str is outside basic's scores 3..18"),
            ([*opened, e.Declared(1, "brin", "문을 찬다", e.Chose(3, Check(dice=(10,), modifier=2, dc=12)), 3.0)],
             "brin declared in round 1: scene 1 offers no choice 3"),
            ([*opened, e.Declared(1, "brin", "문을 찬다", e.Chose(2, Check(dice=(10,), modifier=1, dc=12)), 3.0)],
             "brin declared in round 1: the roll's difficulty 12 is not choice 2's"),
            ([*opened, e.Declared(1, "brin", "문을 찬다", e.Chose(1, Check(dice=(10, 4), modifier=2, dc=12)), 3.0)],
             "brin declared in round 1: the roll does not fit: a check of basic rolls 1 dice, not 2"),
            ([*opened, e.Declared(1, "brin", "문을 찬다", e.Chose(1, Check(dice=(21,), modifier=2, dc=12)), 3.0)],
             r"a die of basic shows 1 to 20, not \[21\]"),
            ([*opened, e.Declared(1, "brin", "문을 찬다", e.HeldBack(), 3.0)],
             "brin declared in round 1: only the operator's seat holds back"),
            ([*opened, scene(1, 2.5, options=({**DOOR, "gain": 9}, LOCK))],
             "scene 1 follows round 1"),
            ([opened[0], scene(1, 2.0, options=({**DOOR, "gain": 9}, LOCK))],
             "scene 1: a choice's gain, danger or hit point change lies outside basic's ranges"),
            ([opened[0], scene(1, 2.0, options=({**DOOR, "ability": "luck"}, LOCK))],
             "scene 1: a choice rolls luck, which basic does not score"),
            ([opened[0], scene(1, 2.0, options=({**DOOR, "dc": 31}, LOCK))],
             "scene 1: a choice's difficulty 31 lies outside 5..30"),
            # The checks the narration makes of a scene, made again of the scene the log holds.
            ([opened[0], scene(1, 2.0, options=(DOOR,))], r"scene 1: options is an array of 2\.\.4 choices"),
            ([opened[0], scene(1, 2.0, options=(DOOR, LOCK, DOOR, LOCK, {**DOOR, "dc": 13}))],
             r"scene 1: options is an array of 2\.\.4 choices"),
            ([opened[0], scene(1, 2.0, options=(DOOR, {**DOOR, "dc": 13}))],
             "scene 1: the choices roll two abilities at least"),
            ([opened[0], scene(1, 2.0, options=(DOOR, LOCK, DOOR))],
             "scene 1: no two choices hold the same ability, numbers and item"),
            ([*opened, e.Epilogue(1, "n", "e", 3.0)], "an epilogue tells an end the tracks or the party decided, and none is"),
        ):
            with self.subTest(message=message), self.assertRaisesRegex(LogError, message):
                fold(one_a_line(broken))

    def test_a_log_that_does_not_open_a_campaign_is_an_error(self):
        folder = self.state / "trpg-table" / "campaigns" / "1"
        folder.mkdir(parents=True)
        (folder / "log.jsonl").write_text('{"events": [{"kind": "ended", "ending": "goal_met", "at": 1.0}]}\n',
                                          encoding="utf-8")
        with self.assertRaises(LogError):
            fold(Log(folder).lines())
        self.assertIsNone(fold(()))

    def test_scene_rows_change_once_a_round(self):
        table = Harness(self.state)
        table.open()
        table.narrate(OPENING)
        before = [r for r in rows(table.table()) if r["lane_id"] == SCENES]
        table.declare("brin")
        self.assertEqual([r for r in rows(table.table()) if r["lane_id"] == SCENES], before)
        self.assertEqual(sorted({r["lane_id"] for r in rows(table.table())}),
                     sorted((SCENES, CHARACTERS, DECLARATIONS, TABLE)))
        status = next(r for r in rows(table.table()) if r["lane_id"] == TABLE)
        self.assertEqual((status["fields"]["round"], status["fields"]["waiting_for"], status["fields"]["ended"]),
                         (1, ["kiri", "me"], None))
        table.declare("kiri")
        assert table.flow.deliver(table.listed("ask")["request_id"],
                                  said(table.listed("ask")["request_id"],
                                      [("intent", {"kind": "wrote", "text": "기다린다"}),
                                       ("option", {"kind": "chose", "choice_ids": ["2"]})]), 3.0)
        table.narrate({**OPENING, "narration": "문이 열린다"})
        self.assertEqual([r["fields"]["round"] for r in rows(table.table()) if r["lane_id"] == SCENES], [1, 2])
        # The characters' rows say what the closed round came to.
        counted = table.table()
        for member in counted.characters:
            row = next(r for r in rows(counted) if r["lane_id"] == CHARACTERS and r["fields"]["seat"] == member.seat)
            self.assertEqual((row["fields"]["hp"], row["fields"]["items"]), (member.hp, list(member.items)))
        status = next(r for r in rows(counted) if r["lane_id"] == TABLE)
        self.assertEqual((status["fields"]["goal_track"], status["fields"]["danger_track"], status["fields"]["decided"]),
                         (counted.goal_track, counted.danger_track, None))
        scene_row = next(r for r in rows(counted) if r["lane_id"] == SCENES and r["fields"]["round"] == 2)
        self.assertEqual([option["text"] for option in scene_row["fields"]["options"]], [DOOR["text"], LOCK["text"]])
        status = next(r for r in rows(table.table()) if r["lane_id"] == TABLE)
        self.assertEqual((status["fields"]["round"], status["fields"]["waiting_for"], status["fields"]["scenes"]),
                         (2, ["brin", "kiri", "me"], 2))
        self.assertEqual(status["fields"]["operator_question_open"], True)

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
        cut = next(r for r in Flow(Campaigns(self.state), PROMPTS, narrow, lambda _lines: None).listing() if r["kind"] == "exact_output")
        self.assertEqual(payload_of(cut)["history"], [])
        self.assertEqual(cut["request_id"], full["request_id"])
        self.assertFalse(narrow(full))

class Codec(unittest.TestCase):
    """Every fact the log keeps reads back as it was written, one line to a write."""

    def facts(self) -> list[e.Event]:
        roll = Check(dice=(10,), modifier=2, dc=12)
        return [e.CampaignOpened("c-1", "premise", GOAL, Then.NEXT, "ko", 7, BASIC, "sea",
                                 (character(BASIC, "brin", "브린", False, SCORES),), 1.0),
                e.NarrationRequested("narrate-c-1-1-1", 1, 2.0),
                scene(1, 3.0),
                e.NarrationRefused("narrate-c-1-1-1", 1, "why", 4.0),
                e.DecisionAsked("decision-narrate-c-1-1-1", "narrate-c-1-1-1", 5.0),
                e.DecisionAnswered("decision-narrate-c-1-1-1", True, {"name": "operator"}, 6.0),
                e.DecisionWritten("decision-narrate-c-1-1-1", "더 짧게 써 주세요", {"name": "operator"}, 6.5),
                e.Declared(1, "brin", "문을 찬다", e.Chose(1, roll), 7.0),
                e.Declared(1, "me", SKIPPED, e.HeldBack(), 8.0),
                e.OperatorAsked("ask-c-1-1", 1, 9.0), e.OperatorAnswered("ask-c-1-1", False, {"name": "operator"}, 10.0),
                e.RoundClosed(1, 10.5),
                e.SeatJoined(2, "kiri", "키리", False, SCORES, 11.5),
                e.ThenSet(Then.STOP, 11.7),
                e.Epilogue(3, "문이 열렸다", "둘은 감옥을 빠져나갔다", 11.9),
                *(e.Ended(ending, 12.0) for ending in (
                    GoalMet(), GoalMissed(), PartyDown(), StoppedByOperator(),
                    *(Broken(cause) for cause in Cause))),
                e.DesignApplied(ProposalId(4, 2)),
                e.PicturesChosen(),
                e.PictureRequested("draw-c-1-1", 1, 3.0),
                e.PictureDrawn("draw-c-1-1", 1, (Rect(0, 0, 160, 60, "#0b1a2e"), Ellipse(130, 22, 8, 8, "#f4e9b0"),
                                                 Polygon(((20, 90), (60, 40), (100, 90)), "#3a3a46"),
                                                 Polyline(((0, 70), (159, 75)), "#ffffff"), Line(1, 2, 3, 4, "#000000")),
                               3.5),
                e.PictureRefused("draw-c-1-2", 2, "the host answered timed out", 12.5)]

    def test_every_fact_reads_back_as_it_was_written(self):
        for fact in self.facts():
            with self.subTest(kind=type(fact).__name__):
                self.assertEqual(e.event_of_json(e.event_to_json(fact)), fact)
        # A kind the log learns is read back here too.
        self.assertEqual({e.event_to_json(fact)["kind"] for fact in self.facts()}, {kind.value for kind in e.Kind})

    def test_a_line_holds_a_whole_write_and_refuses_anything_else(self):
        step = (self.facts()[2], self.facts()[7])
        self.assertEqual(e.step_of_json(e.step_to_json(step)), step)
        for not_a_line in ({}, {"events": []}, {"events": {}, "kind": "x"}, [], {"kind": "ended"}, None):
            with self.subTest(line=not_a_line), self.assertRaises(LogError):
                e.step_of_json(not_a_line)

    def test_an_end_names_one_ending_and_only_a_broken_one_says_why(self):
        self.assertEqual(ending_of_json({"ending": "broken", "cause": "decision_unanswered"}, (), "x"),
                         Broken(Cause.DECISION_UNANSWERED))
        for fields in ({"kind": "ended", "reason": "story_concluded", "at": 1.0},
                       {"kind": "ended", "ending": "story_concluded", "at": 1.0},
                       {"kind": "ended", "ending": "goal_met", "detail": "d", "at": 1.0},
                       {"kind": "ended", "ending": "broken", "at": 1.0},
                       {"kind": "ended", "ending": "broken", "cause": "tired", "at": 1.0},
                       {"kind": "ended", "ending": "broken", "cause": "decision_unanswered", "detail": "d", "at": 1.0}):
            with self.subTest(fields=fields), self.assertRaises(LogError):
                e.event_of_json(fields)


if __name__ == "__main__":
    unittest.main()
