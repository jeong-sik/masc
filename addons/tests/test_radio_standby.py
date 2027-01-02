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

from radio_fixture import FakeVoice, MULTI_CHANNEL_TOML, _kst_ts
from air import AirEngine
from media_vault import MediaVault
from models import ControlCommand, LiveConfig, PlaybackMode, SegmentKind, SignalKind, TrackSource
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

    def cue(self, duration=10, channel="main", *, thread=None):
        name = "voice_" + channel + ".mp3"
        (self.store.audio_dir / name).write_bytes(b"ID3sample")
        return self.store.enqueue_segment(
            channel=channel, kind=SegmentKind.VOICE, duration=duration, audio_file=name,
            speaker="host-a" if channel == "main" else "host-b", text="Host", thread_id=thread, now=self.now,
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
        question = self.cue(thread="guest")
        self.cue(channel="cinema")
        await self.tick()
        await self.rendered()
        await self.rendered("cinema")
        self.store.create_panel_ask(ask_segment_id=question["id"], guest="guest-c", prompt="Join?", now=self.now)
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

    async def test_auto_dj_rechecks_one_excluded_upload_before_the_cut(self):
        self.write("spots.json", "[]")
        first = self.track()
        self.cue()
        await self.tick()
        self.assertEqual(self.air._standby["main"].alternate["id"], first)
        second = self.store.upsert_track(track_id="ZYXWVUTSRQP", source=TrackSource.YOUTUBE,
                                         artist="House", title="Track", seconds=180, now=self.now)
        self.write("station.toml", self.station.replace(
            "[station]", f'[station]\nunavailable_youtube_embeds = ["{first}"]', 1,
        ) + f'\n[[recordings]]\ntracks = ["{first}", "{second["id"]}"]\n')
        self.assertEqual((await self.tick(10))["track_id"], second["id"])

    async def test_missing_local_file_gives_way_to_a_valid_alternate(self):
        self.write("spots.json", "[]")
        self.air.local.music_dir = self.root
        song = self.root / "demo.wav"
        song.write_bytes(b"RIFFtest")
        local = self.store.upsert_track(
            track_id="local:" + "a" * 64, source=TrackSource.LOCAL,
            artist="Station", title="Song", seconds=60, local_path=str(song),
        )
        alternate = self.store.upsert_track(
            track_id="apple:1440857781", source=TrackSource.APPLE_MUSIC,
            artist="Apple Artist", title="Next", seconds=60,
        )
        self.cue()
        await self.tick()
        pending = self.air._standby["main"].track_task
        self.assertEqual((await pending)["id"], local["id"])
        song.unlink()
        self.assertEqual((await self.tick(10))["track_id"], alternate["id"])

    async def test_changed_vault_bytes_cannot_be_selected_at_the_boundary(self):
        self.write("spots.json", "[]")
        source = self.root / "local.mp3"
        source.write_bytes(b"ID3existing")
        vault = MediaVault(self.store.db, self.root / "vault", clock=lambda: self.now)
        self.air.vault = vault
        request = {"title": "Station", "file_path": str(source), "duration": 30}
        asset = await vault.register_existing_async("operator", request, allow_any_path=True)
        self.store.upsert_track(
            track_id="vault:" + asset["asset_id"], source=TrackSource.VAULT,
            artist="Station", title="Song", seconds=30,
        )
        self.cue()
        await self.tick()
        await self.air._standby["main"].track_task
        self.assertTrue(vault.audio_ready(asset["asset_id"]))
        file = await vault.file_path_async(asset["asset_id"])
        assert file is not None
        file.write_bytes(b"ID3modified")
        self.assertFalse(vault.audio_ready(asset["asset_id"]))
        self.assertIsNone(await self.tick(10))
        self.assertFalse(self.store.next_queued())

        # Restoring the original makes it playable again. The missed slot stays empty.
        restored = await vault.register_existing_async("operator", request, allow_any_path=True)
        self.assertEqual(restored["asset_id"], asset["asset_id"])
        self.assertEqual(await vault.file_path_async(restored["asset_id"]), file)
        self.assertTrue(vault.audio_ready(restored["asset_id"]))
        self.assertFalse(self.store.next_queued())

    async def test_closing_stage_and_expired_panel_cover_immediately(self):
        # The question must still be live when the automatic song ends.
        self.track(seconds=self.config.station.panel_ask_timeout_seconds // 2)
        question = self.cue(thread="guest")
        await self.tick()
        stage = True
        self.air.stage_active_fn = lambda channel, now: stage
        self.assertIsNone(await self.tick(10))
        stage = False
        started = await self.tick(1)
        self.assertEqual(started["started_at"], self.now)
        self.now = started["ends_at"] - 1
        self.store.create_panel_ask(ask_segment_id=question["id"], guest="guest-c", prompt="Join?", now=self.now)
        self.assertIsNone(await self.tick(1))
        following = await self.tick(self.config.station.panel_ask_timeout_seconds)
        self.assertEqual(following["started_at"], self.now)

    async def test_scheduled_opening_has_no_extra_idle_grace(self):
        self.now = _kst_ts(15, 59) + 59
        self.track()
        self.assertIsNone(await self.tick(channel="cinema"))
        opened = await self.tick(1, channel="cinema")
        self.assertEqual(opened["started_at"], _kst_ts(16, 0))

    async def test_pause_and_restart_retain_the_spot_limit(self):
        self.write("station.toml", self.station.replace("max_consecutive_spots = 2", "max_consecutive_spots = 1"))
        self.cue()
        await self.tick()
        await self.rendered()
        spot = await self.tick(10)
        self.assertEqual(spot["kind"], "spot")
        await self.air.control(actor=None, command=ControlCommand.PAUSE, channel="main")
        await self.air.control(actor=None, command=ControlCommand.RESUME, channel="main")
        await asyncio.sleep(0)
        self.assertIsNone(await self.tick(6))
        await self.air.shutdown()
        self.air = AirEngine(self.store, self.config, self.voice, clock=lambda: self.now)
        self.addAsyncCleanup(self.air.shutdown)
        self.air.reconcile_on_boot()
        await self.tick()
        await asyncio.sleep(0)
        self.assertIsNone(await self.tick(15))
        self.assertEqual(len(self.voice.calls), 1)

    async def test_restart_preserves_the_remaining_stop_grace(self):
        self.track()
        self.cue()
        await self.tick()
        await self.air.control(actor="host-a", command=ControlCommand.STOP, channel="main")
        await self.air.shutdown()
        self.now += 8
        self.air = AirEngine(self.store, self.config, self.voice, clock=lambda: self.now)
        self.addAsyncCleanup(self.air.shutdown)
        self.air.reconcile_on_boot()
        self.assertIsNone(await self.tick(6))
        self.assertIsNotNone(await self.tick(1))

    async def deferred_notice_through_song(self, *, received):
        self.track(seconds=600)
        self.cue()
        await self.tick()
        await self.rendered()
        notice = await self.tick(10)
        self.assertEqual(notice["kind"], SegmentKind.SPOT)
        await self.rendered()
        song = await self.tick(notice["duration"])
        calls = [(row, json.loads(row["payload_json"])) for row in self.store.due_signals(self.now)
                 if row["kind"] == SignalKind.BREAK_DUE]
        live = [p for row, p in calls if p["channel"] == "main" and self.air.signal_current(row, p, self.now)]
        self.assertEqual([c["track_segment_id"] for c in live], [song["id"]])
        for row, payload in calls:
            if payload["channel"] == "main":
                if payload.get("segment_id") == notice["id"]:
                    self.store.fail_signal(row["id"], self.now, terminal="superseded")
                elif received:
                    self.store.mark_signal_delivered(row["id"], "received", self.now)
        await self.tick(song["duration"] - 1)
        following = await self.tick(1)
        self.assertEqual(following["kind"], SegmentKind.SPOT)
        return [p["segment_id"] for row in self.store.due_signals(self.now)
                if row["kind"] == SignalKind.BREAK_DUE and (p := json.loads(row["payload_json"]))["channel"] == "main"
                and self.air.signal_current(row, p, self.now)]

    async def test_a_delivered_song_call_retires_the_deferred_notice(self):
        self.assertEqual(await self.deferred_notice_through_song(received=True), [])

    async def test_an_unheard_song_call_allows_the_next_notice_to_recover(self):
        active = await self.deferred_notice_through_song(received=False)
        self.assertEqual(active, [self.store.current_segment("main")["id"]])

    async def test_host_wakes_once_when_the_station_covers_a_voice_ending(self):
        self.write("spots.json", "[]")
        self.track(seconds=600)
        self.cue()
        await self.tick()
        song = await self.tick(10)
        self.assertEqual(song["speaker"], "station")
        await self.tick(1)
        await self.tick(1)
        calls = [json.loads(row["payload_json"]) for row in self.store.due_signals(self.now)
                 if row["kind"] == SignalKind.BREAK_DUE]
        self.assertEqual([(c["host"], c["track_segment_id"]) for c in calls if c["channel"] == "main"],
                         [("host-a", song["id"])])
        self.assertEqual(self.air.realtime_status()["channels"]["main"]["idle_seconds"], 0)

    async def test_stop_invalidates_empty_queue_and_outstanding_offers_across_an_opening(self):
        self.now = _kst_ts(15, 59) + 55
        self.track()
        offer = self.store.create_standby_offer(channel="cinema", slot_start=int(self.now),
                                                primary_host="host-b", relief_host="guest-c",
                                                expires_at=self.now + 120, now=self.now)
        before = self.air.queue_revision("host-b", "cinema", self.now)
        await self.air.control(actor=None, command=ControlCommand.STOP, channel="cinema")
        self.assertNotEqual(before, self.air.queue_revision("host-b", "cinema", self.now))
        self.assertEqual(self.store.get_standby_offer(offer["id"])["state"], "cancelled")
        self.assertIsNone(await self.tick(channel="cinema"))
        self.assertIsNone(await self.tick(5, "cinema"))
        self.assertIsNone(await self.tick(9, "cinema"))
        self.assertIsNotNone(await self.tick(1, "cinema"))
        self.assertIsNone(self.store.stopped_at("cinema"))

    async def test_two_returns_in_one_minute_have_distinct_host_wakes(self):
        self.cue(duration=3)
        await self.tick()
        await self.rendered()
        first = await self.tick(3)
        await self.air.speak(actor="host-a", channel="main", text="Back again", consent=True)
        self.assertEqual((await self.tick(6))["speaker"], "host-a")
        pending = self.air._standby["main"].pending
        if pending:
            await pending
        second = await self.tick(6)
        await self.tick(1)
        signals = [json.loads(row["payload_json"]) for row in self.store.due_signals(self.now)]
        self.assertEqual([item["segment_id"] for item in signals if item.get("reason") == "station_fill"],
                         [first["id"], second["id"]])

    async def test_prepared_local_does_not_repeat_a_late_host_selection(self):
        self.write("spots.json", "[]")
        self.air.local.music_dir = self.root
        file = self.root / "selected.mp3"
        file.write_bytes(b"ID3file")
        local = self.store.upsert_track(
            track_id="local:" + "c" * 64, source=TrackSource.LOCAL,
            artist="Local", title="DJ pick", seconds=30, local_path=str(file),
        )
        alternate = self.store.upsert_track(
            track_id="apple:1440857781", source=TrackSource.APPLE_MUSIC,
            artist="Apple Artist", title="Next", seconds=60,
        )
        self.cue()
        await self.tick()
        await self.air._standby["main"].track_task
        self.store.enqueue_segment(kind=SegmentKind.TRACK, duration=30, speaker="host-a",
                                   track_id=local["id"], now=self.now)
        self.assertEqual((await self.tick(10))["track_id"], local["id"])
        self.assertEqual((await self.tick(30))["track_id"], alternate["id"])

    async def test_restart_spot_streak_counts_only_standby_fill_spots(self):
        from models import FillSource, PlayPurpose
        from standby import Standby

        def make_standby():
            return Standby(
                "main", self.store, self.config, self.voice,
                music_dir=None, vault=None,
                reserved_tracks=lambda *_: set(), recording_ids=lambda ids: ids,
            )

        t = self.now
        # Seed a real standby spot first, followed by non-standby SPOT types lacking "station-" prefix.
        first = self.store.enqueue_segment(kind=SegmentKind.SPOT, duration=5, speaker="station",
                                           audio_file="standby-0.mp3", now=t)
        self.store.start_segment(first["id"], t, fill=FillSource.STANDBY)
        self.store.finish_segment(first["id"], now=t + 5)
        t += 5

        for idx, (audio, fill, category) in enumerate((
            ("weather-abc.mp3", None, "weather"),
            ("traffic-hash.mp3", None, "traffic"),
            ("handover-1.mp3", None, "handover"),
            ("theme-1.mp3", None, "opening"),
            ("chime-seg.mp3", None, None),
            ("fallback-hash.mp3", FillSource.STATION, "bumper"),
        )):
            seg = self.store.enqueue_segment(kind=SegmentKind.SPOT, duration=5, speaker="station",
                                             audio_file=audio, now=t)
            started = self.store.start_segment(seg["id"], t, fill=fill)
            if category is not None:
                purpose = PlayPurpose.FALLBACK if fill is FillSource.STATION else PlayPurpose.TRANSITION
                self.store.record_station_play(started, category, None, None, purpose=purpose)
            self.store.finish_segment(seg["id"], now=t + 5)
            t += 5
            self.assertEqual(make_standby().spot_streak, 0, f"non-standby spot {audio} corrupted spot_streak")

        # Two consecutive standby spots at the tail must reconstruct spot_streak == 2.
        for idx in range(2):
            seg = self.store.enqueue_segment(kind=SegmentKind.SPOT, duration=5, speaker="station",
                                             audio_file=f"standby-{idx + 1}.mp3", now=t)
            self.store.start_segment(seg["id"], t, fill=FillSource.STANDBY)
            self.store.finish_segment(seg["id"], now=t + 5)
            t += 5
        self.assertEqual(make_standby().spot_streak, 2)

    async def test_live_and_restarted_spot_streak_agree_after_fallback_station_id(self):
        from standby import Standby

        buffer = self.air._buffer("main")
        st = self.config.station
        key = self.air._programme_key(st.channel("main"), self.now)
        buffer.prepare(None, st, self.now, automatic=False, station_id_only=True)
        await buffer.pending
        started = buffer.station_id(st, self.now, until=None, programme_key=key, panel_blocks=lambda _: False)
        self.assertIsNotNone(started)
        self.assertFalse(started["standby_fill"])
        reconstructed = Standby(
            "main", self.store, self.config, self.voice,
            music_dir=None, vault=None,
            reserved_tracks=lambda *_: set(), recording_ids=lambda ids: ids,
        )
        self.assertEqual(buffer.spot_streak, 0)
        self.assertEqual(buffer.spot_streak, reconstructed.spot_streak)

    async def test_last_idle_call_records_typed_idle_call_reason(self):
        from air_playout import IdleCallReason, _IdleCall

        await self.tick()
        idle_call = self.air._last_idle_call["main"]
        self.assertIsInstance(idle_call, _IdleCall)
        self.assertIs(idle_call.reason, IdleCallReason.IDLE)

        await self.air.speak(actor="host-a", channel="main", text="Back again", consent=True)
        await self.rendered()
        await self.tick(6)
        fill_call = self.air._last_idle_call["main"]
        self.assertIsInstance(fill_call, _IdleCall)
        self.assertIs(fill_call.reason, IdleCallReason.STATION_FILL)
        self.assertNotEqual(fill_call.signal_id, idle_call.signal_id)
