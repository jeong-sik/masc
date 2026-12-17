from __future__ import annotations

from dataclasses import replace
import io
import json
from pathlib import Path
import sys
import tempfile
import unittest
from contextlib import redirect_stdout

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "radio"))
from clock_model import Action, Air, Head, Occurrence, Panel, Regime, Slot, World
from clock_report import Between, Fault, Pair, Row, Unreadable, main, read_line, report

QUIET = World(regime=Regime.LIVE, occurrence=None, slot=Slot.HOSTED, head=Head.NONE, turn=False,
              panel=Panel.NONE, air=Air.NOTHING, left=1800, opening=None, song=200, news=None,
              report=None, part=None, ambience=False, listener=False)


def line(world: World = QUIET, python: str = "song", model: object = "song", **extra: object) -> str:
    return json.dumps({"at": 1_800_000_000.0, "channel": "main", "served": 0, "world": world.as_json(),
                       "python": python, "model": model, **extra})


def rows(text: str) -> list[Row]:
    result = report([read_line(1, text)])
    return [row for row, numbers in result.rows.items() if numbers]


class ReadTests(unittest.TestCase):
    def test_lines_are_read_into_the_model_types(self):
        pair = read_line(3, line(python="timed", model="song", cut="seg-1",
                                 started={"id": "s", "kind": "spot", "title": "t", "air": "timed",
                                          "station": "promo"}))
        assert isinstance(pair, Pair)
        self.assertEqual((pair.number, pair.world, pair.python, pair.model, pair.cut),
                         (3, QUIET, Action.TIMED, Action.SONG, True))
        self.assertEqual((pair.started.air, pair.started.station) if pair.started else None, (Air.TIMED, "promo"))
        self.assertIsInstance(read_line(1, json.dumps({"at": 1.0, "channel": "main",
                                                       "between_ticks": {"was": None, "now": "a"}})), Between)
        self.assertIsInstance(read_line(1, json.dumps({"at": 1.0, "channel": "main", "state_error": "KeyError",
                                                       "step": "read"})), Fault)

    def test_a_line_outside_the_model_names_is_unreadable(self):
        broken = json.loads(line())
        broken["world"]["head"] = "maybe"
        extra = json.loads(line())
        extra["world"]["mood"] = "calm"
        for text in ("{", json.dumps(broken), json.dumps(extra), line(model="dance"),
                     line(started={"air": "elsewhere", "station": None})):
            self.assertIsInstance(read_line(1, text), Unreadable, text)


class RowTests(unittest.TestCase):
    def test_the_same_choice_and_an_unanswered_model_are_not_differences(self):
        result = report([read_line(1, line()), read_line(2, line(model={"unanswered": "late"}))])
        self.assertEqual((result.same, sum(result.unanswered.values()), result.unexplained), (1, 1, ()))
        self.assertTrue(result.explained)

    def test_a_notice_filling_a_gap_is_the_first_row(self):
        notice = line(python="timed", model="song", started={"air": "timed", "station": "promo"})
        self.assertEqual(rows(notice), [Row.NOTICE_FILLS])
        # A notice the timed minute asked for is not a fill.
        due = replace(QUIET, occurrence=Occurrence(1_800_000_000, False))
        self.assertNotIn(Row.NOTICE_FILLS, rows(line(due, python="timed", model="song",
                                                     started={"air": "timed", "station": "promo"})))

    def test_music_cut_for_a_line_needs_the_cut_and_music_on_air(self):
        playing = replace(QUIET, air=Air.SONG, head=Head.READY)
        self.assertEqual(rows(line(playing, python="queue", model="continue", cut="sig")), [Row.MUSIC_CUT_FOR_LINE])
        self.assertEqual(rows(line(playing, python="queue", model="continue")), [])

    def test_a_report_waits_only_while_a_question_is_asked_ahead(self):
        ready = replace(QUIET, report=40)
        self.assertEqual(rows(line(ready, python="song", model="report", asked_ahead=True)), [Row.REPORT_WAITS])
        self.assertEqual(rows(line(ready, python="song", model="report")), [])

    def test_a_song_crossing_the_timed_minute(self):
        tight = replace(QUIET, song=300, left=120)
        self.assertEqual(rows(line(tight, python="song", model="silence")), [Row.FREE_TIMED_MINUTE])

    def test_a_handover_sound_is_not_a_row(self):
        handover = line(python="timed", model="song", started={"air": "timed", "station": "handover"})
        self.assertEqual(rows(handover), [])
        self.assertFalse(report([read_line(1, handover)]).explained)


class MainTests(unittest.TestCase):
    def run_main(self, *texts: str) -> tuple[int, str]:
        with tempfile.TemporaryDirectory() as temp:
            path = Path(temp) / "clock-shadow.jsonl"
            path.write_text("".join(text + "\n" for text in texts))
            out = io.StringIO()
            with redirect_stdout(out):
                status = main([str(path)])
        return status, out.getvalue()

    def test_status_is_zero_only_when_everything_is_explained(self):
        status, out = self.run_main(line(), line(python="silence", model="song"))
        self.assertEqual(status, 0, out)
        self.assertIn("not explained 0", out)
        status, out = self.run_main(line(python="opening", model="queue"))
        self.assertEqual(status, 1)
        self.assertIn("line 1", out)
        for bad in (line(model={"refused": "unknown key"}),
                    json.dumps({"at": 1.0, "channel": "main", "state_error": "KeyError", "step": "read"}), "{"):
            self.assertEqual(self.run_main(bad)[0], 1, bad)


if __name__ == "__main__":
    unittest.main()
