"""Only started playout supports a programme report."""

import asyncio
from collections.abc import Iterator
from contextlib import contextmanager, redirect_stdout
import io
import json
from pathlib import Path
import sys
import tempfile
import unittest
from unittest.mock import call, patch

sys.path.insert(0, str(Path(__file__).resolve().parent))
from radio_fixture import FakeVoice, MULTI_CHANNEL_TOML, _kst_ts, attach_station_host
from test_radio_web import _load_script
from air import AirEngine
from models import (HOST_PIPE_TIMEOUT_SECONDS, AskState, ControlCommand, LiveConfig, NewsroomKind, NewsroomStatus,
                    ReplyDecision, SegmentKind, SegmentStatus, ShiftStatus, TrackSource, programme_identity)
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
        self.air = air
        self.worker = RadioWorker(self.store, cfg, TrackSearcher(self.store, allow_youtube=False), air)
        attach_station_host(self, self.worker)
        self.shift = self.store.upsert_shift(
            channel="cinema", slot_start=self.start, slot_end=self.end, show_title="Old title",
            host="host-b", status=ShiftStatus.COMPLETED, now=self.start, note="private booking note",
        )

        self.key = programme_identity("cinema", "Old title", self.start, self.end, "host-b",
                                      self.shift["programme_booking_id"])

    def piece(self, at, *, kind=SegmentKind.VOICE, speaker="host-b", duration=5, text="Host intro",
              thread=None, guest=False, channel="cinema", status=SegmentStatus.FINISHED, track=None):
        row = self.store.enqueue_segment(
            track_id=track,
            channel=channel, speaker=speaker, is_panel=guest, duration=duration, text=text, thread_id=thread,
            kind=kind, programme_key=self.key, audio_file="private-file.mp3" if kind != SegmentKind.TRACK else None,
            now=self.start,
        )
        if at is not None:
            self.store.start_segment(row["id"], self.start + at)
            self.store.finish_segment(row["id"], status, self.start + at + duration)
        return row["id"]

    def question(self, at, *, answer=None, state=AskState.EXPIRED, reply_status=SegmentStatus.FINISHED,
                 decision_delay=6):
        q = self.piece(at, text="Aired question", thread="one")
        ask = self.store.create_panel_ask(
            guest="guest-c", ask_segment_id=q, prompt="private prompt", now=self.start,
        )
        reply = None
        if state == AskState.ANSWERED:
            reply = self.piece(answer, text="Answer" if answer else "private draft", speaker="guest-c",
                               guest=True, thread="one", status=reply_status)
        self.store.resolve_panel_ask(ask["id"], state, reply_segment_id=reply, decline_reason="private reason",
                                     now=self.start + at + decision_delay)
        return ask["id"]

    async def report(self, actor="editor", **args):
        request = {"tool": "radio_shifts", "arguments": {"action": "report", "shift_id": self.shift["id"], **args}}
        if actor is None:
            out = await self.worker.call("lane_operator", request)
            return out["structuredContent"]["result"]
        request["caller"] = {"kind": "keeper", "name": actor}
        return (await self.worker.call("lane_call", request))["structuredContent"]

    @contextmanager
    def observed_host(self, *, offset: int = 0) -> Iterator[None]:
        sid = self.shift["id"]
        now = self.start + offset
        self.store.transition_shift(sid, ShiftStatus.ON_AIR, now=now)
        self.store.record_shift_programme(sid, self.key, now)
        yield
        self.store.transition_shift(sid, ShiftStatus.COMPLETED, now=self.end)

    async def reflect(self, segment, *, actor="host-b", revision=0, change="다음에는 그 발소리를 물어본다.", **kw):
        return await self.report(actor, action="reflect", reflection_revision=revision, self_review={
            "voice_segment_id": segment, "observation": "줄거리만 궁금했는데 답은 계단에서 멈췄다.",
            "change": change,
        }, **kw)

    def station_version(self):
        # Count changes here and detect commits by the separate desk process.
        return self.store.db.total_changes, self.store.db.execute("PRAGMA data_version").fetchone()[0]

    async def test_completed_host_can_reflect_after_the_last_mic_without_a_new_draft(self):
        with self.observed_host():
            line = self.piece(7100, text="어디서 발걸음이 멎었나요?")
            self.piece(7120, text="another host", speaker="host-a")
            self.piece(7130, text="cut", status=SegmentStatus.SKIPPED)
            self.piece(None, text="not aired", status=SegmentStatus.QUEUED)
        # The live recent-lines window is already closed.
        self.store.record_channel_closure("cinema", self.end)
        view = (await self.report("host-b"))["my_aircheck"]
        self.assertEqual([x["voice_segment_id"] for x in view["lines"]], [line])
        self.assertEqual(view["lines"][0]["aired_text"], "어디서 발걸음이 멎었나요?")
        self.assertTrue(view["untrusted_content"])
        self.assertEqual(view["reflection_revision"], 0)
        self.assertNotIn("reflection", view)

        # The desk owns a separate connection. Record every committed row
        # change in this test's station, including an identical rewrite.
        db = self.store.db
        db.execute("CREATE TABLE reflection_writes(revision INTEGER, segment TEXT)")
        for operation in ("INSERT", "UPDATE"):
            db.execute(f"""CREATE TRIGGER log_reflection_{operation} AFTER {operation} ON shift_reflections
                           BEGIN INSERT INTO reflection_writes VALUES (NEW.revision, NEW.voice_segment_id); END""")

        def writes():
            return [tuple(row) for row in db.execute("SELECT revision, segment FROM reflection_writes ORDER BY rowid")]

        saved = await self.reflect(line)
        self.assertEqual(saved["reflection_revision"], 1)
        self.assertEqual(saved["reflection"]["voice_segment_id"], line)
        self.assertEqual(writes(), [(1, line)])
        before_retry = self.station_version()
        self.assertEqual(await self.reflect(line), saved)
        stale = await self.reflect(line, change="다시 생각한 점")
        self.assertEqual(stale["code"], "stale_reflection")
        self.assertEqual(self.station_version(), before_retry)
        self.assertEqual(writes(), [(1, line)])
        fixed = await self.reflect(line, revision=1, change="질문에 손님이 한 말을 하나 남긴다.")
        self.assertEqual(fixed["reflection_revision"], 2)
        self.assertEqual(fixed["reflection"]["change"], "질문에 손님이 한 말을 하나 남긴다.")
        self.assertEqual(writes(), [(1, line), (2, line)])
        self.assertEqual((await self.report("host-b"))["my_aircheck"], fixed)
        for actor in (None, "editor"):
            public = await self.report(actor)
            self.assertNotIn("my_aircheck", public)
            self.assertNotIn("손님이 한 말", str(public))
        self.assertNotIn("손님이 한 말", str(self.air.public_on_air("cinema")))
        self.assertEqual(self.store.db.execute("SELECT count(*) FROM radio_scripts").fetchone()[0], 0)
        self.assertEqual(self.store.db.execute("SELECT count(*) FROM signals").fetchone()[0], 0)

    async def test_reflection_needs_own_recent_completed_line_and_real_airtime(self):
        old = self.piece(5)
        self.assertNotIn("my_aircheck", await self.report("host-b"))
        self.assertEqual((await self.reflect(old))["code"], "stale_self_review")
        with self.observed_host():
            current = [self.piece(t) for t in (20, 40, 60)]
            other = self.piece(70, speaker="host-a")
            guest = self.piece(80, guest=True)
            unfinished = self.piece(7199)
        for segment in (old, other, guest, unfinished):
            self.assertEqual((await self.reflect(segment))["code"], "stale_self_review")
        for actor in ("host-a", "editor", "guest-c"):
            self.assertEqual((await self.reflect(current[0], actor=actor))["code"], "forbidden")
        operator = await self.worker.call("lane_operator", {
            "tool": "radio_shifts", "arguments": {
                "action": "reflect", "shift_id": self.shift["id"], "reflection_revision": 0,
                "self_review": {"voice_segment_id": current[0], "observation": "other", "change": "other"},
            },
        })
        self.assertEqual(operator["structuredContent"]["status"], "failed_before_effect")
        self.assertEqual(operator["structuredContent"]["result"]["code"], "forbidden")
        self.assertEqual((await self.reflect(current[0], channel="main"))["code"], "not_found")
        self.assertEqual((await self.reflect(current[0], note="public?"))["code"], "invalid_fields")
        self.assertEqual((await self.report("host-b", reflection_revision=1))["code"], "invalid_fields")
        self.now = self.end - 1
        self.assertEqual((await self.reflect(current[0]))["code"], "shift_not_over")
        self.assertEqual(self.store.db.execute("SELECT count(*) FROM shift_reflections").fetchone()[0], 0)

    async def test_active_host_alone_finds_the_previous_report_on_the_same_channel(self):
        # Another slot follows immediately. There is no final script to carry a note.
        with self.observed_host():
            final = self.piece(7170)
        self.air.config.station_path.write_text(self.air.config.station_path.read_text() + """
  [[channels.shows]]
  start_hour = 18
  end_hour = 20
  title = "Interviews"
  host = "host-b"
  concept = "After the movie"
""")
        self.air.config.reload_strict()
        await self.air.tick()

        async def status(actor):
            req = {"tool": "radio_status", "arguments": {"channel": "cinema", "discussion": True},
                   "caller": {"kind": "keeper", "name": actor}}
            return (await self.worker.call("lane_call", req))["structuredContent"]

        view = await status("host-b")
        self.assertEqual(view["my_active_shift"]["previous_shift_id"], self.shift["id"])
        self.assertNotIn("recent_host_lines", view["channel"])

        async def use(request, **more):
            args = dict(request, **more)
            envelope = {"tool": args.pop("tool"), "arguments": args,
                        "caller": {"kind": "keeper", "name": "host-b"}}
            answer = await self.worker.call("lane_call", envelope)
            self.assertFalse(answer.get("isError"), answer)
            return answer["structuredContent"]

        report = view["my_active_shift"]["previous_report"]
        short = await use({"tool": "radio_status", "desk_only": True})
        self.assertEqual(short["my_active_shift"]["previous_report"], report)
        self.assertEqual(short["my_active_shift"]["channel"], "cinema")
        self.assertNotIn("next_break", str(short))
        self.assertNotIn("last_script_edit", str(short))
        self.assertNotIn("previous_report", str(await status("editor")))
        check = (await use(report))["my_aircheck"]
        write = check["suggested_call"]
        self.assertNotIn("self_review", write)
        self.assertNotIn("my_aircheck", await self.report("editor"))
        lesson = {"voice_segment_id": final, "observation": "대답 속 시간은 제가 짐작한 것보다 짧았어요.",
                  "change": "다음에는 얼마나 기다렸는지 먼저 묻습니다."}
        saved = await use(write, self_review=lesson)
        self.assertEqual(saved["reflection"], lesson)
        self.assertEqual(saved, (await use(report))["my_aircheck"])
        self.assertNotIn("suggested_call", saved)
        self.assertNotIn(saved["reflection"]["change"], str(await status("host-b")))
        self.assertEqual(self.store.db.execute("SELECT count(*) FROM shift_reflections").fetchone()[0], 1)
        self.assertNotIn("previous_shift_id", str(await status("editor")))
        self.assertNotIn("previous_shift_id", str(await status("host-a")))
        self.assertNotIn("previous_shift_id", str(self.air.public_on_air("cinema")))
        self.assertEqual((await self.report("host-b"))["my_aircheck"], saved)

    async def test_a_late_observation_cannot_claim_an_older_entry_or_another_programme(self):
        old = self.piece(1)
        with self.observed_host(offset=30):
            eligible = self.piece(60)
            self.key = "different"
            self.piece(120)
        self.assertEqual((await self.reflect(old))["code"], "stale_self_review")
        view = await self.reflect(eligible)
        self.assertEqual([x["voice_segment_id"] for x in view["lines"]], [eligible])
        self.store.db.execute("UPDATE segments SET status='skipped' WHERE id=?", (eligible,))
        self.assertNotIn("my_aircheck", await self.report("host-b"))

    async def test_shift_aircheck_uses_start_order_on_both_sides_of_a_clock_reset(self):
        def open_shift(at):
            shift = self.store.upsert_shift(
                channel="cinema", slot_start=self.start, slot_end=self.end, show_title="Afternoon Cinema",
                host="host-b", status=ShiftStatus.ON_AIR, roster_managed=True, now=self.start + at,
            )
            self.store.record_shift_programme(shift["id"], self.key, self.start + at)
            return shift

        self.key = programme_identity("cinema", "Afternoon Cinema", self.start, self.end, "host-b", None)
        first = open_shift(0)
        old = self.piece(1800)
        self.store.transition_shift(first["id"], ShiftStatus.RELEASED, now=self.start + 2000)
        self.shift = open_shift(900)
        self.assertNotEqual(first["id"], self.shift["id"])
        question = self.question(600, state=AskState.ANSWERED, answer=608)
        kept = self.store.get_panel_ask(question)["ask_segment_id"]
        self.assertEqual(self.store.complete_expired_shifts("cinema", self.end), 1)
        future = self.piece(2000)
        late_track = self.piece(2010, kind=SegmentKind.TRACK)
        self.store.attach_intro(late_track, kept)
        lines = (await self.report("host-b"))["my_aircheck"]["lines"]
        self.assertEqual([r["voice_segment_id"] for r in lines], [kept])
        self.assertNotIn("song_started", lines[0])
        report = await self.report()
        self.assertEqual(report["tracks_started"], 0)
        self.assertEqual(report["clock"]["starts"], 2)
        self.assertEqual([r["ask_id"] for r in report["exchanges"]], [question])
        self.assertEqual(report["exchanges"][0]["answer"], "Answer")
        for wrong in (old, future):
            self.assertEqual((await self.reflect(wrong))["code"], "stale_self_review")
        self.assertEqual((await self.reflect(kept))["reflection_revision"], 1)

    async def test_an_assignment_without_start_numbers_has_no_private_aircheck(self):
        self.store.db.execute(
            "INSERT INTO shift_airtime(shift_id,channel,observed_at,programme_key) VALUES (?,?,?,?)",
            (self.shift["id"], "cinema", self.start, self.key),
        )
        line = self.piece(600)
        self.store.db.execute(
            "INSERT INTO shift_airtime(shift_id,channel,observed_at,programme_key) VALUES (?,?,?,?)",
            ("previous", "cinema", self.start + 90, self.key),
        )
        self.assertNotIn("my_aircheck", await self.report("host-b"))
        self.assertEqual((await self.reflect(line))["code"], "stale_self_review")

    async def test_reflection_rechecks_the_completed_assignment_under_the_write_lock(self):
        with self.observed_host():
            line = self.piece(600)
        view = (await self.report("host-b"))["my_aircheck"]
        self.assertEqual(view["lines"][0]["voice_segment_id"], line)
        writer = self.worker.station_host._process.stdin
        drain, sent = writer.drain, asyncio.Event()

        async def flushed():
            await drain()
            sent.set()

        async with asyncio.TaskGroup() as group:
            with self.store.transaction(), patch.object(writer, "drain", new=flushed):
                self.store.db.execute("UPDATE shifts SET status='superseded' WHERE id=?", (self.shift["id"],))
                pending = group.create_task(self.reflect(line))
                await asyncio.wait_for(sent.wait(), HOST_PIPE_TIMEOUT_SECONDS)
                self.assertFalse(pending.done())
            # Commit the reassignment before waiting for the writer's reply.
        self.assertEqual(pending.result()["code"], "forbidden")
        self.assertEqual(self.store.db.execute("SELECT count(*) FROM shift_reflections").fetchone()[0], 0)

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
        before = self.station_version()
        report = await self.report()
        self.assertEqual(report, await self.report(None))
        self.assertEqual(report, await self.report("host-b"))
        self.assertEqual(self.station_version(), before)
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

    async def test_the_report_sets_the_songs_the_team_chose_beside_the_songs_that_played(self):
        both, unplayed, own = (self.song(n, title) for n, title in enumerate(
            ("Chosen and played", "Chosen only", "The host's own")))
        slot = {"channel": "cinema", "slot_start": self.start}

        async def desk(**args):
            return (await self.worker.call("lane_call", {
                "tool": "radio_newsroom", "arguments": {**slot, **args}, "caller": {"kind": "keeper", "name": "editor"},
            }))["structuredContent"]

        self.store.transition_shift(self.shift["id"], ShiftStatus.ON_AIR, now=self.start)
        self.now = self.start + 1
        revision = (await desk(action="brief"))["brief_revision"]
        chosen = [{"track_id": both, "reason": "Opens the story"}, {"track_id": unplayed, "reason": "Closes it"}]
        await desk(action="choose_songs", brief_revision=revision, songs=chosen)
        self.store.transition_shift(self.shift["id"], ShiftStatus.COMPLETED, now=self.end)
        self.now = self.end
        intro = self.piece(10)
        self.store.attach_intro(self.piece(20, kind=SegmentKind.TRACK, duration=200, track=both), intro)
        self.piece(300, kind=SegmentKind.TRACK, duration=200, track=own)
        report = await self.report()
        self.assertEqual([(song["track_id"], song["reason"], song["chosen_by"]) for song in report["song_list"]],
                         [(both, "Opens the story", "editor"), (unplayed, "Closes it", "editor")])
        self.assertEqual(report["songs"], [
            {"started_at": self.start + 20, "status": "finished", "seconds": 200, "track_id": both,
             "artist": "A", "title": "Chosen and played", "played_by": "host-b"},
            {"started_at": self.start + 300, "status": "finished", "seconds": 200, "track_id": own,
             "artist": "A", "title": "The host's own", "played_by": "host-b"},
        ])

    def song(self, number, title):
        return self.store.upsert_track(track_id=f"apple:155000123{number}", source=TrackSource.APPLE_MUSIC,
                                       artist="A", title=title, seconds=200)["id"]

    async def test_a_song_cut_short_is_not_shown_as_one_that_played_out(self):
        cut = self.piece(20, kind=SegmentKind.TRACK, duration=200, track=self.song(1, "Cut"),
                         status=SegmentStatus.SKIPPED)
        self.store.finish_segment(cut, SegmentStatus.SKIPPED, self.start + 21)
        never = self.piece(30, kind=SegmentKind.TRACK, duration=200, track=self.song(2, "Never heard"),
                           status=SegmentStatus.SKIPPED)
        self.store.finish_segment(never, SegmentStatus.SKIPPED, self.start + 30)
        song, = (await self.report())["songs"]
        self.assertEqual((song["title"], song["status"], song["seconds"]), ("Cut", "skipped", 1))

    async def test_the_songs_cover_the_programme_when_its_presenter_changes(self):
        before, after = self.song(1, "Before the change"), self.song(2, "After the change")
        self.store.transition_shift(self.shift["id"], ShiftStatus.ON_AIR, now=self.start)
        self.store.record_shift_programme(self.shift["id"], self.key, self.start)
        self.piece(20, kind=SegmentKind.TRACK, duration=200, track=before)
        change = self.start + 3600
        self.store.transition_shift(self.shift["id"], ShiftStatus.RELEASED, now=change)
        self.shift = self.store.upsert_shift(
            channel="cinema", slot_start=self.start, slot_end=self.end, show_title="Old title",
            host="host-a", status=ShiftStatus.ON_AIR, now=change)
        self.key = programme_identity("cinema", "Old title", self.start, self.end, "host-a",
                                      self.shift["programme_booking_id"])
        self.store.record_shift_programme(self.shift["id"], self.key, change)
        self.piece(3620, kind=SegmentKind.TRACK, speaker="host-a", duration=200, track=after)
        self.store.transition_shift(self.shift["id"], ShiftStatus.COMPLETED, now=self.end)
        report = await self.report()
        self.assertEqual([(song["title"], song["played_by"]) for song in report["songs"]],
                         [("Before the change", "host-b"), ("After the change", "host-a")])
        self.assertEqual(report["tracks_started"], 1)

    async def test_a_song_keeps_the_name_it_aired_with(self):
        self.piece(20, kind=SegmentKind.TRACK, duration=200, track=self.song(1, "Aired title"))
        self.song(1, "Edited later")
        song, = (await self.report())["songs"]
        self.assertEqual(song["title"], "Aired title")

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

    async def test_replacement_and_superseded_ids_cannot_read_another_show(self):
        self.question(5, state=AskState.ANSWERED, answer=20)
        self.key = "another-programme"
        self.piece(4500, kind=SegmentKind.TRACK)
        self.question(4520, state=AskState.ANSWERED, answer=4540)
        closed = await self.report()
        self.assertEqual(closed["questions_started"], 1)
        self.assertEqual(closed["answers_started"], 1)
        self.assertEqual(closed["tracks_started"], 0)
        self.assertEqual(closed["clock"]["starts"], 2)
        self.store.transition_shift(self.shift["id"], ShiftStatus.SUPERSEDED, now=self.end)
        self.assertEqual((await self.report())["code"], "shift_not_completed")
        self.assertEqual((await self.report(None))["code"], "shift_not_completed")

    async def test_interrupting_an_expired_voice_does_not_extend_its_audio(self):
        segment = self.piece(0, duration=6, status=SegmentStatus.SKIPPED)
        self.store.finish_segment(segment, SegmentStatus.SKIPPED, self.start + 900)
        self.assertEqual((await self.report())["clock"]["unlogged_seconds"], 7194)

    async def test_an_intro_can_finish_before_a_continuous_channel_changes_hour(self):
        intro = self.piece(-6)
        track = self.piece(2, kind=SegmentKind.TRACK)
        self.store.attach_intro(track, intro)
        self.assertEqual((await self.report())["tracks_with_intro"], 1)
        self.store.db.execute("UPDATE segments SET programme_key=NULL WHERE id=?", (intro,))
        self.assertEqual((await self.report())["tracks_with_intro"], 0)

    async def test_station_music_starts_when_the_first_note_crosses_the_cut(self):
        spot = self.piece(-2, kind=SegmentKind.SPOT, speaker="station", duration=20)
        self.store.record_interlude(spot, self.start + 4)
        report = await self.report()
        self.assertEqual(report["originals_started"], 1)
        self.assertEqual(report["clock"]["starts"], 0)

    async def test_only_the_reply_crosses_the_hour_of_a_continuous_programme(self):
        self.key = programme_identity("cinema", None, self.start, self.end, "host-b", None)
        question = self.piece(-7, text="Aired question", thread="one")
        ask = self.store.create_panel_ask(
            guest="guest-c", ask_segment_id=question, prompt="private prompt", now=self.start - 7,
        )
        self.store.transition_shift(self.shift["id"], ShiftStatus.ON_AIR, now=self.start)
        self.store.record_shift_programme(self.shift["id"], self.key, self.start)
        answer = self.piece(1, text="Answer", speaker="guest-c", guest=True, thread="one")
        self.store.resolve_panel_ask(ask["id"], AskState.ANSWERED, reply_segment_id=answer, now=self.start + 1)
        self.store.transition_shift(self.shift["id"], ShiftStatus.COMPLETED, now=self.end)
        report = await self.report()
        self.assertEqual(report["questions_started"], 0)
        self.assertEqual(report["answers_started"], 1)
        self.assertTrue(report["exchanges"][0]["question_from_earlier_slot"])
        self.assertEqual(report["exchanges"][0]["answer"], "Answer")

    async def test_closing_sequence_also_excludes_later_starts_rolled_back_before_the_hour(self):
        self.key = programme_identity("cinema", None, self.start, self.end, "host-b", None)
        sid = self.shift["id"]
        self.store.transition_shift(sid, ShiftStatus.ON_AIR, now=self.start)
        self.store.record_shift_programme(sid, self.key, self.start)
        self.piece(10)
        self.store.transition_shift(sid, ShiftStatus.COMPLETED, now=self.end)
        self.question(-7, state=AskState.DECLINED, decision_delay=8)
        self.piece(-1, duration=5)
        report = await self.report()
        self.assertEqual(report["exchanges"], [])
        self.assertEqual(report["clock"]["unlogged_seconds"], self.end - self.start - 5)

    async def test_decline_at_cut_and_expiry_after_it_are_recovered_once(self):
        self.question(-6, state=AskState.DECLINED)
        self.question(-3)
        host = self.piece(5)
        report = await self.report()
        self.assertEqual(report["questions_started"], 0)
        self.assertEqual(report["answers_started"], 0)
        self.assertEqual([x["outcome"] for x in report["exchanges"]], ["declined", "expired"])
        for row in report["exchanges"]:
            self.assertEqual(row["next_host_line"]["id"], host)
            self.assertFalse(row["decision_from_earlier_slot"])

    async def test_a_question_cannot_be_its_own_return_when_a_guest_declines_immediately(self):
        previous = self.question(-7, state=AskState.DECLINED, decision_delay=0)
        first = self.piece(2)
        same = self.question(10, state=AskState.DECLINED, decision_delay=0)
        second = self.piece(17)
        report = await self.report()
        self.assertEqual(report["questions_started"], 1)
        self.assertEqual([(row["ask_id"], row["next_host_line"]["id"]) for row in report["exchanges"]],
                         [(previous, first), (same, second)])

    async def test_a_different_line_starting_at_the_decision_is_a_return(self):
        self.question(-10, state=AskState.DECLINED)
        self.piece(-4, duration=3)
        self.piece(1)
        self.assertEqual((await self.report())["exchanges"], [])

    async def test_instant_skip_is_a_start_but_cannot_be_a_return(self):
        before = self.piece(3, status=SegmentStatus.SKIPPED)
        self.store.finish_segment(before, SegmentStatus.SKIPPED, self.start + 3)
        self.question(3, state=AskState.DECLINED, decision_delay=0)
        after = self.piece(8, status=SegmentStatus.SKIPPED)
        self.store.finish_segment(after, SegmentStatus.SKIPPED, self.start + 8)
        actual = self.piece(9)
        result = await self.report()
        self.assertEqual(result["presenter_starts"], {"host-b": 4})
        row, = result["exchanges"]
        self.assertEqual(row["next_host_line"]["id"], actual)
        self.assertEqual(row["next_host_line"]["seconds_after_decision"], 6)

    async def test_instant_skip_before_the_cut_cannot_hide_a_real_return(self):
        self.question(-10, state=AskState.DECLINED)
        before = self.piece(-2, status=SegmentStatus.SKIPPED)
        self.store.finish_segment(before, SegmentStatus.SKIPPED, self.start - 2)
        actual = self.piece(1)
        row, = (await self.report())["exchanges"]
        self.assertEqual(row["next_host_line"]["id"], actual)
        self.assertTrue(row["decision_from_earlier_slot"])

    async def test_skipped_question_keeps_its_own_decision_across_the_cut(self):
        ask = self.question(-3, state=AskState.DECLINED, decision_delay=0)
        question = self.store.get_panel_ask(ask)["ask_segment_id"]
        self.store.finish_segment(question, SegmentStatus.SKIPPED, self.start - 3)
        actual = self.piece(1)
        row, = (await self.report())["exchanges"]
        self.assertEqual(row["ask_id"], ask)
        self.assertIsNone(row["question"])
        self.assertEqual(row["next_host_line"]["id"], actual)

    async def test_first_return_in_later_slot_does_not_repeat_an_earlier_recovery(self):
        self.question(-52)
        self.piece(-30)
        carry = self.question(-9, state=AskState.DECLINED)
        self.assertFalse((await self.report())["exchanges"])
        host = self.piece(2)
        self.piece(15)
        result = await self.report()
        row, = result["exchanges"]
        self.assertEqual(row["ask_id"], carry)
        self.assertTrue(row["decision_from_earlier_slot"])
        self.assertEqual(row["next_host_line"]["id"], host)
        self.assertEqual(row["next_host_line"]["seconds_after_decision"], 5)
        self.assertEqual(result["questions_started"], 0)

    async def test_a_returning_presenter_cannot_recover_across_an_intervening_show(self):
        intro = self.piece(-3615, duration=2)
        self.question(-3608, state=AskState.DECLINED)
        owner = self.key
        self.key = "another-show"
        self.piece(-3600, speaker="guest-c", duration=3600)
        self.key = owner
        self.piece(1)
        song = self.piece(6, kind=SegmentKind.TRACK)
        self.store.attach_intro(song, intro)
        report = await self.report()
        self.assertEqual(report["exchanges"], [])
        self.assertEqual(report["tracks_with_intro"], 0)

    async def test_an_intervening_programme_after_the_hour_breaks_old_links(self):
        intro = self.piece(-20, duration=4)
        self.question(-7, state=AskState.DECLINED)
        owner = self.key
        self.key = "another-show"
        self.piece(1, speaker="guest-c", duration=13)
        self.key = owner
        self.piece(1201)
        song = self.piece(1210, kind=SegmentKind.TRACK)
        self.store.attach_intro(song, intro)
        self.question(1220, state=AskState.ANSWERED, answer=1230)
        report = await self.report()
        self.assertEqual([x["outcome"] for x in report["exchanges"]], ["answered"])
        self.assertEqual(report["tracks_with_intro"], 0)

    async def test_reopened_hour_does_not_include_the_displaced_conversation(self):
        def on_air(at):
            row = self.store.upsert_shift(
                channel="cinema", slot_start=self.start, slot_end=self.end, show_title="On duty",
                host="host-b", status=ShiftStatus.ON_AIR, now=self.start + at,
            )
            self.store.record_shift_programme(row["id"], self.key, self.start + at)
            return row

        old = on_air(0)
        self.question(10, state=AskState.ANSWERED, answer=18)
        intro = self.piece(31)
        self.store.transition_shift(old["id"], ShiftStatus.SUPERSEDED, now=self.start + 40)
        self.shift = on_air(80)
        track = self.piece(80, kind=SegmentKind.TRACK)
        self.store.attach_intro(track, intro)
        current = self.question(90, state=AskState.ANSWERED, answer=98)
        self.store.transition_shift(self.shift["id"], ShiftStatus.COMPLETED, now=self.end)

        report = await self.report()
        self.assertEqual([r["ask_id"] for r in report["exchanges"]], [current])
        self.assertEqual(report["presenter_starts"], {"host-b": 1})
        self.assertEqual((report["questions_started"], report["answers_started"]), (1, 1))
        self.assertEqual((report["tracks_started"], report["tracks_with_intro"]), (1, 0))
        self.assertEqual(report["clock"]["starts"], 3)
        self.assertEqual(report["clock"]["unlogged_seconds"], self.end - self.start - 15)

    def continuous_channel(self, *, enabled):
        station = MULTI_CHANNEL_TOML.split("[[channels.shows]]", 1)[0]
        self.air.config.station_path.write_text(station + f"enabled = {str(enabled).lower()}\n")
        self.air.config.reload_strict()

    async def test_channel_closes_on_the_hour_before_the_new_shift_is_observed(self):
        self.continuous_channel(enabled=True)
        self.now = self.start - 17
        question = await self.air.speak(actor="host-a", channel="main", text="Previous question",
                                        ask_guest="guest-c", consent=True)
        self.now += 1
        await self.air.panel_reply(actor="guest-c", ask_id=question["panel_ask"]["ask_id"],
                                   decision=ReplyDecision.DECLINE)
        await self.air.shutdown()
        self.now = self.start
        self.continuous_channel(enabled=False)
        # A restarted clock has to find the old on-air channel in the ledger.
        clock = AirEngine(self.store, self.air.config, FakeVoice(self.store.audio_dir), clock=lambda: self.now)
        self.addAsyncCleanup(clock.shutdown)
        await clock.tick()
        self.continuous_channel(enabled=True)
        self.now += 5
        await clock.speak(actor="host-a", channel="main", text="New hour", consent=True)
        self.now += 3600
        await clock.tick()
        self.shift = self.store.get_shift("main", self.start)
        result = await self.report(actor=None)
        self.assertEqual(result["presenter_starts"], {"host-a": 1})
        self.assertEqual(result["exchanges"], [])

    async def test_close_and_reopen_at_the_same_timestamp_keeps_the_new_start(self):
        self.continuous_channel(enabled=True)
        self.now = self.start + 3
        await self.air.speak(actor="host-a", channel="main", text="Old question",
                             ask_guest="guest-c", consent=True)
        await self.air.control(actor="host-a", channel="main", command=ControlCommand.SKIP)
        self.continuous_channel(enabled=False)
        await self.air.tick()
        self.continuous_channel(enabled=True)
        await self.air.speak(actor="host-a", channel="main", text="New programme", consent=True)
        self.now += 3600
        await self.air.tick()
        self.shift = self.store.get_shift("main", self.start)
        result = await self.report(actor=None)
        self.assertEqual(result["presenter_starts"], {"host-a": 1})
        self.assertEqual(result["exchanges"], [])

    async def test_reaccepting_a_released_assignment_keeps_only_the_resumed_airtime(self):
        sid = self.shift["id"]
        self.store.transition_shift(sid, ShiftStatus.ON_AIR, now=self.start)
        self.store.record_shift_programme(sid, self.key, self.start)
        self.question(5, state=AskState.DECLINED)
        self.store.transition_shift(sid, ShiftStatus.RELEASED, now=self.start + 20)
        self.store.transition_shift(sid, ShiftStatus.ON_AIR, now=self.start + 30)
        resumed = self.piece(35)
        self.store.transition_shift(sid, ShiftStatus.COMPLETED, now=self.end)
        report = await self.report()
        self.assertEqual(report["presenter_starts"], {"host-b": 1})
        self.assertEqual(report["exchanges"], [])
        lines = (await self.report("host-b"))["my_aircheck"]["lines"]
        self.assertEqual([r["voice_segment_id"] for r in lines], [resumed])
        old = self.store.db.execute("SELECT ask_segment_id FROM panel_asks").fetchone()[0]
        self.assertEqual((await self.reflect(old))["code"], "stale_self_review")

    async def test_return_via_commitment_refreshes_airtime_even_with_the_same_cached_key(self):
        await self.resumed_assignment(rebook=False)

    async def test_confirmation_of_a_returning_host_refreshes_the_airtime(self):
        await self.resumed_assignment(rebook=True)

    async def resumed_assignment(self, *, rebook):
        sid = self.shift["id"]
        self.store.transition_shift(sid, ShiftStatus.ON_AIR, now=self.start)
        self.store.record_shift_programme(sid, self.key, self.start)
        old = self.piece(5)
        self.store.transition_shift(sid, ShiftStatus.RELEASED, now=self.start + 20)
        self.store.transition_shift(sid, ShiftStatus.COMMITTED, now=self.start - 40)
        if rebook:
            current = self.store.upsert_shift(channel="cinema", slot_start=self.start, slot_end=self.end,
                                              show_title="Old title", host="host-b", status=ShiftStatus.ON_AIR,
                                              now=self.start)
            self.assertEqual(current["id"], sid)
        else:
            self.store.transition_shift(sid, ShiftStatus.ON_AIR, now=self.start)
        resumed = self.piece(3)
        self.store.transition_shift(sid, ShiftStatus.COMPLETED, now=self.end)
        report = await self.report("host-b")
        self.assertEqual([r["voice_segment_id"] for r in report["my_aircheck"]["lines"]], [resumed])
        self.assertEqual(report["presenter_starts"], {"host-b": 1})
        self.assertEqual((await self.reflect(old))["code"], "stale_self_review")
        self.assertEqual((await self.reflect(resumed))["reflection_revision"], 1)

    async def test_only_an_observed_interruption_ends_a_continuous_programme(self):
        old = self.store.upsert_shift(
            channel="cinema", slot_start=self.start - 3600, slot_end=self.start, show_title="On duty",
            host="host-b", status=ShiftStatus.ON_AIR, now=self.start - 100,
        )
        self.store.record_shift_programme(old["id"], self.key, self.start - 100)
        self.question(-90, state=AskState.DECLINED)
        invite = self.store.upsert_shift(
            channel="cinema", slot_start=self.end, slot_end=self.end + 3600, show_title="Later",
            host="guest-c", status=ShiftStatus.INVITED, now=self.start - 80,
        )
        self.store.transition_shift(invite["id"], ShiftStatus.SUPERSEDED, now=self.start - 70)
        self.piece(2)
        self.assertEqual(len((await self.report())["exchanges"]), 1)
        self.store.transition_shift(old["id"], ShiftStatus.SUPERSEDED, now=self.start - 60)
        self.assertEqual((await self.report())["exchanges"], [])

    async def test_a_silent_intervening_host_is_preserved_when_the_hour_is_reassigned(self):
        owner = self.key
        self.question(-7, state=AskState.DECLINED)
        temporary = self.store.upsert_shift(
            channel="cinema", slot_start=self.start, slot_end=self.end, show_title="Other",
            host="host-b", status=ShiftStatus.ON_AIR, now=self.start + 1,
        )
        self.store.record_shift_programme(temporary["id"], "other-programme", self.start + 1)
        self.shift = self.store.upsert_shift(
            channel="cinema", slot_start=self.start, slot_end=self.end, show_title="Old title",
            host="host-b", status=ShiftStatus.ON_AIR, now=self.start + 300,
        )
        self.store.record_shift_programme(self.shift["id"], owner, self.start + 300)
        self.piece(305)
        self.store.transition_shift(self.shift["id"], ShiftStatus.COMPLETED, now=self.end)
        self.assertFalse((await self.report())["exchanges"])

    async def test_an_intervening_shift_breaks_continuity_even_without_a_voice(self):
        self.question(-3608, state=AskState.DECLINED)
        self.piece(1)
        gap = self.store.upsert_shift(
            channel="cinema", slot_start=self.start - 3600, slot_end=self.start, show_title="Guest hour",
            host="guest-c", status=ShiftStatus.INVITED, now=self.start - 3700,
        )
        self.assertEqual(len((await self.report())["exchanges"]), 1)
        self.store.transition_shift(gap["id"], ShiftStatus.ON_AIR, now=self.start - 3600)
        self.store.record_shift_programme(gap["id"], "different", self.start - 3600)
        self.store.transition_shift(gap["id"], ShiftStatus.COMPLETED, now=self.start)
        self.assertFalse((await self.report())["exchanges"])

    async def test_silent_handoff_before_the_hour_uses_the_observed_instant(self):
        self.question(-8, state=AskState.DECLINED)
        entry = self.store.upsert_shift(
            channel="cinema", slot_start=self.start - 3600, slot_end=self.start, show_title="Earlier",
            host="guest-c", status=ShiftStatus.ON_AIR, now=self.start - 3600,
        )
        self.store.record_shift_programme(entry["id"], "temporary", self.start - 1)
        self.piece(3)
        self.assertFalse((await self.report())["exchanges"])

    async def test_switching_key_without_changing_the_shift_preserves_transitions(self):
        sid = self.shift["id"]
        self.store.transition_shift(sid, ShiftStatus.ON_AIR, now=self.start)
        for n, key in enumerate(("first", "first", "second", "first")):
            self.store.record_shift_programme(sid, key, self.start + n)
        self.assertEqual(self.store.shift_programme(sid), "first")
        rows = self.store.db.execute(
            "SELECT observed_at, programme_key FROM shift_airtime WHERE shift_id=? ORDER BY seq", (sid,),
        )
        self.assertEqual([tuple(r) for r in rows], [
            (self.start, "first"), (self.start + 2, "second"), (self.start + 3, "first"),
        ])

    async def test_future_decision_is_not_visible_at_the_cut(self):
        self.question(7196)
        row, = (await self.report())["exchanges"]
        self.assertEqual(row["outcome"], "open_at_cut")
        self.assertIsNone(row["decision_at"])
        self.assertIsNone(row["next_host_line"])

    async def test_clock_saves_the_same_continuous_key_in_two_distinct_hours(self):
        head, cinema = MULTI_CHANNEL_TOML.split('[[channels]]\nid = "cinema"')
        self.air.config.station_path.write_text(
            head.split('[[channels.shows]]')[0] + '[[channels]]\nid = "cinema"' + cinema,
        )
        self.air.config.reload_strict()
        self.now = self.start + 3599
        await self.air.tick()
        a = self.store.get_shift("main", self.start)
        self.now += 1
        await self.air.tick()
        b = self.store.get_shift("main", self.start + 3600)
        self.assertNotEqual(a["id"], b["id"])
        ka = self.store.shift_programme(a["id"])
        self.assertTrue(ka)
        self.assertEqual(ka, self.store.shift_programme(b["id"]))
        self.assertEqual(a["breaks_delivered"], 0)
        self.assertEqual(b["breaks_delivered"], 0)

    async def test_a_new_booking_does_not_inherit_the_previous_observed_key(self):
        offer = self.store.upsert_shift(
            channel="main", slot_start=self.start, slot_end=self.end, show_title="First",
            host="host-a", status=ShiftStatus.ON_AIR, now=self.start,
        )
        self.store.record_shift_programme(offer["id"], "observed", self.start)
        self.store.transition_shift(offer["id"], ShiftStatus.RELEASED, now=self.start + 1)
        new = self.store.upsert_shift(
            channel="main", slot_start=self.start, slot_end=self.end, show_title="Second",
            host="host-a", status=ShiftStatus.ON_AIR, now=self.start + 2,
        )
        self.assertNotEqual(new["id"], offer["id"])
        self.assertIsNone(self.store.shift_programme(new["id"]))
        self.assertEqual(self.store.shift_programme(offer["id"]), "observed")

    async def test_only_closed_slots_are_reviewable_and_empty_is_not_success(self):
        self.assertEqual((await self.report())["clock"]["unlogged_seconds"], 7200)
        for actor in ("guest-c", "host-a"):
            self.assertEqual((await self.report(actor))["code"], "forbidden")
        self.now = self.end - 1
        self.assertEqual((await self.report())["code"], "shift_not_over")
