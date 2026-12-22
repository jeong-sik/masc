"""Campaign after campaign (addons/trpg-table/campaign_folders.py): each in
its own numbered folder, the next one opened only once the last has ended,
and folders that break the numbering read as an error, not as an empty
Add-on (campaign RFC §2)."""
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
from campaigns import Empty, Over, Playing  # noqa: E402
from endings import Broken, Cause, GoalMet, StoppedByOperator, Then  # noqa: E402
from flow import Flow, Prompts, Refused  # noqa: E402
from records import LogError  # noqa: E402
from rules import Abilities, Member  # noqa: E402
from trpg_table_scenes import written  # noqa: E402

PROMPTS = Prompts("You are the game master.", "Draw the scene.")
SCORES = Abilities.of(dict(str=15, dex=12, con=14, int=10, wis=8, cha=13))
PARTY = (Member("brin", "브린", False, SCORES),)
PREMISE, GOAL = "두 도적이 감옥에서 깨어난다", "감옥에서 빠져나간다"


def always(_request: dict[str, object]) -> bool:
    return True


class Campaigns_(unittest.TestCase):
    def setUp(self) -> None:
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.state = Path(temp.name)
        self.root = self.state / "trpg-table" / "campaigns"
        self.flow = Flow(Campaigns(self.state), PROMPTS, always, lambda _lines: None)

    def open(self, request_id: str = "request-1", then: Then = Then.NEXT) -> e.CampaignOpened:
        outcome = self.flow.open(request_id, PREMISE, GOAL, then, "ko", PARTY, 1.0)
        assert not isinstance(outcome, Refused), outcome
        self.flow.write(outcome)
        opened = outcome[0]
        assert isinstance(opened, e.CampaignOpened)
        return opened

    def end(self, ending=StoppedByOperator()) -> None:
        self.flow.write((e.Ended(ending, 2.0),))

    def state_now(self):
        return Campaigns(self.state).current().state

    def test_an_add_on_with_no_folder_has_opened_nothing(self):
        self.assertEqual((self.state_now(), Campaigns(self.state).current().opens), (Empty(), 1))
        self.assertEqual(self.flow.declare("brin", 1, "문을 찬다", 1.0),
                         Refused("no campaign is open at this table"))

    def test_the_next_campaign_opens_in_the_next_folder_once_the_last_has_ended(self):
        first = self.open()
        self.assertEqual((self.state_now(), (first.goal, first.then)), (Playing(1), (GOAL, Then.NEXT)))
        self.assertEqual(self.flow.open("request-2", PREMISE, GOAL, Then.STOP, "ko", PARTY, 1.5),
                         Refused("campaign 1 is being played: one campaign at a time"))
        broken = Broken(Cause.NARRATION_REQUEST_UNFIT)
        self.end(broken)
        self.assertEqual(self.state_now(), Over(1, broken))
        self.assertEqual(self.flow.declare("brin", 1, "문을 찬다", 2.5),
                         Refused("campaign 1 ended as broken (narration_request_unfit)"))
        # The same request opens another campaign: its number is in the id and the seed.
        second = self.open()
        self.assertEqual(sorted(path.name for path in self.root.iterdir()), ["1", "2"])
        self.assertNotEqual((second.campaign_id, second.seed), (first.campaign_id, first.seed))
        self.assertEqual(self.state_now(), Playing(2))
        self.assertEqual(self.flow.table().campaign_id, second.campaign_id)
        self.end()
        self.assertEqual(self.state_now(), Over(2, StoppedByOperator()))

    def test_a_campaign_opens_with_a_premise_and_a_goal(self):
        self.assertEqual(self.flow.open("request-1", PREMISE, " ", Then.STOP, "ko", PARTY, 1.0),
                         Refused("a campaign opens with a goal"))
        self.assertFalse(self.root.exists())

    def test_nothing_is_written_after_an_end(self):
        self.open()
        self.end()
        with self.assertRaisesRegex(LogError, "campaign 1 ended as stopped by operator"):
            self.flow.write((e.Ended(StoppedByOperator(), 3.0),))
        with self.assertRaisesRegex(LogError, "campaign 1 ended as stopped by operator"):
            self.flow.write((e.RoundClosed(1, 3.0),))
        with self.assertRaisesRegex(LogError, "no line follows its end"):
            self.flow.table_after((e.RoundClosed(1, 3.0),))

    def test_a_highest_folder_without_a_complete_line_is_opened_again(self):
        self.open()
        self.end()
        torn = self.root / "2"
        torn.mkdir()
        (torn / "log.jsonl").write_bytes(b'{"events": [')
        self.assertEqual((self.state_now(), Campaigns(self.state).current().opens), (Over(1, StoppedByOperator()), 2))
        self.open("request-2")
        self.assertEqual(self.state_now(), Playing(2))
        self.assertEqual(len((torn / "log.jsonl").read_bytes().splitlines()), 1)

    def test_a_folder_opened_in_part_keeps_only_the_campaign_below_it_read(self):
        for number in (1, 2):
            self.open(f"request-{number}")
            self.end()
        (self.root / "3").mkdir()
        campaigns = Campaigns(self.state)
        for _ in range(2):
            self.assertEqual(campaigns.current().state, Over(2, StoppedByOperator()))
            self.assertEqual([tally.number for tally in campaigns.tallies(5)], [2, 1])
        # Campaign 1 is read once and let go; campaign 2 is the table the Add-on shows.
        self.assertEqual((sorted(campaigns._logs), sorted(campaigns._closed)), ([2, 3], [1]))

    def test_two_folders_opened_in_part_are_an_error_and_nothing_is_opened(self):
        # Only the highest folder may be a write cut short. Below it, the next open would write after
        # campaign 1's end.
        self.open()
        self.end()
        for number in (2, 3):
            (self.root / str(number)).mkdir()
        written = (self.root / "1" / "log.jsonl").read_bytes()
        for read in (lambda: Campaigns(self.state).current(), lambda: Campaigns(self.state).tallies(5),
                     lambda: self.flow.open("request-2", PREMISE, GOAL, Then.STOP, "ko", PARTY, 2.0)):
            with self.assertRaisesRegex(LogError, "campaign 2 .* holds no complete line, and campaign 3 follows it"):
                read()
        self.assertEqual((self.root / "1" / "log.jsonl").read_bytes(), written)

    def test_a_first_folder_without_a_complete_line_is_an_add_on_that_opened_nothing(self):
        (self.root / "1").mkdir(parents=True)
        self.assertEqual((self.state_now(), Campaigns(self.state).current().opens), (Empty(), 1))

    def test_folders_that_break_the_numbering_are_an_error(self):
        for make, message in (
            (lambda: (self.root / "notes").mkdir(), "is not a campaign folder"),
            (lambda: (self.root / "01").mkdir(), "is not a campaign folder"),
            (lambda: (self.root / "3").mkdir(), "campaign folders skip 2"),
            (lambda: (self.root / "2").write_text(""), "is a file where campaign 2's folder goes"),
        ):
            with self.subTest(message=message):
                with tempfile.TemporaryDirectory() as other:
                    self.state = Path(other)
                    self.root = self.state / "trpg-table" / "campaigns"
                    self.flow = Flow(Campaigns(self.state), PROMPTS, always, lambda _lines: None)
                    self.open()
                    self.end()
                    make()
                    with self.assertRaisesRegex(LogError, message):
                        Campaigns(self.state).current()

    def test_a_sparse_folder_reports_the_first_missing_campaign_and_can_be_repaired(self):
        self.open()
        self.end()
        sparse = self.root / "8192"
        sparse.mkdir()
        campaigns = Campaigns(self.state)
        with self.assertRaisesRegex(LogError, "campaign folders skip 2 under "):
            campaigns.current()
        sparse.rename(self.root / "2")
        self.assertEqual(campaigns.current().opens, 2)

    def test_a_plain_file_among_the_folders_is_passed_over(self):
        self.open()
        self.end()
        (self.root / ".DS_Store").write_bytes(b"\x00\x00\x00\x01Bud1")
        (self.root / "1" / ".DS_Store").write_bytes(b"\x00")
        self.assertEqual(Campaigns(self.state).current().state, Over(1, StoppedByOperator()))
        self.open("request-2")
        self.assertEqual(self.state_now(), Playing(2))

    def test_the_operator_ends_a_campaign_once_no_question_is_open(self):
        self.assertEqual(self.flow.end(1.0), Refused("no campaign is open at this table"))
        self.open()
        ended = self.flow.end(3.0)
        self.assertEqual(ended, (e.Ended(StoppedByOperator(), 3.0),))
        assert not isinstance(ended, Refused)
        self.flow.write(ended)
        self.assertEqual(self.state_now(), Over(1, StoppedByOperator()))
        self.assertEqual(self.flow.end(4.0), Refused("campaign 1 ended as stopped by operator"))

    def test_an_end_waits_for_the_question_of_the_table_to_be_answered(self):
        self.open()
        request, = self.flow.listing()
        # A refused narration asks the operator how to go on.
        self.assertTrue(self.flow.deliver(str(request["request_id"]), {"status": "failed", "reason": "x"}, 2.0))
        self.assertEqual(self.flow.end(3.0),
                         Refused("the table asks how to go on: answer that question, or end through it"))

    def test_an_end_waits_for_the_operator_seat_to_answer(self):
        self.flow = Flow(Campaigns(self.state), PROMPTS, always, lambda _lines: None)
        outcome = self.flow.open("request-1", PREMISE, GOAL, Then.NEXT, "ko",
                                 (Member("me", "나", True, SCORES),), 1.0)
        assert not isinstance(outcome, Refused), outcome
        self.flow.write(outcome)
        request, = self.flow.listing()
        scene = written()
        self.assertTrue(self.flow.deliver(str(request["request_id"]),
                                          {"status": "answered", "slot": "local.narrator", "output": scene}, 2.0))
        self.assertEqual(self.flow.end(3.0),
                         Refused("the table asks the operator's seat what it does: answer that question first"))

    def test_a_goal_is_one_line(self):
        for goal in ("나간다\n그리고 돌아온다", "나간다\r\n돌아온다"):
            with self.subTest(goal=goal):
                self.assertEqual(self.flow.open("request-1", PREMISE, goal, Then.NEXT, "ko", PARTY, 1.0),
                                 Refused("the goal is one line of text"))

    def test_a_file_where_the_campaign_folders_go_is_an_error(self):
        self.root.parent.mkdir(parents=True)
        self.root.write_text("")
        with self.assertRaisesRegex(LogError, "is a file where the campaign folders go"):
            Campaigns(self.state).current()

    def test_an_end_while_a_scene_is_asked_for_leaves_its_late_answer_unkept(self):
        self.open()
        request, = self.flow.listing()
        self.flow.write(self.flow.end(2.0))  # type: ignore[arg-type]
        self.assertEqual(self.flow.listing(), ())
        late = {"status": "answered", "slot": "local.narrator",
                "output": written()}
        self.assertFalse(self.flow.deliver(str(request["request_id"]), late, 3.0))
        self.assertEqual(self.state_now(), Over(1, StoppedByOperator()))

    def test_a_write_the_fold_refuses_is_not_written(self):
        self.open()
        log = self.root / "1" / "log.jsonl"
        before = log.read_bytes()
        # Two ends in one write: the first ends the campaign, and nothing follows an end.
        with self.assertRaisesRegex(LogError, "no line follows its end"):
            self.flow.write((e.Ended(StoppedByOperator(), 2.0), e.Ended(StoppedByOperator(), 2.0)))
        # Only the tracks or the party decide a campaign's goal or its fall: no write says so on its own.
        with self.assertRaisesRegex(LogError, "ends as goal met only once the tracks or the party decide it"):
            self.flow.write((e.Ended(GoalMet(), 2.0),))
        self.assertEqual(log.read_bytes(), before)

    def test_a_campaign_below_the_highest_that_did_not_end_is_an_error(self):
        self.open()
        playing = self.root / "1" / "log.jsonl"
        self.end()
        ended = playing.read_bytes()
        self.open("request-2")
        # Campaign 1 loses its end: campaign 2 follows a campaign that never ended.
        playing.write_bytes(b"".join(ended.splitlines(keepends=True)[:-1]))
        with self.assertRaisesRegex(LogError, "campaign 1 .* did not end, and campaign 2 follows it"):
            Campaigns(self.state).current()

    def test_a_folder_opened_in_part_above_a_campaign_that_did_not_end_is_read_as_one_error(self):
        # A write cut short opened folder 2 while campaign 1 was being played: the folders and the
        # campaign list read it alike.
        self.open()
        (self.root / "2").mkdir()
        (self.root / "2" / "log.jsonl").write_bytes(b'{"events": [')
        for read in (lambda: Campaigns(self.state).current(), lambda: Campaigns(self.state).tallies(None)):
            with self.subTest(read=read), self.assertRaisesRegex(
                    LogError, "campaign 1 .* did not end, and campaign 2 follows it"):
                read()

    def test_the_log_from_before_campaign_folders_is_not_read(self):
        (self.state / "trpg-table").mkdir()
        (self.state / "trpg-table" / "log.jsonl").write_text('{"events": []}\n', encoding="utf-8")
        self.assertEqual(self.state_now(), Empty())


if __name__ == "__main__":
    unittest.main()
