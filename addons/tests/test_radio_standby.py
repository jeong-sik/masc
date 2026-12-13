"""Exercise handoffs through the broadcast clock with a private store and fake audio."""

from __future__ import annotations

import asyncio
import json
import os
from pathlib import Path
import sys
import tempfile
import unittest

sys.path.insert(0, str(Path(__file__).resolve().parent))

from test_radio_addon import FakeVoice, MULTI_CHANNEL_TOML, _kst_ts
from air import AirEngine
from models import ControlCommand, LiveConfig, PlaybackMode, SegmentKind, TrackSource
from store import RadioStore


class StandbyTests(unittest.IsolatedAsyncioTestCase):
    async def asyncSetUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.root = Path(tmp.name)
        self.station = MULTI_CHANNEL_TOML.replace("idle_spot_delay_seconds = 10", "idle_spot_delay_seconds = 15")
        self.write("station.toml", self.station)
        self.spots("Station sound")
        self.store = RadioStore(self.root / "state")
        self.addCleanup(self.store.close)
        self.config = LiveConfig(self.root)
        self.voice = FakeVoice(self.store.audio_dir)
        self.now = _kst_ts(22, 57)
        self.air = AirEngine(self.store, self.config, self.voice, clock=lambda: self.now)
        self.addAsyncCleanup(self.air.shutdown)

    def write(self, name, content):
        path = self.root / name
        path.write_text(content, encoding="utf-8")
        path.chmod(0o600)

    def spots(self, words):
        self.write("spots.json", json.dumps([{"id": "test", "title": "Station", "words": words}]))

    def track(self, seconds=180):
        return self.store.upsert_track(
            track_id="a1234567890", source=TrackSource.YOUTUBE, artist="House", title="Track",
            seconds=seconds, now=self.now,
        )["id"]

    def cue(self, duration=10, channel="main"):
        return self.store.enqueue_segment(
            channel=channel, kind=SegmentKind.VOICE, duration=duration,
            speaker="host-a" if channel == "main" else "host-b", text="Host", now=self.now,
        )

    async def tick(self, advance=0, channel="main"):
        self.now += advance
        await self.air.tick()
        return self.store.current_segment(channel)

    async def rendered(self, channel="main"):
        # The producer never writes the queue or advances the broadcast clock.
        pending = self.air._standby[channel].pending
        self.assertIsNotNone(pending)
        await pending

    async def test_same_tick_handoff_through_spot_and_song(self):
        track = self.track()
        first = self.cue()
        self.assertEqual((await self.tick())["id"], first["id"])
        await self.rendered()
        await self.tick(9.9)
        self.assertAlmostEqual(self.air.next_tick_delay(0.2), 0.1, places=5)
        self.assertEqual(self.store.queued_segments(), [])
        self.assertIsNone(self.store.current_segment("cinema"))
        spot = await self.tick(0.1)
        self.assertEqual(spot["kind"], "spot")
        self.assertEqual(spot["started_at"], self.store.get_segment(first["id"])["ends_at"])
        self.assertEqual(spot["text"], "Station sound")
        await self.rendered()
        song = await self.tick(spot["duration"])
        self.assertEqual(song["track_id"], track)
        self.assertEqual(song["started_at"], spot["ends_at"])
        following = await self.tick(song["duration"])
        self.assertEqual(following["kind"], "spot")
        self.assertEqual(following["started_at"], song["ends_at"])
        self.assertEqual(self.store.queued_segments(), [])

    async def test_late_host_entry_has_priority_over_preparation(self):
        self.track()
        self.cue()
        await self.tick()
        await self.rendered()
        await self.tick(9.99)
        late = self.cue()
        self.assertEqual((await self.tick(0.01))["id"], late["id"])
        self.assertFalse(self.store.next_queued())
        self.assertEqual((await self.tick(10))["kind"], "spot")

    async def test_slow_renderer_never_blocks_the_track_or_enqueues_on_completion(self):
        gate = asyncio.Event()
        original = self.voice.synthesize_spot

        async def delayed(*args, **kwargs):
            await gate.wait()
            return await original(*args, **kwargs)

        self.voice.synthesize_spot = delayed
        track = self.track()
        self.cue()
        await self.tick()
        playing = await self.tick(10)
        self.assertEqual(playing["track_id"], track)
        gate.set()
        await self.rendered()
        self.assertEqual(self.store.current_segment()["id"], playing["id"])
        self.assertFalse(self.store.next_queued())
        self.assertEqual((await self.tick(180))["kind"], "spot")

    async def test_no_replay_of_changed_or_missing_spot(self):
        self.track()
        self.cue()
        await self.tick()
        await self.rendered()
        self.spots("Revised station announcement")
        self.assertEqual((await self.tick(10))["kind"], "track")
        await self.rendered()
        played = await self.tick(180)
        self.assertEqual(played["text"], "Revised station announcement")
        await self.rendered()
        await self.tick(6)
        audio = self.store.audio_dir / self.air._standby["main"].spot.audio_file
        os.utime(audio, (self.now - 4000, self.now - 4000))
        self.air._last_retire = 0.0
        await self.tick(5)
        self.assertTrue(audio.exists())
        audio.unlink()
        self.assertEqual((await self.tick(175))["kind"], "track")

    async def test_failed_tts_retries_with_backoff_and_respects_streak_limit(self):
        original = self.voice.synthesize_spot

        async def offline(*args, **kwargs):
            raise OSError("offline")

        self.voice.synthesize_spot = offline
        self.cue()
        await self.tick()
        with self.assertLogs("radio.standby", "WARNING"):
            await self.rendered()
        self.voice.synthesize_spot = original
        self.assertIsNone(await self.tick(10))
        self.assertIsNone(self.air._standby["main"].pending)
        await self.tick(60)
        await self.rendered()
        self.assertEqual((await self.tick())["kind"], "spot")
        await self.rendered()
        self.assertEqual((await self.tick(6))["kind"], "spot")
        self.assertIsNone(await self.tick(6))
        self.assertIsNone(await self.tick(20))

    async def test_panel_and_disabled_channel_invalidate_their_own_buffer(self):
        self.now = _kst_ts(16, 10)
        self.track()
        self.cue()
        self.cue(channel="cinema")
        await self.tick()
        await self.rendered()
        await self.rendered("cinema")
        self.store.create_panel_ask(host="host-a", guest="guest-c", prompt="Join?", now=self.now)
        self.assertIsNone(await self.tick(10))
        self.assertEqual(self.store.current_segment("cinema")["kind"], "spot")
        self.write("station.toml", self.station.replace('id = "cinema"', 'id = "cinema"\nenabled = false'))
        await self.tick()
        self.assertIsNone(self.store.current_segment("cinema"))
        self.assertNotIn("cinema", self.air._standby)
        self.assertFalse(self.store.next_queued("cinema"))

    async def test_stop_and_pause_cannot_be_undone_by_preparation(self):
        self.track()
        self.cue()
        await self.tick()
        await self.rendered()
        await self.air.control(actor="host-a", command=ControlCommand.STOP, channel="main")
        self.assertIsNone(await self.tick())
        self.assertIsNone(await self.tick(14))
        await self.air.control(actor=None, command=ControlCommand.PAUSE, channel="main")
        self.assertEqual(self.store.mode(), PlaybackMode.OFF)
        self.assertIsNone(await self.tick(200))
        self.assertFalse(self.air._standby)
        self.assertFalse(self.store.next_queued())

    async def test_schedule_end_shortens_track_and_never_cuts_speech(self):
        self.now = _kst_ts(17, 59) + 46
        self.track()
        self.cue(channel="cinema")
        await self.tick()
        await self.rendered("cinema")
        track = await self.tick(10, "cinema")
        self.assertEqual(track["kind"], "track")
        self.assertEqual(track["ends_at"], _kst_ts(18, 0))
        self.assertIsNone(await self.tick(4, "cinema"))
        self.assertIsNone(await self.tick(30, "cinema"))

    async def test_restart_covers_an_idle_live_channel_and_keeps_active_audio(self):
        self.track()
        self.air.reconcile_on_boot()
        playing = await self.tick()
        self.assertEqual(playing["kind"], "track")
        await self.air.shutdown()
        self.air = AirEngine(self.store, self.config, self.voice, clock=lambda: self.now)
        self.addAsyncCleanup(self.air.shutdown)
        self.air.reconcile_on_boot()
        self.assertEqual((await self.tick(3))["id"], playing["id"])

    async def test_disabled_sources_leave_no_hidden_queue(self):
        self.write("station.toml", self.station.replace(
            "max_consecutive_spots = 2", "max_consecutive_spots = 0\nauto_dj_enabled = false",
        ))
        self.track()
        self.cue()
        await self.tick()
        self.assertIsNone(await self.tick(10))
        self.assertIsNone(await self.tick(15))
        self.assertEqual(self.voice.calls, [])
        self.assertEqual(self.store.queued_segments(), [])
