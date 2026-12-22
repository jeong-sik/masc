"""What each campaign comes to (addons/trpg-table/tally.py): the tally folded
from its log, its score by the ruleset's points, whether the next campaign
opens, the operator's then, and the rows and trpg_table answer that show
the last few (campaign RFC §4, §5.2)."""
from __future__ import annotations

from pathlib import Path
import sys
import tempfile
import unittest

PACKAGE = Path(__file__).resolve().parents[1] / "trpg-table"
sys.path.insert(0, str(PACKAGE))
sys.path.insert(0, str(PACKAGE.parent))

import events as e  # noqa: E402
from campaign_folders import Campaigns  # noqa: E402
from endings import Broken, Cause, PartyDown, StoppedByOperator, Then  # noqa: E402
from flow import Flow, Prompts, Refused  # noqa: E402
from projection import CAMPAIGNS, campaign_view  # noqa: E402
from rules import Abilities, Member  # noqa: E402
from records import LogError  # noqa: E402
from rulesets import RULESETS  # noqa: E402
from tally import SHOWN, tally_to_json  # noqa: E402
from trpg_table_scenes import EPILOGUE, written  # noqa: E402

PROMPTS = Prompts("You are the game master.", "Draw the scene.")
# A constitution of 3 gives 6 hit points: one failed deadly choice fells the seat.
SCORES = Abilities.of(dict(str=15, dex=12, con=3, int=10, wis=8, cha=13))
PARTY = (Member("brin", "브린", False, SCORES), Member("kiri", "키리", False, SCORES))
PREMISE, GOAL = "두 도적이 감옥에서 깨어난다", "감옥에서 빠져나간다"
SLOT = "local.narrator"
# A choice no roll of the basic ruleset passes, at the most a failure costs, and one that costs nothing.
DEADLY = {"text": "불길을 뚫는다", "ability": "str", "dc": 30, "gain": 1, "hp_delta": -10, "danger": 1}
SAFE = {"text": "숨는다", "ability": "dex", "dc": 5, "gain": 1, "hp_delta": 0, "danger": 1}
OPENING = written(options=(DEADLY, SAFE))
POINTS = RULESETS["basic"].points


def always(_request: dict[str, object]) -> bool:
    return True


