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
from clock_log import Between, Fault, Pair, Unreadable, read_line
from clock_report import GATE_HOURS, Row, main, report

QUIET = World(regime=Regime.LIVE, occurrence=None, slot=Slot.HOSTED, head=Head.NONE, turn=False,
              panel=Panel.NONE, air=Air.NOTHING, left=1800, opening=None, song=200, news=None,
              report=None, part=None, ambience=False, listener=False)


START = 1_800_000_000.0


def line(world: World = QUIET, python: str = "song", model: object = "song", *, at: float = START,
         bound: str = "slot_end", **extra: object) -> str:
    if python not in ("silence", "stop", "continue"):
        extra.setdefault("started", {"air": "reading" if python == "read" else python, "station": None})
    return json.dumps({"at": at, "channel": "main", "served": 0, "world": world.as_json(), "bound": bound,
                       "python": python, "model": model, **extra})


def rows(text: str) -> list[Row]:
    result = report([read_line(1, text)])
    return [row for row, numbers in result.rows.items() if numbers]


class ReadTests(unittest.TestCase):
    def test_lines_are_read_into_the_model_types(self):
        playing = replace(QUIET, air=Air.SONG)
        pair = read_line(3, line(playing, python="timed", model="song", cut="seg-1",
                                 started={"id": "s", "kind": "spot", "title": "t", "air": "timed",
                                          "station": "promo"}))
        assert isinstance(pair, Pair)
        self.assertEqual((pair.number, pair.world, pair.python, pair.model, pair.cut),
                         (3, playing, Action.TIMED, Action.SONG, True))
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

    def test_starts_cuts_and_tick_changes_agree_with_the_observer(self):
        for choice in ("timed", "queue", "panel", "song", "read"):
            missing = json.loads(line(python=choice, model=choice))
            missing.pop("started")
            self.assertIsInstance(read_line(1, json.dumps(missing)), Unreadable)
        news = {"air": "news", "station": None}
        for choice in ("queue", "panel", "news"):
            self.assertIsInstance(read_line(1, line(python=choice, started=news)), Pair)
        self.assertEqual(rows(line(python="timed", started={"air": "timed", "station": None})), [Row.NOTICE_FILLS])
        for text in (line(python="timed", started=news), line(python="silence", started=news),
                     line(python="stop"), line(python="continue", cut="a")):
            self.assertIsInstance(read_line(1, text), Unreadable)
        playing = replace(QUIET, air=Air.SONG)
        for text in (line(cut="absent"), line(python="stop", cut="absent"), line(python="continue"),
                     line(playing, python="queue"), line(playing, python="continue", cut="a"), line(channel=" "),
                     line(channel="\ud800"), line(model={"refused": "\ud800"})):
            self.assertIsInstance(read_line(1, text), Unreadable, text)
        self.assertIsInstance(read_line(1, line(playing, python="stop", cut="a")), Pair)
        self.assertIsInstance(read_line(1, line(playing, python="continue")), Pair)
        for bad_id in (1, None, " ", "same"):
            start = {"id": bad_id, "air": "queue", "station": None}
            self.assertIsInstance(read_line(1, line(playing, python="queue", cut="same", started=start)), Unreadable)
        for choice, kind in (("queue", "panel"), ("panel", "queue")):
            start = {"id": "next", "air": kind, "station": None}
            self.assertIsInstance(read_line(1, line(python=choice, started=start)), Unreadable)
        for change in ({"was": None, "now": None}, {"was": "a", "now": "a", "air": "news"},
                       {"was": "a", "now": None, "air": "news"}, {"was": None, "now": "a", "air": None},
                       {"was": "a", "now": "b", "air": "nothing"}, {"was": "a", "now": None, "model": "song"}):
            text = json.dumps({"at": START, "channel": "main", "between_ticks": change})
            self.assertIsInstance(read_line(1, text), Unreadable, text)

    def test_invalid_log_entries_cannot_overwrite_an_answer_or_hide_in_a_tick_change(self):
        raw = line()
        for value in (raw.replace('"model":', '"model":"queue","model":'),
                      raw.replace('"left":', '"left":1,"left":'),
                      line(between_ticks={}), line(channel=""), line(cut=False),
                      line(asked_ahead=1), line(at=float("nan")), line(at=float("inf")),
                      line(at=10**500), line(at=1e40)):
            self.assertIsInstance(read_line(42, value), Unreadable, value)


