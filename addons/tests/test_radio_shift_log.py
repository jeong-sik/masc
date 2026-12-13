"""Only started playout supports a programme report."""

from contextlib import redirect_stdout
import io
import json
from pathlib import Path
import sys
import tempfile
import unittest
from unittest.mock import call, patch

sys.path.insert(0, str(Path(__file__).resolve().parent))
from test_radio_addon import FakeVoice, MULTI_CHANNEL_TOML, _kst_ts
from test_radio_web import _load_script
from air import AirEngine
from models import (AskState, LiveConfig, NewsroomKind, NewsroomStatus,
                    SegmentKind, SegmentStatus, ShiftStatus)
from search import TrackSearcher
from store import RadioStore
from worker import RadioWorker


class OperatorLogTests(unittest.TestCase):
    def test_operator_reads_the_grid_and_a_page_of_exchanges(self):
        cli = _load_script("radio-ctl.py")
        base = ["radio-ctl", "--base-path", "/work", "--masc-port", "8935"]
        with patch.object(cli, "RadioOperatorClient") as instance, patch.object(cli.os, "umask"):
            instance.return_value.invoke.return_value = {}
            for command in (["shifts", "--date", "2026-12-14", "--channel", "main"],
                            ["shift-report", "--shift-id", "f" * 64, "--offset", "5", "--limit", "2"]):
                with patch.object(sys, "argv", base + command), redirect_stdout(io.StringIO()):
                    cli.main()
            self.assertEqual(instance.return_value.invoke.call_args_list, [
                call("radio_shifts", {"action": "list", "channel": "main", "date": "2026-12-14"}),
                call("radio_shifts", {"action": "report", "shift_id": "f" * 64, "offset": 5, "limit": 2}),
            ])


