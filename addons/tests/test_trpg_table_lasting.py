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
sys.path.insert(0, str(PACKAGE))
sys.path.insert(0, str(PACKAGE.parent))

import events as e  # noqa: E402
from flow import Flow, Prompts, Refused, SKIPPED  # noqa: E402
from narrate import Fits  # noqa: E402
from projection import CHARACTERS, DECLARATIONS, SCENES, TABLE, rows  # noqa: E402
from records import LogError  # noqa: E402
from rules import Abilities, Check, Effect, Member, character  # noqa: E402
from rulesets import RULESETS  # noqa: E402
from table import Log, STORY_CONCLUDED, Table, fold  # noqa: E402
from themes import DEFAULT_THEME  # noqa: E402

PROMPTS = Prompts("You are the game master.")
BASIC = RULESETS["basic"]
# The runtime slot an answered narration names, as the host delivers it.
SLOT = "local.narrator"
SCORES = Abilities.of(dict(str=15, dex=12, con=14, int=10, wis=8, cha=13))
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

    def declare(self, seat: str, ability: str = "str", intent: str = "문을 찬다") -> e.Declared | Refused:
        outcome = self.flow.declare(seat, intent, ability, 4.0)
        if isinstance(outcome, Refused):
            return outcome
        self.flow.log.append(list(outcome))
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
        self.assertEqual(Flow(Log(self.state), PROMPTS, always).listing(), before)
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
        self.assertEqual(Flow(Log(self.state), PROMPTS, always).listing()[0], before)
        self.assertIn('"refused":null', before["messages"][0]["text"])

    def test_the_events_of_one_write_are_all_there_or_none_is(self):
        """A crash can cut the log anywhere. A line holds every event of one
        write, so no cut leaves half of a write behind: the table is either
        not open, or waiting for something the host or the operator will bring."""
        table = Harness(self.state)
        table.open()
        table.narrate(OPENING)
        table.declare("brin")
        path = self.state / "trpg-table" / "log.jsonl"
        raw = path.read_bytes()
        # open with its theme, the scene with its question, the declaration
        self.assertEqual([len(json.loads(line)["events"]) for line in raw.split(b"\n") if line], [3, 2, 1])
        for cut in range(len(raw)):
            path.write_bytes(raw[:cut])
            fresh = Flow(Log(self.state), PROMPTS, always)
            current = fresh.table()
            stuck = current is not None and current.ended is None and fresh.listing() == ()
            self.assertFalse(stuck, f"the log cut after {cut} bytes leaves the table waiting for nothing")
        # A line without its end is not read, and the next write cuts it off.
        path.write_bytes(raw[:-10])
        self.assertEqual([type(event) for event in Log(self.state).read()][-1], e.OperatorAsked)
        Harness(self.state).declare("kiri")
        self.assertEqual([len(json.loads(line)["events"]) for line in path.read_bytes().split(b"\n") if line],
                         [3, 2, 1])

    def test_a_log_written_before_themes_reads_as_the_default_theme(self):
        opened = [e.CampaignOpened("c-1", "premise", "ko", 7, (character(BASIC, "brin", "브린", False, SCORES),), 1.0),
                  e.NarrationRequested("narrate-c-1-1-1", 1, 2.0)]
        table = fold(opened)
        assert table is not None
        self.assertEqual(table.theme, DEFAULT_THEME)
        themed = fold((*opened, e.ThemeChosen("dungeon", 3.0)))
        assert themed is not None
        self.assertEqual(themed.theme, "dungeon")
        # The log keeps only a theme the package knows, so a restarted worker reads what it wrote.
        with self.assertRaises(LogError):
            e.event_of_json({"kind": "theme_chosen", "theme": "garden", "at": 3.0})

    def test_a_log_whose_seats_or_declarations_the_ruleset_cannot_play_is_refused(self):
        brin = character(BASIC, "brin", "브린", False, SCORES)
        opened = [e.CampaignOpened("c-1", "premise", "ko", 7, (brin,), 1.0),
                  e.SceneNarrated(1, "낭독", "상황", 12, "질문", (), False, 2.0)]
        self.assertIsNotNone(fold(opened))
        lucky = Abilities.of(dict(str=15, dex=12, con=14, int=10, wis=8, luck=13))
        for broken, message in (
            ([e.CampaignOpened("c-1", "premise", "ko", 7, (character(BASIC, "brin", "브린", False, lucky),), 1.0)],
             "brin: the scores name con, dex, int, luck, str, wis; basic scores str, dex, con, int, wis, cha"),
            ([*opened, e.SeatJoined(1, "kiri", "kiri", False, Abilities.of({**SCORES.to_json(), "str": 19}), 3.0)],
             "kiri: str is outside basic's scores 3..18"),
            ([*opened, e.Declared(1, "brin", "문을 찬다", "luck", Check(die=10, modifier=0, dc=12), 3.0)],
             "brin declared with luck, which basic does not score"),
        ):
            with self.subTest(message=message), self.assertRaisesRegex(LogError, message):
                fold(broken)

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
                     sorted((SCENES, CHARACTERS, DECLARATIONS, TABLE)))
        status = next(r for r in rows(table.table()) if r["lane_id"] == TABLE)
        self.assertEqual((status["fields"]["round"], status["fields"]["waiting_for"], status["fields"]["ended"]),
                         (1, ["kiri", "me"], None))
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
        cut = next(r for r in Flow(Log(self.state), PROMPTS, narrow).listing() if r["kind"] == "exact_output")
        self.assertEqual(payload_of(cut)["history"], [])
        self.assertEqual(cut["request_id"], full["request_id"])
        self.assertFalse(narrow(full))

class Codec(unittest.TestCase):
    """Every fact the log keeps reads back as it was written, one line to a write."""

    def facts(self) -> list[e.Event]:
        roll = Check(die=10, modifier=2, dc=12)
        return [e.CampaignOpened("c-1", "premise", "ko", 7, (character(BASIC, "brin", "브린", False, SCORES),), 1.0),
                e.NarrationRequested("narrate-c-1-1-1", 1, 2.0),
                e.SceneNarrated(1, "낭독", "상황", 12, "질문", (Effect("brin", -2, "rope"), Effect("kiri", 0, None)),
                                False, 3.0),
                e.NarrationRefused("narrate-c-1-1-1", 1, "why", 4.0),
                e.DecisionAsked("decision-narrate-c-1-1-1", "narrate-c-1-1-1", 5.0),
                e.DecisionAnswered("decision-narrate-c-1-1-1", True, {"name": "operator"}, 6.0),
                e.DecisionWritten("decision-narrate-c-1-1-1", "더 짧게 써 주세요", {"name": "operator"}, 6.5),
                e.Declared(1, "brin", "문을 찬다", "dex", roll, 7.0),
                e.Declared(1, "me", SKIPPED, None, None, 8.0),
                e.OperatorAsked("ask-c-1-1", 1, 9.0), e.OperatorAnswered("ask-c-1-1", False, {"name": "operator"}, 10.0),
                e.RoundClosed(1, 10.5),
                e.ThemeChosen("sea", 10.75),
                e.ThemeChosen("sea", 10.75),
                e.SeatJoined(2, "kiri", "키리", False, SCORES, 11.5),
                e.Ended(STORY_CONCLUDED, 12.0)]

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


if __name__ == "__main__":
    unittest.main()
