"""The table as frames (addons/trpg-table/frames.py): the screen after each line
of the log, which the page plays back and follows."""
from __future__ import annotations

import dataclasses
from pathlib import Path
import sys
import tempfile
import threading
import unittest

PACKAGE = Path(__file__).resolve().parents[1] / "trpg-table"
GOAL = "감옥에서 빠져나간다"
sys.path.insert(0, str(PACKAGE))
sys.path.insert(0, str(PACKAGE.parent))

from campaign_folders import Campaigns  # noqa: E402
from endings import Then  # noqa: E402
from flow import Flow, Prompts, Refused  # noqa: E402
from frames import UNOPENED, Frames, Page, Readable, Served, Unreadable  # noqa: E402

from screen import dice, lines  # noqa: E402
import events as e  # noqa: E402
from events import Step  # noqa: E402
from rules import Tracks  # noqa: E402
from rulesets import RULESETS  # noqa: E402
from table import fold  # noqa: E402
import trpg_table_scenes as scenes  # noqa: E402

PROMPTS = Prompts("You are the game master.", "Draw the scene.")
# The runtime slot an answered narration names, as the host delivers it.
SLOT = "local.narrator"
# Choices that cost no hit points, so no seat falls in a long campaign.
HARMLESS = tuple({**choice, "hp_delta": 0} for choice in scenes.CHOICES)
OPENING = scenes.written("축축한 지하 감옥.", "녹슨 자물쇠.", HARMLESS)
SECOND = scenes.written("문이 열린다.", "발소리.", HARMLESS)
# Every round moves a track, so a campaign by basic's tracks ends within a dozen rounds. The long
# campaigns these tests read play by tracks no campaign fills; the log keeps the ruleset whole.
LONG = dataclasses.replace(RULESETS["basic"], name="long", tracks=Tracks(1000, 1000, 1))


def answered(output: object) -> dict[str, object]:
    return {"status": "answered", "output": output, "slot": SLOT}


def campaign(state: Path, theme: str, rounds: int) -> None:
    """A campaign played in [state]: opened, its first scene narrated, then
    [rounds] rounds in which both seats declare, the round closes and the
    next scene is narrated."""
    Campaigns(state).log(1).append([e.CampaignOpened("c-1", "두 도적", GOAL, Then.STOP, "ko", 7, LONG, theme, (), 1.0),
                                    e.NarrationRequested("narrate-c-1-1-1", 1, 1.0)])
    flow = Flow(Campaigns(state), PROMPTS, lambda _request: True, lambda _lines: None)
    assert flow.deliver(str(flow.listing()[0]["request_id"]), answered(OPENING), 2.0)
    at = 2.0
    for _ in range(rounds):
        for seat in ("trpg-brin", "trpg-kiri"):
            at += 1
            outcome = flow.declare(seat, 1, "문을 찬다", at)
            assert not isinstance(outcome, Refused), outcome
            flow.write(outcome)
        at += 1
        resolved = flow.resolve(at)
        assert not isinstance(resolved, Refused), resolved
        flow.write(resolved)
        at += 1
        assert flow.deliver(str(flow.listing()[0]["request_id"]), answered(SECOND), at)


