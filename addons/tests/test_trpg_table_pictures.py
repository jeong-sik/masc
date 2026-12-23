"""The picture of each scene (addons/trpg-table/pictures.py, draws.py): a
campaign opened with pictures asks for one with each scene and with its
epilogue, the host's answer is read and kept or refused with its reason,
and the last picture still comes once the campaign has ended. The screen
names the round of each scene's picture in its frames, and answers what a
round's picture came to by the lines read by then (frames.py, watch.py)."""
from __future__ import annotations

import http.client
import errno
import json
import os
from pathlib import Path
import sys
import tempfile
from typing import Any
import unittest
from unittest.mock import patch

PACKAGE = Path(__file__).resolve().parents[1] / "trpg-table"
sys.path.insert(0, str(PACKAGE))
sys.path.insert(0, str(PACKAGE.parent))

import draws  # noqa: E402
import events as e  # noqa: E402
import pictures  # noqa: E402
import projection  # noqa: E402
from campaign_folders import Campaigns  # noqa: E402
from endings import GoalMissed, StoppedByOperator, Then  # noqa: E402
from flow import Flow, Prompts, Refused  # noqa: E402
from frames import Drawing, Drawn, Frames, Page, Refused as PictureRefused, Unasked, Unserved  # noqa: E402
from pictures import Ellipse, Line, Polygon, Polyline, Rect, picture_of  # noqa: E402
from records import LogError  # noqa: E402
from rules import Abilities, Member  # noqa: E402
from rulesets import RULESETS  # noqa: E402
from table import Log, Table  # noqa: E402
from tally import tally_of  # noqa: E402
from trpg_table_scenes import EPILOGUE, written  # noqa: E402
from watch import Serving, Watch  # noqa: E402

PROMPTS = Prompts("You are the game master.", "Draw the scene.")
BASIC = RULESETS["basic"]
SCORES = Abilities.of(dict(str=15, dex=12, con=14, int=10, wis=8, cha=13))
BRIN = Member("brin", "브린", False, SCORES)
SLOT = "local.painter"
DRAWN = {"shapes": [{"kind": "rect", "x": 0, "y": 0, "w": 160, "h": 60, "fill": "#0B1A2E"},
                    {"kind": "polygon", "points": [[20, 90], [60, 40], [100, 90]], "fill": "#3a3a46"},
                    {"kind": "ellipse", "cx": 130, "cy": 22, "rx": 8, "ry": 8, "fill": "#f4e9b0"},
                    {"kind": "polyline", "points": [[0, 70], [80, 65], [160, 72]], "stroke": "#99aabb"},
                    {"kind": "line", "x1": 10, "y1": 80, "x2": 30, "y2": 85, "stroke": "#000000"}]}
SHAPES = (Rect(0, 0, 160, 60, "#0b1a2e"), Polygon(((20, 90), (60, 40), (100, 90)), "#3a3a46"),
          Ellipse(130, 22, 8, 8, "#f4e9b0"), Polyline(((0, 70), (80, 65), (160, 72)), "#99aabb"),
          Line(10, 80, 30, 85, "#000000"))


def always(_request: dict[str, object]) -> bool:
    return True


def answered(output: object) -> dict[str, object]:
    return {"status": "answered", "output": output, "slot": SLOT}


class Harness:
    """A table opened with pictures and nobody seated, driven as the worker drives it."""

    def __init__(self, state: Path, pictures: bool = True):
        self.flow = Flow(Campaigns(state), PROMPTS, always, lambda _lines: None)
        outcome = self.flow.open("request-1", "두 도적이 감옥에서 깨어난다", "감옥에서 빠져나간다", Then.STOP, "ko", (),
                                 1.0, pictures=pictures)
        assert not isinstance(outcome, Refused), outcome
        self.flow.write(outcome)

    def table(self) -> Table:
        table = self.flow.table()
        assert table is not None
        return table

    def outputs(self) -> list[str]:
        return [str(request["output"]) for request in self.flow.listing() if request["kind"] == "exact_output"]

    def request(self, output: str) -> dict[str, object]:
        return next(r for r in self.flow.listing() if r["kind"] == "exact_output" and r["output"] == output)

    def narrate(self, output: object) -> None:
        assert self.flow.deliver(str(self.request("narrate")["request_id"]), answered(output), 2.0)

    def draw(self, result: object) -> bool:
        return self.flow.deliver(str(self.request(pictures.OUTPUT)["request_id"]), result, 3.0)

    def events(self) -> list[e.Event]:
        return self.flow.read_events()


