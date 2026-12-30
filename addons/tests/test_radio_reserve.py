"""End-to-end emergency music tests with an isolated schedule, reviewer and station voice."""
from dataclasses import replace
import hashlib
import json
from pathlib import Path
import sys
import tempfile
import unittest
from unittest.mock import patch

sys.path.insert(0, str(Path(__file__).resolve().parent))
from radio_fixture import FakeVoice, MULTI_CHANNEL_TOML, _kst_ts
from air import AirEngine
from models import LiveConfig, PlaybackMode, RequestStatus, SegmentStatus, TrackSource
from reserve_music import Recording, _introduction_credit
from script_desk import Verdict
from search import TrackSearcher, _read_upload, _youtube_row
from station_breaks import Rotation, StationBreaks, StationClip
from store import RadioStore
from voice import VoiceSynthesizer
from worker import RadioWorker


class ReserveStation(unittest.IsolatedAsyncioTestCase):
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

    async def reserve_status(self, actor="host-a", channel="main", *, discussion=False):
        search = TrackSearcher(self.store, allow_youtube=False, allow_live_network=False)
        worker = RadioWorker(self.store, self.config, search, self.air)
        reply = await worker.call("lane_call", {
            "tool": "radio_status", "arguments": {"channel": channel, "discussion": discussion},
            "caller": {"kind": "keeper", "name": actor},
        })
        self.assertFalse(reply.get("isError"), reply)
        return reply["structuredContent"]["channel"].get("music_reserve")