class Tallies(unittest.TestCase):
    def setUp(self) -> None:
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.state = Path(temp.name)
        self.flow = Flow(Campaigns(self.state), PROMPTS, always, lambda _lines: None)

    def write(self, outcome: object) -> None:
        assert not isinstance(outcome, Refused), outcome
        assert isinstance(outcome, tuple)
        # What the reply says before a write is what the campaigns show after it.
        promised = self.flow.snapshot().after(outcome)
        self.flow.write(outcome)
        self.assertEqual(self.flow.snapshot(), promised)

    def open(self, request_id: str = "request-1", then: Then = Then.NEXT) -> None:
        self.write(self.flow.open(request_id, PREMISE, GOAL, then, "ko", PARTY, 1.0))

    def narrate(self, output: dict[str, object], at: float) -> None:
        request_id = next(r for r in self.flow.listing() if r["kind"] == "exact_output")["request_id"]
        assert isinstance(request_id, str)
        assert self.flow.deliver(request_id, {"status": "answered", "output": output, "slot": SLOT}, at)

    def play_a_round(self) -> None:
        """Open, narrate the opening, have both seats roll, kiri on the deadly
        choice that fells it, and narrate the next scene."""
        self.open()
        self.narrate(OPENING, 2.0)
        for seat, option in (("brin", 2), ("kiri", 1)):
            self.write(self.flow.declare(seat, option, "문을 찬다", 3.0))
        self.narrate(OPENING, 4.0)

    def test_a_campaign_being_played_has_no_result_and_counts_as_it_goes(self):
        self.play_a_round()
        tally, = self.flow.snapshot().tallies
        self.assertEqual((tally.number, tally.goal, tally.then, tally.rounds, tally.finished),
                         (1, GOAL, Then.NEXT, 1, None))
        brin, kiri = tally.seats
        self.assertEqual((brin.declared, brin.rolled, kiri.declared, kiri.rolled), (1, 1, 1, 1))
        self.assertEqual(tally_to_json(tally)["result"], None)
        self.assertEqual(self.flow.snapshot().opens_next, False)

    def test_an_ended_campaign_scores_by_the_points_its_ruleset_holds(self):
        self.play_a_round()
        # Brin falls too: the party is down, and the epilogue ends the campaign.
        self.write(self.flow.declare("brin", 1, "불길로 뛰어든다", 5.0))
        self.narrate(EPILOGUE, 9.0)
        tally, = self.flow.snapshot().tallies
        assert tally.finished is not None
        successes = sum(seat.succeeded for seat in tally.seats)
        standing = sum(not seat.down for seat in tally.seats)
        self.assertEqual(tally.finished.score, POINTS.success * successes + POINTS.survivor * standing)
        self.assertEqual((tally.finished.ending, tally.finished.at, tally.finished.opens_next),
                         (PartyDown(), 9.0, True))
        result = tally_to_json(tally)["result"]
        assert isinstance(result, dict)
        self.assertEqual((result["ending"], result["seconds"]), ("party_down", 8.0))
        # Where the tracks stood at the end: brin's safe choice rose the goal track on a success and the
        # danger track on a failure, and the two deadly choices failed (RFC: a TRPG scene offers
        # choices, §5.2).
        tracks = RULESETS["basic"].tracks
        self.assertEqual(result["tracks"], {"goal": {"value": successes, "length": tracks.goal},
                                            "danger": {"value": 3 - successes, "length": tracks.danger}})
        self.assertEqual(self.flow.snapshot().opens_next, True)

    def test_a_stop_or_a_break_opens_nothing_next(self):
        for then, ending, opens in ((Then.STOP, StoppedByOperator(), False),
                                    (Then.NEXT, Broken(Cause.DECISION_UNANSWERED), False),
                                    (Then.NEXT, StoppedByOperator(), True)):
            with self.subTest(then=then, ending=ending), tempfile.TemporaryDirectory() as other:
                self.flow = Flow(Campaigns(Path(other)), PROMPTS, always, lambda _lines: None)
                self.open(then=then)
                self.write((e.Ended(ending, 2.0),))
                self.assertEqual(self.flow.snapshot().opens_next, opens)

    def test_the_operator_changes_then_while_the_campaign_is_played_only(self):
        self.open(then=Then.NEXT)
        self.assertEqual(self.flow.set_then(Then.NEXT, 2.0),
                         Refused("the campaign already asks for next once it ends"))
        self.write(self.flow.set_then(Then.STOP, 2.0))
        self.assertEqual(self.flow.snapshot().tallies[0].then, Then.STOP)
        self.write((e.Ended(StoppedByOperator(), 3.0),))
        self.assertEqual(self.flow.snapshot().opens_next, False)
        self.assertEqual(self.flow.set_then(Then.NEXT, 4.0), Refused("campaign 1 ended as stopped by operator"))

    def test_the_last_campaigns_come_first_and_no_more_than_are_shown(self):
        for campaign in range(1, SHOWN + 3):
            self.open(f"request-{campaign}")
            self.write((e.Ended(StoppedByOperator(), 2.0),))
        self.open("request-last")
        shown = self.flow.snapshot().tallies
        self.assertEqual([tally.number for tally in shown], list(range(SHOWN + 3, 3, -1)))
        self.assertIsNone(shown[0].finished)
        # A highest folder opened in part holds no campaign yet and is not shown.
        self.write((e.Ended(StoppedByOperator(), 3.0),))
        torn = self.state / "trpg-table" / "campaigns" / str(SHOWN + 4)
        torn.mkdir()
        (torn / "log.jsonl").write_bytes(b'{"events": [')
        self.assertEqual(self.flow.snapshot().tallies[0].number, SHOWN + 3)
        self.open("request-again")
        self.assertEqual(self.flow.snapshot().tallies[0].number, SHOWN + 4)

    def test_an_end_projected_from_an_old_table_never_borrows_the_next_campaign(self):
        self.open(then=Then.DESIGN)
        first = self.flow.snapshot()
        stop = (e.Ended(StoppedByOperator(), 2.0),)
        self.write(stop)
        closed = self.flow.snapshot()
        self.open("second")
        second = self.flow.snapshot()
        self.assertEqual(first.after(stop), closed)
        broken = first.after((e.Ended(Broken(Cause.DECISION_UNANSWERED), 3.0),))
        self.assertEqual((broken.next, broken.opens_next, broken.designs_next), (closed.next, False, False))
        self.assertTrue(closed.designs_next)
        self.assertIsNone(first.tallies[0].finished)
        self.assertEqual(self.flow.snapshot(), second)

    def test_a_campaign_below_the_last_that_did_not_end_is_an_error(self):
        self.open()
        log = self.state / "trpg-table" / "campaigns" / "1" / "log.jsonl"
        opened = log.read_bytes()
        self.write((e.Ended(StoppedByOperator(), 2.0),))
        self.open("request-2")
        # Campaign 1 loses its ending in a worker that has not read it yet.
        log.write_bytes(opened)
        with self.assertRaisesRegex(LogError, "campaign 1 under .* did not end, and campaign 2 follows it"):
            Campaigns(self.state).tallies(SHOWN)

    def test_a_campaign_row_changes_when_it_opens_or_ends_and_not_each_round(self):
        self.open()
        self.narrate(OPENING, 2.0)
        opened = campaign_view(self.flow.snapshot().tallies).rows
        # A declaration, the round it closes and the next scene move the table, not the campaign's row.
        for seat in ("brin", "kiri"):
            self.write(self.flow.declare(seat, 2, "숨는다", 3.0))
            self.assertEqual(campaign_view(self.flow.snapshot().tallies).rows, opened)
        self.narrate({**OPENING, "narration": "복도"}, 4.0)
        self.assertEqual((self.flow.snapshot().tallies[0].rounds, campaign_view(self.flow.snapshot().tallies).rows), (1, opened))
        row, = opened
        fields = row["fields"]
        assert isinstance(fields, dict)
        self.assertEqual((row["lane_id"], fields["result"], fields["then"]), (CAMPAIGNS, None, "next"))
        self.write((e.Ended(StoppedByOperator(), 9.0),))
        ended, = campaign_view(self.flow.snapshot().tallies).rows
        self.assertEqual(ended["id"], row["id"])
        self.assertEqual(ended["fields"], tally_to_json(self.flow.snapshot().tallies[0]))


if __name__ == "__main__":
    unittest.main()
