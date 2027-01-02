"""Exercise the broadcast clock, not just the playlist reader."""
import asyncio
import hashlib
import sqlite3
from pathlib import Path
import sys
import tempfile
import unittest
from unittest.mock import AsyncMock, patch

sys.path.insert(0, str(Path(__file__).resolve().parent))
from radio_fixture import seed_request, FakeVoice, MULTI_CHANNEL_TOML, _kst_ts, attach_station_host
from air import AirEngine
from models import ControlCommand, LiveConfig, ReplyDecision, SegmentKind, SegmentStatus, TrackSource
from script_desk import Verdict
from search import TrackSearcher
from station_breaks import Rotation, StationBreaks, StationClip
from store import RadioStore
from worker import RadioWorker


class ProgrammeMusicTests(unittest.IsolatedAsyncioTestCase):
    async def asyncSetUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.home = Path(temp.name)
        (self.home / "station.toml").write_text(MULTI_CHANNEL_TOML)
        self.config = LiveConfig(self.home)
        self.store = RadioStore(self.home / "state")
        self.addCleanup(self.store.close)
        self.now = _kst_ts(16, 0)
        self.opening = self.master(400)
        self.signal = self.master(2000)
        self.listing = self.home / "programme-music.toml"
        self.plan = f"""station_owned = true
[[opening]]
channel = "cinema"
start_hour = 16
programme = "Afternoon Cinema"
title = "Cinema doors"
sha256 = "{self.opening}"
talk_at = 3.5

[[signal]]
channel = "cinema"
title = "Blue signal"
bpm = 80
sha256 = "{self.signal}"
"""
        self.listing.write_text(self.plan)
        await self.boot()

    def master(self, frames):
        # Frame-aligned audio for the test clock. No encoder or network access.
        data = (bytes.fromhex("fffb9000") + bytes(413)) * frames
        digest = hashlib.sha256(data).hexdigest()
        path = self.home / "programme-music"
        path.mkdir(exist_ok=True)
        (path / (digest + ".mp3")).write_bytes(data)
        return digest

    async def boot(self, *, campaign=False, original=False):
        self.air = AirEngine(self.store, self.config, FakeVoice(self.store.audio_dir), clock=lambda: self.now)
        self.addAsyncCleanup(self.air.shutdown)
        clips = [
            StationClip("Usual", "Notice", "station-notice.mp3", 9, None),
            StationClip("Other channel", "Intro", "station-song.mp3", 31, 4,
                        Rotation("original", channels=("cinema",) if original else ("main",))),
        ]
        if campaign:
            clips.append(StationClip("Booked", "Campaign", "station-booked.mp3", 12, None, Rotation(
                "campaign", minute=0, channels=("cinema",), start=self.now - 3600, end=self.now + 3600)))
        for clip in clips:
            (self.store.audio_dir / clip.filename).write_bytes(b"ID3AUDIO")
        self.air.breaks = StationBreaks(self.store.audio_dir, clips)
        self.air.breaks_error = False
        await self.air.music.refresh()

    async def at(self, ts):
        self.now = ts
        await self.air.tick()
        return self.store.current_segment("cinema")

    async def music_status(self, actor="host-b"):
        search = TrackSearcher(self.store, allow_youtube=False, allow_live_network=False)
        worker = RadioWorker(self.store, self.config, search, self.air)
        reply = await worker.call("lane_call", {
            "tool": "radio_status", "arguments": {"channel": "cinema"},
            "caller": {"kind": "keeper", "name": actor},
        })
        self.assertFalse(reply.get("isError"), reply)
        return reply["structuredContent"]["channel"]["programme_music"]

    async def talk(self, **extra):
        return await self.air.speak(actor="host-b", channel="cinema", consent=True,
                                    text="여기부터 첫 말을 시작합니다.", **extra)

    def limit_songs(self, *rules):
        (self.home / "station.toml").write_text(MULTI_CHANNEL_TOML.replace(
            "[station]", "\n".join(("[station]", *rules)), 1,
        ))
        self.config.reload_strict()

    def gap(self, title, original, file, *, delay=18):
        return f"""
[[gap]]
channel = "cinema"
title = "{title}"
sha256 = "{file}"
original_sha256 = "{original}"
after_seconds = {delay}
music_after = 3.5
bpm = 120
"""

    async def gap_reel(self):
        self.limit_songs("one_play_per_day = true", "song_cooldown_hours = 30",
                         "repeat_break_music = false")
        self.first_master = self.master(800)
        self.second_master = self.master(900)
        self.listing.write_text('station_owned = true\n'
                                + self.gap("First", self.first_master, self.master(1000))
                                + self.gap("Second", self.second_master, self.master(1100)))
        await self.air.music.refresh()
        self.assertFalse(self.air.music.error)
        self.assertIsNone(self.air.music.lookup("cinema"))
        start = _kst_ts(16, 12)
        for ts in (start, start + 9):
            notice = await self.at(ts)
            self.assertEqual(notice["title"], "Usual")
        return start + 18

    async def test_checking_a_new_motto_keeps_the_same_gap_song_playing(self):
        t = await self.gap_reel()
        first = await self.at(t)
        self.assertEqual(first["title"], "First")
        path = self.home / "station.toml"
        async with self.config.on_air():
            path.write_text(path.read_text().replace("Two signals, one engine", "Edited"))
            during = await self.at(t + 1)
            self.assertEqual(during["id"], first["id"])
            self.assertIsNone(self.config.last_error)
            await self.config.refresh()
            self.assertEqual(self.config.station.motto, "Edited")
            after = await self.at(t + 4)
            self.assertEqual((after["id"], after["ends_at"]), (first["id"], first["ends_at"]))
            self.assertEqual(self.store.get_segment(first["id"])["status"], SegmentStatus.PLAYING)

    async def test_a_lineup_read_failure_cannot_revoke_a_playing_gap_song(self):
        t = await self.gap_reel()
        first = await self.at(t)
        path = self.home / "station.toml"
        accepted = path.read_bytes()
        edit = path.read_text().replace("Two signals, one engine", "New ID")
        async with self.config.on_air():
            path.write_text(edit)
            with patch.object(self.config, "for_broadcast", side_effect=sqlite3.OperationalError("temporarily busy")):
                await self.config.refresh()
            self.assertIsNotNone(self.config.last_error)
            self.assertEqual(self.config.active_document, accepted)
            self.assertIsNone(self.config.recording_access.same_recording_seconds)
            self.assertEqual((await self.at(t + 1))["id"], first["id"])
            await self.config.reload()
            self.assertEqual(self.config.active_document, edit.encode())
            self.assertIsNone(self.config.last_error)
            self.assertEqual((await self.at(t + 2))["id"], first["id"])
            path.write_text("[station")
            await self.config.refresh()
            await self.at(t + 3)
            self.assertEqual(self.store.get_segment(first["id"])["status"], SegmentStatus.SKIPPED)

    async def test_gap_requires_consecutive_notices_and_restarts_the_wait_after_each_master(self):
        t = await self.gap_reel()
        first = await self.at(t)
        self.assertEqual(first["title"], "First")
        live = self.air.public_on_air("cinema")["playing"]
        self.assertEqual(live["programme_music"], {"kind": "gap", "beat_seconds": .5})
        self.assertEqual(live["music_after"], 3.5)
        self.assertEqual({key for _, key in self.store.announced_originals("cinema", t)},
                         {self.first_master, self.master(1000)})
        self.assertEqual(self.store.playlist("cinema", now=t + 1), [])
        self.assertEqual(self.store.playlist("cinema", now=t + 4)[0]["title"], "First")
        await self.boot()
        self.air.reconcile_on_boot()
        self.assertEqual((await self.at(t + 4))["id"], first["id"])
        end = first["ends_at"]
        self.assertEqual((await self.at(end))["title"], "Usual")
        self.assertEqual((await self.at(end + 9))["title"], "Usual")
        second = await self.at(end + 18)
        self.assertEqual(second["title"], "Second")
        for delta in (0, 9, 18):
            self.assertEqual((await self.at(second["ends_at"] + delta))["title"], "Usual")
        # A full gap song is never eligible for the shorter station excerpt rest.
        self.assertIn((first["audio_file"], self.first_master),
                      self.store.station_music_since("cinema", t, t + 800, t + 700, excerpt_since=t + 100))

    async def test_gap_rechecks_listener_plays_at_the_actual_cut(self):
        t = _kst_ts(16, 12)
        aired = self.store.enqueue_segment(channel="cinema", kind=SegmentKind.TRACK, duration=45, now=t - 90)
        self.assertIsNotNone(self.store.start_segment(aired["id"], t - 90))
        self.store.finish_segment(aired["id"], SegmentStatus.FINISHED, t - 45)
        boundary = await self.gap_reel()
        self.store.issue_listener_interval(aired["id"], self.first_master, "a" * 64, t - 75, 5)
        self.assertEqual((await self.at(boundary))["title"], "Second")

    async def test_pending_request_takes_priority_over_gap_music(self):
        t = await self.gap_reel()
        seed_request(self.store, channel="cinema", listener_name="Listener", query_text="First", now=t - 1)
        self.assertEqual((await self.at(t))["title"], "Usual")

    async def test_gap_observes_request_hold_and_preserves_the_inbox(self):
        t = await self.gap_reel()
        self.limit_songs("request_hold_seconds = 30")
        seed_request(self.store, channel="cinema", listener_name="Listener", query_text="First", now=t - 24)
        self.assertEqual((await self.at(t))["title"], "Usual")
        self.assertEqual((await self.at(t + 9))["title"], "First")
        self.assertEqual(self.store.count_pending_requests("cinema"), 1)

    async def gap_beside_an_unrecorded_song(self, seconds, *, requested):
        """What airs once the presenter's song is approved and no engine can record its introduction."""
        t = await self.gap_reel()
        self.limit_songs("one_song_ahead = true", "request_hold_seconds = 30")
        self.air.wired_outputs |= {"script_review", "script-host-b"}
        self.store.upsert_track(track_id="ABCDEFGHIJK", source=TrackSource.YOUTUBE, artist="하늘", title="먼 바다",
                                seconds=seconds)
        request = (seed_request(self.store, channel="cinema", listener_name="Listener", query_text="바다",
                                                   track_id="ABCDEFGHIJK", now=t - 45)["id"] if requested else None)
        draft = await self.talk(track_id="ABCDEFGHIJK", listen_for="첫 소절을 들어 보세요.", delivery="scripted",
                                request_id=request)
        self.assertEqual((await self.at(t))["title"], "Usual")
        event, = self.store.db.execute("SELECT review_event_id FROM radio_script_versions WHERE script_id=?",
                                       (draft["script_id"],)).fetchone()
        self.air.voice.synthesize = AsyncMock(return_value=(None, 0.0))
        await self.air.scripts.review("editor", draft["script_id"], 1, Verdict.APPROVE, None, None, event, lambda: None)
        return (await self.at(t + 9))["title"]

    async def test_gap_covers_an_approved_next_song_that_has_no_audio_yet(self):
        self.assertEqual(await self.gap_beside_an_unrecorded_song(221, requested=False), "First")

    async def test_gap_makes_way_for_an_approved_request_that_barely_fits(self):
        # When the gap opens at 16:12:27, the requested song leaves 30 seconds of the programme.
        opens, end, speak = _kst_ts(16, 12) + 27, _kst_ts(18, 0), self.air.voice.synthesize
        self.assertEqual(await self.gap_beside_an_unrecorded_song(int(end - opens) - 30, requested=True), "First")
        self.air.voice.synthesize = speak
        for second in range(1, 31):
            await self.at(opens + second)
            await asyncio.gather(*self.air.scripts.recordings.values())
        song = self.store.current_segment("cinema")
        self.assertEqual(song["track_id"], "ABCDEFGHIJK")
        self.assertLessEqual(song["ends_at"], end)

    async def test_elapsed_request_hold_does_not_spend_the_requested_master(self):
        t = await self.gap_reel()
        self.limit_songs("request_hold_seconds = 30", "one_play_per_day = true")
        self.store.upsert_track(track_id="vault:" + self.first_master, source=TrackSource.VAULT,
                                artist="Station", title="First", seconds=21)
        seed_request(self.store, channel="cinema", listener_name="Listener", query_text="First",
                                        track_id="vault:" + self.first_master, now=t - 45)
        self.assertEqual((await self.at(t))["title"], "Second")
        self.assertEqual(self.store.count_pending_requests("cinema"), 1)

    async def test_gap_master_released_elsewhere_is_still_station_music(self):
        await self.gap_reel()
        (self.home / "station.toml").write_text(MULTI_CHANNEL_TOML + f"""
[[recordings]]
tracks = ["vault:{self.first_master}", "ABCDEFGHIJK"]
""")
        self.config.reload_strict()
        self.assertIn("ABCDEFGHIJK", self.air.reserve._station_tracks(self.air))

    async def test_relabelled_gap_audio_cannot_repeat_as_a_signal(self):
        t = await self.gap_reel()
        first = await self.at(t)
        await self.at(t + 5)
        self.listing.write_text(self.plan.replace(self.signal, self.master(1000)))
        await self.air.music.refresh()
        self.assertFalse(self.air.music.error)
        self.assertEqual((await self.at(first["ends_at"]))["title"], "Usual")
        self.assertEqual(len(self.store.playlist("cinema", now=first["ends_at"])), 1)

    async def test_gap_cannot_displace_a_booked_minute_or_extend_the_programme(self):
        t = await self.gap_reel()
        booked = StationClip("Booked", "C", "station-booked.mp3", 12, None,
                             Rotation("campaign", channels=("cinema",), minute=13))
        (self.store.audio_dir / booked.filename).write_bytes(b"ID3AUDIO")
        previous = self.air.breaks
        self.air.breaks = StationBreaks(self.store.audio_dir, [*previous.short, *previous.music, booked])
        # Let the programme clock progress right up to the next booked opening.
        self.assertEqual((await self.at(t + 25))["title"], "Usual")
        self.assertEqual((await self.at(_kst_ts(16, 13)))["title"], "Booked")
        self.assertEqual((await self.at(_kst_ts(17, 59) + 46))["title"], "Usual")

    async def test_gap_yields_to_a_ready_question_after_its_spoken_credit_and_first_beat(self):
        t = await self.gap_reel()
        song = await self.at(t)
        self.assertEqual(song["title"], "First")
        self.now = t + 1
        ch = self.config.station.channel("cinema")
        self.assertEqual(self.air.reserve._cut(self.air, ch, self.now), t + 4)
        turn = await self.talk(ask_guest="guest-c", question="첫 음이 들렸나요?")
        self.assertEqual(self.store.current_segment("cinema")["ends_at"], t + 4)
        self.assertEqual(self.store.next_queued("cinema")["id"], turn["voice_segment"]["id"])
        line = await self.at(t + 4)
        self.assertEqual((line["id"], line["speaker"], line["started_at"]),
                         (turn["voice_segment"]["id"], "host-b", t + 4))
        ask, = self.store.open_panel_asks(channel="cinema")
        self.assertEqual((ask["id"], ask["ask_segment_id"]), (turn["panel_ask"]["ask_id"], line["id"]))
        played, = self.store.playlist("cinema", now=self.now)
        self.assertEqual((played["id"], played["started_at"], played["duration"], played["status"]),
                         (song["id"], t + 3.5, .5, SegmentStatus.FINISHED))

    async def test_gap_does_not_separate_an_open_question_and_answer(self):
        t = await self.gap_reel()
        self.now = t - 1
        await self.talk(ask_guest="guest-c", question="첫 음이 들렸나요?")
        question = await self.at(t)
        self.assertEqual(question["speaker"], "host-b")
        for delay in (0, 9, 18):
            self.assertEqual((await self.at(question["ends_at"] + delay))["title"], "Usual")
        self.assertTrue(self.store.count_open_panel_asks("cinema"))

    async def test_skipping_during_credit_keeps_master_available(self):
        t = await self.gap_reel()
        first = await self.at(t)
        self.store.finish_segment(first["id"], SegmentStatus.SKIPPED, t + 1)
        for delay in (1, 10):
            self.assertEqual((await self.at(t + delay))["title"], "Usual")
        self.assertEqual((await self.at(t + 19))["title"], "First")

    async def test_gap_withdrawal_or_invalid_credit_prevents_airplay(self):
        t = await self.gap_reel()
        plan = self.listing.read_text()
        self.listing.unlink()
        self.assertEqual((await self.at(t))["title"], "Usual")
        for bad in ("music_after = 0", "music_after = 45", "music_after = true"):
            self.listing.write_text(plan.replace("music_after = 3.5", bad))
            await self.air.music.refresh()
            self.assertTrue(self.air.music.error)
            self.assertFalse(self.air.music.library)
        for invalid in (plan.replace("after_seconds = 18", "after_seconds = false"),
                        plan.replace(self.second_master, self.first_master)):
            self.listing.write_text(invalid)
            await self.air.music.refresh()
            self.assertTrue(self.air.music.error)

    async def test_one_day_signal_does_not_restart_under_a_new_name_or_after_reopening(self):
        self.limit_songs("one_play_per_day = true")
        first = await self.at(_kst_ts(16, 12))
        self.assertEqual(first["title"], "Blue signal")
        second = await self.at(first["ends_at"])
        self.assertEqual(second["title"], "Usual")
        self.listing.write_text(self.plan.replace("Blue signal", "Renamed").replace("bpm = 80", "bpm = 85"))
        await self.boot()
        self.air.reconcile_on_boot()
        self.assertEqual((await self.at(second["ends_at"]))["title"], "Usual")
        self.assertEqual((await self.at(first["started_at"] + 86400))["title"], "Renamed")

    async def test_signal_credits_the_master_at_first_sound_and_respects_a_rolling_window(self):
        self.limit_songs("one_play_per_day = true", "song_cooldown_hours = 30")
        start = _kst_ts(16, 30)
        first = await self.at(start)
        self.assertEqual(first["title"], "Blue signal")
        self.assertIn("vault:" + self.signal, self.air.scripts.reserved_tracks("cinema", start + 1))
        self.assertNotIn("vault:" + self.signal, self.air.scripts.reserved_tracks("main", start + 1))
        self.assertEqual(self.store.song_start_times("cinema", start, start + 10), [start])
        self.assertEqual((await self.at(start + 86400))["title"], "Usual")
        self.assertNotIn("vault:" + self.signal, self.air.scripts.reserved_tracks("cinema", start + 30 * 3600))

    async def test_an_earlier_listener_original_also_rests_as_a_signal(self):
        self.limit_songs("one_play_per_day = true")
        start = _kst_ts(16, 30)
        item = self.store.enqueue_segment(channel="cinema", kind=SegmentKind.TRACK, speaker="host-b",
                                          duration=60, now=start - 85)
        self.store.start_segment(item["id"], start - 85)
        self.store.finish_segment(item["id"], SegmentStatus.FINISHED, start - 25)
        self.store.issue_listener_interval(item["id"], self.signal, "f" * 64, start - 80, 5)
        self.assertEqual((await self.at(start))["title"], "Usual")

    async def test_legacy_signal_uses_the_verified_master_and_rests_as_a_station_song(self):
        self.limit_songs("one_play_per_day = true")
        first = await self.at(_kst_ts(16, 30))
        self.store.db.execute("UPDATE station_plays SET original_sha256=NULL WHERE segment_id=?", (first["id"],))
        await self.boot(original=True)
        self.air.reconcile_on_boot()
        credit = self.store.db.execute(
            "SELECT original_sha256 FROM station_plays WHERE segment_id=?", (first["id"],),
        ).fetchone()
        self.assertEqual(credit[0], self.signal)
        self.air.breaks = StationBreaks(self.store.audio_dir, [*self.air.breaks.short, StationClip(
            "Same master", "Intro", "station-song.mp3", 31, 4, Rotation("original"), self.signal,
        )])
        self.assertEqual((await self.at(first["ends_at"]))["title"], "Usual")

    async def test_a_station_song_blocks_the_same_signal_even_if_the_introduction_differs(self):
        self.limit_songs("one_play_per_day = true")
        start = _kst_ts(16, 24)
        item = self.store.enqueue_segment(channel="cinema", kind=SegmentKind.SPOT, speaker="station",
                                          audio_file="station-song.mp3", duration=31, now=start - 60)
        self.store.start_segment(item["id"], start - 60)
        self.store.record_station_play(item, "original", None, None, original_sha256=self.signal)
        self.store.db.execute("INSERT INTO interludes(segment_id,music_at) VALUES(?,?)",
                              (item["id"], start - 56))
        self.store.finish_segment(item["id"], SegmentStatus.FINISHED, start - 29)
        self.assertEqual((await self.at(start))["title"], "Usual")

    async def test_immediate_cut_without_elapsed_audio_does_not_consume_the_signal(self):
        self.limit_songs("one_play_per_day = true")
        first = await self.at(_kst_ts(16, 20))
        self.store.finish_segment(first["id"], SegmentStatus.SKIPPED, self.now)
        self.assertEqual((await self.at(self.now + 10))["title"], first["title"])

    async def test_heard_signal_survives_restart_and_skip_before_its_start_time(self):
        self.limit_songs("one_play_per_day = true")
        start = _kst_ts(16, 20)
        first = await self.at(start)
        self.assertIsNone(self.store.heard_song(first["id"]))
        await self.at(start + 15)
        await self.air.shutdown()
        await self.boot()
        self.now = start - 15
        self.air.reconcile_on_boot()
        await self.air.control(actor=None, command=ControlCommand.SKIP, channel="cinema")
        self.assertEqual(self.store.get_segment(first["id"])["ends_at"], start + 15)
        self.assertEqual((await self.at(start + 20))["title"], "Usual")

    async def test_return_to_first_beat_cannot_cut_off_heard_signal_history(self):
        self.limit_songs("one_play_per_day = true")
        start = _kst_ts(16, 20)
        first = await self.at(start)
        await self.at(start + 1)
        self.now = start
        await self.talk()
        cut = self.store.get_segment(first["id"])["ends_at"]
        self.assertEqual(cut, start + 1.5)
        line = await self.at(cut)
        self.assertEqual(line["speaker"], "host-b")
        self.assertEqual((await self.at(line["ends_at"]))["title"], "Usual")

    async def test_the_same_master_cannot_appear_twice_in_one_channels_signal_list(self):
        self.listing.write_text(self.plan + f"""
[[signal]]
channel = "cinema"
title = "Different label"
bpm = 110
sha256 = "{self.signal}"
""")
        await self.air.music.refresh()
        self.assertTrue(self.air.music.error)
        self.assertEqual((await self.at(_kst_ts(16, 12)))["title"], "Usual")

    async def test_published_alternatives_skip_used_signals_until_normal_notices_resume(self):
        self.limit_songs("one_play_per_day = true")
        self.listing.write_text(self.plan + f"""
[[signal]]
channel = "cinema"
title = "Green signal"
bpm = 92
sha256 = "{self.master(500)}"
""")
        await self.air.music.refresh()
        self.assertFalse(self.air.music.error)
        self.assertNotIn("panel_signal", await self.music_status("guest-c"))
        self.assertEqual((await self.music_status())["panel_signal"]["title"], "Blue signal")
        first = await self.at(_kst_ts(16, 20))
        await self.at(first["started_at"] + 1)
        preview = await self.music_status()
        self.assertEqual(preview["signal"]["title"], "Blue signal")
        self.assertEqual(preview["panel_signal"]["title"], "Green signal")
        self.assertAlmostEqual(preview["panel_signal"]["beat_seconds"], 60 / 92)
        second = await self.at(first["ends_at"])
        self.assertAlmostEqual(second["duration"], preview["panel_signal"]["seconds"])
        await self.at(second["started_at"] + 1)
        self.assertIsNone((await self.music_status())["panel_signal"])
        third = await self.at(second["ends_at"])
        self.assertEqual([x["title"] for x in (first, second, third)], ["Blue signal", "Green signal", "Usual"])

    async def test_first_eligible_cut_keeps_booked_spot_and_consumes_opening_once(self):
        await self.boot(campaign=True)
        first = await self.at(self.now)
        self.assertEqual(first["title"], "Booked")
        opened = await self.at(first["ends_at"])
        self.assertEqual(opened["title"], "Cinema doors")
        ch = self.config.station.channel("cinema")
        # A presenter may speak at the talk mark. A reserve must wait for the full opening.
        self.assertEqual(self.air.reserve._cut(self.air, ch, self.now + 1), opened["ends_at"])
        self.assertEqual(self.store.current_segment("main")["title"], "Other channel")
        for _ in range(2):
            public = self.air.public_on_air("cinema")
            self.assertEqual(public["playing"]["id"], opened["id"])
            self.assertEqual(public["playing"]["programme_music"]["talk_at"], 3.5)
        await self.boot(campaign=True)
        self.air.reconcile_on_boot()
        waiting = await self.at(opened["ends_at"])
        self.assertEqual(waiting["title"], "Blue signal")
        self.assertEqual(self.air.reserve._cut(self.air, ch, self.now + .2), waiting["started_at"] + .75)
        self.assertNotEqual((await self.at(waiting["ends_at"]))["id"], opened["id"])
        count = self.store.db.execute("SELECT count(*) FROM station_plays WHERE category='opening'").fetchone()[0]
        self.assertEqual(count, 1)

    async def test_first_word_at_mic_mark_and_next_song_stays_paired(self):
        first = await self.at(self.now)
        self.assertEqual(first["title"], "Cinema doors")
        t = self.store.upsert_track(track_id="ABCDEFGHIJK", source=TrackSource.YOUTUBE,
                                    artist="하늘", title="빛", seconds=144)
        await self.talk(track_id=t["id"])
        cut = await self.at(self.now + .5)
        self.assertEqual(cut["ends_at"], first["started_at"] + 3.5)
        voice = await self.at(cut["ends_at"])
        self.assertEqual(voice["speaker"], "host-b")
        self.assertEqual((await self.at(voice["ends_at"]))["track_id"], t["id"])

    async def test_open_question_keeps_the_next_beat_after_the_reading_delay(self):
        from readings import Readings
        from test_radio_reading_clock import book
        from voice import _atomic_write_mp3

        (self.home / "station.toml").write_text(MULTI_CHANNEL_TOML.replace(
            "[station]", "[station]\nreading_after_silence_seconds = 60\npanel_ask_timeout_seconds = 300", 1))
        self.config.reload_strict()
        story = book("example", "First page")
        for piece in story.recordings():
            _atomic_write_mp3(self.store.audio_dir / piece.filename, piece.text.encode())
        self.air.readings = Readings((story,), ())
        opened = await self.at(self.now)
        await self.talk(ask_guest="guest-c", question="가장 먼저 들린 소리는요?")
        await self.at(self.now + 1)
        question = await self.at(opened["started_at"] + 3.5)
        # Play through the silence threshold while the guest still has the floor.
        first = await self.at(question["ends_at"])
        second = await self.at(first["ends_at"])
        signal = await self.at(second["ends_at"])
        self.assertGreaterEqual(signal["started_at"] - question["ends_at"], 60)
        ask, = self.store.open_panel_asks(channel="cinema")
        self.now += 2.09
        await self.air.panel_reply(actor="guest-c", ask_id=ask["id"], decision=ReplyDecision.ACCEPT,
                                   consent=True, text="나무 문이 열렸어요.")
        guest = await self.at(signal["started_at"] + 2.25)
        self.assertEqual(guest["speaker"], "guest-c")
        self.assertTrue(guest["is_panel"])

    async def test_panel_gets_the_next_beat_without_waiting_for_the_signal_to_end(self):
        opened = await self.at(self.now)
        await self.talk(ask_guest="guest-c", question="가장 먼저 들린 소리는요?")
        await self.at(self.now + 1)
        line = await self.at(opened["started_at"] + 3.5)
        signal = await self.at(line["ends_at"])
        self.assertEqual(signal["title"], "Blue signal")
        ask = self.store.open_panel_asks(channel="cinema")[0]
        updates = []
        self.air.add_change_listener(lambda *e: updates.append(e))
        self.now += 2.09
        reply = await self.air.panel_reply(actor="guest-c", ask_id=ask["id"], decision=ReplyDecision.ACCEPT,
                                           consent=True, text="나무 문이 열렸어요.")
        cut = self.store.current_segment("cinema")
        self.assertEqual(cut["ends_at"], signal["started_at"] + 2.25)
        self.assertIn(("cinema", "music_exit", "playback",
                       {"music_id": signal["id"], "ends_at": cut["ends_at"]}), updates)
        guest = await self.at(cut["ends_at"])
        self.assertEqual((guest["id"], guest["started_at"]), (reply["segment"]["id"], cut["ends_at"]))
        self.assertEqual(guest["speaker"], "guest-c")
        self.assertTrue(guest["is_panel"])
        played = self.store.get_segment(signal["id"])
        self.assertEqual((played["status"], played["ends_at"]), (SegmentStatus.FINISHED, guest["started_at"]))

    async def test_panel_holds_declared_recordings_including_local_master_pins(self):
        master, local = "a" * 64, "local:" + "b" * 64
        (self.home / "station.toml").write_text(MULTI_CHANNEL_TOML + f"""
[[recordings]]
tracks = ["vault:{master}", "{local}"]
local_sha256 = {{ "{local}" = "{self.signal}" }}
""")
        self.config.reload_strict()
        self.air.breaks = StationBreaks(self.store.audio_dir, [*self.air.breaks.short, StationClip(
            "Different label", "Intro", "station-song.mp3", 31, 4, Rotation("original"), master,
        )])
        opened = await self.at(self.now)
        await self.talk(ask_guest="guest-c", question="무엇이 남았나요?")
        await self.at(self.now + 1)
        question = await self.at(opened["started_at"] + 3.5)
        notice = await self.at(question["ends_at"])
        self.assertEqual(notice["title"], "Usual")
        self.assertNotIn("vault:" + self.signal, self.air.scripts.reserved_tracks("cinema", self.now))

    async def test_panel_holds_an_equivalent_signal_but_keeps_a_separate_bed(self):
        master = "a" * 64
        other = self.master(1800)
        for digest in (master, self.signal, other):
            self.store.upsert_track(track_id="vault:" + digest, source=TrackSource.VAULT,
                                    artist="Station", title="Blue signal", seconds=50)
        (self.home / "station.toml").write_text(MULTI_CHANNEL_TOML + f"""
[[recordings]]
tracks = ["vault:{master}", "vault:{self.signal}"]
""")
        self.config.reload_strict()
        self.listing.write_text(self.plan + f"""
[[signal]]
channel = "cinema"
title = "Blue signal"
bpm = 80
sha256 = "{other}"
""")
        await self.air.music.refresh()
        self.air.breaks = StationBreaks(self.store.audio_dir, [*self.air.breaks.short, StationClip(
            "Blue signal", "Intro", "station-song.mp3", 31, 4, Rotation("original"), master,
        )])
        channel = self.config.station.channel("cinema")
        before = self.air._available_signal(channel, self.config.station, self.now, "show")
        held = self.air._available_signal(channel, self.config.station, self.now, "show", preparing=True)
        self.assertEqual(before.sha256, self.signal)
        self.assertEqual(held.sha256, other)
        selection = await self.music_status()
        self.assertEqual(selection["signal"]["seconds"], before.seconds)
        self.assertEqual(selection["panel_signal"]["seconds"], held.seconds)
        self.assertIsNone(self.store.current_segment("cinema"))
        self.assertIsNone(self.store.next_queued("cinema"))

    async def test_a_song_reused_as_a_signal_stays_out_of_both_sides_of_the_answer(self):
        self.air.breaks = StationBreaks(self.store.audio_dir, [*self.air.breaks.short, StationClip(
            "Also a song", "Intro", "station-song.mp3", 31, 4, Rotation("original"), self.signal,
        )])
        opened = await self.at(self.now)
        await self.talk(ask_guest="guest-c", question="가장 먼저 들린 소리는요?")
        await self.at(self.now + 1)
        question = await self.at(opened["started_at"] + 3.5)
        notice = await self.at(question["ends_at"])
        self.assertEqual(notice["title"], "Usual")
        ask, = self.store.open_panel_asks(channel="cinema")
        await self.air.panel_reply(actor="guest-c", ask_id=ask["id"], decision=ReplyDecision.ACCEPT,
                                   consent=True, text="노래가 시작되기 전의 기침이요.")
        reply = await self.at(notice["ends_at"])
        self.assertTrue(reply["is_panel"])
        self.assertEqual((await self.at(reply["ends_at"]))["title"], "Usual")

    async def test_first_tick_spans_boundary_and_stop_before_it_keeps_grace(self):
        start = self.now
        self.now = start - .01
        original = self.air._tick_channel

        async def crossing(ch, st, ts):
            self.now = start + .01
            return await original(ch, st, ts)

        self.air._tick_channel = crossing
        await self.air.tick()
        self.air._tick_channel = original
        self.assertGreater(self.air._last_tick_at, start)
        self.assertEqual((await self.at(start + .14))["title"], "Cinema doors")
        tomorrow = start + 86400
        await self.at(tomorrow - 1)
        await self.air.control(actor=None, command=ControlCommand.STOP, channel="cinema")
        self.assertIsNone(await self.at(tomorrow))
        self.assertEqual((await self.at(tomorrow + 10))["title"], "Blue signal")

    async def test_last_show_question_and_queue_do_not_block_new_opening(self):
        previous = self.store.enqueue_segment(
            kind=SegmentKind.VOICE, channel="cinema", duration=2, speaker="host-b",
            programme_key="previous", thread_id="old", now=self.now - 4,
        )
        self.store.create_panel_ask(ask_segment_id=previous["id"], guest="guest-c",
                                    prompt="이전 회차의 질문", now=self.now - 4)
        self.assertEqual((await self.at(self.now))["title"], "Cinema doors")
        self.assertEqual(self.store.get_segment(previous["id"])["status"], SegmentStatus.CANCELLED)
        self.assertEqual(self.store.count_open_panel_asks("cinema"), 0)

    async def test_slot_change_is_not_limited_by_inbox_page_size(self):
        with self.store.transaction():
            for i in range(102):
                at = self.now if i == 101 else self.now - 4
                row = self.store.enqueue_segment(
                    kind=SegmentKind.VOICE, channel="cinema", duration=2, speaker="host-b",
                    programme_key="episode", thread_id=f"thread-{i}", now=at,
                )
                last = self.store.create_panel_ask(ask_segment_id=row["id"], guest="guest-c",
                                                   prompt="인터뷰", now=at)
            self.store.withdraw_previous_questions("cinema", self.now, self.now)
        self.assertEqual(self.store.count_open_panel_asks("cinema"), 1)
        self.assertEqual(self.store.open_panel_asks(channel="cinema")[0]["id"], last["id"])

    async def test_aired_question_from_previous_slot_cannot_displace_a_booking(self):
        await self.boot(campaign=True)
        previous = self.store.enqueue_segment(
            kind=SegmentKind.VOICE, channel="cinema", duration=2, speaker="host-b",
            programme_key="previous", thread_id="old", now=self.now - 4,
        )
        self.store.create_panel_ask(ask_segment_id=previous["id"], guest="guest-c",
                                    prompt="앞선 회차의 질문", now=self.now - 4)
        self.store.start_segment(previous["id"], self.now - 4)
        self.store.finish_segment(previous["id"], SegmentStatus.FINISHED, self.now - 2)
        self.assertEqual(self.store.count_open_panel_asks("cinema"), 1)
        booking = await self.at(self.now)
        self.assertEqual(booking["title"], "Booked")
        self.assertEqual(self.store.count_open_panel_asks("cinema"), 0)
        self.assertEqual((await self.at(booking["ends_at"]))["title"], "Cinema doors")

    async def test_signal_preserves_rotation_of_originals_in_memory_and_on_restart(self):
        for restart in (False, True):
            if restart:
                self.now += 86400
                (self.home / "station.toml").write_text(
                    MULTI_CHANNEL_TOML.replace("[station]", "[station]\nrepeat_break_music = false"))
                self.config.reload_strict()
                await self.boot(original=True)
            else:
                await self.boot(original=True)
            first = await self.at(_kst_ts(16, 30) + (86400 if restart else 0))
            self.assertEqual(first["title"], "Blue signal")
            if restart:
                await self.boot(original=True)
                self.air.reconcile_on_boot()
            second = await self.at(first["ends_at"])
            self.assertEqual(second["title"], "Other channel")
            third = await self.at(second["ends_at"])
            self.assertEqual(third["title"], "Blue signal")
            if restart:
                await self.boot(original=True)
                self.air.reconcile_on_boot()
                self.assertNotEqual((await self.at(third["ends_at"]))["title"], "Other channel")

    async def test_no_extra_beat_when_regular_tick_falls_after_admitted_cut(self):
        signal = await self.at(_kst_ts(16, 7))
        self.now += 1.49
        waiter = asyncio.create_task(self.air.wait_for_boundary(60))
        await asyncio.sleep(0)
        await self.talk()
        await asyncio.wait_for(waiter, 1)
        self.assertAlmostEqual(self.air.next_tick_delay(.2), .01, places=5)
        self.assertEqual(self.store.current_segment("cinema")["ends_at"], signal["started_at"] + 1.5)
        self.assertEqual((await self.at(self.now + .11))["speaker"], "host-b")

    async def test_no_midshow_opening_and_explicit_stop_or_change_of_programme_wins(self):
        initial = await self.at(_kst_ts(16, 36))
        self.assertEqual(initial["title"], "Blue signal")
        await self.air.control(actor=None, command=ControlCommand.STOP, channel="cinema")
        self.assertIsNone(await self.at(self.now))
        self.assertNotEqual((await self.at(self.now + 15))["title"], "Cinema doors")

    async def test_requested_recording_and_introduction_both_follow_the_music(self):
        signal = await self.at(_kst_ts(16, 5))
        track = self.store.upsert_track(track_id="REQ00000001", source=TrackSource.YOUTUBE,
                                        artist="마을", title="봄", seconds=96)
        request = seed_request(self.store, channel="cinema", listener_name="listener",
                                                  query_text="봄", track_id=track["id"], now=self.now)
        self.now += 1.1
        await self.talk(track_id=track["id"], request_id=request["id"])
        cut = await self.at(self.now)
        self.assertEqual(cut["ends_at"], signal["started_at"] + 1.5)
        voice = await self.at(cut["ends_at"])
        self.assertEqual(voice["speaker"], "host-b")
        self.assertEqual((await self.at(voice["ends_at"]))["track_id"], request["track_id"])

    async def test_opening_on_the_following_day_and_no_repeat_after_clock_step(self):
        midnight = self.now
        opened = await self.at(midnight)
        await self.at(opened["ends_at"])
        await self.at(_kst_ts(18, 0))
        self.assertNotEqual((await self.at(midnight))["title"], "Cinema doors")
        later = await self.at(midnight + 86400)
        self.assertEqual(later["title"], "Cinema doors")
        self.assertNotEqual(opened["id"], later["id"])

    async def test_signal_preserves_a_campaign_that_can_return_inside_its_window(self):
        # A campaign may air up to eight minutes after its reserved minute.
        # Four hours after a late start the same recording can be used again.
        path = self.home / "station.toml"
        path.write_text(path.read_text().replace("start_hour = 16", "start_hour = 8"))
        self.config.reload_strict()
        start = self.now
        campaign = StationClip("Booked", "Campaign", "station-booked.mp3", 12, None, Rotation(
            "campaign", minute=0, channels=("cinema",), start=start - 8 * 3600, end=start + 3600))
        (self.store.audio_dir / campaign.filename).write_bytes(b"ID3AUDIO")
        reel = self.air.breaks
        self.air.breaks = StationBreaks(self.store.audio_dir, [*reel.short, *reel.music, campaign])
        self.assertEqual((await self.at(_kst_ts(12, 7) + 30))["title"], "Booked")
        signal = await self.at(_kst_ts(16, 7) + 10)
        self.assertEqual(signal["title"], "Blue signal")
        self.assertEqual(signal["ends_at"], _kst_ts(16, 7) + 30)
        self.assertEqual((await self.at(signal["ends_at"]))["title"], "Booked")

    async def test_opening_leaves_a_short_campaign_window_after_a_late_previous_start(self):
        path = self.home / "station.toml"
        path.write_text(MULTI_CHANNEL_TOML.replace("start_hour = 16", "start_hour = 8"))
        self.config.reload_strict()
        start = self.now
        campaign = StationClip("Booked", "Campaign", "station-booked.mp3", 12, None, Rotation(
            "campaign", minute=0, channels=("cinema",), start=start - 8 * 3600, end=start + 18))
        (self.store.audio_dir / campaign.filename).write_bytes(b"ID3AUDIO")
        reel = self.air.breaks
        self.air.breaks = StationBreaks(self.store.audio_dir, [*reel.short, *reel.music, campaign])
        self.assertEqual((await self.at(_kst_ts(12, 0) + 5))["title"], "Booked")
        # The next showing starts at 16. The same spot can air at 16:00:05
        # and has to finish by 16:00:18. The uncut opening would hide it.
        path.write_text(MULTI_CHANNEL_TOML)
        self.config.reload_strict()
        bridge = await self.at(start)
        self.assertEqual(bridge["ends_at"], start + 5)
        self.assertEqual((await self.at(bridge["ends_at"]))["title"], "Booked")

    async def test_short_signal_yields_at_slot_end(self):
        until = _kst_ts(18, 0)
        item = await self.at(until - 4)
        self.assertEqual(item["title"], "Blue signal")
        self.assertEqual(item["ends_at"], until)
        self.assertIsNone(await self.at(until))

    async def test_restart_long_after_a_booked_spot_does_not_open_midshow(self):
        await self.boot(campaign=True)
        booked = await self.at(self.now)
        self.assertEqual(booked["title"], "Booked")
        self.now = _kst_ts(16, 36)
        await self.boot(campaign=True)
        self.air.reconcile_on_boot()
        self.assertEqual((await self.at(self.now))["title"], "Blue signal")

    async def test_long_clock_gap_cannot_replay_an_unobserved_opening(self):
        await self.at(_kst_ts(15, 59))
        self.assertEqual((await self.at(_kst_ts(16, 36)))["title"], "Blue signal")

    async def test_restart_at_the_end_of_a_booked_spot_still_opens_the_show(self):
        await self.boot(campaign=True)
        booked = await self.at(self.now)
        self.assertEqual(booked["title"], "Booked")
        self.now = booked["ends_at"] + .1
        await self.boot(campaign=True)
        self.air.reconcile_on_boot()
        self.assertEqual((await self.at(self.now))["title"], "Cinema doors")

    async def test_the_opening_follows_the_exact_title_accepted_by_the_programme_desk(self):
        title = "극장 \U0001faea"
        self.air.config = self.config = LiveConfig(self.home, schedule_provider=self.store.list_channel_slots)
        worker = RadioWorker(self.store, self.config, TrackSearcher(self.store), self.air)
        attach_station_host(self, worker)
        result = await worker.call("lane_operator", {"tool": "radio_configure", "arguments": {
            "action": "set_schedule", "channel_id": "cinema",
            "slots": [{"start_hour": 16, "end_hour": 18, "title": title, "host": "host-b"}],
        }})
        self.assertEqual(result["structuredContent"]["status"], "confirmed", result)
        show, = self.config.station.channel("cinema").shows
        self.assertEqual(show.title, title)
        self.assertIsNone(self.air.music.lookup("cinema", show=show))
        self.listing.write_text(self.plan.replace("Afternoon Cinema", title))
        await self.air.music.refresh()
        self.assertFalse(self.air.music.error)
        self.assertEqual(self.air.music.lookup("cinema", show=show).sha256, self.opening)
        self.assertEqual((await self.at(self.now))["title"], "Cinema doors")

    async def test_rejected_or_withdrawn_programme_files_cannot_play(self):
        self.listing.write_text(self.plan.replace('station_owned = true', 'station_owned = false'))
        await self.air.music.refresh()
        self.assertTrue(self.air.music.error)
        self.assertEqual((await self.at(self.now))["title"], "Usual")
        self.listing.write_text(self.plan)
        await self.air.music.refresh()
        now = await self.at(self.now + 9)
        self.assertEqual(now["title"], "Blue signal")
        self.listing.rename(self.home / "programme-music.next.toml")
        await self.air.music.refresh()
        self.assertEqual((await self.at(self.now + 1))["title"], "Usual")
        self.assertEqual(self.store.get_segment(now["id"])["status"], SegmentStatus.FAILED)

    async def test_cannot_start_an_unverified_or_reassigned_opening(self):
        self.listing.write_text(self.plan.replace("Afternoon Cinema", "Other show"))
        await self.air.music.refresh()
        self.assertEqual((await self.at(self.now))["title"], "Blue signal")
        path = self.home / "programme-music" / (self.opening + ".mp3")
        path.write_bytes(b"substituted file")
        self.listing.write_text(self.plan)
        await self.air.music.refresh()
        self.assertTrue(self.air.music.error)
        self.assertFalse(self.air.music.library)