class RowTests(unittest.TestCase):
    def test_the_same_choice_and_an_unanswered_model_are_not_differences(self):
        result = report([read_line(1, line()), read_line(2, line(model={"unanswered": "late"}))])
        self.assertEqual((result.same, result.different, sum(result.unanswered.values()), result.unexplained),
                         (1, 0, 1, ()))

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
        self.assertEqual(rows(line(tight, python="song", model="silence", bound="timed_minute")),
                         [Row.FREE_TIMED_MINUTE])
        # Ending before the slot end or a panel answer is the model's own rule, not this row.
        self.assertEqual(rows(line(tight, python="song", model="silence", bound="answer_window")), [])

    def test_the_handover_tone_is_an_id(self):
        handover = line(python="timed", model="silence", started={"air": "timed", "station": "handover"})
        self.assertEqual(rows(handover), [Row.NOTICE_FILLS])

    def test_a_builder_mistake_stays_unexplained(self):
        # Each pair below means the state missed something the Python clock saw.
        ready = replace(QUIET, head=Head.READY)
        answer = replace(QUIET, panel=Panel.ANSWER_READY)
        paid = replace(QUIET, occurrence=Occurrence(1_800_000_000, True))
        ad = {"air": "timed", "station": "ad"}
        for text in (line(ready, python="silence", model="queue"),
                     line(answer, python="silence", model="panel"),
                     line(replace(answer, song=200, left=150), python="song", model="panel", bound="timed_minute"),
                     line(paid, python="queue", model="timed"),
                     line(replace(QUIET, turn=True, occurrence=paid.occurrence), python="panel", model="timed"),
                     line(replace(QUIET, opening=30), python="panel", model="opening"),
                     line(replace(QUIET, slot=Slot.READING), python="timed", model="silence", started=ad)):
            self.assertEqual(rows(text), [], text)


class MainTests(unittest.TestCase):
    def run_main(self, *texts: str) -> tuple[int, str]:
        with tempfile.TemporaryDirectory() as temp:
            path = Path(temp) / "clock-shadow.jsonl"
            path.write_text("".join(text + "\n" for text in texts))
            out = io.StringIO()
            with redirect_stdout(out):
                status = main([str(path)])
        return status, out.getvalue()

    def test_status_is_zero_only_when_three_days_are_explained(self):
        later = START + GATE_HOURS * 3600
        status, out = self.run_main(line(), line(python="silence", model="song", at=later))
        self.assertEqual(status, 0, out)
        self.assertIn("stage 1 condition: met", out)
        status, out = self.run_main(line(), line(python="opening", model="queue", at=later))
        self.assertEqual(status, 1)
        self.assertIn("line 2", out)
        for bad in (line(model={"refused": "unknown key"}, at=later),
                    json.dumps({"at": later, "channel": "main", "state_error": "KeyError", "step": "read"}),
                    line(model={"unanswered": "other_names"}, at=later), "{"):
            self.assertEqual(self.run_main(line(), bad)[0], 1, bad)

    def test_only_answers_in_the_same_channel_establish_the_three_day_span(self):
        later = START + GATE_HOURS * 3600
        for reason in ("starting", "late", "exited"):
            missing = {"unanswered": reason}
            self.assertEqual(self.run_main(line(), line(at=later, model=missing))[0], 1)
            self.assertEqual(self.run_main(line(model=missing), line(at=later))[0], 1)
            self.assertEqual(self.run_main(line(), line(model=missing), line(at=later))[0], 0)
            self.assertEqual(self.run_main(line(), line(channel="other", model=missing), line(at=later))[0], 1)
        self.assertEqual(self.run_main(line(), line(at=later, channel="other"))[0], 1)
        self.assertEqual(self.run_main(line(), line(at=later), line(at=later, channel="other"))[0], 1)
        # Asynchronous record tasks may finish in a different order.
        self.assertEqual(self.run_main(line(at=later), line(channel="other"), line(),
                                       line(at=later, channel="other"))[0], 0)

    def test_a_log_without_answers_or_days_does_not_pass(self):
        later = START + GATE_HOURS * 3600
        self.assertIn("no line the model answered", self.run_main()[1])
        status, out = self.run_main(line(model={"unanswered": "late"}), line(model={"unanswered": "late"}, at=later))
        self.assertEqual(status, 1)
        self.assertIn("no line the model answered", out)
        status, out = self.run_main(line(), line(at=START + 3600))
        self.assertEqual(status, 1)
        self.assertIn(f"1.0 of {GATE_HOURS} hours", out)


if __name__ == "__main__":
    unittest.main()