class Reading(unittest.TestCase):
    def test_the_schema_file_is_the_schema_the_worker_reads_by(self):
        self.assertIsNone(pictures.schema_file_problem())
        self.assertEqual(json.loads(pictures.FILE.read_text(encoding="utf-8")), pictures.SCHEMA)

    def test_a_picture_reads_into_its_shapes_with_colours_in_lower_case(self):
        self.assertEqual(picture_of(DRAWN), SHAPES)
        self.assertEqual(picture_of({"shapes": []}), ())
        # What the log keeps reads back to the same shapes.
        self.assertEqual(picture_of(pictures.picture_to_json(SHAPES)), SHAPES)

    def test_what_the_host_cannot_check_the_worker_refuses(self):
        cases = {
            "shape 0.fill is a colour written #rrggbb": {"kind": "rect", "x": 0, "y": 0, "w": 1, "h": 1, "fill": "red"},
            "shape 0.points[1].y is a whole number from 0 to 90": {
                "kind": "polygon", "points": [[0, 0], [5, 91], [9, 9]], "fill": "#000000"},
            "shape 0.w is a whole number from 1 to 10": {"kind": "rect", "x": 150, "y": 0, "w": 11, "h": 1,
                                                         "fill": "#000000"},
            "shape 0.h is a whole number from 1 to 1": {"kind": "rect", "x": 0, "y": 89, "w": 1, "h": 2,
                                                        "fill": "#000000"},
            "shape 0.kind is one of rect, ellipse, polygon, polyline, line": {"kind": "text", "x": 0},
            "shape 0 holds exactly kind, x1, y1, x2, y2, stroke": {"kind": "line", "x1": 0, "y1": 0, "x2": 1,
                                                                   "y2": 1, "fill": "#000000"},
            "shape 0.points holds 2 to 24 points": {"kind": "polyline", "points": [[0, 0]], "stroke": "#000000"},
        }
        for reason, shape in cases.items():
            with self.subTest(reason=reason):
                self.assertEqual(picture_of({"shapes": [shape]}), reason)
        too_many = {"shapes": [DRAWN["shapes"][0]] * (pictures.MOST_SHAPES + 1)}
        self.assertEqual(picture_of(too_many), f"the picture's shapes are a list of at most {pictures.MOST_SHAPES}")
        self.assertEqual(picture_of({"shapes": [], "words": "x"}), "the picture holds exactly shapes")

    def test_a_shape_closes_on_the_far_edges_and_a_rectangle_starts_inside_the_grid(self):
        # The model drew the ground of a scene to the right and bottom edges (§6 of the RFC).
        edges = [{"kind": "polygon", "points": [[0, 82], [160, 82], [160, 90], [0, 90]], "fill": "#1a3436"},
                 {"kind": "line", "x1": 0, "y1": 90, "x2": 160, "y2": 90, "stroke": "#000000"},
                 {"kind": "ellipse", "cx": 160, "cy": 0, "rx": 9, "ry": 9, "fill": "#f4c542"}]
        self.assertEqual(picture_of({"shapes": edges}),
                         (Polygon(((0, 82), (160, 82), (160, 90), (0, 90)), "#1a3436"), Line(0, 90, 160, 90, "#000000"),
                          Ellipse(160, 0, 9, 9, "#f4c542")))
        self.assertEqual(picture_of({"shapes": [{"kind": "rect", "x": 160, "y": 0, "w": 1, "h": 1, "fill": "#000000"}]}),
                         "shape 0.x is a whole number from 0 to 159")

    def test_a_log_line_with_a_picture_the_model_could_not_have_drawn_is_an_error(self):
        line = e.event_to_json(e.PictureDrawn("draw-c-1-1", 1, SHAPES, 3.0))
        line["picture"] = {"shapes": [{"kind": "rect", "x": 0, "y": 0, "w": 1, "h": 1, "fill": "red"}]}
        with self.assertRaises(LogError):
            e.event_of_json(line)

    def test_the_prompt_fills_every_token_and_refuses_a_source_that_names_another(self):
        prompt = draws.prompt_of((PACKAGE / "prompts" / "draw.md").read_text(encoding="utf-8"))
        self.assertNotIn("{{", prompt)
        self.assertIn(f"{pictures.GRID_WIDTH} cells wide", prompt)
        for source in ("{{width}}", "{{width}} {{height}} {{shapes}} {{points}} {{colour}}"):
            with self.subTest(source=source), self.assertRaises(LogError):
                draws.prompt_of(source)