class ShiftLogTests(unittest.IsolatedAsyncioTestCase):
    async def asyncSetUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        root = Path(tmp.name)
        (root / "station.toml").write_text(MULTI_CHANNEL_TOML.replace(
            "[participants]", '[participants]\nnewsroom = ["editor"]'
        ))
        self.store = RadioStore(root / "state")
        self.addCleanup(self.store.close)
        cfg = LiveConfig(root)
        self.start = int(_kst_ts(16, 0))
        self.end = int(_kst_ts(18, 0))
        self.now = self.end
        air = AirEngine(self.store, cfg, FakeVoice(self.store.audio_dir), clock=lambda: self.now)
        self.addAsyncCleanup(air.shutdown)
        self.worker = RadioWorker(self.store, cfg, TrackSearcher(self.store, allow_youtube=False), air)
        self.shift = self.store.upsert_shift(
            channel="cinema", slot_start=self.start, slot_end=self.end, show_title="Old title",
            host="host-b", status=ShiftStatus.COMPLETED, now=self.start, note="private booking note",
        )

    def piece(self, at, *, kind=SegmentKind.VOICE, speaker="host-b", duration=5, text="Host intro",
              thread=None, guest=False, channel="cinema", status=SegmentStatus.FINISHED):
        row = self.store.enqueue_segment(
            channel=channel, speaker=speaker, is_panel=guest, duration=duration, text=text, thread_id=thread,
            kind=kind, audio_file="private-file.mp3" if kind != SegmentKind.TRACK else None,
            now=self.start,
        )
        if at is not None:
            self.store.start_segment(row["id"], self.start + at)
            self.store.finish_segment(row["id"], status, self.start + at + duration)
        return row["id"]

    def question(self, at, *, answer=None, state=AskState.EXPIRED, reply_status=SegmentStatus.FINISHED):
        q = self.piece(at, text="Aired question", thread="one")
        ask = self.store.create_panel_ask(
            channel="cinema", host="host-b", guest="guest-c", ask_segment_id=q, prompt="private prompt",
            thread_id="one", now=self.start,
        )
        reply = None
        if state == AskState.ANSWERED:
            reply = self.piece(answer, text="Answer" if answer else "private draft", speaker="guest-c",
                               guest=True, thread="one", status=reply_status)
        self.store.resolve_panel_ask(ask["id"], state, reply_segment_id=reply, decline_reason="private reason",
                                     now=self.start + at + 6)
        return ask["id"]

    async def report(self, actor="editor", **args):
        request = {"tool": "radio_shifts", "arguments": {"action": "report", "shift_id": self.shift["id"], **args}}
        if actor is None:
            out = await self.worker.call("lane_operator", request)
            return out["structuredContent"]["result"]
        request["caller"] = {"kind": "keeper", "name": actor}
        return (await self.worker.call("lane_call", request))["structuredContent"]

    async def test_time_comes_from_started_intervals_and_actual_host_voices(self):
        self.piece(-4, duration=6)
        intro = self.piece(2)
        track = self.piece(7, kind=SegmentKind.TRACK, duration=20)
        self.store.attach_intro(track, intro)
        for n, kind in enumerate(("ad", "campaign", "original", "original")):
            at = 30 + 5 * n
            spot = self.piece(at, kind=SegmentKind.SPOT, speaker="station")
            self.store.record_station_play(self.store.get_segment(spot), kind, None, None)
            if kind == "original":
                self.store.record_interlude(spot, self.start + at + (2 if n == 2 else 5))
        read = self.piece(50, speaker="editor")
        self.store.create_newsroom_item(
            channel="cinema", kind=NewsroomKind.BULLETIN, author="editor", title="Desk", body="private copy",
            status=NewsroomStatus.AIRED, aired_segment_id=read,
        )
        self.piece(None, text="private tomorrow")
        self.piece(0, channel="main", duration=7200)
        self.piece(55, duration=7145, speaker="host-a")
        self.piece(7200)
        version = self.store.db.total_changes
        report = await self.report()
        self.assertEqual(report, await self.report(None))
        self.assertEqual(report, await self.report("host-b"))
        self.assertEqual(self.store.db.total_changes, version)
        self.assertNotIn("private", json.dumps(report))
        self.assertEqual(report["slot"]["show_title"], "Old title")
        self.assertEqual(report["clock"]["unlogged_seconds"], 3)
        self.assertEqual(report["clock"]["longest_gap"]["start"], self.start + 27)
        self.assertEqual(report["presenter_starts"], {"host-a": 1, "host-b": 1})
        self.assertEqual(report["tracks_started"], 1)
        self.assertEqual(report["tracks_with_intro"], 1)
        self.assertEqual(report["station_breaks"], {"ad": 1, "campaign": 1, "original": 2})
        self.assertEqual(report["originals_started"], 1)
        self.assertEqual(report["bulletins_started"], 1)

    async def test_follow_up_uses_first_same_host_line_after_actual_expiry(self):
        self.question(5)
        self.piece(12, channel="main")
        self.piece(13, speaker="host-a")
        self.piece(14, kind=SegmentKind.SPOT, speaker="station")
        follow = self.piece(20)
        self.question(30, state=AskState.DECLINED)
        self.piece(7200)
        report = await self.report()
        first, second = report["exchanges"]
        self.assertEqual(first["question"], "Aired question")
        self.assertEqual(first["outcome"], "expired")
        self.assertEqual(first["next_host_line"]["id"], follow)
        self.assertEqual(first["next_host_line"]["seconds_after_decision"], 9)
        self.assertEqual(second["outcome"], "declined")
        self.assertIsNone(second["next_host_line"])
        self.assertNotIn("private", json.dumps(report))

    async def test_paired_answers_exclude_drafts_interruptions_and_withdrawals(self):
        first = self.question(1, answer=10, state=AskState.ANSWERED)
        self.question(21, state=AskState.ANSWERED)
        self.question(40, answer=50, state=AskState.ANSWERED, reply_status=SegmentStatus.SKIPPED)
        self.question(61, state=AskState.WITHDRAWN)
        page = await self.report(limit=1)
        self.assertEqual(page["questions_started"], 4)
        self.assertEqual(page["answers_started"], 2)
        self.assertEqual(page["exchanges"][0]["ask_id"], first)
        self.assertEqual(page["exchanges"][0]["answer"], "Answer")
        self.assertNotIn("private", json.dumps(page))
        more = await self.report(offset=page["next_offset"])
        self.assertEqual([x["outcome"] for x in more["exchanges"]], ["not_aired", "interrupted", "withdrawn"])
        self.assertTrue(all(x["answer"] is None for x in more["exchanges"]))
        self.assertIsNone(more["next_offset"])

    async def test_only_closed_slots_are_reviewable_and_empty_is_not_success(self):
        self.assertEqual((await self.report())["clock"]["unlogged_seconds"], 7200)
        for actor in ("guest-c", "host-a"):
            self.assertEqual((await self.report(actor))["code"], "forbidden")
        self.now = self.end - 1
        self.assertEqual((await self.report())["code"], "shift_not_over")
