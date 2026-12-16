"""Listener order under a fixed clock, slow production and station fill."""

import asyncio
from pathlib import Path
import sys
import tempfile
import unittest
from unittest.mock import AsyncMock, patch

sys.path.insert(0, str(Path(__file__).resolve().parent))
from test_radio_addon import FakeVoice, MULTI_CHANNEL_TOML, _kst_ts
from air import AirEngine
from models import ControlCommand, LiveConfig, ReplyDecision, SegmentKind, SegmentStatus, TrackSource
from store import RadioStore


class PlayoutTests(unittest.IsolatedAsyncioTestCase):
    async def asyncSetUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        root = Path(tmp.name)
        cfg = root / "station.toml"
        cfg.write_text(MULTI_CHANNEL_TOML, encoding="utf-8")
        cfg.chmod(0o600)
        self.now = _kst_ts(16, 15)
        self.store = RadioStore(root / "state")
        self.addCleanup(self.store.close)
        self.voice = FakeVoice(self.store.audio_dir)
        self.air = AirEngine(self.store, LiveConfig(root), self.voice, clock=lambda: self.now)
        self.addAsyncCleanup(self.air.shutdown)
        self.first, self.second = [
            self.store.upsert_track(
                track_id=key, source=TrackSource.YOUTUBE, artist="DJ", title=name, seconds=120,
            )["id"] for key, name in (("AAAAAAAAAAA", "하나"), ("BBBBBBBBBBB", "둘"))
        ]

    async def test_rapid_intros_keep_their_tracks_in_preview_and_on_air(self):
        pairs = [
            await self.air.speak(actor="host-a", text="다음 곡은 {song}입니다.", track_id=tid, consent=True)
            for tid in (self.first, self.second)
        ]
        expected = [p[k]["id"] for p in pairs for k in ("voice_segment", "track_segment")]
        while expected:
            info = self.air.public_on_air("main")
            self.assertEqual(info["playing"]["id"], expected.pop(0))
            self.assertEqual([s["id"] for s in info["up_next"]], expected)
            self.now = info["playing"]["ends_at"]
            await self.air.tick()

    async def test_an_expired_question_can_finish_locally_before_the_station_tick(self):
        question = await self.air.speak(actor="host-a", text="어떤 소리였어요?", consent=True,
                                        ask_guest="guest-c", question="어떤 소리였어요?")
        prompt = self.air.public_on_air("main")
        self.assertNotIn("ending_voice_id", prompt)
        line = prompt["playing"]
        guest = await self.air.panel_reply(actor="guest-c", ask_id=question["panel_ask"]["ask_id"],
                                           consent=True, decision=ReplyDecision.ACCEPT, text="종소리요.")
        self.now = line["ends_at"]
        waiting = self.air.public_on_air("main")
        self.assertEqual((waiting["state"], waiting["playing"]), ("waiting", None))
        self.assertEqual(waiting.get("ending_voice_id"), line["id"])
        self.assertEqual(waiting["finished_voice_ids"], [])
        self.assertNotIn(line["audio_url"], str(waiting))
        self.assertNotIn("ending_voice_id", self.air.public_on_air("cinema"))
        await self.air.tick()
        active = self.air.public_on_air("main")
        self.assertNotIn("ending_voice_id", active)
        self.assertEqual(active["finished_voice_ids"], [line["id"]])
        self.assertEqual(active["playing"]["id"], guest["segment"]["id"])
        self.now = active["playing"]["ends_at"]
        self.assertEqual(self.air.public_on_air("main").get("ending_voice_id"), guest["segment"]["id"])
        await self.air.panel_withdraw(actor="guest-c", ask_id=question["panel_ask"]["ask_id"])
        self.assertNotIn("ending_voice_id", self.air.public_on_air("main"))

    async def test_a_missing_file_or_stop_cannot_grant_time_for_a_late_voice(self):
        await self.air.speak(actor="host-a", text="마지막 한마디입니다.", consent=True)
        line = self.store.current_segment("main")
        self.now = line["ends_at"]
        self.assertEqual(self.air.public_on_air("main").get("ending_voice_id"), line["id"])
        with patch.object(self.air, "_audio_ready", return_value=False):
            self.assertNotIn("ending_voice_id", self.air.public_on_air("main"))
        await self.air.control(actor="host-a", channel="main", command=ControlCommand.STOP)
        self.assertNotIn("ending_voice_id", self.air.public_on_air("main"))

    async def test_only_a_naturally_finished_adjacent_voice_may_drain(self):
        pair = await self.air.speak(actor="host-a", text="오늘 첫 곡이에요.", track_id=self.first, consent=True)
        sid = pair["voice_segment"]["id"]
        self.assertFalse(self.air.public_on_air("main")["finished_voice_ids"])
        self.now += 6
        await self.air.tick()
        info = self.air.public_on_air("main")
        self.assertEqual(info["finished_voice_ids"], [sid])
        self.assertEqual(info["playing"]["kind"], "track")
        self.assertFalse(self.air.public_on_air("cinema")["finished_voice_ids"])
        await self.air.speak(actor="host-a", text="다시 만나요.", consent=True)
        await self.air.control(actor="host-a", channel="main", command=ControlCommand.SKIP)
        self.assertFalse(self.air.public_on_air("main")["finished_voice_ids"])
        await self.air.control(actor="host-a", channel="main", command=ControlCommand.SKIP)
        self.assertFalse(self.air.public_on_air("main")["finished_voice_ids"])

    async def test_idle_stop_revokes_tail_and_clock_rollback_keeps_last_actual_voice(self):
        # This test needs an idle boundary even with a populated catalogue.
        self.air.config.station_path.write_text(
            MULTI_CHANNEL_TOML.replace("[station]", "[station]\nauto_dj_enabled = false"),
            encoding="utf-8",
        )
        self.air.config.reload_strict()
        for correction in (0, -120):
            self.now += correction
            pair = await self.air.speak(actor="host-a", text="잠시 후에 만나요.", consent=True)
            self.now += 6
            await self.air.tick()
            self.assertEqual(self.air.public_on_air("main")["finished_voice_ids"][0], pair["voice_segment"]["id"])
        await self.air.control(actor="host-a", channel="main", command=ControlCommand.STOP)
        self.assertFalse(self.air.public_on_air("main")["finished_voice_ids"])

    async def test_retired_audio_does_not_authorize_a_late_handoff(self):
        await self.air.speak(actor="host-a", text="곧 다시 만나요.", consent=True)
        self.now += 6
        await self.air.tick()
        self.assertTrue(self.air.public_on_air("main")["finished_voice_ids"])
        newest = max(path.stat().st_mtime for path in self.store.audio_dir.glob("*.mp3"))
        self.store.retire_expired_audio(max_age_seconds=1, now=newest + 2)
        self.assertEqual(self.air.public_on_air("main")["finished_voice_ids"], [])

    async def test_retracting_a_previous_guest_revokes_their_tail_after_the_next_voice(self):
        prompt = await self.air.speak(actor="host-a", text="어떤 소리가 들리세요?", consent=True,
                                      ask_guest="guest-c", question="어떤 소리가 들리세요?")
        ask = prompt["panel_ask"]["ask_id"]
        guest = await self.air.panel_reply(actor="guest-c", ask_id=ask, consent=True,
                                           decision=ReplyDecision.ACCEPT, text="종소리가 들려요.")
        reply = await self.air.speak(actor="host-a", text="저도 들었어요.", consent=True)
        for _ in (prompt, guest, reply):
            self.now += 6
            await self.air.tick()
        self.assertEqual(self.air.public_on_air("main")["finished_voice_ids"],
                         [reply["voice_segment"]["id"], guest["segment"]["id"]])
        await self.air.panel_withdraw(actor="guest-c", ask_id=ask)
        self.assertEqual(self.air.public_on_air("main")["finished_voice_ids"], [reply["voice_segment"]["id"]])
        await self.air.close_channel_runtime("main")
        self.assertEqual(self.air.public_on_air("main")["finished_voice_ids"], [])

    async def test_fifo_survives_clock_step_restart_and_cancelled_rows(self):
        for sid, when in (("c", 20), ("b", 20), ("a", 19)):
            name, duration = await self.voice.synthesize("host-a", sid, key=sid)
            ch = self.air.config.station.channel("main")
            self.store.enqueue_segment(seg_id=sid, kind=SegmentKind.VOICE, duration=duration, now=self.now + when - 20,
                                       speaker="host-a", text=sid, audio_file=name,
                                       programme_key=self.air._programme_key(ch, self.now))
        self.store.finish_segment("b", SegmentStatus.CANCELLED, now=self.now)
        reopened = RadioStore(self.store.state_dir)
        self.addCleanup(reopened.close)
        self.assertEqual([s["id"] for s in reopened.queued_segments()], ["c", "a"])
        self.assertEqual(reopened.next_queued()["id"], "c")
        await self.air.tick()
        self.assertEqual(self.store.current_segment()["id"], "c")

    async def test_slow_intro_is_not_overtaken_by_next_song_or_auto_dj(self):
        started = asyncio.Event()
        release = asyncio.Event()
        render = self.voice.synthesize

        async def slow(*args, **kwargs):
            started.set()
            await release.wait()
            return await render(*args, **kwargs)

        self.voice.synthesize = slow
        await self.air.tick()
        self.air.local.play_segment_async = AsyncMock()
        intro = asyncio.create_task(self.air.speak(
            actor="host-a", text="지금 들으실 곡입니다.", consent=True, track_id=self.first,
        ))
        await started.wait()
        follow = asyncio.create_task(self.air.play_track(actor="host-a", track_id=self.second))
        await self.air.play_track(actor="host-b", channel="cinema", track_id=self.second)
        self.now += 15
        await self.air.tick()
        fill = self.air.public_on_air("main")["playing"]
        self.now += 2
        release.set()
        first, second = await asyncio.gather(intro, follow)
        self.assertEqual(fill["track"]["id"], self.second)
        self.assertEqual(self.store.get_segment(fill["id"])["status"], SegmentStatus.SKIPPED)
        self.assertEqual(self.store.get_segment(fill["id"])["ends_at"], self.now)
        self.assertEqual([c.args[0]["id"] for c in self.air.local.play_segment_async.await_args_list],
                         [fill["id"], first["voice_segment"]["id"]])
        self.assertEqual(self.store.current_segment("cinema")["track_id"], self.second)
        self.assertEqual(self.store.current_segment()["id"], first["voice_segment"]["id"])
        self.assertEqual([s["id"] for s in self.store.queued_segments()],
                         [first["track_segment"]["id"], second["track_segment"]["id"]])

    async def test_only_song_is_not_started_and_cut_short_before_its_intro(self):
        await self.air.tick()
        render = self.voice.synthesize

        async def slow(*args, **kwargs):
            self.now += 15
            await self.air.tick()
            self.now += 3
            return await render(*args, **kwargs)

        self.voice.synthesize = slow
        with patch.object(self.store, "list_tracks", return_value=[self.store.get_track(self.first)]):
            pair = await self.air.speak(actor="host-a", text="첫 곡은 {song}.", consent=True, track_id=self.first)
        self.assertEqual(self.store.current_segment()["id"], pair["voice_segment"]["id"])
        self.assertFalse(self.store.playlist("main"))
        self.now += 6
        await self.air.tick()
        self.assertEqual([s["id"] for s in self.store.playlist("main")], [pair["track_segment"]["id"]])

    async def test_failed_render_commit_keeps_auto_dj_on_air(self):
        await self.air.tick()
        render = self.voice.synthesize

        async def slow(*args, **kwargs):
            self.now += 15
            await self.air.tick()
            return await render(*args, **kwargs)

        self.voice.synthesize = slow
        with patch.object(self.store, "record_shift_break", side_effect=ValueError("no longer valid")):
            with self.assertRaisesRegex(ValueError, "no longer valid"):
                await self.air.speak(actor="host-a", text="소개합니다.", consent=True, track_id=self.first)
        self.assertEqual(self.air.public_on_air("main")["playing"]["track"]["id"], self.second)
        self.assertFalse(self.store.queued_segments())
        self.assertFalse(list(self.store.audio_dir.iterdir()))

    async def test_no_synthesized_audio_never_becomes_a_silent_intro_or_a_track(self):
        self.voice.synthesize = AsyncMock(return_value=(None, 4.0))
        with self.assertRaisesRegex(ValueError, "synthesis"):
            await self.air.speak(actor="host-a", text="들으실 곡은 {song}입니다.",
                                 consent=True, track_id=self.first)
        self.assertIsNone(self.store.current_segment())
        self.assertFalse(self.store.queued_segments())

    async def test_auto_dj_respects_host_history_and_plays_on_monitor(self):
        await self.air.play_track(actor="host-a", track_id=self.first)
        self.now += 121
        self.air.local.play_segment_async = AsyncMock()
        await self.air.tick()
        current = self.store.current_segment()
        self.assertEqual(current["track_id"], self.second)
        self.air.local.play_segment_async.assert_awaited_once_with(current, self.store.audio_dir)

    async def test_stop_invalidates_queued_and_rendering_host_submissions(self):
        started = asyncio.Event()
        release = asyncio.Event()
        render = self.voice.synthesize

        async def slow(*args, **kwargs):
            started.set()
            await release.wait()
            return await render(*args, **kwargs)

        self.voice.synthesize = slow
        pending = asyncio.create_task(self.air.speak(actor="host-a", text="첫 멘트예요.", consent=True))
        await started.wait()
        await self.air.control(actor="host-a", command=ControlCommand.STOP, channel="main")
        release.set()
        with self.assertRaises(ValueError):
            await pending
        self.assertIsNone(self.store.current_segment())
        self.assertFalse(self.store.queued_segments())
        self.assertFalse(list(self.store.audio_dir.iterdir()))