class EmergencyMusic(ReserveStation):
    async def test_reserve_report_matches_the_clock_and_is_private(self):
        self.assertIsNone(await self.reserve_status())
        await self.history()
        free = {"min_seconds": 180, "reviewed_and_aired": 1, "held": 0, "too_short": 0,
                "unavailable_source": 0, "missing_introduction_credit": 0, "available": 1}
        self.assertEqual(await self.reserve_status(), free)
        self.assertEqual(await self.reserve_status(discussion=True), free)
        self.assertIsNone(await self.reserve_status("guest-c"))
        self.assertIsNone(await self.reserve_status("host-b", "cinema"))
        self.assertNotIn("music_reserve", self.air.public_on_air("main"))
        self.assertFalse(self.air.reserve.prepared)
        self.configure(min_seconds=222)
        self.assertEqual(await self.reserve_status(), {**free, "available": 0, "too_short": 1, "min_seconds": 222})
        self.configure()
        self.exclude_video()
        self.assertEqual(await self.reserve_status(), {**free, "available": 0, "unavailable_source": 1})
        await self.gap()
        self.assertFalse(self.air.reserve.prepared)

    async def test_report_excludes_todays_approved_airing(self):
        await self.history(next_day=False)
        self.assertEqual((await self.reserve_status())["reviewed_and_aired"], 0)

    async def test_report_excludes_unreviewed_airing(self):
        await self.history(reviewed=False)
        self.assertEqual((await self.reserve_status())["reviewed_and_aired"], 0)

    async def test_reviewer_sees_the_same_reservation_as_the_presenter(self):
        await self.history()
        draft = await self.air.speak(actor="host-a", channel="main", consent=True, delivery="scripted",
                                     text="오늘 다시 듣는 곡입니다. {song}", track_id=self.track["id"])
        grant = self.store.db.execute("SELECT review_event_id FROM radio_script_versions WHERE script_id=?",
                                      (draft["script_id"],)).fetchone()[0]
        review = self.air.scripts.list("editor", script_id=draft["script_id"], grant=grant,
                                       channel="main", file_ready=lambda *_: False)
        inventory = await self.reserve_status()
        self.assertEqual((inventory["held"], inventory["available"]), (1, 0))
        self.assertEqual(review["music_reserve"], inventory)
        await self.gap()
        self.assertFalse(self.air.reserve.prepared)

    async def panel_gap(self, *, opt_in=True, seconds=420, master=None):
        await self.history()
        config = self.home / "station.toml"
        config.write_text(config.read_text().replace(
            "[station]", f"[station]\npanel_buffer_seconds = {seconds}\npanel_followup_seconds = 320"))
        if master:
            config.write_text(config.read_text() + f'\n[[recordings]]\ntracks = ["vault:{master}", "{self.track["id"]}"]\n')
        self.config.reload_strict()
        if opt_in:
            self.configure(before_panel=True)
        self.air.prepare_panel = True
        question = await self.air.speak(actor="host-a", text="파도가 왜 그렇게 들릴까요?",
                                        ask_guest="guest-c", consent=True)
        await self.gap()
        return question

    async def test_panel_start_yields_to_a_due_campaign_but_not_a_reserve_song(self):
        from datetime import datetime
        await self.history()
        config = self.home / "station.toml"
        config.write_text(config.read_text().replace(
            "[station]", "[station]\npanel_buffer_seconds = 420\npanel_start_seconds = 12"))
        self.config.reload_strict()
        self.configure(before_panel=True)
        self.air.prepare_panel = True
        question = await self.air.speak(actor="host-a", text="어떤 소리인가요?", ask_guest="guest-c", consent=True)
        answer = await self.air.panel_reply(actor="guest-c", ask_id=question["panel_ask"]["ask_id"],
                                            decision="accept", text="파도예요.", consent=True)
        minute = datetime.fromtimestamp(self.store.current_segment()["ends_at"], self.config.station.tz()).minute
        spot = StationClip("Campaign", "C", "campaign.mp3", 9, None, Rotation("campaign", minute=minute))
        (self.store.audio_dir / spot.filename).write_bytes(b"ID3" + bytes(512))
        reel = self.air.breaks
        self.air.breaks = StationBreaks(self.store.audio_dir, [*reel.short, *reel.music, spot])
        self.assertEqual((await self.boundary())["title"], "Campaign")
        await self.prepare()
        self.assertNotIn("main", self.air.reserve.prepared)
        self.assertEqual((await self.boundary())["id"], question["voice_segment"]["id"])
        self.assertEqual((await self.boundary())["id"], answer["segment"]["id"])

    async def test_reserve_before_panel_keeps_the_introduction_song_and_discussion_in_order(self):
        q = await self.panel_gap()
        intro = await self.boundary()
        self.assertEqual(intro["speaker"], "station")
        self.assertIn("먼 바다", intro["text"])
        answer = await self.air.panel_reply(actor="guest-c", ask_id=q["panel_ask"]["ask_id"],
                                            decision="accept", text="그보단 바람에 가까워요.", consent=True)
        close = await self.air.speak(actor="host-a", text="바람이 먼저 왔군요.", consent=True,
                                     thread_id=q["panel_ask"]["thread_id"], no_reply=True)
        song = await self.boundary()
        self.assertEqual(song["track_id"], self.track["id"])
        self.assertEqual(song["duration"], self.track["seconds"])
        for next_line in (q["voice_segment"], answer["segment"], close["voice_segment"]):
            self.assertEqual((await self.boundary())["id"], next_line["id"])

    async def test_reserve_before_panel_requires_explicit_opt_in(self):
        await self.panel_gap(opt_in=False)
        self.assertFalse(self.air.reserve.prepared)
        self.assertEqual((await self.boundary())["title"], "bumper")

    async def test_reserve_before_panel_never_extends_the_wait_to_fit_a_song(self):
        await self.panel_gap(seconds=250)
        self.assertEqual((await self.boundary())["title"], "bumper")
        self.assertFalse(self.store.db.execute("SELECT 1 FROM station_plays WHERE category='reserve'").fetchone())

    async def test_reserve_before_panel_yields_if_a_closing_line_arrives_before_air(self):
        q = await self.panel_gap()
        self.assertIn("main", self.air.reserve.prepared)
        await self.air.panel_reply(actor="guest-c", ask_id=q["panel_ask"]["ask_id"],
                                   decision="accept", text="귀가 먼저 열리죠.", consent=True)
        await self.air.speak(actor="host-a", text="저도 그렇네요.", consent=True,
                             thread_id=q["panel_ask"]["thread_id"], no_reply=True)
        self.assertEqual((await self.boundary())["id"], q["voice_segment"]["id"])
        self.assertFalse(any(s["kind"] == "track" for s in self.store.queued_segments()))

    async def test_reserve_before_panel_yields_to_a_new_listener(self):
        await self.panel_gap()
        self.assertIn("main", self.air.reserve.prepared)
        self.store.add_listener_request(listener_name="listener", query_text="신청", now=self.now)
        self.assertEqual((await self.boundary())["title"], "bumper")
        self.assertEqual(self.store.count_pending_requests("main"), 1)

    async def test_reserve_before_panel_keeps_the_promised_song_after_restart_and_no_second_pick(self):
        q = await self.panel_gap(seconds=800)
        intro = await self.boundary()
        question = q["voice_segment"]["id"]
        promised = self.store.next_queued()
        self.assertEqual(promised["track_id"], self.track["id"])
        self.assertEqual(self.store.queued_segments(limit=1, offset=1)[0]["id"], question)
        self.assertNotIn("파도가 왜", json.dumps(self.air.public_on_air("main"), ensure_ascii=False))
        await self.air.shutdown()
        self.store.close()
        self.store = RadioStore(self.home / "state")
        self.addCleanup(self.store.close)
        self.air = AirEngine(self.store, self.config, self.voice, clock=lambda: self.now, prepare_panel=True,
                             wired_outputs={"script_review", "mic-host-a", "script-host-a", "panel-guest-c"})
        self.addAsyncCleanup(self.air.shutdown)
        self.reel()
        self.now = intro["ends_at"] + 1
        self.air.reconcile_on_boot()
        await self.air.tick()
        self.assertEqual(self.store.current_segment()["id"], promised["id"])
        self.assertEqual((await self.boundary())["title"], "bumper")
        await self.gap()
        self.assertTrue(self.store.panel_reserve_used("main", question))
        self.assertIsNone(self.air.reserve._opening(self.air, self.member, self.now))
        self.assertEqual(self.store.next_queued()["id"], question)

    async def test_reserve_before_panel_withdrawal_cannot_turn_a_pick_into_an_ordinary_reserve(self):
        q = await self.panel_gap()
        self.assertIn("main", self.air.reserve.prepared)
        await self.air.panel_withdraw(actor="guest-c", ask_id=q["panel_ask"]["ask_id"])
        await self.air.tick()
        self.assertEqual((await self.boundary())["title"], "bumper")
        self.assertIsNone(self.store.next_queued())

    async def test_reserve_before_panel_does_not_take_time_from_an_ad(self):
        await self.panel_gap()
        self.assertIn("main", self.air.reserve.prepared)
        from datetime import datetime
        minute = datetime.fromtimestamp(self.now, self.config.station.tz()).minute + 2
        ad = StationClip("Ad", "Ad", "station-ad.mp3", 12, None, Rotation("ad", minute=minute))
        (self.store.audio_dir / ad.filename).write_bytes(b"ID3" + bytes(512))
        self.air.breaks = StationBreaks(self.store.audio_dir, [*self.air.breaks.short, *self.air.breaks.music, ad])
        self.assertEqual((await self.boundary())["title"], "bumper")
        self.assertFalse(self.store.db.execute("SELECT 1 FROM station_plays WHERE category='reserve'").fetchone())

    async def test_reserve_before_panel_rechecks_operator_opt_in_before_the_intro(self):
        await self.panel_gap()
        self.assertIn("main", self.air.reserve.prepared)
        self.configure(before_panel=False)
        self.assertEqual((await self.boundary())["title"], "bumper")
        self.assertFalse(self.air.reserve.prepared)

    async def test_reserve_before_panel_skipped_intro_does_not_force_the_question_live(self):
        q = await self.panel_gap()
        intro = await self.boundary()
        self.store.finish_segment(intro["id"], SegmentStatus.SKIPPED, self.now + 1)
        self.now += 1
        await self.air.tick()
        self.assertEqual(self.store.current_segment()["title"], "bumper")
        self.assertEqual(self.store.next_queued()["id"], q["voice_segment"]["id"])

    async def test_reserve_before_panel_late_song_leaves_the_original_wait_intact(self):
        q = await self.panel_gap()
        await self.boundary()
        song = self.store.next_queued()
        self.now += 190
        await self.air.tick()
        self.assertEqual(self.store.get_segment(song["id"])["status"], SegmentStatus.CANCELLED)
        self.assertEqual(self.store.current_segment()["title"], "bumper")
        self.assertEqual(self.store.next_queued()["id"], q["voice_segment"]["id"])

    async def test_reserve_before_panel_rejects_non_boolean_opt_in(self):
        from reserve_music import policy
        for value in (1, 0, "true", [], None):
            self.configure(before_panel=value)
            with self.assertRaises(ValueError):
                policy(self.home)

    async def test_reserve_before_panel_never_returns_for_an_unanswered_followup(self):
        question = await self.panel_gap(seconds=45)
        answer = await self.air.panel_reply(actor="guest-c", ask_id=question["panel_ask"]["ask_id"],
                                            decision="accept", text="귀가 먼저 열려요.", consent=True)
        self.assertEqual((await self.boundary())["title"], "bumper")
        self.assertEqual((await self.boundary())["id"], question["voice_segment"]["id"])
        self.assertEqual((await self.boundary())["id"], answer["segment"]["id"])
        await self.boundary()
        followup = await self.air.speak(actor="host-a", text="그러면 눈을 감아 볼까요?", consent=True,
                                       thread_id=question["panel_ask"]["thread_id"], ask_guest="guest-c")
        await self.gap()
        self.assertNotIn("main", self.air.reserve.prepared)
        self.assertEqual(self.store.next_queued()["id"], followup["voice_segment"]["id"])

    async def test_reserve_before_panel_never_replaces_a_queued_or_aired_question(self):
        q = await self.panel_gap()
        self.assertIn("main", self.air.reserve.prepared)
        await self.air.panel_withdraw(actor="guest-c", ask_id=q["panel_ask"]["ask_id"])
        replacement = await self.air.speak(actor="host-a", text="두 번째 소리도 들으셨어요?",
                                           consent=True, ask_guest="guest-c")
        self.assertEqual((await self.boundary())["title"], "bumper")
        self.assertEqual(self.store.next_queued()["id"], replacement["voice_segment"]["id"])
        self.assertFalse(self.air.reserve.prepared)

    def mark_as_station_recording(self, digest):
        from dataclasses import replace
        original, = self.air.breaks.music
        self.air.breaks = StationBreaks(self.store.audio_dir, [
            *self.air.breaks.short, replace(original, original_sha256=digest),
        ])

    async def test_reserve_before_panel_never_uses_a_station_original_under_its_external_id(self):
        master = "c" * 64
        await self.panel_gap(master=master)
        self.assertIn("main", self.air.reserve.prepared)
        self.mark_as_station_recording(master)
        self.assertIn(self.track["id"], self.air.reserve._held(self.air, "main", self.now))
        self.assertEqual((await self.boundary())["title"], "bumper")
        self.now += 12
        await self.prepare()
        self.assertNotIn("main", self.air.reserve.prepared)

    async def test_reserve_before_panel_plays_the_due_campaign_first(self):
        await self.panel_gap()
        self.assertIn("main", self.air.reserve.prepared)
        from datetime import datetime
        minute = datetime.fromtimestamp(self.now, self.config.station.tz()).minute
        spot = StationClip("Campaign", "C", "campaign.mp3", 12, None, Rotation("campaign", minute=minute))
        (self.store.audio_dir / spot.filename).write_bytes(b"ID3" + bytes(512))
        self.air.breaks = StationBreaks(self.store.audio_dir, [*self.air.breaks.short, *self.air.breaks.music, spot])
        self.assertEqual((await self.boundary())["title"], "Campaign")
        self.assertIn("먼 바다", (await self.boundary())["text"])
        self.assertEqual((await self.boundary())["track_id"], self.track["id"])

    async def test_reserve_before_panel_a_new_booking_during_the_intro_protects_its_minute(self):
        await self.panel_gap()
        intro = await self.boundary()
        self.assertIn("먼 바다", intro["text"])
        song = self.store.next_queued()
        from datetime import datetime
        minute = (datetime.fromtimestamp(self.now, self.config.station.tz()).minute + 1) % 60
        spot = StationClip("Campaign", "C", "campaign.mp3", 12, None, Rotation("campaign", minute=minute))
        (self.store.audio_dir / spot.filename).write_bytes(b"ID3" + bytes(512))
        self.air.breaks = StationBreaks(self.store.audio_dir, [*self.air.breaks.short, *self.air.breaks.music, spot])
        self.assertEqual((await self.boundary())["title"], "bumper")
        self.assertEqual(self.store.get_segment(song["id"])["status"], SegmentStatus.CANCELLED)
        self.now = self.air.breaks.next_timed_at("main", self.now, self.config.station.tz(),
                                                 self.config.station.timed_window_seconds)
        await self.air.tick()
        self.assertEqual(self.store.current_segment()["title"], "Campaign")

    async def test_reserve_before_panel_keeps_a_short_booking_at_the_first_cut_after_restart(self):
        q = await self.panel_gap()
        self.assertIn("먼 바다", (await self.boundary())["text"])
        await self.air.shutdown()
        self.air = AirEngine(self.store, self.config, self.voice, clock=lambda: self.now, prepare_panel=True,
                             wired_outputs={"mic-host-a", "panel-guest-c"})
        self.addAsyncCleanup(self.air.shutdown)
        self.reel()
        from datetime import datetime
        at = (int(self.now // 60) + 1) * 60
        minute = datetime.fromtimestamp(at, self.config.station.tz()).minute
        spot = StationClip("Campaign", "C", "campaign.mp3", 12, None, Rotation("campaign", minute=minute, end=at + 17))
        (self.store.audio_dir / spot.filename).write_bytes(b"ID3" + bytes(512))
        self.air.breaks = StationBreaks(self.store.audio_dir, [*self.air.breaks.short, *self.air.breaks.music, spot])
        self.now = at + 1
        self.air.reconcile_on_boot()
        await self.air.tick()
        self.assertEqual(self.store.current_segment()["title"], "Campaign")
        self.assertEqual(self.store.next_queued()["id"], q["voice_segment"]["id"])

    async def test_reserve_before_panel_excludes_a_catalog_alias_of_the_station_theme(self):
        audio = (bytes.fromhex("fffb9000") + bytes(413)) * 2000
        digest = hashlib.sha256(audio).hexdigest()
        await self.panel_gap(master=digest)
        self.assertIn("main", self.air.reserve.prepared)
        folder = self.home / "programme-music"
        folder.mkdir()
        master = folder / (digest + ".mp3")
        master.write_bytes(audio)
        master.chmod(0o600)
        plan = self.home / "programme-music.toml"
        plan.write_text(f"""station_owned = true
[[opening]]
channel = "main"
start_hour = 0
programme = "All-Day Main"
talk_at = 2
title = "Opening"
sha256 = "{digest}"
""")
        plan.chmod(0o600)
        await self.air.music.refresh()
        self.assertFalse(self.air.music.error)
        self.assertEqual((await self.boundary())["title"], "bumper")
        self.assertIn(self.track["id"], self.air.reserve._held(self.air, "main", self.now))

    async def instrumental_wait(self):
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
        return signal

    async def panel_instrumental(self):
        await self.history()
        config = self.home / "station.toml"
        config.write_text(config.read_text().replace("[station]", "[station]\npanel_buffer_seconds = 260", 1))
        self.config.reload_strict()
        self.configure(before_panel=True)
        self.air.prepare_panel = True
        question = await self.air.speak(actor="host-a", text="파도가 왜 그렇게 들릴까요?",
                                        ask_guest="guest-c", consent=True)
        signal = await self.instrumental_wait()
        self.assertIsNotNone(self.air.reserve.hint(self.air, "main", self.now))
        return question, signal

    def add_brief_campaign(self, *, expires=30):
        from datetime import datetime
        at = int(self.now // 60) * 60
        minute = datetime.fromtimestamp(at, self.config.station.tz()).minute
        rule = Rotation("campaign", channels=("main",), minute=minute, start=at - 5, end=at + expires)
        spot = StationClip("Brief campaign", "C", "campaign.mp3", 12, None, rule)
        (self.store.audio_dir / spot.filename).write_bytes(b"ID3" + bytes(512))
        reel = self.air.breaks
        self.air.breaks = StationBreaks(self.store.audio_dir, [*reel.short, *reel.music, spot])
        self.air.breaks.recent = reel.recent

    async def test_signal_yields_to_new_campaign_when_the_song_would_miss_it(self):
        await self.history()
        signal = await self.instrumental_wait()
        self.assertIn("main", self.air.reserve.prepared)
        self.add_brief_campaign()
        await self.air.tick()
        self.assertEqual(self.store.current_segment()["ends_at"], signal["started_at"] + 13)
        self.assertEqual((await self.boundary())["title"], "Brief campaign")

    async def test_signal_yields_to_new_campaign_before_panel_even_without_a_song(self):
        question, signal = await self.panel_instrumental()
        self.air.reserve.prepared.clear()
        self.add_brief_campaign()
        await self.air.tick()
        self.assertEqual(self.store.current_segment()["ends_at"], signal["started_at"] + 13)
        self.assertEqual((await self.boundary())["title"], "Brief campaign")
        self.assertEqual(self.store.next_queued()["id"], question["voice_segment"]["id"])

    async def test_signal_hands_the_beat_to_a_campaign_ahead_of_a_panel_reserve(self):
        question, signal = await self.panel_instrumental()
        self.add_brief_campaign()
        await self.air.tick()
        self.assertEqual(self.store.current_segment()["ends_at"], signal["started_at"] + 13)
        self.assertEqual((await self.boundary())["title"], "Brief campaign")
        self.assertEqual(self.store.next_queued()["id"], question["voice_segment"]["id"])

    async def test_signal_keeps_playing_if_a_campaign_would_expire_at_the_next_beat(self):
        _, signal = await self.panel_instrumental()
        self.air.reserve.prepared.clear()
        # Fits at +9.25, but airing the full clip at +10 would exceed +21.5.
        self.add_brief_campaign(expires=21.5)
        await self.air.tick()
        self.assertEqual(self.store.current_segment()["ends_at"], signal["ends_at"])

    async def test_signal_does_not_cut_for_a_campaign_during_a_listener_hold(self):
        await self.history()
        signal = await self.instrumental_wait()
        self.add_brief_campaign()
        self.store.add_listener_request(listener_name="listener", query_text="신청", now=self.now)
        await self.air.tick()
        self.assertEqual(self.store.current_segment()["ends_at"], signal["ends_at"])
        self.assertEqual(self.store.count_pending_requests("main"), 1)

    async def test_signal_yields_before_the_only_preparation_window_closes(self):
        question, signal = await self.panel_instrumental()
        await self.air.tick()
        self.assertEqual(self.store.current_segment()["ends_at"], signal["started_at"] + 13)
        self.assertEqual((await self.boundary())["kind"], "voice")
        self.assertEqual((await self.boundary())["track_id"], self.track["id"])
        self.assertEqual(self.store.next_queued()["id"], question["voice_segment"]["id"])

    async def test_withdrawing_the_question_does_not_truncate_the_signal(self):
        question, signal = await self.panel_instrumental()
        await self.air.panel_withdraw(actor="guest-c", ask_id=question["panel_ask"]["ask_id"])
        await self.air.tick()
        self.assertEqual(self.store.current_segment()["ends_at"], signal["ends_at"])

    async def test_instrumental_wait_hands_back_to_ready_reserve_instead_of_running_to_end(self):
        await self.history()
        signal = await self.instrumental_wait()
        await self.air.tick()
        self.assertEqual(self.store.current_segment()["ends_at"], signal["started_at"] + 13)
        self.assertEqual((await self.boundary())["kind"], "voice")
        self.assertEqual((await self.boundary())["track_id"], self.track["id"])

    async def test_invalidated_recording_keeps_the_signal_playing(self):
        await self.history()
        signal = await self.instrumental_wait()
        self.store.upsert_track(track_id=self.track["id"], source=TrackSource.YOUTUBE, artist="다른 가수",
                                title=self.track["title"], seconds=221)
        await self.air.tick()
        self.assertEqual(self.store.current_segment()["ends_at"], signal["ends_at"])

    async def test_pickup_hold_limit_frees_the_reserve_song_for_an_absent_presenter(self):
        (self.home / "station.toml").write_text(MULTI_CHANNEL_TOML.replace(
            "[station]",
            "[station]\nstation_music = false\none_song_ahead = true\none_play_per_day = true"
            "\npanel_pickup_hold_seconds = 100", 1,
        ))
        self.config.reload_strict()
        await self.history()
        spoken = len(self.voice.calls)
        reply = {"status": SegmentStatus.FINISHED, "ends_at": self.now}
        with patch.object(self.store, "panel_pickup", side_effect=lambda *_: reply):
            await self.prepare()
            await self.boundary()
            await self.prepare()
            await self.boundary()
            await self.prepare()
            self.assertEqual(len(self.voice.calls), spoken)
            reply["ends_at"] = self.now - 100
            await self.prepare()
            self.assertEqual(len(self.voice.calls), spoken + 1)
            self.assertEqual(self.voice.calls[-1][0], "station")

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

    def paid_recordings(self):
        """The real synthesizer finds an earlier file by its name. Only the paid call is replaced."""
        def record(_, speaker, words, dest, *args, **options):
            dest.write_bytes(b"ID3" + bytes(512))
            return True

        self.air.voice = VoiceSynthesizer(self.store.audio_dir)
        length = patch("voice._probe_mp3_duration", return_value=6.0)
        length.start()
        self.addCleanup(length.stop)
        paid = patch.object(VoiceSynthesizer, "_synth_elevenlabs_sync", autospec=True, side_effect=record)
        self.addCleanup(paid.stop)
        return paid.start()

    async def test_a_songs_introduction_is_recorded_once_a_day(self):
        await self.history()
        self.configure(introductions=[f"인사말 {n}. {{artist}}, {{title}}." for n in range(5)])
        paid = self.paid_recordings()
        await self.gap()
        first = self.air.reserve.prepared["main"].clip
        for _ in range(3):
            # A listener's request closes the opening, and the station drops what it prepared.
            request = self.store.add_listener_request(channel="main", listener_name="L", query_text="신청", now=self.now)
            await self.gap()
            self.assertNotIn("main", self.air.reserve.prepared)
            self.store.update_listener_request(request["id"], status=RequestStatus.DISMISSED, now=self.now)
            await self.gap()
            again = self.air.reserve.prepared["main"].clip
            self.assertEqual((again.notice, again.filename), (first.notice, first.filename))
        self.assertEqual(paid.call_count, 1)
        self.assertEqual((await self.boundary())["audio_file"], first.filename)
        self.assertEqual((await self.boundary())["track_id"], self.track["id"])

    async def test_the_next_day_records_the_same_words_again(self):
        # A stand-in voice may have made yesterday's file.
        await self.history()
        paid = self.paid_recordings()
        await self.gap()
        first = self.air.reserve.prepared["main"].clip
        self.now += 86400
        await self.air.tick()
        await self.gap()
        again = self.air.reserve.prepared["main"].clip
        self.assertEqual(again.notice, first.notice)
        self.assertNotEqual(again.filename, first.filename)
        self.assertEqual(paid.call_count, 2)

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

    async def test_reading_status_during_a_policy_change_keeps_the_prepared_intro(self):
        await self.history()
        await self.gap()
        self.configure(min_seconds=self.track["seconds"] + 1)
        self.assertEqual((await self.reserve_status())["too_short"], 1)
        self.path.unlink()
        self.assertIsNone(await self.reserve_status("host-b", "cinema"))
        self.configure()
        self.assertEqual((await self.boundary())["kind"], "voice")
        self.assertEqual((await self.boundary())["track_id"], self.track["id"])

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

    async def test_station_introduction_strips_upload_packaging(self):
        self.track = self.store.upsert_track(
            track_id=self.track["id"], source=TrackSource.YOUTUBE, seconds=221,
            artist="Mariya Takeuchi「September」▼Concert tickets on sale▼See the description",
            title="Exit Music (For A Film) (Live in London) (Official Lyric Video) lyrics",
            channel="Example Records",
        )
        await self.history()
        await self.gap()
        intro = await self.boundary()
        self.assertIn("Mariya Takeuchi, Exit Music (For A Film) (Live in London).", intro["text"])

    def test_introduction_removes_only_what_an_upload_says_of_itself(self):
        song = Recording("test", TrackSource.YOUTUBE, "A ▼ B", "", 221, 0, None, "script", 1, "Example Records")
        for title, said in (
            ("Audio", "Audio"),
            ("Live Audio", "Live Audio"),
            ("Wrong Lyrics", "Wrong Lyrics"),
            ("A ▼ B", "A ▼ B"),
            ("The (Audio) Sessions", "The (Audio) Sessions"),
            ("Run Away With Me (Official Lyric Video)", "Run Away With Me"),
            ("Exit Music (For A Film) lyrics", "Exit Music (For A Film)"),
            ("September (Live) (Official Video) [Audio]", "September (Live)"),
            ("September - Official Audio", "September"),
            ("September OFFICIAL VIDEO", "September"),
            ("(Official Video)", None),
        ):
            with self.subTest(title=title):
                credit = _introduction_credit(replace(song, title=title), None)
                self.assertEqual(credit and (credit.artist, credit.title), said and ("A ▼ B", said))

    async def test_station_announces_an_artists_own_channel_that_a_catalogue_credits(self):
        self.track = self.store.upsert_track(
            track_id=self.track["id"], source=TrackSource.YOUTUBE, seconds=221,
            artist="Mariya Takeuchi", title="September (Official Audio)", channel="Mariya Takeuchi",
        )
        await self.history()
        self.assertEqual((await self.reserve_status())["missing_introduction_credit"], 1)
        for number, artist in enumerate(("Somebody Else", "MARIYA  Takeuchi")):
            other = self.store.upsert_track(
                track_id=f"apple:100000000{number}", source=TrackSource.APPLE_MUSIC, seconds=221,
                artist=artist, title="September",
            )
            self.store.link_recordings("track:september", [self.track["id"], other["id"]])
            status = await self.reserve_status()
            self.assertEqual((status["missing_introduction_credit"], status["available"]), (1 - number, number))
        await self.gap()
        self.assertIn("Mariya Takeuchi, September.", (await self.boundary())["text"])

    async def test_station_announces_an_explicit_upload_credit_without_catalogue(self):
        upload = _read_upload({
            "title": "September (Official Audio)", "channel": "Mariya Takeuchi",
            "artist": "Mariya Takeuchi", "track": "September",
        })
        candidate = _youtube_row(self.track["id"], upload, upload.credit, 221)
        search = TrackSearcher(self.store, allow_youtube=False, allow_live_network=False)
        self.track, = search._commit_youtube_candidates([candidate], None)
        await self.history()
        status = await self.reserve_status()
        self.assertEqual((status["missing_introduction_credit"], status["available"]), (0, 1))
        await self.gap()
        self.assertIn("Mariya Takeuchi, September.", (await self.boundary())["text"])

    async def test_legacy_catalog_edit_does_not_inherit_an_explicit_credit(self):
        self.store.upsert_track(
            track_id=self.track["id"], source=TrackSource.YOUTUBE, seconds=221,
            artist="Mariya Takeuchi", title="September", channel="Example Records",
            youtube_explicit_credit=True,
        )
        # Old writers update the catalog without touching the new column.
        with self.store.transaction():
            self.store.db.execute(
                "UPDATE tracks SET artist = ?, title = ? WHERE id = ?",
                ("Example Records", "Changed Song", self.track["id"]),
            )
        self.track = self.store.get_track(self.track["id"])
        await self.history()
        status = await self.reserve_status()
        self.assertEqual((status["missing_introduction_credit"], status["available"]), (1, 0))

    async def test_station_does_not_announce_a_channel_fallback(self):
        self.track = self.store.upsert_track(
            track_id=self.track["id"], source=TrackSource.YOUTUBE, seconds=221,
            artist="Example Records", title="September (Official Audio)",
            channel="Example Records",
        )
        await self.history()
        await self.gap()
        self.assertIsNone(self.air.reserve.hint(self.air, "main", self.now))
        self.assertEqual((await self.boundary())["title"], "bumper")

    async def test_station_uses_a_matching_credit_for_a_channel_fallback(self):
        self.track = self.store.upsert_track(
            track_id=self.track["id"], source=TrackSource.YOUTUBE, seconds=221,
            artist="Example Records", title="September (Official Audio)",
            channel="Example Records",
        )
        await self.history()
        self.configure(credits={self.track["id"]: {
            "match": "Example Records - September (Official Audio)",
            "artist": "Mariya Takeuchi", "title": "September",
        }})
        await self.gap()
        self.assertIn("Mariya Takeuchi, September.", (await self.boundary())["text"])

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
        counts = await self.reserve_status()
        self.configure(introductions=["{artist.upper} {title}"])
        # The last valid settings stay, so the introduction that is ready still leads into its song.
        await self.prepare()
        told = await self.reserve_status()
        self.assertTrue(told.pop("config_error"))
        self.assertEqual(told, counts)
        self.assertEqual((await self.boundary())["kind"], "voice")
        self.assertEqual((await self.boundary())["track_id"], self.track["id"])
        # A station that starts with them has no settings to keep.
        self.air = AirEngine(self.store, self.config, self.voice, clock=lambda: self.now)
        self.addAsyncCleanup(self.air.shutdown)
        self.reel()
        await self.prepare()
        self.assertEqual((await self.reserve_status()).keys(), {"config_error"})
        self.assertEqual((await self.boundary())["title"], "bumper")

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
