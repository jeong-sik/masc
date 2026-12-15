"""End-to-end emergency music tests with an isolated schedule, reviewer and station voice."""
import hashlib
import json
from pathlib import Path
import sys
import tempfile
import unittest

sys.path.insert(0, str(Path(__file__).resolve().parent))
from test_radio_addon import FakeVoice, MULTI_CHANNEL_TOML, _kst_ts
from air import AirEngine
from models import LiveConfig, PlaybackMode, SegmentStatus, TrackSource
from script_desk import Verdict
from station_breaks import Rotation, StationBreaks, StationClip
from store import RadioStore


class EmergencyMusic(unittest.IsolatedAsyncioTestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.home = Path(tmp.name)
        self.path = self.home / "music-reserve.json"
        config = self.home / "station.toml"
        config.write_text(MULTI_CHANNEL_TOML.replace(
            "[station]", "[station]\nstation_music = false\none_song_ahead = true\none_play_per_day = true", 1,
        ))
        config.chmod(0o600)
        self.now = _kst_ts(16, 12)
        self.store = RadioStore(self.home / "state")
        self.addCleanup(self.store.close)
        self.voice = FakeVoice(self.store.audio_dir)
        self.config = LiveConfig(self.home)
        self.air = AirEngine(self.store, self.config, self.voice, clock=lambda: self.now,
                             wired_outputs={"script_review", "script-host-a", "mic-host-a", "panel-guest-c"})
        self.addAsyncCleanup(self.air.shutdown)
        self.track = self.store.upsert_track(
            track_id="ABCDEFGHIJK", source=TrackSource.YOUTUBE, artist="하늘", title="먼 바다", seconds=221,
        )
        self.member = self.config.station.channel("main")

    def configure(self, **options):
        doc = {"version": 1, "channels": ["main"], "after_seconds": 20, "min_seconds": 180,
               "introductions": ["지난 {month}월 {day}일의 선곡입니다. {artist}, {title}."]}
        self.path.write_text(json.dumps({**doc, **options}))
        self.path.chmod(0o600)

    def reel(self):
        clips = []
        for kind, duration, start in (("bumper", 10, None), ("original", 50, 2)):
            name = f"station-{kind}.mp3"
            (self.store.audio_dir / name).write_bytes(b"ID3" + bytes(512))
            rotation = Rotation(kind, channels=("cinema",) if start else ("main",))
            clips.append(StationClip(kind, kind, name, duration, start, rotation))
        self.air.breaks = StationBreaks(self.store.audio_dir, clips)

    async def boundary(self):
        self.now = self.store.current_segment()["ends_at"]
        await self.air.tick()
        return self.store.current_segment()

    async def history(self, *, reviewed=True, next_day=True):
        draft = await self.air.speak(actor="host-a", channel="main", text="그 시절 얘기는 여기까지. {song}.",
                                     consent=True, delivery="scripted" if reviewed else "ad_lib",
                                     listen_for="첫 소절의 휘파람을 들어 보세요.", track_id=self.track["id"])
        if reviewed:
            event = self.store.db.execute("SELECT review_event_id FROM radio_script_versions WHERE script_id=?",
                                          (draft["script_id"],)).fetchone()[0]
            await self.air.scripts.review("editor", draft["script_id"], 1, Verdict.APPROVE, None, None, event, None)
        await self.air.tick()
        self.assertEqual((await self.boundary())["track_id"], self.track["id"])
        self.now = self.store.current_segment()["ends_at"]
        await self.air.tick()
        if next_day:
            self.now += 86400
        self.reel()
        self.configure()
        await self.air.tick()
        self.assertEqual(self.store.current_segment()["title"], "bumper")

    async def prepare(self):
        await self.air.reserve.refresh(self.air, self.home)

    async def gap(self):
        for _ in range(2):
            self.assertEqual((await self.boundary())["title"], "bumper")
        await self.prepare()

    async def test_instrumental_wait_hands_back_to_ready_reserve_instead_of_running_to_end(self):
        await self.history()
        body = (bytes.fromhex("fffb9000") + bytes(413)) * 2000
        digest = hashlib.sha256(body).hexdigest()
        root = self.home / "programme-music"
        root.mkdir()
        (root / (digest + ".mp3")).write_bytes(body)
        (self.home / "programme-music.toml").write_text(f"""station_owned=true
[[signal]]
channel="main"
title="Instrumental"
bpm=60
sha256="{digest}"
""")
        await self.air.music.refresh()
        signal = await self.boundary()
        self.assertEqual(signal["title"], "Instrumental")
        self.now += 12.25
        await self.prepare()
        await self.air.tick()
        self.assertEqual(self.store.current_segment()["ends_at"], signal["started_at"] + 13)
        self.assertEqual((await self.boundary())["kind"], "voice")
        self.assertEqual((await self.boundary())["track_id"], self.track["id"])

    async def test_one_fresh_station_intro_and_reviewed_external_song_after_real_notices(self):
        await self.history()
        spoken = len(self.voice.calls)
        await self.prepare()
        await self.boundary()
        await self.prepare()
        self.assertEqual(len(self.voice.calls), spoken)
        await self.boundary()
        await self.prepare()
        self.assertEqual(len(self.voice.calls), spoken + 1)
        self.assertEqual(self.voice.calls[-1][0], "station")
        self.assertIn("하늘, 먼 바다", self.voice.calls[-1][1])
        self.assertNotIn("그 시절", self.voice.calls[-1][1])
        self.assertFalse(self.store.next_queued("main"))
        intro = await self.boundary()
        self.assertEqual((intro["kind"], intro["speaker"]), ("voice", "station"))
        self.assertEqual(self.store.queued_song_after("main", intro["id"]), self.store.next_queued("main")["id"])
        song = await self.boundary()
        self.assertEqual((song["track_id"], song["speaker"]), (self.track["id"], "station"))
        self.assertAlmostEqual(song["ends_at"] - song["started_at"], 221)
        self.assertEqual(self.air.public_on_air("main")["playing"]["track"]["source"], "youtube")
        self.assertEqual(self.store.playlist("main", now=self.now + 1)[0]["track_id"], self.track["id"])
        self.assertTrue(any(json.loads(sig["payload_json"]).get("reason") == "prepare_script"
                            for sig in self.store.due_signals(self.now, limit=60)))
        await self.boundary()
        await self.gap()
        self.assertEqual((await self.boundary())["title"], "bumper")
        self.assertEqual(len(self.voice.calls), spoken + 1)

    async def test_a_traffic_report_between_notices_continues_the_wait(self):
        await self.history()
        name = "station-traffic.mp3"
        (self.store.audio_dir / name).write_bytes(b"ID3" + bytes(512))
        report = StationClip("traffic", "traffic", name, 10, None, Rotation("traffic"))

        def ready_once(store, channel, *_, **__):
            return None if store.traffic_since(channel, 0) else report

        self.air.traffic.fill = ready_once
        self.assertEqual((await self.boundary())["title"], "traffic")
        self.assertEqual((await self.boundary())["title"], "bumper")
        spoken = len(self.voice.calls)
        await self.prepare()
        self.assertEqual(len(self.voice.calls), spoken + 1)
        self.assertIn("하늘, 먼 바다", self.voice.calls[-1][1])

    async def return_after_clock_correction(self):
        from unittest.mock import patch
        from models import ControlCommand

        await self.history()
        start = self.now
        report = StationClip("Weather", "Weather", "weather-r.mp3", 15, None,
                             Rotation("weather", start=start, end=start + 1000))
        (self.store.audio_dir / report.filename).write_bytes(b"ID3" + bytes(512))
        with patch.object(self.air.weather, "fill", return_value=report):
            weather = await self.boundary()
        self.assertEqual(weather["title"], "Weather")
        await self.air.speak(actor="host-a", channel="main", consent=True, delivery="ad_lib",
                             text="다시 이야기 나누죠.")
        self.now = weather["ends_at"]
        await self.air.control(actor=None, command=ControlCommand.PAUSE)
        # The host now has an earlier wall-clock start than the weather they followed.
        self.now = start + 5
        await self.air.control(actor=None, command=ControlCommand.RESUME)
        self.assertEqual(self.store.current_segment()["speaker"], "host-a")

    async def test_clock_rollback_keeps_a_weather_report_before_the_returning_host(self):
        await self.return_after_clock_correction()
        first = await self.boundary()
        self.assertEqual(first["title"], "bumper")
        self.now = first["ends_at"] - 0.5
        await self.prepare()
        self.assertNotIn("main", self.air.reserve.prepared)
        self.assertEqual((await self.boundary())["title"], "bumper")
        self.now = self.store.current_segment()["ends_at"]
        await self.prepare()
        self.assertIn("main", self.air.reserve.prepared)

    async def test_old_weather_cannot_reenter_the_wait_after_several_late_notices(self):
        await self.return_after_clock_correction()
        self.configure(after_seconds=40)
        self.now += 30
        await self.air.tick()
        for _ in range(2):
            self.assertEqual((await self.boundary())["title"], "bumper")
        # The three saved handoffs are notices now. The old weather is still
        # dated later than the last presenter, but aired before that presenter.
        self.now += 8
        await self.prepare()
        self.assertNotIn("main", self.air.reserve.prepared)
        await self.boundary()
        self.now = self.store.current_segment()["ends_at"]
        await self.prepare()
        self.assertIn("main", self.air.reserve.prepared)

    async def test_only_the_last_confirmed_notice_counts_on_the_first_start_after_upgrade(self):
        await self.history()
        second = await self.boundary()
        # Older stations knew the last start and the theme decision, but not
        # how many announcements actually preceded this one.
        self.store.set_meta("break_music:main", json.dumps([second["id"], 0]))
        await self.assert_a_fresh_wait()

    async def test_restart_keeps_the_same_wait_without_counting_the_time_off_air(self):
        await self.history()
        self.configure(after_seconds=50)
        for _ in range(3):
            self.assertEqual((await self.boundary())["title"], "bumper")
        self.now = self.store.current_segment()["ends_at"] + 90
        await self.air.shutdown()
        self.store.close()
        self.store = RadioStore(self.home / "state")
        self.addCleanup(self.store.close)
        self.air = AirEngine(self.store, self.config, self.voice, clock=lambda: self.now)
        self.addAsyncCleanup(self.air.shutdown)
        self.reel()
        self.air.reconcile_on_boot()
        await self.air.tick()
        self.assertEqual(self.store.current_segment()["title"], "bumper")
        self.now = self.store.current_segment()["ends_at"] - 1
        await self.prepare()
        self.assertNotIn("main", self.air.reserve.prepared)
        self.now += 1
        await self.prepare()
        self.assertIn("main", self.air.reserve.prepared)

    async def test_a_booked_advert_neither_starts_nor_restarts_the_wait(self):
        from datetime import datetime
        await self.history()
        due = self.store.current_segment()["ends_at"]
        minute = datetime.fromtimestamp(due, self.config.station.tz()).minute
        ad = StationClip("Ad", "Ad", "station-ad.mp3", 20, None, Rotation("ad", minute=minute))
        (self.store.audio_dir / ad.filename).write_bytes(b"ID3" + bytes(512))
        self.air.breaks = StationBreaks(self.store.audio_dir, [*self.air.breaks.short, *self.air.breaks.music, ad])
        spoken = len(self.voice.calls)
        self.assertEqual((await self.boundary())["title"], "Ad")
        self.now = self.store.current_segment()["ends_at"]
        await self.prepare()
        self.assertNotIn("main", self.air.reserve.prepared)
        self.assertEqual((await self.boundary())["title"], "bumper")
        await self.prepare()
        self.assertNotIn("main", self.air.reserve.prepared)
        self.assertEqual((await self.boundary())["title"], "bumper")
        await self.prepare()
        self.assertEqual(len(self.voice.calls), spoken + 1)

    async def test_a_skipped_campaign_breaks_the_wait_even_though_it_never_counts(self):
        from datetime import datetime
        from models import ControlCommand

        await self.history()
        due = self.store.current_segment()["ends_at"]
        minute = datetime.fromtimestamp(due, self.config.station.tz()).minute
        campaign = StationClip("Campaign", "Campaign", "station-campaign.mp3", 20, None,
                               Rotation("campaign", minute=minute, start=due - 60, end=due + 600))
        (self.store.audio_dir / campaign.filename).write_bytes(b"ID3" + bytes(512))
        self.air.breaks = StationBreaks(self.store.audio_dir, [*self.air.breaks.short, *self.air.breaks.music, campaign])
        self.assertEqual((await self.boundary())["title"], "Campaign")
        self.now += 3
        await self.air.control(actor=None, channel="main", command=ControlCommand.SKIP)
        self.assertEqual(self.store.current_segment()["title"], "bumper")
        await self.assert_a_fresh_wait()

    async def test_a_failed_report_breaks_the_wait_before_the_next_notice(self):
        from unittest.mock import patch

        await self.history()
        report = StationClip("Weather", "Weather", "weather-r.mp3", 15, None,
                             Rotation("weather", start=self.now, end=self.now + 1000))
        audio = self.store.audio_dir / report.filename
        audio.write_bytes(b"ID3" + bytes(512))
        with patch.object(self.air.weather, "fill", return_value=report):
            weather = await self.boundary()
        self.assertEqual(weather["title"], "Weather")
        self.now += 3
        audio.unlink()
        await self.air.tick()
        self.assertEqual(self.store.get_segment(weather["id"])["status"], SegmentStatus.FAILED)
        self.assertEqual(self.store.current_segment()["title"], "bumper")
        await self.assert_a_fresh_wait()

    async def assert_a_fresh_wait(self):
        self.now = self.store.current_segment()["ends_at"]
        await self.prepare()
        self.assertNotIn("main", self.air.reserve.prepared)
        self.assertEqual((await self.boundary())["title"], "bumper")
        self.now = self.store.current_segment()["ends_at"]
        await self.prepare()
        self.assertIn("main", self.air.reserve.prepared)

    async def test_unreviewed_history_is_not_eligible(self):
        await self.history(reviewed=False)
        await self.gap()
        self.assertEqual((await self.boundary())["title"], "bumper")

    async def test_song_cooldown_excludes_yesterdays_reviewed_song(self):
        await self.history()
        station = self.home / "station.toml"
        station.write_text(station.read_text().replace("[station]", "[station]\nsong_cooldown_hours = 48", 1))
        self.config.reload_strict()
        await self.gap()
        self.assertEqual((await self.boundary())["title"], "bumper")

    async def test_already_played_today_is_not_eligible(self):
        await self.history(next_day=False)
        await self.gap()
        self.assertEqual((await self.boundary())["title"], "bumper")

    async def test_new_host_line_wins_over_the_uncommitted_song(self):
        await self.history()
        await self.gap()
        live = await self.air.speak(actor="host-a", channel="main", consent=True, delivery="ad_lib",
                                    text="다시 이야기 나누죠.")
        self.assertEqual((await self.boundary())["id"], live["voice_segment"]["id"])
        self.assertIsNone(self.store.next_queued("main"))
        self.assertEqual((await self.boundary())["title"], "bumper")

    async def test_request_hold_allows_reserve_without_consuming_the_pending_request(self):
        await self.history()
        path = self.home / "station.toml"
        path.write_text(path.read_text().replace("[station]", "[station]\nrequest_hold_seconds = 45"))
        self.config.reload_strict()
        request = self.store.add_listener_request(channel="main", listener_name="L", query_text="신청",
                                                  now=self.now - 30)
        await self.boundary()
        await self.prepare()
        self.assertNotIn("main", self.air.reserve.prepared)
        await self.boundary()
        await self.prepare()
        self.assertIn("main", self.air.reserve.prepared)
        self.assertEqual((await self.boundary())["kind"], "voice")
        self.assertEqual((await self.boundary())["track_id"], self.track["id"])
        self.assertEqual(self.store.get_listener_request(request["id"]), request)

    async def test_request_hold_leaves_the_requested_recording_for_the_presenter(self):
        await self.history()
        path = self.home / "station.toml"
        path.write_text(path.read_text().replace("[station]", "[station]\nrequest_hold_seconds = 45"))
        self.config.reload_strict()
        other = self.store.upsert_track(track_id="apple:123456789", source=TrackSource.APPLE_MUSIC,
                                        artist=self.track["artist"], title=self.track["title"], seconds=221)
        self.store.add_listener_request(channel="main", listener_name="L", query_text="그 곡",
                                        track_id=other["id"], now=self.now - 60)
        await self.gap()
        self.assertNotIn("main", self.air.reserve.prepared)
        self.assertEqual(self.store.count_pending_requests("main"), 1)

    async def test_new_request_before_the_cut_defers_the_station(self):
        await self.history()
        await self.gap()
        self.store.add_listener_request(channel="main", listener_name="L", query_text="신청", now=self.now)
        self.assertEqual((await self.boundary())["title"], "bumper")
        self.assertIsNone(self.store.next_queued("main"))

    async def test_private_file_removal_retires_a_prepared_intro(self):
        await self.history()
        await self.gap()
        self.path.unlink()
        self.assertEqual((await self.boundary())["title"], "bumper")
        self.assertIsNone(self.store.next_queued("main"))

    async def test_station_pronunciation_and_listening_note_cannot_choose_the_track(self):
        await self.history()
        credit = {"match": "하늘 - 먼 바다", "artist": "가수 하늘", "title": "먼 바다",
                  "note": "휘파람에 귀 기울여 보세요."}
        self.configure(credits={self.track["id"]: credit, "not-a-track": credit})
        await self.gap()
        intro = await self.boundary()
        self.assertIn("가수 하늘, 먼 바다", intro["text"])
        self.assertIn(credit["note"], intro["text"])
        self.assertEqual((await self.boundary())["track_id"], self.track["id"])

    async def test_changed_catalog_label_cannot_speak_a_stale_credit(self):
        await self.history()
        self.configure(credits={self.track["id"]: {"match": "Different artist - Different song",
                                                   "artist": "Wrong", "title": "Different song"}})
        await self.gap()
        self.assertNotIn("Wrong", self.voice.calls[-1][1])
        self.assertEqual((await self.boundary())["speaker"], "station")

    async def test_no_reviewed_song_is_selected_for_a_disabled_or_rehearsing_channel(self):
        await self.history()
        before = len(self.voice.calls)
        self.path.unlink()
        await self.gap()
        self.configure(channels=["cinema"])
        await self.prepare()
        self.configure()
        self.store.set_mode(PlaybackMode.REHEARSAL, now=self.now)
        await self.prepare()
        self.assertEqual(len(self.voice.calls), before)
        self.assertFalse(self.air.reserve.prepared)

    async def test_same_title_cannot_be_read_from_a_different_catalog_recording(self):
        await self.history()
        await self.gap()
        self.store.upsert_track(track_id=self.track["id"], source=TrackSource.YOUTUBE, artist="다른 가수",
                                title=self.track["title"], seconds=221)
        self.assertEqual((await self.boundary())["title"], "bumper")
        self.assertIsNone(self.store.next_queued("main"))

    async def test_tts_failure_never_leaves_an_unannounced_song(self):
        await self.history()
        from unittest.mock import patch
        with patch.object(self.voice, "synthesize", return_value=(None, 0.0)):
            await self.gap()
        self.assertEqual((await self.boundary())["title"], "bumper")
        self.assertIsNone(self.store.next_queued("main"))

    async def test_a_song_in_review_is_not_a_reserve_candidate(self):
        await self.history()
        draft = await self.air.speak(actor="host-a", channel="main", consent=True, delivery="scripted",
                                     text="지금은 이 곡입니다. {song}", track_id=self.track["id"])
        self.assertEqual(draft["state"], "in_review")
        await self.gap()
        self.assertEqual((await self.boundary())["title"], "bumper")
        self.assertIsNone(self.store.next_queued("main"))

    async def reserve_different_song(self):
        track = self.store.upsert_track(track_id="ZBCDEFGHIJK", source=TrackSource.YOUTUBE,
                                        artist="바다", title="먼 하늘", seconds=231)
        draft = await self.air.speak(actor="host-a", channel="main", consent=True, delivery="scripted",
                                     text="다음 곡으로 골랐어요. {song}", track_id=track["id"])
        self.assertEqual(draft["state"], "in_review")
        self.assertTrue(self.air.scripts.next_song_reserved("main"))

    async def test_pending_different_song_owns_the_single_slot_before_synthesis(self):
        await self.history()
        await self.reserve_different_song()
        before = len(self.voice.calls)
        await self.gap()
        self.assertEqual(len(self.voice.calls), before)
        self.assertFalse(self.air.reserve.prepared)

    async def test_new_reservation_after_synthesis_keeps_the_only_song_slot(self):
        await self.history()
        await self.gap()
        await self.reserve_different_song()
        self.assertEqual((await self.boundary())["title"], "bumper")
        self.assertIsNone(self.store.next_queued("main"))

    async def test_do_not_play_a_replaced_intro_even_at_the_same_path(self):
        await self.history()
        await self.gap()
        clip = self.air.reserve.prepared["main"].clip
        (self.store.audio_dir / clip.filename).write_bytes(b"ID3" + bytes(1234))
        self.assertEqual((await self.boundary())["title"], "bumper")
        self.assertIsNone(self.store.next_queued("main"))

    async def linked_pick(self):
        cfg = self.home / "station.toml"
        cfg.write_text(cfg.read_text().replace("[station]", "[station]\nprefer_auto_sources = true", 1)
                       + '\n[[recordings]]\ntracks = ["apple:123456789", "ABCDEFGHIJK"]\n')
        self.config.reload_strict()
        self.track = self.store.upsert_track(track_id="apple:123456789", source=TrackSource.APPLE_MUSIC,
                                             artist="하늘", title="먼 바다", seconds=221)
        await self.history()
        await self.gap()
        self.assertEqual(self.air.reserve.prepared["main"].recording.track_id, self.track["id"])

    def unlink_auto_source(self):
        self.store.upsert_track(track_id="ABCDEFGHIJK", source=TrackSource.YOUTUBE,
                                artist="하늘", title="먼 바다", seconds=201)

    def exclude_video(self):
        cfg = self.home / "station.toml"
        cfg.write_text(cfg.read_text().replace(
            "[station]", '[station]\nunavailable_youtube_embeds = ["ABCDEFGHIJK"]', 1,
        ))
        self.config.reload_strict()

    async def test_rejected_embed_is_not_announced_even_without_search_preference(self):
        await self.history()
        self.exclude_video()
        await self.gap()
        self.assertNotIn("main", self.air.reserve.prepared)
        self.assertEqual((await self.boundary())["title"], "bumper")

    async def test_rejected_linked_embed_withdraws_a_prepared_reserve(self):
        await self.linked_pick()
        self.exclude_video()
        self.assertIsNone(self.air.reserve.hint(self.air, "main", self.now))
        await self.prepare()
        self.assertNotIn("main", self.air.reserve.prepared)
        self.assertEqual((await self.boundary())["title"], "bumper")
        self.assertIsNone(self.store.next_queued("main"))

    async def test_excluding_an_embed_during_the_intro_does_not_swap_the_recording(self):
        await self.linked_pick()
        self.assertEqual((await self.boundary())["kind"], "voice")
        self.exclude_video()
        self.assertEqual((await self.boundary())["title"], "bumper")
        self.assertIsNone(self.store.next_queued("main"))

    async def test_loss_of_the_automatic_provider_before_the_intro(self):
        await self.linked_pick()
        self.unlink_auto_source()
        self.assertEqual((await self.boundary())["title"], "bumper")
        self.assertIsNone(self.store.next_queued("main"))

    async def test_loss_of_the_automatic_provider_during_the_intro(self):
        await self.linked_pick()
        self.assertEqual((await self.boundary())["kind"], "voice")
        self.unlink_auto_source()
        self.assertEqual((await self.boundary())["title"], "bumper")
        self.assertIsNone(self.store.next_queued("main"))

    async def late_music(self, *, reboot):
        await self.history()
        self.now = _kst_ts(23, 55) + 40 + 86400
        await self.air.tick()
        await self.gap()
        intro = await self.boundary()
        self.assertEqual(intro["kind"], "voice")
        track = self.store.next_queued("main")
        self.assertEqual(track["kind"], "track")
        self.now = intro["ends_at"] + 8
        if reboot:
            self.air = AirEngine(self.store, self.config, self.voice, clock=lambda: self.now)
            self.addAsyncCleanup(self.air.shutdown)
            self.reel()
            self.air.reconcile_on_boot()
        await self.air.tick()
        self.assertEqual(self.store.get_segment(track["id"])["status"], SegmentStatus.CANCELLED)
        self.assertEqual(self.store.current_segment()["title"], "bumper")

    async def test_missed_deadline_cannot_start_a_partial_song(self):
        await self.late_music(reboot=False)

    async def test_deadline_survives_a_restart_after_the_intro(self):
        await self.late_music(reboot=True)

    async def test_keep_an_announced_song_when_restarting_on_time_without_the_policy(self):
        await self.history()
        await self.gap()
        intro = await self.boundary()
        self.assertEqual(intro["kind"], "voice")
        self.path.unlink()
        self.air = AirEngine(self.store, self.config, self.voice, clock=lambda: self.now)
        self.addAsyncCleanup(self.air.shutdown)
        self.reel()
        self.air.reconcile_on_boot()
        song = await self.boundary()
        self.assertEqual(song["track_id"], self.track["id"])
        self.assertEqual(song["ends_at"] - song["started_at"], 221)

    async def test_a_late_clock_cannot_consume_the_reserved_advertising_window(self):
        await self.history()
        self.now = _kst_ts(16, 55) + 40 + 86400
        await self.air.tick()
        ad = StationClip("Ad", "Ad", "station-ad.mp3", 12, None, Rotation("ad", minute=0))
        (self.store.audio_dir / ad.filename).write_bytes(b"ID3" + bytes(512))
        self.air.breaks = StationBreaks(self.store.audio_dir, [*self.air.breaks.short, *self.air.breaks.music, ad])
        await self.gap()
        intro = await self.boundary()
        self.assertEqual(intro["kind"], "voice")
        queued = self.store.next_queued("main")
        self.now = intro["ends_at"] + 8
        await self.air.tick()
        self.assertEqual(self.store.get_segment(queued["id"])["status"], SegmentStatus.CANCELLED)
        self.assertEqual(self.store.current_segment()["title"], "bumper")

    async def test_rejected_pair_rolls_back_both_segments_and_resumes_the_reel(self):
        from unittest.mock import patch
        await self.history()
        await self.gap()
        with patch.object(self.store, "attach_intro", side_effect=ValueError("fixture failure")):
            self.assertEqual((await self.boundary())["title"], "bumper")
        self.assertIsNone(self.store.next_queued("main"))
        self.assertFalse(self.store.db.execute("SELECT 1 FROM station_plays WHERE category='reserve'").fetchone())

    async def test_malformed_operator_settings_do_not_take_the_clock_down(self):
        await self.history()
        await self.gap()
        self.configure(introductions=["{artist.upper} {title}"])
        self.assertEqual((await self.boundary())["title"], "bumper")
        self.assertIsNone(self.store.next_queued("main"))

    async def test_changing_station_voice_settings_invalidates_an_unplayed_pick(self):
        await self.history()
        await self.gap()
        config = self.home / "station.toml"
        config.write_text(config.read_text().replace('language = "ko"', 'language = "en"'))
        self.config.reload_strict()
        self.assertEqual((await self.boundary())["title"], "bumper")

    async def test_cannot_cross_the_next_scheduled_spot_or_the_show_boundary(self):
        await self.history()
        self.now = _kst_ts(23, 57) + 86400
        await self.air.tick()
        await self.gap()
        self.assertFalse(self.air.reserve.prepared)
        self.assertEqual((await self.boundary())["title"], "bumper")

    async def test_a_new_timed_campaign_before_playout_protects_its_booking(self):
        await self.history()
        await self.gap()
        self.assertIn("main", self.air.reserve.prepared)
        from datetime import datetime
        minute = datetime.fromtimestamp(self.now, self.config.station.tz()).minute + 2
        ad = StationClip("Ad", "Ad", "station-ad.mp3", 12, None, Rotation("ad", minute=minute))
        (self.store.audio_dir / ad.filename).write_bytes(b"ID3" + bytes(512))
        self.air.breaks = StationBreaks(self.store.audio_dir, [*self.air.breaks.short, *self.air.breaks.music, ad])
        self.assertEqual((await self.boundary())["title"], "bumper")
        self.assertIsNone(self.store.next_queued("main"))

    async def test_live_panel_has_the_floor_even_if_there_have_been_many_notices(self):
        await self.history()
        await self.gap()
        self.assertIn("main", self.air.reserve.prepared)
        question = await self.air.speak(actor="host-a", channel="main", consent=True, delivery="ad_lib",
                                        ask_guest="guest-c", text="가장 기억나는 소리는요?")
        self.assertEqual((await self.boundary())["id"], question["voice_segment"]["id"])
        await self.boundary()
        await self.gap()
        self.assertIsNone(self.store.next_queued("main"))
        self.assertEqual((await self.boundary())["title"], "bumper")

    async def test_new_information_wins_the_boundary(self):
        await self.history()
        await self.gap()
        from unittest.mock import patch
        report = StationClip("News", "News", "weather-r.mp3", 17, None,
                             Rotation("weather", start=self.now, end=self.now + 100))
        (self.store.audio_dir / report.filename).write_bytes(b"ID3" + bytes(512))
        with patch.object(self.air.weather, "fill", return_value=report):
            self.assertEqual((await self.boundary())["title"], "News")
        self.assertIsNone(self.store.next_queued("main"))