class Pictures(unittest.TestCase):
    def setUp(self) -> None:
        self.temp = tempfile.TemporaryDirectory()
        self.addCleanup(self.temp.cleanup)
        self.state = Path(self.temp.name)

    def test_a_campaign_opened_with_pictures_says_so_on_its_first_line(self):
        table = Harness(self.state)
        first = Log(Campaigns(self.state).root / "1").lines()[0]
        self.assertIsInstance(first[1], e.PicturesChosen)
        self.assertTrue(table.table().pictures)
        self.assertFalse(Harness(Path(tempfile.mkdtemp(dir=self.state)), pictures=False).table().pictures)

    def test_each_scene_asks_for_its_picture_in_the_same_write(self):
        table = Harness(self.state)
        self.assertEqual(table.outputs(), ["narrate"])
        table.narrate(written())
        scene_line = Log(Campaigns(self.state).root / "1").lines()[-1]
        self.assertEqual([type(event) for event in scene_line], [e.SceneNarrated, e.PictureRequested])
        request = table.request(pictures.OUTPUT)
        self.assertEqual((request["request_id"], request["system"], request.get("unconfigured"), "schema" in request),
                         (f"draw-{table.table().campaign_id}-1", PROMPTS.draw, "refuse", False))
        self.assertNotIn("unconfigured", table.request("narrate") if "narrate" in table.outputs() else {})
        self.assertEqual(json.loads(str(request["messages"][0]["text"])),  # type: ignore[index]
                         {"premise": "두 도적이 감옥에서 깨어난다", "theme": table.table().theme,
                          "scene": {"round": 1, "narration": "지하 감옥", "situation": "잠긴 문"}})

    def test_a_drawn_picture_is_kept_and_no_longer_asked(self):
        table = Harness(self.state)
        table.narrate(written())
        self.assertTrue(table.draw(answered(DRAWN)))
        drawn = table.events()[-1]
        self.assertEqual(drawn, e.PictureDrawn(f"draw-{table.table().campaign_id}-1", 1, SHAPES, 3.0))
        self.assertEqual((table.outputs(), table.table().drawing), ([], ()))

    def test_a_picture_that_cannot_be_kept_is_refused_with_why_and_never_asked_again(self):
        bad = {"shapes": [{"kind": "rect", "x": 0, "y": 0, "w": 1, "h": 1, "fill": "red"}]}
        for result, reason in ((answered(bad), "shape 0.fill is a colour written #rrggbb"),
                               ({"status": "timed_out"}, "the host answered timed_out")):
            with self.subTest(reason=reason):
                table = Harness(Path(tempfile.mkdtemp(dir=self.state)))
                table.narrate(written())
                self.assertTrue(table.draw(result))
                refused = table.events()[-1]
                assert isinstance(refused, e.PictureRefused)
                self.assertTrue(refused.reason.startswith(reason), refused.reason)
                self.assertEqual(table.outputs(), [])

    def test_a_picture_is_asked_beside_the_next_narration_and_comes_in_the_order_asked(self):
        table = Harness(self.state)
        table.narrate(written())
        table.flow.write(table.flow.resolve(5.0))  # type: ignore[arg-type]
        self.assertEqual(table.outputs(), ["narrate", pictures.OUTPUT])
        table.narrate(written())
        # Only the oldest open picture is listed: round 1's, then round 2's.
        self.assertEqual(table.request(pictures.OUTPUT)["request_id"], f"draw-{table.table().campaign_id}-1")
        self.assertEqual([ask.round_no for ask in table.table().drawing], [1, 2])
        table.draw(answered(DRAWN))
        self.assertEqual(table.request(pictures.OUTPUT)["request_id"], f"draw-{table.table().campaign_id}-2")

    def test_a_campaign_without_pictures_asks_for_none(self):
        table = Harness(self.state, pictures=False)
        table.narrate(written())
        self.assertEqual(table.outputs(), [])
        self.assertNotIn(e.PictureRequested, [type(event) for event in table.events()])

    def test_the_epilogue_is_drawn_after_the_end_and_the_end_keeps_its_time(self):
        table = Harness(self.state)
        table.narrate(written())
        table.draw(answered(DRAWN))
        for _ in range(BASIC.tracks.danger // BASIC.tracks.idle - 1):
            table.flow.write(table.flow.resolve(5.0))  # type: ignore[arg-type]
            table.narrate(written())
            table.draw(answered(DRAWN))
        table.flow.write(table.flow.resolve(5.0))  # type: ignore[arg-type]
        table.narrate(EPILOGUE)
        ended = table.table()
        self.assertEqual(ended.ended, GoalMissed())
        epilogue_line = Log(Campaigns(self.state).root / "1").lines()[-1]
        self.assertEqual([type(event) for event in epilogue_line], [e.Epilogue, e.PictureRequested, e.Ended])
        before = tally_of(1, ended)
        self.assertEqual(table.outputs(), [pictures.OUTPUT])
        request = table.request(pictures.OUTPUT)
        self.assertEqual(json.loads(str(request["messages"][0]["text"]))["scene"],  # type: ignore[index]
                         {"round": ended.pictured, **EPILOGUE})
        self.assertTrue(table.draw(answered(DRAWN)))
        after = table.table()
        self.assertEqual((after.drawing, after.ended, tally_of(1, after)), ((), GoalMissed(), before))
        self.assertIsInstance(table.events()[-1], e.PictureDrawn)
        self.assertEqual(table.flow.listing(), ())

    def test_an_ended_campaigns_pictures_are_still_asked_after_the_next_opens_and_kept_in_its_log(self):
        table = Harness(self.state)
        table.narrate(written())
        table.flow.write(table.flow.end(6.0))  # type: ignore[arg-type]
        late = str(table.request(pictures.OUTPUT)["request_id"])
        first_end = tally_of(1, table.table())
        opened = table.flow.open("request-2", "다음 이야기", "탈출한다", Then.STOP, "ko", (BRIN,), 7.0, pictures=True)
        assert not isinstance(opened, Refused)
        table.flow.write(opened)
        # The new campaign's narration, and the picture the first one still waits for.
        self.assertEqual(table.outputs(), ["narrate", pictures.OUTPUT])
        self.assertEqual(table.request(pictures.OUTPUT)["request_id"], late)
        self.assertTrue(table.flow.deliver(late, answered(DRAWN), 8.0))
        first = Campaigns(self.state)
        old = first.table(1)
        assert old is not None
        self.assertEqual((old.drawing, old.ended), ((), e.Ended(StoppedByOperator(), 6.0).ending))
        self.assertIsInstance(Log(first.root / "1").lines()[-1][0], e.PictureDrawn)
        self.assertEqual(tally_of(1, old), first_end)
        # The second campaign did not move, and the answer is not taken twice.
        self.assertEqual((table.table().campaign_id != old.campaign_id, table.outputs()), (True, ["narrate"]))
        self.assertFalse(table.flow.deliver(late, answered(DRAWN), 9.0))

    def test_unconfirmed_late_picture_cannot_disappear_from_the_host_on_recovery(self):
        table = Harness(self.state)
        table.narrate(written())
        ended = table.flow.end(6.0)
        assert not isinstance(ended, Refused)
        table.flow.write(ended)
        request = str(table.request(pictures.OUTPUT)["request_id"])
        opened = table.flow.open("next", "다음", "탈출한다", Then.STOP, "ko", (BRIN,), 7.0)
        assert not isinstance(opened, Refused)
        table.flow.write(opened)
        previous = table.flow.campaigns.log(1).path.stat()
        sync = os.fsync

        def fail(fd):
            now = os.fstat(fd)
            if os.path.samestat(previous, now) and now.st_size > previous.st_size:
                raise OSError(errno.EIO, "earlier campaign cannot sync")
            return sync(fd)

        with patch("os.fsync", fail):
            with self.assertRaises(OSError):
                table.flow.deliver(request, answered(DRAWN), 8.0)
            self.assertGreater(table.flow.campaigns.log(1).path.stat().st_size, previous.st_size)
            for flow in (table.flow, Flow(Campaigns(self.state), PROMPTS, always, lambda _lines: None)):
                with self.subTest(restarted=flow is not table.flow), self.assertRaises(OSError):
                    flow.listing()
        self.assertEqual(table.outputs(), ["narrate"])
        self.assertFalse(table.flow.deliver(request, answered(DRAWN), 9.0))
        self.assertEqual(sum(isinstance(item, e.PictureDrawn) for item in Campaigns(self.state).log(1).read()), 1)

    def test_an_earlier_campaigns_picture_comes_before_the_next_ones(self):
        table = Harness(self.state)
        table.narrate(written())
        table.flow.write(table.flow.end(6.0))  # type: ignore[arg-type]
        opened = table.flow.open("request-2", "다음 이야기", "탈출한다", Then.STOP, "ko", (BRIN,), 7.0, pictures=True)
        assert not isinstance(opened, Refused)
        table.flow.write(opened)
        table.narrate(written())
        first, second = (str(table.request(pictures.OUTPUT)["request_id"]),
                         f"draw-{table.table().campaign_id}-1")
        self.assertNotEqual(first, second)
        self.assertTrue(table.draw({"status": "timed_out"}))
        self.assertEqual(table.request(pictures.OUTPUT)["request_id"], second)

    def test_unconfigured_draw_refuses_into_projection_and_does_not_stall_later_scenes_or_campaigns(self):
        table = Harness(self.state)
        self.assertNotIn("unconfigured", table.request("narrate"))
        table.narrate(written())
        first_campaign = table.table().campaign_id
        first_draw = table.request(pictures.OUTPUT)
        self.assertEqual(first_draw.get("unconfigured"), "refuse")
        reason = "exact lane trpg-table/draw is not configured in runtime.toml"
        self.assertTrue(table.draw({"status": "not_allowed", "reason": reason}))
        refused = table.events()[-1]
        assert isinstance(refused, e.PictureRefused)
        self.assertEqual((refused.round_no, refused.reason), (1, f"the host answered not_allowed: {reason}"))
        status = next(r["fields"] for r in projection.rows(table.table()) if r["lane_id"] == projection.TABLE)
        self.assertIsNone(status["picture_open"])
        self.assertEqual(status["picture_last_refused"],
                         {"round": 1, "reason": f"the host answered not_allowed: {reason}", "at": 3.0})
        # Subsequent scene in the same campaign advances and requests its own picture.
        table.flow.write(table.flow.resolve(5.0))  # type: ignore[arg-type]
        table.narrate(written())
        second_draw = table.request(pictures.OUTPUT)
        self.assertEqual(second_draw["request_id"], f"draw-{first_campaign}-2")
        self.assertEqual(second_draw.get("unconfigured"), "refuse")
        self.assertTrue(table.draw({"status": "not_allowed", "reason": reason}))
        # A newly opened campaign starts with no stale refusal and requests its own picture.
        table.flow.write(table.flow.end(6.0))  # type: ignore[arg-type]
        opened = table.flow.open("request-2", "다음 이야기", "탈출한다", Then.STOP, "ko", (BRIN,), 7.0, pictures=True)
        assert not isinstance(opened, Refused)
        table.flow.write(opened)
        table.narrate(written())
        new_campaign = table.table().campaign_id
        self.assertNotEqual(new_campaign, first_campaign)
        new_draw = table.request(pictures.OUTPUT)
        self.assertEqual(new_draw["request_id"], f"draw-{new_campaign}-1")
        self.assertEqual(new_draw.get("unconfigured"), "refuse")
        new_status = next(r["fields"] for r in projection.rows(table.table()) if r["lane_id"] == projection.TABLE)
        self.assertEqual(new_status["picture_open"], {"round": 1, "asked_at": 2.0})
        self.assertIsNone(new_status["picture_last_refused"])

    def test_a_picture_refused_on_the_spot_is_written_while_an_older_one_is_drawn(self):
        """The second scene's request does not fit, the first scene's picture is still open."""
        flow = Flow(Campaigns(self.state), PROMPTS,
                    lambda request: request.get("output") != pictures.OUTPUT
                    or json.loads(str(request["messages"][0]["text"]))["scene"]["round"] != 2,  # type: ignore[index]
                    lambda _lines: None)
        opened = flow.open("request-1", "두 도적이 감옥에서 깨어난다", "감옥에서 빠져나간다", Then.STOP, "ko", (), 1.0,
                           pictures=True)
        assert not isinstance(opened, Refused)
        flow.write(opened)
        for round_no in (1, 2):
            narrate = next(r for r in flow.listing() if r["output"] == "narrate")
            self.assertTrue(flow.deliver(str(narrate["request_id"]), answered(written()), 2.0))
            if round_no == 1:
                flow.write(flow.resolve(5.0))  # type: ignore[arg-type]
        table = flow.table()
        assert table is not None
        self.assertEqual([ask.round_no for ask in table.drawing], [1])
        refused = flow.read_events()[-1]
        assert isinstance(refused, e.PictureRefused)
        self.assertEqual((refused.round_no, refused.reason), (2, "the scene is too long for a picture request"))

    def test_open_pictures_may_be_answered_in_any_order_in_the_log(self):
        table = Harness(self.state)
        table.narrate(written())
        table.flow.write(table.flow.resolve(5.0))  # type: ignore[arg-type]
        table.narrate(written())
        campaign = table.table().campaign_id
        after = table.flow.table_after((e.PictureDrawn(f"draw-{campaign}-2", 2, SHAPES, 3.0),))
        self.assertEqual([ask.round_no for ask in after.drawing], [1])

    def test_the_log_refuses_an_answer_to_no_open_picture_or_where_none_is_drawn(self):
        table = Harness(self.state)
        table.narrate(written())
        current = table.table()
        wrong = e.PictureDrawn("draw-other", 1, (), 3.0)
        with self.assertRaises(LogError):
            table.flow.table_after((wrong,))
        with self.assertRaises(LogError):
            table.flow.table_after((e.PictureRequested(f"draw-{current.campaign_id}-1", 1, 3.0),))
        plain = Harness(Path(tempfile.mkdtemp(dir=self.state)), pictures=False)
        plain.narrate(written())
        with self.assertRaises(LogError):
            plain.flow.table_after((e.PictureRequested("draw-x-1", 1, 3.0),))



class Screen(unittest.TestCase):
    def setUp(self) -> None:
        self.temp = tempfile.TemporaryDirectory()
        self.addCleanup(self.temp.cleanup)
        self.state = Path(self.temp.name)

    def read(self, frames: Frames, campaign: int | None = None) -> Page:
        frames.refresh()
        page = frames.page(0, 100) if campaign is None else frames.of(campaign, 0, 100)
        assert isinstance(page, Page), page
        return page

    def test_a_frame_names_the_round_of_its_scenes_picture_and_none_in_a_campaign_that_draws_none(self):
        table = Harness(self.state)
        frames = Frames(Campaigns(self.state), "t")
        self.assertEqual([frame["picture"] for frame in self.read(frames).frames], [{"round": None}])
        table.narrate(written())
        table.flow.write(table.flow.resolve(5.0))  # type: ignore[arg-type]
        table.narrate(written())
        self.assertEqual([frame["picture"] for frame in self.read(frames).frames][-3:],
                         [{"round": 1}, {"round": 1}, {"round": 2}])
        plain = Path(self.temp.name) / "plain"
        Harness(plain, pictures=False).narrate(written())
        self.assertEqual({str(frame["picture"]) for frame in self.read(Frames(Campaigns(plain), "t")).frames}, {"None"})

    def test_a_picture_that_comes_after_the_next_scene_is_still_the_picture_of_its_own(self):
        table = Harness(self.state)
        frames = Frames(Campaigns(self.state), "t")
        table.narrate(written())
        edition = self.read(frames).edition
        self.assertEqual(frames.picture(edition, 1), Drawing())
        table.flow.write(table.flow.resolve(5.0))  # type: ignore[arg-type]
        table.narrate(written())
        # Round 1's picture is answered once round 2 is told: the frames of round 1 read before still name it.
        shown = [frame for frame in self.read(frames).frames if frame["picture"] == {"round": 1}]
        self.assertTrue(table.draw(answered(DRAWN)))
        self.assertEqual(self.read(frames).edition, edition)
        self.assertEqual((frames.picture(edition, 1), frames.picture(edition, 2)), (Drawn(SHAPES), Drawing()))
        self.assertTrue(shown)
        self.assertTrue(table.draw({"status": "timed_out"}))
        self.read(frames)
        refused = frames.picture(edition, 2)
        self.assertIsInstance(refused, PictureRefused)
        self.assertEqual((frames.picture(edition, 3), frames.picture("t.9", 1)), (Unasked(3), Unserved("t.9")))

    def test_an_ended_campaigns_last_picture_is_read_from_its_log_after_the_next_opens(self):
        table = Harness(self.state)
        table.narrate(written())
        table.flow.write(table.flow.end(6.0))  # type: ignore[arg-type]
        opened = table.flow.open("request-2", "다음 이야기", "탈출한다", Then.STOP, "ko", (BRIN,), 7.0, pictures=True)
        assert not isinstance(opened, Refused)
        table.flow.write(opened)
        frames = Frames(Campaigns(self.state), "t")
        first = self.read(frames, 1)
        self.assertEqual(frames.picture(first.edition, 1), Drawing())
        # The replay of campaign 1 is kept while the picture is drawn; its log gains the answer.
        self.assertTrue(table.draw(answered(DRAWN)))
        again = self.read(frames, 1)
        self.assertEqual((again.edition, again.total), (first.edition, first.total + 1))
        self.assertEqual(frames.picture(first.edition, 1), Drawn(SHAPES))
        self.assertEqual(again.frames[:-1], first.frames)

    def test_the_screen_answers_a_rounds_picture_by_the_edition_its_frames_came_in(self):
        table = Harness(self.state)
        table.narrate(written())
        frames = Frames(Campaigns(self.state), "t")
        edition = self.read(frames).edition
        watch = Watch(frames, 0, lambda: 100.0)
        watch.start()
        self.addCleanup(watch.stop)
        screen = watch.screen()
        assert isinstance(screen, Serving), screen
        port = int(screen.url.rsplit(":", 1)[1].rstrip("/"))

        def get(path: str) -> tuple[int, dict[str, Any]]:
            connection = http.client.HTTPConnection("127.0.0.1", port, timeout=10)
            self.addCleanup(connection.close)
            connection.request("GET", path, headers={"Host": f"127.0.0.1:{port}"})
            response = connection.getresponse()
            return response.status, json.loads(response.read())

        self.assertEqual(get(f"/api/pictures?edition={edition}&round=1"), (200, {"kind": "drawing"}))
        self.assertTrue(table.draw(answered(DRAWN)))
        frames.refresh()
        status, body = get(f"/api/pictures?round=1&edition={edition}")
        self.assertEqual((status, body["kind"], len(body["shapes"])), (200, "drawn", len(SHAPES)))
        self.assertEqual(body["shapes"][0], {"kind": "rect", "x": 0, "y": 0, "w": 160, "h": 60, "fill": "#0b1a2e"})
        # A round asked no picture; an edition gone is told apart, so a page holding it loads anew.
        self.assertEqual([get(f"/api/pictures?edition={edition}&round=2")[0], get("/api/pictures?edition=x.1&round=1")[0]],
                         [404, 409])
        for query in ("", f"edition={edition}", "round=1", "edition=&round=1", f"edition={edition}&round=0",
                      f"edition={edition}&round=01", f"edition={edition}&round=1&round=2",
                      f"edition={edition}&round=1&campaign=1", f"edition={'a' * 65}&round=1"):
            with self.subTest(query=query):
                self.assertEqual(get(f"/api/pictures?{query}")[0], 400)


if __name__ == "__main__":
    unittest.main()