class Frame(unittest.TestCase):
    def setUp(self) -> None:
        self.temp = tempfile.TemporaryDirectory()
        self.addCleanup(self.temp.cleanup)
        self.state = Path(self.temp.name)
        self.flow = Flow(Campaigns(self.state), PROMPTS, lambda _request: True, lambda _lines: None)

    def open(self) -> None:
        opened = self.flow.open("request-1", "두 도적", GOAL, Then.STOP, "ko", (), 1.0, theme="sea")
        assert not isinstance(opened, Refused), opened
        self.flow.write(opened)

    def declare(self, seat: str, at: float) -> None:
        outcome = self.flow.declare(seat, 1, "문을 찬다", at)
        assert not isinstance(outcome, Refused), outcome
        self.flow.write(outcome)

    def narrate(self, scene: dict[str, object], at: float) -> None:
        assert self.flow.deliver(str(self.flow.listing()[0]["request_id"]), answered(scene), at)

    def play(self) -> None:
        self.open()
        self.narrate(OPENING, 2.0)
        self.declare("trpg-brin", 3.0)
        self.declare("trpg-kiri", 3.5)
        resolved = self.flow.resolve(4.0)
        assert not isinstance(resolved, Refused), resolved
        self.flow.write(resolved)
        self.narrate(SECOND, 5.0)

    def written(self) -> list[Step]:
        return Campaigns(self.state).log(1).lines()

    def test_a_frame_is_the_screen_after_each_line_of_the_log(self):
        self.play()
        frames = Frames(Campaigns(self.state), "t")
        frames.refresh()
        page = frames.page(0, 100)
        assert isinstance(page, Page)
        lines_of_log = self.written()
        self.assertEqual((page.total, [f["seq"] for f in page.frames]),
                         (len(lines_of_log), list(range(1, len(lines_of_log) + 1))))
        for number, shown in enumerate(page.frames, start=1):
            table = fold(lines_of_log[:number])
            assert table is not None
            self.assertEqual((shown["lines"], shown["dice"], shown["at"]), (lines(table), dice(table), table.at))
        last = page.frames[-1]
        # A campaign opened without pictures has no place for one.
        self.assertEqual((sorted(last), last["theme"], last["language"], last["picture"]),
                         (["at", "dice", "language", "lines", "picture", "seq", "theme"], "sea", "ko", None))

    def test_a_replay_shows_the_dice_the_log_holds(self):
        self.play()
        first, second = Frames(Campaigns(self.state), "a"), Frames(Campaigns(self.state), "b")
        first.refresh()
        second.refresh()
        pages = first.page(0, 100), second.page(0, 100)
        assert isinstance(pages[0], Page) and isinstance(pages[1], Page)
        self.assertTrue([shown["dice"] for shown in pages[0].frames if shown["dice"]])
        self.assertEqual([shown["dice"] for shown in pages[0].frames], [shown["dice"] for shown in pages[1].frames])
        table = self.flow.table()
        assert table is not None
        self.assertEqual([d["value"] for d in dice(table)],
                         [value for d in table.declarations if d.roll for value in d.roll.dice])

    def test_a_page_starts_after_the_frame_named_and_stops_at_the_limit(self):
        self.play()
        frames = Frames(Campaigns(self.state), "t")
        frames.refresh()
        page = frames.page(2, 2)
        assert isinstance(page, Page)
        self.assertEqual([f["seq"] for f in page.frames], [3, 4])
        beyond = frames.page(page.total, 10)
        assert isinstance(beyond, Page)
        self.assertEqual((beyond.total, beyond.frames), (page.total, ()))

    def test_an_unopened_table_has_no_frame_and_the_page_shows_the_waiting_screen(self):
        frames = Frames(Campaigns(self.state), "t")
        frames.refresh()
        self.assertEqual(frames.page(0, 10), Page("t.0", 0, ()))
        self.assertEqual(list(UNOPENED), lines(None))

    def test_a_watcher_wakes_when_the_log_gains_a_line(self):
        self.open()
        frames = Frames(Campaigns(self.state), "t")
        frames.refresh()
        version, served = frames.watch(-1, 0)
        # The campaign was open when the frames were first read: the list changed once.
        self.assertEqual(served, Readable("t.0", 1, 1))
        seen: list[tuple[int, Served]] = []
        waiter = threading.Thread(target=lambda: seen.append(frames.watch(version, 10)))
        waiter.start()
        self.narrate(OPENING, 2.0)
        frames.refresh()
        waiter.join(5)
        self.assertFalse(waiter.is_alive())
        # A scene changes no campaign's label: the list is the same.
        self.assertEqual(seen[0][1], Readable("t.0", 2, 1))
        self.assertNotEqual(seen[0][0], version)

    def test_a_watcher_with_nothing_new_waits_out_its_time(self):
        self.open()
        frames = Frames(Campaigns(self.state), "t")
        frames.refresh()
        version, _ = frames.watch(-1, 0)
        frames.refresh()
        self.assertEqual(frames.watch(version, 0.05), (version, Readable("t.0", 1, 1)))

    def test_a_log_that_cannot_be_read_is_said_and_not_shown_empty(self):
        folder = self.state / "trpg-table" / "campaigns" / "1"
        folder.mkdir(parents=True)
        (folder / "log.jsonl").write_text('{"events": [{"kind": "ended", "ending": "goal_met", "at": 1.0}]}\n',
                                          encoding="utf-8")
        frames = Frames(Campaigns(self.state), "t")
        frames.refresh()
        problem = frames.page(0, 10)
        assert isinstance(problem, Unreadable)
        self.assertIn("does not open a campaign", problem.reason)
        self.assertEqual(frames.watch(-1, 0)[1], problem)

    def test_a_log_that_cannot_be_opened_is_said_and_its_frames_come_back_when_it_can(self):
        self.play()
        frames = Frames(Campaigns(self.state), "t")
        frames.refresh()
        before = frames.page(0, 100)
        assert isinstance(before, Page)
        log = self.state / "trpg-table" / "campaigns" / "1" / "log.jsonl"
        kept = log.with_name("kept.jsonl")
        log.rename(kept)
        # Opening a folder fails with an OSError for whoever runs the test, as a log without permissions does.
        log.mkdir()
        frames.refresh()
        problem = frames.page(0, 100)
        assert isinstance(problem, Unreadable)
        self.assertIn(str(log), problem.reason)
        self.assertEqual(frames.watch(-1, 0)[1], problem)
        log.rmdir()
        kept.rename(log)
        frames.refresh()
        self.assertEqual(frames.page(0, 100), before)

    def test_a_page_past_the_kept_tables_shows_the_frames_a_fold_from_the_first_line_shows(self):
        # Long enough that pages start before, on and after the tables kept every hundred lines.
        campaign(self.state, "dungeon", 70)
        frames = Frames(Campaigns(self.state), "t")
        frames.refresh()
        lines_of_log = self.written()
        self.assertGreater(len(lines_of_log), 250)
        for after, limit in ((0, 100), (95, 10), (99, 1), (100, 100), (150, 100), (199, 2), (250, 100),
                             (len(lines_of_log) - 1, 100)):
            page = frames.page(after, limit)
            assert isinstance(page, Page)
            wanted = list(range(after + 1, min(after + limit, len(lines_of_log)) + 1))
            self.assertEqual(([f["seq"] for f in page.frames], page.total), (wanted, len(lines_of_log)), (after, limit))
            for shown in page.frames:
                number = shown["seq"]
                assert isinstance(number, int)
                table = fold(lines_of_log[:number])
                assert table is not None
                self.assertEqual((shown["lines"], shown["dice"], shown["at"]), (lines(table), dice(table), table.at))

    def test_a_log_replaced_under_the_reader_is_folded_again_as_the_next_edition(self):
        self.play()
        frames = Frames(Campaigns(self.state), "t")
        frames.refresh()
        old = frames.page(0, 100)
        assert isinstance(old, Page)
        # Another campaign, longer than this one, takes the log's place between two reads.
        with tempfile.TemporaryDirectory() as other:
            campaign(Path(other), "space", 2)
            replacement = (Path(other) / "trpg-table" / "campaigns" / "1" / "log.jsonl").read_bytes()
        (self.state / "trpg-table" / "campaigns" / "1" / "log.jsonl").write_bytes(replacement)
        frames.refresh()
        page = frames.page(0, 100)
        assert isinstance(page, Page)
        lines_of_log = self.written()
        self.assertGreater(len(lines_of_log), old.total)
        self.assertEqual((page.edition, page.total), ("t.1", len(lines_of_log)))
        for number, shown in enumerate(page.frames, start=1):
            table = fold(lines_of_log[:number])
            assert table is not None
            self.assertEqual((shown["theme"], shown["lines"], shown["dice"]), ("space", lines(table), dice(table)))

    def test_a_long_log_replaced_by_another_is_folded_from_none_of_the_old_log_s_tables(self):
        campaign(self.state, "dungeon", 40)
        frames = Frames(Campaigns(self.state), "t")
        frames.refresh()
        old = frames.page(150, 1)
        assert isinstance(old, Page) and old.frames, old
        # Both logs are longer than the stretch after which the reader keeps a table.
        with tempfile.TemporaryDirectory() as other:
            campaign(Path(other), "space", 60)
            replacement = (Path(other) / "trpg-table" / "campaigns" / "1" / "log.jsonl").read_bytes()
        (self.state / "trpg-table" / "campaigns" / "1" / "log.jsonl").write_bytes(replacement)
        frames.refresh()
        lines_of_log = self.written()
        self.assertGreater(len(lines_of_log), 200)
        for after in (100, 150, 200):
            page = frames.page(after, 100)
            assert isinstance(page, Page)
            self.assertEqual((page.edition, page.frames[0]["seq"]), ("t.1", after + 1))
            for shown in page.frames:
                number = shown["seq"]
                assert isinstance(number, int)
                table = fold(lines_of_log[:number])
                assert table is not None
                self.assertEqual((shown["theme"], shown["lines"], shown["dice"]), ("space", lines(table), dice(table)))

    def test_the_first_campaign_is_another_edition_than_none(self):
        # A page opened before any campaign is told of the first by the edition changing: that is
        # when it lists the campaigns again and shows its picker.
        frames = Frames(Campaigns(self.state), "t")
        frames.refresh()
        self.assertEqual(frames.page(0, 10), Page("t.0", 0, ()))
        version, _ = frames.watch(-1, 0)
        self.open()
        frames.refresh()
        self.assertEqual(frames.watch(version, 0), (version + 1, Readable("t.1", 1, 1)))

    def test_a_deleted_log_is_an_unopened_table_of_the_next_edition(self):
        self.play()
        frames = Frames(Campaigns(self.state), "t")
        frames.refresh()
        version, _ = frames.watch(-1, 0)
        (self.state / "trpg-table" / "campaigns" / "1" / "log.jsonl").unlink()
        frames.refresh()
        # The campaign listed is gone: the list changed a second time.
        self.assertEqual(frames.watch(version, 0), (version + 1, Readable("t.1", 0, 2)))
        self.assertEqual(frames.page(0, 10), Page("t.1", 0, ()))
        # A new campaign is another edition again: its first frame is frame 1.
        self.open()
        frames.refresh()
        page = frames.page(0, 10)
        assert isinstance(page, Page)
        self.assertEqual((page.edition, [shown["seq"] for shown in page.frames]), ("t.2", [1]))


if __name__ == "__main__":
    unittest.main()
