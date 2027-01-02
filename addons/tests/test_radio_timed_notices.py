"""One station notice at each booked minute. Songs cover a quiet presenter in between."""
import asyncio
from dataclasses import replace
from datetime import datetime
import hashlib
from pathlib import Path
import secrets
import sqlite3
import sys
from types import SimpleNamespace
import unittest
from unittest.mock import AsyncMock, patch

sys.path.insert(0, str(Path(__file__).resolve().parent))
from radio_fixture import MULTI_CHANNEL_TOML, _kst_ts
import test_radio_reserve
from clock_model import Head
from clock_state import Deadline, world
from models import AskState, RequestStatus, SegmentKind, SegmentStatus, TrackSource
from script_desk import State, Verdict
from song_rotation import original_history
from station_breaks import Rotation, StationBreaks, StationClip, StationService
from store import RadioStore

STEP_SECONDS = 5


class TimedNotices(test_radio_reserve.ReserveStation):
    def use(self, **keys):
        lines = "\n".join(f"{key} = {value}" for key, value in keys.items())
        (self.home / "station.toml").write_text(MULTI_CHANNEL_TOML.replace(
            "[station]", f"[station]\nstation_music = false\none_song_ahead = true\none_play_per_day = true\n{lines}", 1))
        self.config.reload_strict()

    async def broadcast(self, until):
        """Run the clock with nobody at the mic and list what started on main."""
        started, last = [], (self.store.current_segment() or {}).get("id")
        while self.now < until:
            self.now += STEP_SECONDS
            await self.prepare()
            await self.air.tick()
            await asyncio.gather(*self.air.scripts.recordings.values())
            current = self.store.current_segment()
            if current and current["id"] != last:
                last = current["id"]
                started.append(current)
        return started

    def minutes(self, segments):
        tz = self.config.station.tz()
        return [datetime.fromtimestamp(s["started_at"], tz).strftime("%H:%M") for s in segments]

    async def stock(self, *seconds):
        """Yesterday the presenter aired one reviewed song of each length."""
        tracks = []
        for i, length in enumerate(seconds):
            # Without a reel the auto DJ plays any other track in the catalogue.
            track = self.store.upsert_track(track_id=f"RESERVE{i:04d}", source=TrackSource.YOUTUBE,
                                            artist=f"가수 {i}", title=f"노래 {i}", seconds=length)
            tracks.append(track["id"])
            draft = await self.air.speak(actor="host-a", channel="main", text="오늘의 한 곡입니다. {song}.", consent=True,
                                         delivery="scripted", listen_for="첫 소절을 들어 보세요.", track_id=track["id"])
            event, = self.store.db.execute("SELECT review_event_id FROM radio_script_versions WHERE script_id=?",
                                           (draft["script_id"],)).fetchone()
            await self.air.scripts.review("editor", draft["script_id"], 1, Verdict.APPROVE, None, None, event, None)
            await self.air.tick()
            self.assertEqual((await self.boundary())["track_id"], track["id"])
            self.now = self.store.current_segment()["ends_at"]
        self.now = _kst_ts(16, 12) + 86400
        self.reel()
        self.configure(after_seconds=1)
        await self.air.tick()
        return tracks

    def add_clip(self, clip):
        (self.store.audio_dir / clip.filename).write_bytes(b"ID3" + bytes(512))
        reel = self.air.breaks
        self.air.breaks = StationBreaks(self.store.audio_dir, [*reel.short, *reel.music, clip])

    def songs(self, started):
        return [s["track_id"] for s in started if s["kind"] == SegmentKind.TRACK]

    def past_broadcasts(self, count):
        """Two months ago: a question nobody answered, a song, a booked notice, a signal and a relief offer each minute."""
        rows = [{"row": n - count, "n": n, "at": self.now - 60 * 86400 + 60 * n} for n in range(count)]
        with self.store.transaction():
            for n in range(count):
                self.store.upsert_track(track_id=f"PAST{n:07d}", source=TrackSource.YOUTUBE,
                                        artist="가수 0", title=f"지난 노래 {n}", seconds=200)
            for part in ("""segments(rowid,id,channel,kind,status,speaker,thread_id,duration,created_at,started_at,ends_at)
                            VALUES(4*:row,'line'||:n,'main','voice','finished','host-a','talk'||:n,9,:at,:at,:at+9)""",
                         """segments(rowid,id,channel,kind,status,speaker,track_id,duration,created_at,started_at,ends_at)
                            VALUES(4*:row+1,'song'||:n,'main','track','finished','host-a',printf('PAST%07d',:n),20,
                                   :at+10,:at+10,:at+30)""",
                         """segments(rowid,id,channel,kind,status,speaker,audio_file,duration,created_at,started_at,ends_at)
                            VALUES(4*:row+2,'spot'||:n,'main','spot','finished','station','past.mp3',20,
                                   :at+30,:at+30,:at+50)""",
                         """segments(rowid,id,channel,kind,status,speaker,audio_file,duration,created_at,started_at,ends_at)
                            VALUES(4*:row+3,'sign'||:n,'main','spot','finished','station','sign.mp3',8,
                                   :at+51,:at+51,:at+59)""",
                         "track_air_credits(segment_id,artist,title) VALUES('song'||:n,'가수 0','지난 노래 '||:n)",
                         "interludes(segment_id,music_at) VALUES('spot'||:n,:at+32)",
                         "station_plays(segment_id,channel,category,slot) VALUES('spot'||:n,'main','ad',:at)",
                         "station_plays(segment_id,channel,category) VALUES('sign'||:n,'main','signal')",
                         """panel_asks(id,channel,thread_id,host,guest,prompt,turn_index,ask_segment_id,state,created_at,updated_at)
                            VALUES('ask'||:n,'main','talk'||:n,'host-a','guest-c','질문',1,'line'||:n,'expired',:at,:at)""",
                         """standby_offers(id,channel,slot_start,primary_host,relief_host,state,created_at,expires_at,updated_at)
                            VALUES('offer'||:n,'main',CAST(:at AS INTEGER),'host-a','host-b','expired',:at,:at+60,:at+60)"""):
                self.store.db.executemany("INSERT INTO " + part, rows)

    async def test_a_tick_reads_no_more_after_months_of_broadcasts(self):
        self.use(timed_minutes=[0, 30], song_cooldown_hours=30)
        await self.stock(*[200] * 8)

        async def read():
            steps = []
            for _ in range(60):
                self.now += STEP_SECONDS
                await self.prepare()
                self.store.db.set_progress_handler(lambda: steps.append(1), 100)
                await self.air.tick()
                self.observe()
                original_history(self.store, self.config.station, self.air.breaks, "main", self.now)
                self.store.db.set_progress_handler(None, 0)
            return len(steps)

        before = await read()
        self.past_broadcasts(2000)
        # One statement that scans one of these tables on every tick would triple the total.
        self.assertLess(await read(), 2 * before)

    async def test_a_window_airs_its_notice_before_the_next_of_many_songs(self):
        self.use(timed_minutes=[0, 30])
        ids = await self.stock(*[200] * 18)
        started = await self.broadcast(_kst_ts(17, 5) + 86400)
        notices = [s for s in started if s["title"] == "bumper"]
        self.assertEqual([m[:4] for m in self.minutes(notices)], ["16:3", "17:0"])
        self.assertGreater(len(self.songs(started)), 10)
        self.assertEqual(len(set(self.songs(started))), len(self.songs(started)))
        self.assertTrue(set(self.songs(started)) <= set(ids))

    def bumper_on_cinema_only(self):
        bumper = next(c for c in self.air.breaks.short if c.rotation.kind == "bumper")
        elsewhere = StationClip(bumper.title, bumper.notice, bumper.filename, bumper.duration, None,
                                Rotation("bumper", channels=("cinema",)))
        self.air.breaks = StationBreaks(self.store.audio_dir, [elsewhere, *self.air.breaks.music])

    async def test_songs_keep_playing_in_a_window_without_a_notice_for_this_channel(self):
        self.use(timed_minutes=[0, 30])
        await self.stock(*[200] * 18)
        self.bumper_on_cinema_only()
        started = await self.broadcast(_kst_ts(16, 50) + 86400)
        # The window from 16:30 to 16:38 has no notice to give, so songs go on inside it.
        songs = self.minutes([s for s in started if s["kind"] == SegmentKind.TRACK])
        self.assertTrue(any("16:30" <= m < "16:38" for m in songs), songs)

    async def approve_without_audio(self, song, *, requested):
        """The host's next song is approved, but no engine speaks for the host. Returns the request and the engine."""
        asked = self.now - self.config.station.request_hold_seconds
        request = (self.store.add_listener_request(listener_name="청취자", query_text="신청", track_id=song,
                                                   now=asked)["id"] if requested else None)
        draft = await self.air.speak(actor="host-a", channel="main", text="다음 곡입니다. {song}.", consent=True,
                                     delivery="scripted", listen_for="첫 소절을 들어 보세요.", track_id=song,
                                     request_id=request)
        event, = self.store.db.execute("SELECT review_event_id FROM radio_script_versions WHERE script_id=?",
                                       (draft["script_id"],)).fetchone()
        speak = self.voice.synthesize

        async def silent_host(speaker, words, **options):
            return (None, 0.0) if speaker == "host-a" else await speak(speaker, words, **options)

        self.voice.synthesize = silent_host
        await self.air.scripts.review("editor", draft["script_id"], 1, Verdict.APPROVE, None, None, event, lambda: None)
        self.assertFalse(self.observe().world.listener)
        return request, speak

    async def songs_around_a_silent_engine(self, song, *, requested, silent=1000):
        """What airs while the approved song waits for an engine, and in the ten minutes after one answers."""
        request, speak = await self.approve_without_audio(song, requested=requested)
        waiting = self.songs(await self.broadcast(self.now + silent))
        self.voice.synthesize = speak
        # The booking itself stands: nobody else can answer the request or choose another next song.
        self.assertTrue(self.air.scripts.next_song_reserved("main"))
        if request:
            with self.assertRaises(ValueError):
                self.air.scripts.check_request_available("main", request, self.now)
        return waiting, self.songs(await self.broadcast(self.now + 600))

    async def test_station_songs_cover_an_approved_request_that_has_no_audio_yet(self):
        self.use(timed_minutes=[0, 30])
        # The station could play the requested song itself.
        song, *others = await self.stock(*[200] * 4)
        waiting, later = await self.songs_around_a_silent_engine(song, requested=True)
        self.assertEqual(set(waiting), set(others))
        self.assertEqual(later.count(song), 1)

    async def test_station_songs_cover_an_approved_next_song_that_has_no_audio_yet(self):
        self.use()
        song, *others = await self.stock(*[200] * 4)
        waiting, later = await self.songs_around_a_silent_engine(song, requested=False)
        self.assertEqual(set(waiting), set(others))
        self.assertEqual(later.count(song), 1)

    async def test_no_station_song_pushes_an_approved_request_past_the_end_of_its_programme(self):
        self.use(timed_minutes=[0, 30])
        song, *_ = await self.stock(*[200] * 4)
        self.now = _kst_ts(23, 59) + 86400 + 60 - 400
        waiting, later = await self.songs_around_a_silent_engine(song, requested=True, silent=60)
        self.assertEqual((waiting, later[:1]), ([], [song]))

    async def last_pick_in_review(self, *, warm=True, preface=False, fillers=(256, 180)):
        self.use(timed_minutes=[0, 30])
        own, long, short, *_ = await self.stock(146, *fillers)
        self.configure(after_seconds=1, min_seconds=135)
        end = _kst_ts(23, 59) + 86400 + 60
        left = 425 if preface else 400
        self.now = end - left - 5
        # Draw the long song whenever the clock offers it.
        choose = patch("reserve_music.secrets.choice", side_effect=lambda ids: long if long in ids else ids[0])
        choose.start()
        self.addCleanup(choose.stop)
        if warm:
            await self.prepare()
            self.assertEqual(self.air.reserve.prepared["main"].recording.track_id, long)
        self.now = end - left
        drafts = []
        if preface:
            text = ("위층에서 피아노 소리가 나요. 조금 전까지는 한 소절을 자꾸 틀리더니, "
                    "이번에는 한 번도 멈추지 않고 쳤어요. 다음 소절이 이렇게 시작하는 거였네요. "
                    "그동안은 앞만 들어서 뒤는 상상으로 채웠거든요. 제가 생각한 것보다 훨씬 조용하네요.")
            drafts.append(await self.air.speak(actor="host-a", channel="main", consent=True,
                                                delivery="scripted", text=text))
        draft = await self.air.speak(actor="host-a", channel="main", consent=True, delivery="scripted",
                                     text="이제 마지막 곡입니다. {song}.", track_id=own)
        return [*drafts, draft], end, own, long, short

    async def prepare_with_intro(self, seconds):
        speak = self.voice.synthesize

        async def introduction(*args, **kwargs):
            name, _ = await speak(*args, **kwargs)
            return name, seconds

        with patch.object(self.voice, "synthesize", new=introduction):
            await self.prepare()

    async def play_around_review(self, *, warm, preface=False, fillers=(256, 180), intro=6):
        drafts, end, own, _, short = await self.last_pick_in_review(warm=warm, preface=preface, fillers=fillers)
        await self.prepare_with_intro(intro)
        await self.air.tick()
        first = self.store.current_segment()
        self.assertEqual(first["speaker"], "station")
        self.assertAlmostEqual(first["duration"], intro, places=3)
        self.assertEqual((await self.boundary())["track_id"], short)
        # Approval comes after the station has already promised and begun a recording.
        self.now += 10
        speak = self.voice.synthesize

        async def measured(speaker, words, **kwargs):
            name, duration = await speak(speaker, words, **kwargs)
            return name, 24 if len(words) > 100 else duration

        self.voice.synthesize = measured
        for draft in drafts:
            event, = self.store.db.execute("SELECT review_event_id FROM radio_script_versions WHERE script_id=?",
                                           (draft["script_id"],)).fetchone()
            await self.air.scripts.review("editor", draft["script_id"], 1, Verdict.APPROVE, None, None, event, None)
        for duration in ([24, 6] if preface else [6]):
            line = await self.boundary()
            self.assertEqual((line["speaker"], line["duration"]), ("host-a", duration))
        song = await self.boundary()
        self.assertEqual(song["track_id"], own)
        self.assertLessEqual(song["started_at"] + song["duration"], end)
        await self.boundary()
        finished = self.store.get_segment(song["id"])
        self.assertEqual(finished["status"], SegmentStatus.FINISHED)
        self.assertEqual(finished["ends_at"] - finished["started_at"], 146)

    async def one_song_left(self, *, room=264.784, seconds=(158, 240, 251), resting_campaign=False):
        if resting_campaign:
            self.use(timed_minutes=[55], timed_window_seconds=300, timed_rest_seconds=3600)
        else:
            self.use(timed_minutes=[0, 30])
        tracks = await self.stock(*seconds)
        self.configure(after_seconds=1, min_seconds=135)
        end = _kst_ts(23, 59) + 86400 + 60
        if resting_campaign:
            # The previous play began 220 seconds into the 22:55 window.
            # The nine-second spot can return from 23:58:40 until midnight.
            # A regular bumper on main would serve this slot immediately.
            self.bumper_on_cinema_only()
            self.campaign(55)
            self.record_start(end - 3600 - 80, slot=end - 3600 - 300)
        self.now = end - room - 6
        await self.air.speak(actor="host-a", channel="main", delivery="ad_lib", consent=True,
                             text="오늘 들은 노래에서 종소리가 가장 오래 남아요.")
        await self.air.tick()
        self.assertEqual(self.store.current_segment()["speaker"], "host-a")
        self.assertAlmostEqual(self.store.current_segment()["ends_at"], end - room, places=3)
        choose = patch("reserve_music.secrets.choice", side_effect=lambda ids: tracks[0] if tracks[0] in ids else ids[0])
        choose.start()
        self.addCleanup(choose.stop)
        return tracks, end

    async def play_last_reserve(self, expected):
        intro = await self.boundary()
        self.assertEqual((intro["kind"], intro["speaker"]), ("voice", "station"))
        song = await self.boundary()
        self.assertEqual((song["track_id"], song["speaker"]), (expected, "station"))
        await self.boundary()
        result = self.store.get_segment(song["id"])
        self.assertEqual(result["status"], SegmentStatus.FINISHED)
        return result

    async def test_one_reserve_left_uses_the_longer_pair_that_actually_fits(self):
        (_, longer, _), end = await self.one_song_left()
        await self.prepare_with_intro(13.74)
        self.now += 2
        await self.prepare()
        song = await self.play_last_reserve(longer)
        self.assertAlmostEqual(end - song["ends_at"], 11.044, places=3)

    async def test_prepared_recording_leaves_no_second_slot_even_when_two_minimum_songs_fit(self):
        (_, longer, _), end = await self.one_song_left(room=289.631, seconds=(214, 277, 283))
        await self.prepare_with_intro(7.58)
        song = await self.play_last_reserve(longer)
        self.assertAlmostEqual(end - song["ends_at"], 5.051, places=3)

    async def test_only_the_measured_introduction_rules_out_a_second_song(self):
        (_, longer, _), end = await self.one_song_left(room=354, seconds=(214, 345, 135))
        await self.prepare_with_intro(7.58)
        song = await self.play_last_reserve(longer)
        self.assertAlmostEqual(end - song["ends_at"], 1.42, places=3)

    async def test_longer_take_cannot_displace_a_song_that_leaves_room_for_a_resting_campaign(self):
        (short, _), end = await self.one_song_left(seconds=(158, 250), resting_campaign=True)
        await self.prepare_with_intro(13.74)
        song = await self.play_last_reserve(short)
        self.assertAlmostEqual(end - song["ends_at"], 93.044, places=3)

    async def test_longer_take_leaves_time_for_the_returning_campaign_to_air(self):
        (_, longer), end = await self.one_song_left(seconds=(158, 240), resting_campaign=True)
        await self.prepare_with_intro(13.74)
        song = await self.play_last_reserve(longer)
        campaign = self.store.current_segment()
        self.assertEqual(campaign["audio_file"], "campaign.mp3")
        self.assertEqual(campaign["started_at"], song["ends_at"])
        self.assertLessEqual(campaign["ends_at"], end)

    async def test_longer_recording_does_not_extend_the_original_or_get_retried_at_every_tick(self):
        (short, _), _end = await self.one_song_left(seconds=(158, 244))
        speech = self.voice.synthesize
        lengths = []

        async def measured(*args, **kwargs):
            name, _ = await speech(*args, **kwargs)
            lengths.append(14 if not lengths else 23)
            return name, lengths[-1]

        with patch.object(self.voice, "synthesize", new=measured):
            await self.prepare()
            self.now += 2
            await self.prepare()
        self.assertEqual(lengths, [14, 23])
        await self.play_last_reserve(short)

    async def test_a_presenter_draft_keeps_its_room_when_only_one_reserve_fits(self):
        (short, *_), _end = await self.one_song_left()
        await self.air.speak(actor="host-a", channel="main", delivery="scripted", consent=True,
                             text="종소리가 그치면 마당에서 부르는 목소리가 남습니다.")
        await self.prepare_with_intro(13.74)
        await self.play_last_reserve(short)

    async def test_a_choice_arriving_during_the_longer_take_keeps_the_existing_reserve(self):
        (short, *_), _end = await self.one_song_left()
        render = self.air.render_speech
        drafts = []

        async def during_voice(*args, **kwargs):
            if self.air.reserve.hint(self.air, "main", self.now):
                drafts.append(await self.air.speak(
                    actor="host-a", channel="main", delivery="scripted", consent=True,
                    text="종소리가 그친 뒤부터 아이들이 다시 얘기하네요."))
            return await render(*args, **kwargs)

        with patch.object(self.air, "render_speech", new=during_voice):
            await self.prepare()
        self.assertEqual(len(drafts), 1)
        self.assertEqual(drafts[0]["state"], "in_review")
        await self.play_last_reserve(short)

    async def test_last_song_keeps_the_first_of_the_editors_selections(self):
        tracks, _end = await self.one_song_left()
        with patch.object(self.air.show_songs, "on_now", return_value=tuple(tracks)):
            await self.prepare_with_intro(13.74)
            await self.play_last_reserve(tracks[0])

    async def test_the_end_of_the_next_booking_window_does_not_choose_a_longer_song(self):
        # The same time left at half past is a booking deadline, not a handover.
        (short, *_), _end = await self.one_song_left(room=1800 + 264.784)
        self.campaign(30)
        await self.prepare_with_intro(13.74)
        await self.play_last_reserve(short)

    async def test_having_room_for_two_songs_preserves_the_regular_draw(self):
        (short, *_), _end = await self.one_song_left(room=365, seconds=(214, 345, 135))
        await self.prepare_with_intro(7.58)
        await self.play_last_reserve(short)

    async def test_reserve_leaves_room_for_a_whole_presenter_pick_in_review(self):
        await self.play_around_review(warm=False)

    async def test_a_ready_intro_can_yield_to_a_shorter_pair_before_playout(self):
        await self.play_around_review(warm=True)

    async def test_first_station_intro_also_counts_before_the_presenter_pick(self):
        # 240 and 238 fit on their own. Their 12.94s intros push them over.
        await self.play_around_review(warm=False, fillers=(240, 180, 238), intro=12.94)

    async def test_a_measured_miss_gives_another_recording_a_turn(self):
        _, _, _, long, _ = await self.last_pick_in_review(fillers=(256, 180, 200))
        await self.prepare_with_intro(79)
        self.assertEqual(self.air.reserve.prepared["main"].recording.track_id, long)
        self.now += 2
        await self.prepare()
        await self.air.tick()
        self.assertEqual((await self.boundary())["duration"], 200)

    async def test_with_no_whole_pick_the_shortest_fresh_song_still_covers_the_wait(self):
        _, _, _, _, short = await self.last_pick_in_review(warm=False, fillers=(285, 273))
        await self.prepare()
        await self.air.tick()
        self.assertEqual((await self.boundary())["track_id"], short)

    async def test_a_spoken_script_ahead_of_the_pick_needs_time_too(self):
        # The 256s song would fit beside both introductions and the 146s song alone.
        # The extra 24s line puts the same sequence past the hour.
        await self.play_around_review(warm=False, preface=True)

    async def test_a_failed_shorter_intro_leaves_the_original_ready_to_play(self):
        _, _, _, long, _ = await self.last_pick_in_review()
        with patch.object(self.air, "render_speech", new=AsyncMock(return_value=(None, 0))) as render:
            await self.prepare()
            render.assert_awaited_once()
        await self.air.tick()
        self.assertEqual((await self.boundary())["track_id"], long)

    async def test_an_unexpectedly_long_intro_cannot_replace_a_ready_reserve(self):
        _, _, _, long, _ = await self.last_pick_in_review()
        await self.prepare_with_intro(79)
        await self.air.tick()
        self.assertEqual((await self.boundary())["track_id"], long)

    async def test_cancel_during_the_new_intro_keeps_the_original_choice(self):
        drafts, _, _, long, _ = await self.last_pick_in_review()
        self.voice.on_before_finish = lambda: self.air.scripts.cancel("host-a", drafts[0]["script_id"], 1)
        await self.prepare()
        self.assertFalse(self.air.scripts.next_song_reserved("main"))
        await self.air.tick()
        self.assertEqual((await self.boundary())["track_id"], long)

    async def test_a_draft_never_reorders_the_editors_list(self):
        _, _, _, long, short = await self.last_pick_in_review(warm=False)
        with patch.object(self.air.show_songs, "on_now", return_value=(long, short)):
            await self.prepare()
            await self.air.tick()
            self.assertEqual((await self.boundary())["track_id"], long)

    async def songs_until_the_end_of_an_own_pick(self, **rest):
        """Where notices rest, only a song can cover the wait, and the end of the programme may cut the pick."""
        self.use(**rest)
        song, *_ = await self.stock(*[200] * 4)
        self.now = _kst_ts(23, 59) + 86400 + 60 - 700
        waiting, _ = await self.songs_around_a_silent_engine(song, requested=False, silent=690)
        self.assertNotIn(song, waiting)
        return len(waiting)

    async def test_station_songs_cover_an_own_pick_without_audio_between_timed_notices(self):
        self.assertEqual(await self.songs_until_the_end_of_an_own_pick(timed_minutes=[0, 30]), 3)

    async def test_station_songs_cover_an_own_pick_without_audio_while_notices_rest(self):
        self.assertEqual(await self.songs_until_the_end_of_an_own_pick(notice_repeat_seconds=60), 3)

    async def test_no_station_song_takes_the_time_a_long_own_pick_has_left(self):
        # Short notices cover this wait, so the pick starts as soon as an engine answers.
        self.use()
        song, *_ = await self.stock(300, *[200] * 3)
        self.now = _kst_ts(23, 59) + 86400 + 60 - 320
        waiting, later = await self.songs_around_a_silent_engine(song, requested=False, silent=60)
        self.assertEqual((waiting, later[:1]), ([], [song]))

    async def request_beside(self, offer, *, left):
        """A 200 second request is approved with `left` seconds to go, and one recording fails.

        `offer` gives the station something else it could air meanwhile.
        """
        self.use(timed_minutes=[0, 30])
        song, *_ = await self.stock(*[200] * 4)
        offer()
        self.now = _kst_ts(23, 59) + 86400 + 60 - left
        _, later = await self.songs_around_a_silent_engine(song, requested=True, silent=20)
        self.assertEqual(later[:1], [song])

    async def test_a_station_original_leaves_an_approved_request_its_time(self):
        theme = StationClip("theme", "T", "main-theme.mp3", 200, 2, Rotation("original", channels=("main",)))
        await self.request_beside(lambda: self.add_clip(theme), left=300)

    async def test_a_booked_campaign_leaves_an_approved_request_its_time(self):
        campaign = StationClip("Campaign", "C", "campaign.mp3", 45, None, Rotation("campaign", minute=56))
        await self.request_beside(lambda: self.add_clip(campaign), left=250)

    def add_weather(self):
        expires = self.now + 86400
        clip = StationClip("Weather", "W", "weather-report.mp3", 45, None, Rotation("weather", end=expires))
        (self.store.audio_dir / clip.filename).write_bytes(b"ID3" + bytes(512))
        self.air.weather.channels = frozenset({"main"})
        self.air.weather.latest = SimpleNamespace(
            current=lambda now: now < expires, report=SimpleNamespace(expires=expires),
            audio=SimpleNamespace(clip=clip), catalog=dict, on_air=dict)

    async def test_a_report_leaves_an_approved_request_its_time(self):
        await self.request_beside(self.add_weather, left=250)

    async def test_the_clock_sees_what_playout_airs_beside_an_approved_request(self):
        self.use(timed_minutes=[57])
        song, *_ = await self.stock(*[170] * 4)
        self.add_clip(StationClip("theme", "T", "main-theme.mp3", 100, 2, Rotation("original", channels=("main",))))
        self.add_weather()
        end = _kst_ts(23, 59) + 86400 + 60
        self.now = end - 220
        self.assertEqual((self.observe().world.song, self.observe().world.report), (100, 45))
        await self.approve_without_audio(song, requested=True)
        self.assertFalse(self.songs(await self.broadcast(end - 185)))
        seen = self.observe().world
        self.assertEqual((seen.song, seen.report, seen.occurrence), (None, None, None))
        # The window opens. Its notice is short enough to cover the wait.
        self.now = end - 180
        self.assertFalse(self.observe().world.occurrence.paid)
        self.assertEqual([s["title"] for s in await self.broadcast(self.now + STEP_SECONDS)], ["bumper"])

    async def test_a_campaign_too_long_for_the_programme_does_not_silence_its_notice(self):
        self.use(timed_minutes=[59])
        self.reel()
        self.add_clip(StationClip("Campaign", "C", "campaign.mp3", 45, None, Rotation("campaign", minute=59)))
        self.now = _kst_ts(23, 59) + 40
        self.assertFalse(self.observe().world.occurrence.paid)
        await self.air.tick()
        self.assertEqual((self.store.current_segment() or {}).get("audio_file"), "station-bumper.mp3")

    async def test_a_campaign_cannot_displace_an_approved_request_or_the_short_notice(self):
        self.use(timed_minutes=[57])
        song, *_ = await self.stock(170)
        self.add_clip(StationClip("Campaign", "C", "campaign.mp3", 45, None, Rotation("campaign", minute=57)))
        end = _kst_ts(23, 59) + 86400 + 60
        self.now = end - 220
        await self.approve_without_audio(song, requested=True)
        self.now = end - 180
        self.assertFalse(self.observe().world.occurrence.paid)
        await self.air.tick()
        self.assertEqual((self.store.current_segment() or {}).get("audio_file"), "station-bumper.mp3")

    async def test_the_longest_rested_song_returns_when_no_fresh_one_is_left(self):
        self.use(timed_minutes=[0, 30])
        await self.stock(400, 400, 400)
        started = self.songs(await self.broadcast(_kst_ts(17, 20) + 86400))
        self.assertGreater(len(started), 6)
        self.assertEqual(len(set(started[:3])), 3)
        self.assertEqual(started[3:], started[:-3])
        day, _ = self.config.station.broadcast_day(self.now)
        self.assertFalse(self.air.reserve.inventory(self.air, "main", self.now, day, 180).available)

    async def test_a_returning_song_the_presenter_plays_first_waits_again(self):
        self.use(timed_minutes=[0, 30])
        await self.stock(400, 400, 400)
        fresh = []
        while not (pick := self.air.reserve.prepared.get("main")) or pick.last_heard is None:
            fresh += self.songs(await self.broadcast(self.now + STEP_SECONDS))
            self.assertLess(len(fresh), 4)
        self.assertEqual(pick.recording.track_id, fresh[0])
        # The presenter airs that song first.
        play = self.store.enqueue_segment(channel="main", kind=SegmentKind.TRACK, speaker="host-a", duration=1,
                                          track_id=fresh[0], now=self.now)
        self.store.db.execute("UPDATE segments SET status='finished', started_at=?, ends_at=? WHERE id=?",
                              (self.now, self.now, play["id"]))
        self.assertEqual(self.songs(await self.broadcast(self.now + 500))[:1], fresh[1:2])

    async def test_one_song_never_follows_itself(self):
        self.use(timed_minutes=[0, 30])
        await self.stock(400)
        self.assertEqual(len(self.songs(await self.broadcast(_kst_ts(17, 20) + 86400))), 1)

    async def test_a_station_original_covers_the_time_between_windows(self):
        self.use(timed_minutes=[0, 30])
        await self.stock(200)
        self.path.unlink()
        self.add_clip(StationClip("theme", "T", "main-theme.mp3", 100, 2, Rotation("original", channels=("main",))))
        started = await self.broadcast(self.now + 600)
        self.assertIn("theme", [s["title"] for s in started])

    async def test_the_clock_sees_a_station_original_free_at_its_first_note(self):
        """The rest can end while the introduction plays. Playout starts the introduction, so the clock has a song."""
        self.use(timed_minutes=[0, 30], song_cooldown_hours=30)
        await self.stock(200)
        self.path.unlink()
        self.add_clip(StationClip("theme", "T", "main-theme.mp3", 100, 2, Rotation("original", channels=("main",))))
        started = await self.broadcast(self.now + 600)
        first, = (s["started_at"] for s in started if s["title"] == "theme")
        for at, song in ((first + 30 * 3600 - 1, None), (first + 30 * 3600 + 1, 100)):
            self.now = at
            self.assertEqual(self.observe().world.song, song)
            await self.air.tick()
            self.assertEqual((self.store.current_segment() or {}).get("title") == "theme", song is not None)

    async def test_a_campaign_due_after_a_guest_is_not_joined_by_a_notice(self):
        await self.history()
        self.use(timed_minutes=[0, 30], panel_pickup_hold_seconds=30)
        self.add_clip(StationClip("Campaign", "C", "campaign.mp3", 9, None, Rotation("campaign", minute=30)))
        self.now = _kst_ts(16, 30) + 86400 + 2
        self.assertIsNotNone(self.air._recent_notices(self.member, self.config.station, self.now))
        # A spot booked for another minute that starts late still takes this window.
        self.add_clip(StationClip("Ad", "A", "ad.mp3", 9, None, Rotation("ad", minute=31)))
        self.now += 60
        await self.broadcast(self.now + 60)
        self.assertIsNotNone(self.air._recent_notices(self.member, self.config.station, self.now))

    async def prepare_fallback_id(self):
        self.use(timed_minutes=[0, 30])
        self.now = _kst_ts(16, 30)
        self.air.breaks = None
        self.air.breaks_error = True
        await self.air.tick()
        self.now += self.config.station.idle_spot_delay_seconds
        await self.air.tick()
        await self.air._standby["main"].pending

    async def fallback_id(self):
        await self.prepare_fallback_id()
        await self.air.tick()
        first = self.store.current_segment("main")
        self.assertEqual(first["text"], self.config.station.name)
        self.now = first["ends_at"]
        return first

    async def test_an_emergency_id_and_its_service_record_commit_together(self):
        await self.prepare_fallback_id()
        buffer = self.air._standby["main"]
        st = self.config.station
        key = self.air._programme_key(self.member, self.now)
        def start():
            return buffer.station_id(st, self.now, until=None, programme_key=key, panel_blocks=lambda _: False)

        with patch.object(self.store, "record_station_play", side_effect=sqlite3.OperationalError("read only")):
            with self.assertRaises(sqlite3.OperationalError):
                start()
        self.assertIsNone(self.store.current_segment("main"))
        self.assertIsNone(self.store.next_queued("main"))
        started = start()
        self.assertEqual(self.store.station_play(started["id"])[0], "bumper")

    async def test_a_recovered_reel_remembers_the_emergency_id(self):
        first = await self.fallback_id()
        self.reel()
        self.campaign()
        self.air.breaks_error = False
        seen = self.observe()
        await self.air.tick()
        self.assertIsNone(self.store.current_segment("main"))
        self.assertEqual(seen.served, int(_kst_ts(16, 30)))
        self.assertEqual(self.store.station_play(first["id"])[0], "bumper")
        self.now = _kst_ts(17, 0)
        await self.air.tick()
        self.assertEqual(self.store.current_segment("main")["audio_file"], "station-bumper.mp3")

    async def test_a_served_window_does_not_repeat_an_emergency_id(self):
        await self.fallback_id()
        await self.air.tick()
        self.now += 120
        await self.air.tick()
        if pending := self.air._standby["main"].pending:
            await pending
            await self.air.tick()
        self.assertIsNone(self.store.current_segment("main"))

    async def test_a_notice_on_the_first_second_uses_up_its_window(self):
        await self.history()
        self.use(timed_minutes=[0, 30])
        self.now = _kst_ts(16, 30) + 86400
        await self.air.tick()
        self.store.finish_segment(self.store.current_segment()["id"], now=self.now)
        play = self.store.enqueue_segment(channel="main", kind=SegmentKind.SPOT, speaker="station", duration=10,
                                          audio_file="station-bumper.mp3", now=self.now)
        self.store.record_station_play(self.store.start_segment(play["id"], self.now), "bumper", None, None)
        self.assertIsNotNone(self.air._recent_notices(self.member, self.config.station, self.now + 10))
        self.assertIsNone(self.air._recent_notices(self.member, self.config.station, self.now + 1800))

    async def test_several_songs_can_cover_one_private_answer(self):
        self.use(timed_minutes=[0, 30], panel_buffer_seconds=800, panel_followup_seconds=800,
                 panel_ask_timeout_seconds=900, panel_pickup_hold_seconds=30)
        await self.stock(200, 200, 200, 200, 200, 200)
        self.configure(after_seconds=1, before_panel=True)
        self.air.prepare_panel = True
        await self.broadcast(self.now + 20)
        question = await self.air.speak(actor="host-a", text="파도가 왜 그렇게 들릴까요?", ask_guest="guest-c", consent=True)
        started = await self.broadcast(self.now + 600)
        self.assertEqual(len(self.songs(started)), 2)
        self.assertEqual(self.store.next_queued("main")["id"], question["voice_segment"]["id"])
        answer = await self.air.panel_reply(actor="guest-c", ask_id=question["panel_ask"]["ask_id"],
                                            decision="accept", text="귀가 먼저 열려요.", consent=True)
        while (await self.boundary())["id"] != answer["segment"]["id"]:
            pass
        # The wait for the presenter ends, a song starts, and they ask again behind it.
        self.assertEqual(len(self.songs(await self.broadcast(self.store.current_segment()["ends_at"] + 60))), 1)
        followup = await self.air.speak(actor="host-a", text="그러면 눈을 감아 볼까요?", consent=True,
                                        thread_id=question["panel_ask"]["thread_id"], ask_guest="guest-c")
        self.assertEqual(len(self.songs(await self.broadcast(self.now + 240))), 1)
        self.assertEqual(self.store.next_queued("main")["id"], followup["voice_segment"]["id"])

    async def followup_across_the_booked_minute(self, *, before_panel):
        """A reviewed follow-up whose prepared reply is still in review waits across the :30 campaign."""
        self.use(timed_minutes=[0, 30], panel_buffer_seconds=800, panel_followup_seconds=360,
                 panel_ask_timeout_seconds=900, panel_pickup_hold_seconds=30,
                 review_prepared_replies="true", panel_review_seconds=900)
        await self.stock(*([190] * 16))
        self.configure(after_seconds=1, before_panel=before_panel)
        self.air.prepare_panel = True
        spot = StationClip("Campaign", "C", "campaign.mp3", 9, None, Rotation("campaign", minute=30))
        (self.store.audio_dir / spot.filename).write_bytes(b"ID3" + bytes(512))
        self.air.breaks = StationBreaks(self.store.audio_dir, [*self.air.breaks.short, *self.air.breaks.music, spot])
        await self.broadcast(self.now + 20)
        question = await self.air.speak(actor="host-a", text="파도가 왜 그렇게 들릴까요?", ask_guest="guest-c", consent=True)
        answer = await self.air.panel_reply(actor="guest-c", ask_id=question["panel_ask"]["ask_id"],
                                            decision="accept", text="귀가 먼저 열려요.", consent=True)
        while (await self.boundary())["id"] != answer["segment"]["id"]:
            pass
        # The presenter records the follow-up over a song that ends just before the booked minute.
        before, minute = _kst_ts(16, 27) + 86400, _kst_ts(16, 30) + 86400
        while not ((song := self.store.current_segment()) and song["kind"] == SegmentKind.TRACK
                   and before <= song["ends_at"] < minute):
            self.assertLess(self.now, minute, "no song ends just before the booked minute")
            await self.broadcast(self.now + STEP_SECONDS)
        self.now = song["ends_at"] - 125
        draft = await self.air.speak(actor="host-a", text="그러면 눈을 감아 볼까요?", consent=True, delivery="scripted",
                                     thread_id=question["panel_ask"]["thread_id"], ask_guest="guest-c")
        event, = self.store.db.execute("SELECT review_event_id FROM radio_script_versions WHERE script_id=?",
                                       (draft["script_id"],)).fetchone()
        await self.air.scripts.review("editor", draft["script_id"], 1, Verdict.APPROVE,
                                      "눈을 감는 감각을 묻고 답이 파도의 거리를 더합니다.", None, event, None)
        followup, = self.store.db.execute("SELECT voice_segment_id FROM radio_scripts WHERE script_id=?",
                                          (draft["script_id"],)).fetchone()
        ask = self.store.question_for_segment(followup)
        reply = await self.air.panel_reply(actor="guest-c", ask_id=ask["id"], decision="accept", consent=True,
                                           submit_for_review=True, text="눈을 감으면 파도가 더 가까워요.")
        return followup, ask["id"], reply

    def assert_campaign_opens_the_window(self, started):
        opens = _kst_ts(16, 30) + 86400
        self.assertEqual([s["title"] for s in started[:1]], ["Campaign"])
        self.assertLess(started[0]["started_at"], opens + self.config.station.timed_window_seconds)
        self.assertEqual([s["title"] for s in started if s["kind"] == SegmentKind.SPOT], ["Campaign"])
        unplayed = self.store.db.execute("SELECT count(*) FROM segments WHERE kind=? AND status IN (?, ?)",
                                         (SegmentKind.TRACK, SegmentStatus.CANCELLED, SegmentStatus.FAILED))
        self.assertEqual(unplayed.fetchone()[0], 0)

    async def test_a_reviewed_followup_waits_behind_the_booked_campaign_then_whole_songs(self):
        # On air 12-19 22:30: introductions aired every 15 s, each song was cut and the ad never aired.
        followup, ask_id, reply = await self.followup_across_the_booked_minute(before_panel=True)
        started = await self.broadcast(_kst_ts(16, 34) + 86400)
        self.assert_campaign_opens_the_window(started)
        self.assertTrue(self.songs(started))
        self.assertEqual(self.store.next_queued("main")["id"], followup)
        event, = self.store.db.execute("SELECT review_event_id FROM radio_script_versions WHERE script_id=? AND revision=?",
                                       (reply["script_id"], reply["revision"])).fetchone()
        await self.air.scripts.review("editor", reply["script_id"], reply["revision"], Verdict.APPROVE,
                                      "감은 눈이 파도를 가깝게 한다는 답이 질문을 넓힙니다.", None, event, None)
        answer = self.store.get_panel_ask(ask_id)["reply_segment_id"]
        after = await self.broadcast(self.store.current_segment()["ends_at"] + 30)
        self.assertEqual([s["id"] for s in after[:2]], [followup, answer])

    async def test_a_followup_wait_without_reserve_songs_still_airs_the_booked_campaign(self):
        followup, _, _ = await self.followup_across_the_booked_minute(before_panel=False)
        started = await self.broadcast(_kst_ts(16, 34) + 86400)
        self.assert_campaign_opens_the_window(started)
        self.assertEqual(self.store.next_queued("main")["id"], followup)

    async def test_a_station_song_keeps_the_line_the_presenter_is_recording(self):
        for minutes, kept in (([0, 30], True), ([], False)):
            with self.subTest(timed_minutes=minutes):
                if not self.air.breaks:
                    await self.stock(200, 200, 200)
                self.use(timed_minutes=minutes)
                before = self.air.queue_revision("host-a", "main", self.now)
                intro = self.store.enqueue_segment(channel="main", kind=SegmentKind.VOICE, speaker="station",
                                                   duration=5, programme_key="p", now=self.now)
                song = self.store.enqueue_segment(channel="main", kind=SegmentKind.TRACK, speaker="station",
                                                  duration=200, track_id=self.track["id"], programme_key="p", now=self.now)
                self.store.attach_intro(song["id"], intro["id"])
                self.store.record_station_play(intro, "reserve", None, None)
                self.assertEqual(self.air.queue_revision("host-a", "main", self.now) == before, kept)
                self.assertEqual(self.air.scripts.next_song_reserved("main"), not kept)
                self.store.cancel_queued("main")

    async def test_a_busy_presenter_costs_one_introduction(self):
        self.use(timed_minutes=[0, 30])
        await self.stock(200, 200, 200)
        self.voice.calls.clear()
        for line in range(6):
            await self.prepare()
            await self.air.speak(actor="host-a", channel="main", text=f"{line}번째 이야기입니다.", consent=True,
                                 delivery="ad_lib")
            await self.prepare()
            while self.store.next_queued("main"):
                await self.boundary()
            self.now += 2
        self.assertEqual(len([speaker for speaker, _ in self.voice.calls if speaker == "station"]), 1)
        self.assertEqual(len(self.songs(await self.broadcast(self.now + 60))), 1)

    async def test_a_quiet_hour_has_one_notice_per_window_and_a_song_without_waiting_for_one(self):
        await self.history()
        self.use(timed_minutes=[0, 30])
        started = await self.broadcast(self.now + 3600)
        notices = [s for s in started if s["title"] == "bumper"]
        self.assertEqual(self.minutes(notices), ["16:30", "17:00"])
        songs = [s for s in started if s["kind"] == SegmentKind.TRACK]
        self.assertEqual([s["track_id"] for s in songs], [self.track["id"]])
        self.assertLess(songs[0]["started_at"], notices[0]["started_at"])

    async def test_an_empty_list_keeps_notices_as_ordinary_fill(self):
        await self.history()
        self.use(timed_minutes=[])
        started = await self.broadcast(self.now + 600)
        self.assertGreater(len([s for s in started if s["title"] == "bumper"]), 10)

    async def test_a_booked_campaign_takes_the_place_of_the_notice(self):
        await self.history()
        self.use(timed_minutes=[0, 30])
        spot = StationClip("Campaign", "C", "campaign.mp3", 9, None, Rotation("campaign", minute=30))
        (self.store.audio_dir / spot.filename).write_bytes(b"ID3" + bytes(512))
        reel = self.air.breaks
        self.air.breaks = StationBreaks(self.store.audio_dir, [*reel.short, *reel.music, spot])
        started = await self.broadcast(_kst_ts(16, 45) + 86400)
        self.assertEqual([s["title"] for s in started if s["kind"] == SegmentKind.SPOT], ["Campaign"])

    async def test_a_song_covers_a_presenter_who_is_still_preparing(self):
        await self.history()
        async with self.air._host_turn("main", None):
            for _ in range(2):
                self.assertEqual((await self.boundary())["title"], "bumper")
            await self.prepare()
            self.assertFalse(self.air.reserve.prepared)
            self.use(timed_minutes=[0, 30])
            await self.prepare()
            self.assertIn("main", self.air.reserve.prepared)

    async def test_only_the_presenters_song_closes_the_wait_after_a_guest(self):
        await self.history()
        key = self.air._programme_key(self.member, self.now)
        marker = "panel_pickup:main"
        for speaker, kept in (("station", True), ("host-a", False)):
            with self.subTest(speaker=speaker):
                self.store.finish_segment(self.store.current_segment()["id"], now=self.now)
                self.store.set_meta(marker, "guest-reply")
                song = self.store.enqueue_segment(
                    channel="main", kind=SegmentKind.TRACK, speaker=speaker, speaker_name=speaker,
                    track_id=self.track["id"], duration=60, programme_key=key, now=self.now)
                self.assertIsNotNone(self.store.start_segment(song["id"], self.now))
                self.assertEqual(self.store.get_meta(marker) is not None, kept)

    async def test_the_loader_rejects_minutes_whose_windows_would_meet(self):
        self.use(timed_minutes=[30, 0])
        self.assertEqual(self.config.station.timed_minutes, (0, 30))
        for invalid in ([0, 8], [0, 0], [55, 2], [60], [-1], [True], "[0, 30]", 30):
            value = f'"{invalid}"' if isinstance(invalid, str) else str(invalid).lower()
            with self.subTest(invalid=invalid), self.assertRaisesRegex(ValueError, "timed_minutes"):
                self.use(timed_minutes=value)


    def campaign(self, minute=30):
        spot = StationClip("Campaign", "C", "campaign.mp3", 9, None, Rotation("campaign", minute=minute))
        self.add_clip(spot)

    def observe(self):
        return world(self.air, self.member, self.config.station, self.now, None, None)

    def test_observed_booking_leaves_the_queue_its_airtime_in_the_same_snapshot(self):
        self.use(timed_minutes=[59])
        self.now = _kst_ts(23, 59) + 46
        self.reel()
        self.campaign(minute=59)
        first = self.store.enqueue_segment(kind=SegmentKind.TRACK, duration=5, now=self.now, track_id=self.track["id"])
        writer = RadioStore(self.home / "state")
        self.addCleanup(writer.close)
        order = self.store._ordered_queue

        def add_line(*args, **kwargs):
            writer.enqueue_segment(kind=SegmentKind.TRACK, duration=1, track_id=self.track["id"], now=self.now)
            return order(*args, **kwargs)

        # An exact fit before the concurrent insert. One second short afterwards.
        with patch.object(self.store, "_ordered_queue", side_effect=add_line):
            reading = self.observe()
        self.assertEqual(reading.queued, {first["id"]})
        self.assertTrue(reading.world.occurrence.paid)
        self.assertIsNone(self.observe().world.occurrence)
        self.add_clip(StationClip("ID", "ID", "station-brief.mp3", 8, None, Rotation("bumper")))
        self.assertFalse(self.observe().world.occurrence.paid)
        self.now += 0.01
        self.assertIsNone(self.observe().world.occurrence)

    def missing_voice_before_cut(self):
        self.use(timed_minutes=[59])
        self.now = _kst_ts(23, 59) + 46
        self.reel()
        self.campaign(minute=59)
        return self.store.enqueue_segment(kind=SegmentKind.VOICE, duration=6, speaker="host-a",
                                          programme_key=self.air._programme_key(self.member, self.now),
                                          text="안녕", audio_file="unavailable.mp3", now=self.now)

    async def test_observed_booking_matches_playout_after_discarding_the_only_line(self):
        missing = self.missing_voice_before_cut()
        reading = self.observe()
        self.assertEqual(reading.queued, {missing["id"]})
        self.assertEqual(self.store.get_segment(missing["id"])["status"], SegmentStatus.QUEUED)
        await self.air.tick()
        self.assertEqual(self.store.get_segment(missing["id"])["status"], SegmentStatus.FAILED)
        self.assertEqual(self.store.current_segment()["audio_file"], "campaign.mp3")
        self.assertTrue(reading.world.occurrence.paid)

    def test_observed_booking_reserves_the_surviving_queue_after_a_missing_line(self):
        missing = self.missing_voice_before_cut()
        song = self.store.enqueue_segment(kind=SegmentKind.TRACK, duration=5, now=self.now, track_id=self.track["id"])
        reading = self.observe()
        self.assertEqual(reading.queued, {missing["id"], song["id"]})
        self.assertTrue(reading.world.occurrence.paid)
        self.now += 0.01
        self.assertIsNone(self.observe().world.occurrence)

    def test_observed_window_counts_the_first_start_even_with_no_rest(self):
        self.use(timed_minutes=[30], timed_rest_seconds=0)
        self.now = _kst_ts(16, 30)
        self.reel()
        self.campaign()
        play = self.store.enqueue_segment(kind=SegmentKind.SPOT, speaker="station", duration=10,
                                          audio_file="station-ad.mp3", now=self.now)
        self.store.record_station_play(self.store.start_segment(play["id"], self.now), "ad", self.now - 3600, None)
        self.assertEqual(self.observe().served, self.now)

    def test_observed_rest_ends_exactly_at_the_configured_second(self):
        self.use(timed_minutes=[30], timed_rest_seconds=3600)
        self.now = _kst_ts(16, 30)
        self.reel()
        self.campaign()
        previous = self.now - 3600
        play = self.store.enqueue_segment(kind=SegmentKind.SPOT, speaker="station", duration=9,
                                          audio_file="campaign.mp3", now=previous)
        self.store.record_station_play(self.store.start_segment(play["id"], previous + 1), "campaign", previous, None)
        self.store.finish_segment(play["id"], now=previous + 10)
        self.assertFalse(self.observe().world.occurrence.paid)
        self.now += 1
        self.assertTrue(self.observe().world.occurrence.paid)

    async def approved_question(self, **words):
        draft = await self.air.speak(**words, delivery="scripted")
        event, = self.store.db.execute("SELECT review_event_id FROM radio_script_versions WHERE script_id=?",
                                       (draft["script_id"],)).fetchone()
        await self.air.scripts.review("editor", draft["script_id"], 1, Verdict.APPROVE,
                                      "파도 소리에 관한 질문입니다.", None, event, None)
        line, = self.store.db.execute("SELECT voice_segment_id FROM radio_scripts WHERE script_id=?",
                                      (draft["script_id"],)).fetchone()
        return self.store.question_for_segment(line)

    async def waiting_panel(self, *, missing=0, paired=0, repeated=False, hour=16, minute=30,
                            review=False, unanswered=False, timed=True, **station):
        options = dict(review_prepared_replies="true", panel_review_seconds=240) if review or unanswered else {}
        self.use(timed_minutes=[minute] if timed else [], panel_buffer_seconds=60,
                 panel_ask_timeout_seconds=900, **options, **station)
        self.reel()
        self.campaign(minute=minute)
        self.now = _kst_ts(hour, minute)
        song = self.store.enqueue_segment(kind=SegmentKind.TRACK, duration=51, now=self.now, track_id=self.track["id"],
                                          speaker="host-a", programme_key=self.air._programme_key(self.member, self.now))
        self.store.start_segment(song["id"], self.now)
        # Materialize the presenter's shift before observing a private wait.
        await self.air.tick()
        if missing:
            intro = self.store.enqueue_segment(kind=SegmentKind.VOICE, duration=missing, speaker="host-a",
                                               programme_key=song["programme_key"], now=self.now,
                                               text="안녕", audio_file="unavailable.mp3")
            if paired:
                recording = self.track if repeated else self.store.upsert_track(
                    track_id="LKJIHGFEDCB", source=TrackSource.YOUTUBE, artist="해변", title="물결", seconds=paired)
                track = self.store.enqueue_segment(kind=SegmentKind.TRACK, duration=paired, speaker="host-a",
                                                   programme_key=song["programme_key"], now=self.now,
                                                   track_id=recording["id"])
                self.store.attach_intro(track["id"], intro["id"])
        self.air.prepare_panel = True
        words = dict(actor="host-a", text="파도가 왜 그렇게 들릴까요?", ask_guest="guest-c", consent=True)
        submission = None
        if unanswered:
            self.air.wired_outputs.add("panel-host-b")
            submission = await self.approved_question(actor="host-a", text="오늘 바다는 어떤가요?",
                                                      ask_guest="host-b", consent=True)
        if review:
            ask = await self.approved_question(**words)
            submission = await self.air.panel_reply(actor="guest-c", ask_id=ask["id"], decision="accept", consent=True,
                                                    submit_for_review=True, text="눈을 감으면 파도가 더 가까워요.")
        else:
            await self.air.speak(**words)
        self.now += 51
        self.store.finish_segment(song["id"], now=self.now)
        return submission

    async def pending_panel_copy(self):
        self.configure(channels=["cinema"])
        await self.waiting_panel(review=True, hour=23, minute=57, handover_seconds=30)
        draft = await self.air.speak(actor="host-a", channel="main", delivery="scripted", consent=True,
                                     text=("창문을 살짝 열었더니 골목 끝에서 자전거가 멈추는 소리가 들려요. " * 14).strip())
        event, = self.store.db.execute("SELECT review_event_id FROM radio_script_versions WHERE script_id=?",
                                       (draft["script_id"],)).fetchone()
        self.voice.synthesize = AsyncMock(return_value=(None, 0.0))
        await self.air.scripts.review("editor", draft["script_id"], 1, Verdict.APPROVE, None, None, event, lambda: None)
        self.now = self.air.scripts.fill_deadline("main", self.now) - 5
        self.member = self.config.station.channel("main")

    async def test_a_panel_campaign_leaves_time_for_approved_copy(self):
        await self.pending_panel_copy()
        reading = self.observe()
        await self.air.tick()
        self.assertTrue(reading.asked_ahead)
        self.assertEqual((reading.world.occurrence.paid, self.store.current_segment()["audio_file"]),
                         (False, "station-bumper.mp3"))

    async def test_a_panel_report_leaves_time_for_approved_copy(self):
        await self.pending_panel_copy()
        self.reel()
        self.add_weather()
        reading = self.observe()
        self.assertTrue(reading.asked_ahead)
        self.assertIsNone(reading.world.report)
        await self.air.tick()
        self.assertEqual(self.store.current_segment()["audio_file"], "station-bumper.mp3")

    async def test_observed_panel_deadline_survives_a_lost_recording(self):
        await self.waiting_panel(missing=6)
        self.now += 0.01
        reading = self.observe()
        self.assertEqual(len(reading.queued), 2)
        self.assertEqual(reading.world.left, 8)
        self.assertIsNone(reading.world.occurrence)

    async def test_lost_recording_cannot_push_a_pending_question_past_handover(self):
        # The missing line and six-second question fit at admission. One
        # second after the song, only the real queue still has room.
        await self.waiting_panel(missing=302, hour=23, minute=54)
        self.now += 1
        reading = self.observe()
        self.assertEqual(len(reading.queued), 2)
        self.assertEqual(reading.world.left, 8)
        self.assertIsNone(reading.world.occurrence)

    async def test_private_panel_waits_for_a_permitted_booking_without_a_rotation_draw(self):
        self.configure(before_panel=True)
        await self.waiting_panel()
        reel = self.air.breaks
        plan = self.air.reserve.plan
        with patch("station_breaks.secrets.choice", wraps=secrets.choice) as draw:
            reading = self.observe()
        draw.assert_not_called()
        self.assertNotIn(("main", False), reel.recent)
        self.assertNotIn("main", reel.notice_order)
        self.assertIs(self.air.reserve.plan, plan)
        await self.air.tick()
        self.assertEqual(self.store.current_segment()["audio_file"], "campaign.mp3")
        self.assertIs(reading.world.head, Head.NONE)
        self.assertTrue(reading.asked_ahead)

    async def test_private_panel_without_a_fitting_clip_is_ready_to_air(self):
        self.configure(before_panel=True)
        await self.waiting_panel()
        self.now += 0.01
        line = self.store.next_queued("main")
        reading = self.observe()
        await self.air.tick()
        self.assertEqual(self.store.current_segment()["id"], line["id"])
        self.assertIs(reading.world.head, Head.READY)
        self.assertFalse(reading.asked_ahead)

    async def test_scheduled_campaign_survives_a_withdrawn_music_plan(self):
        self.configure(before_panel=True)
        await self.waiting_panel()
        self.air.reserve._configure()
        plan = self.air.reserve.plan
        self.path.unlink()
        line = self.store.next_queued("main")
        reading = self.observe()
        self.assertIs(self.air.reserve.plan, plan)
        self.assertTrue(reading.world.occurrence.paid)
        await self.air.tick()
        self.assertEqual(self.store.current_segment()["audio_file"], "campaign.mp3")
        self.assertEqual(self.store.next_queued("main")["id"], line["id"])
        self.assertIs(reading.world.head, Head.NONE)
        self.assertTrue(reading.asked_ahead)

    async def test_a_withdrawn_campaign_releases_the_question(self):
        await self.waiting_panel()
        line = self.store.next_queued("main")
        self.reel()
        reading = self.observe()
        await self.air.tick()
        self.assertIsNone(reading.world.occurrence)
        self.assertIs(reading.world.head, Head.READY)
        self.assertFalse(reading.asked_ahead)
        self.assertEqual(self.store.current_segment()["id"], line["id"])

    async def test_first_reply_review_keeps_the_booking_outside_the_reserve_channels(self):
        self.configure(before_panel=True, channels=["cinema"])
        await self.waiting_panel(review=True)
        line = self.store.next_queued("main")
        ask = self.store.question_for_segment(line["id"])
        self.assertEqual(ask["turn_index"], 1)
        self.assertIsNotNone(ask["reply_review_id"])
        reading = self.observe()
        self.assertTrue(reading.world.occurrence.paid)
        self.assertTrue(reading.asked_ahead)
        await self.air.tick()
        current = self.store.current_segment()
        self.assertIsNotNone(current)
        self.assertEqual(current["audio_file"], "campaign.mp3")
        self.assertEqual(self.store.next_queued("main")["id"], line["id"])
        self.assertEqual(self.store.get_panel_ask(ask["id"])["state"], AskState.OPEN)
        self.assertEqual(self.store.last_station_slot("main"), reading.world.occurrence.slot)
        self.assertFalse(self.air.reserve.prepared)

    async def test_a_clip_with_its_own_minute_needs_no_song_reserve(self):
        await self.waiting_panel(review=True, timed=False)
        reading = self.observe()
        self.assertTrue(reading.world.occurrence.paid)
        await self.air.tick()
        self.assertEqual(self.store.current_segment()["audio_file"], "campaign.mp3")
        self.assertIsNone(self.observe().world.occurrence)

    async def test_private_panel_accounts_for_the_invitation_cancelled_before_its_cut(self):
        self.configure(before_panel=True)
        earlier = await self.waiting_panel(hour=23, minute=54, unanswered=True)
        reading = self.observe()
        self.assertEqual(self.store.get_panel_ask(earlier["id"])["state"], AskState.OPEN)
        await self.air.tick()
        self.assertEqual(self.store.get_panel_ask(earlier["id"])["state"], AskState.WITHDRAWN)
        self.assertEqual(self.store.current_segment()["audio_file"], "campaign.mp3")
        self.assertIs(reading.world.head, Head.NONE)
        self.assertTrue(reading.asked_ahead)

    async def test_private_panel_does_not_withdraw_an_invitation_on_recording_failure(self):
        self.configure(before_panel=True)
        earlier = await self.waiting_panel(hour=23, minute=54, unanswered=True)
        question = self.store.get_segment(earlier["ask_segment_id"])
        (self.store.audio_dir / question["audio_file"]).unlink()
        second = self.store.queued_segments()[1]
        reading = self.observe()
        await self.air.tick()
        self.assertEqual(self.store.get_segment(question["id"])["status"], SegmentStatus.FAILED)
        self.assertEqual(self.store.current_segment()["id"], second["id"])
        self.assertIs(reading.world.head, Head.READY)
        self.assertFalse(reading.asked_ahead)

    async def test_notice_serves_a_panel_window_even_when_the_campaign_rest_ends(self):
        await self.waiting_panel(review=True)
        station = self.config.station
        # Previous campaign started one minute into its own window. The
        # current one is open, but the campaign is still resting at this cut.
        slot = _kst_ts(16, 30)
        previous = slot - station.timed_rest_seconds
        play = self.store.enqueue_segment(kind=SegmentKind.SPOT, speaker="station", duration=9,
                                          audio_file="campaign.mp3", now=previous)
        self.store.record_station_play(self.store.start_segment(play["id"], previous + 60),
                                       "campaign", previous, None)
        self.store.finish_segment(play["id"], now=previous + 69)
        await self.air.tick()
        notice = self.store.current_segment()
        self.assertEqual(notice["audio_file"], "station-bumper.mp3")
        self.now = notice["ends_at"]
        self.store.finish_segment(notice["id"], now=self.now)
        self.assertGreaterEqual(self.now, slot + 60)
        self.assertEqual(self.observe().served, slot)
        await self.air.tick()
        self.assertIsNone(self.store.current_segment())
        self.assertEqual(self.store.last_station_slot("main"), previous)

    def record_start(self, at, *, slot=None):
        category, name = ("bumper", "station-bumper.mp3") if slot is None else ("campaign", "campaign.mp3")
        item = self.store.enqueue_segment(kind=SegmentKind.SPOT, speaker="station", duration=10,
                                          audio_file=name, now=at)
        self.store.record_station_play(self.store.start_segment(item["id"], at), category, slot, None)
        self.store.finish_segment(item["id"], now=at + 10)

    def test_other_windows_do_not_consume_an_earlier_notice(self):
        self.use(timed_minutes=[0, 30], timed_rest_seconds=0)
        self.now = _kst_ts(16, 30)
        self.reel()
        self.campaign()

        def has_campaign():
            return self.air.reserve.has_due_spot(self.air, self.member, self.now + 60, None, observe=True)

        later = self.now + self.config.station.timed_window_seconds
        for at in (_kst_ts(17, 0), later):
            with self.subTest(seconds=at - self.now):
                self.record_start(at)
                self.assertTrue(has_campaign())
        # A correction inside this very window cannot cause a second start.
        self.record_start(later - 1)
        self.assertFalse(has_campaign())

    def test_a_later_booking_still_fences_earlier_minutes(self):
        self.use(timed_minutes=[0, 30], timed_rest_seconds=0)
        self.now = _kst_ts(16, 30)
        self.reel()
        self.campaign()
        future = _kst_ts(17, 0)
        self.record_start(future, slot=future)
        self.assertFalse(self.air.reserve.has_due_spot(self.air, self.member, self.now, None, observe=True))
        self.assertEqual(self.observe().served, future)

    def test_a_timezone_gap_can_shorten_the_first_window(self):
        self.use(timed_minutes=[30, 59])
        st = replace(self.config.station, timezone="Australia/Lord_Howe")
        before = datetime(2026, 10, 4, 1, 59, tzinfo=st.tz()).timestamp()
        after = datetime(2026, 10, 4, 2, 30, tzinfo=st.tz()).timestamp()
        self.assertEqual(after - before, 60)
        self.record_start(after)
        self.assertTrue(StationService(self.store, "main", st, before).open)
        self.assertFalse(StationService(self.store, "main", st, after).open)

    def test_filling_a_notice_window_consumes_only_the_station_minute(self):
        self.use(timed_minutes=[30], timed_rest_seconds=0)
        self.now = _kst_ts(16, 30)
        self.reel()
        self.campaign()
        self.record_start(self.now)
        self.now += 11

        def has_campaign():
            return self.air.reserve.has_due_spot(self.air, self.member, self.now, None, observe=True)
        self.assertFalse(has_campaign())
        self.use(timed_minutes=[], timed_rest_seconds=0)
        self.assertTrue(has_campaign())

    async def test_a_booked_clip_goes_first_when_a_follow_up_lost_its_answer(self):
        await self._check_missed_followup_during_pickup(booked=True, expected="campaign.mp3")

    async def test_music_goes_before_an_ordinary_notice_during_missed_followup_pickup(self):
        await self._check_missed_followup_during_pickup(booked=False, expected="main-theme.mp3")

    async def _check_missed_followup_during_pickup(self, *, booked: bool, expected: str):
        # The guest's last reply still waits for the presenter.
        self.use(timed_minutes=[30], panel_buffer_seconds=0, panel_followup_seconds=360, panel_ask_timeout_seconds=900,
                 panel_pickup_hold_seconds=30, review_prepared_replies="true", panel_review_seconds=900)
        self.reel()
        self.add_clip(StationClip("theme", "T", "main-theme.mp3", 200, 2, Rotation("original", channels=("main",)), "a" * 64))
        if booked:
            self.campaign()
        self.air.prepare_panel = True
        self.now = _kst_ts(16, 29) + 50
        first = await self.air.speak(actor="host-a", channel="main", text="파도가 왜 그렇게 들릴까요?", ask_guest="guest-c", consent=True)
        reply = await self.air.panel_reply(actor="guest-c", ask_id=first["panel_ask"]["ask_id"], decision="accept",
                                           text="귀가 먼저 열려요.", consent=True)
        await self.air.tick()
        while self.store.current_segment()["id"] != reply["segment"]["id"]:
            await self.boundary()
        draft = await self.air.speak(actor="host-a", channel="main", text="그러면 눈을 감아 볼까요?", consent=True,
                                     delivery="scripted", thread_id=first["panel_ask"]["thread_id"], ask_guest="guest-c")
        event, = self.store.db.execute("SELECT review_event_id FROM radio_script_versions WHERE script_id=?",
                                       (draft["script_id"],)).fetchone()
        await self.air.scripts.review("editor", draft["script_id"], 1, Verdict.APPROVE, "감각을 묻습니다.", None, event, None)
        line, = self.store.db.execute("SELECT voice_segment_id FROM radio_scripts WHERE script_id=?",
                                      (draft["script_id"],)).fetchone()
        ask = self.store.question_for_segment(line)["id"]
        await self.air.panel_reply(actor="guest-c", ask_id=ask, decision="decline", consent=False)
        self.now = max(self.store.current_segment()["ends_at"], _kst_ts(16, 30) + 1)
        await self.air.tick()
        self.assertTrue(self.air.pickup_holds_floor("main", self.air._programme_key(self.member, self.now), self.now))
        self.assertEqual(self.store.current_segment()["audio_file"], expected)

    async def test_individual_booking_uses_the_clip_minute_and_recorded_start(self):
        self.configure(before_panel=True)
        await self.waiting_panel(timed=False)
        reading = self.observe()
        await self.air.tick()
        self.assertEqual(self.store.current_segment()["audio_file"], "campaign.mp3")
        self.assertTrue(reading.world.occurrence.paid)
        self.assertEqual(reading.world.occurrence.slot, self.store.last_station_slot("main"))
        self.assertIsNone(self.observe().world.occurrence)

    def test_individual_booking_does_not_create_a_notice_window(self):
        self.use(timed_minutes=[])
        self.reel()
        self.campaign()
        self.now = _kst_ts(16, 30) - 10
        reading = self.observe()
        self.assertEqual(reading.bound, Deadline.TIMED_MINUTE)
        self.assertEqual(reading.world.left, 10)
        self.assertIsNone(reading.world.occurrence)
        self.now += 10
        self.assertTrue(self.observe().world.occurrence.paid)
        (self.store.audio_dir / "campaign.mp3").unlink()
        self.assertIsNone(self.observe().world.occurrence)

    def test_individual_bookings_report_the_first_outstanding_minute_without_a_draw(self):
        self.overlapping_bookings()
        with patch("station_breaks.secrets.choice", wraps=secrets.choice) as draw:
            reading = self.observe()
        self.assertEqual(reading.world.occurrence.slot, _kst_ts(16, 30))
        draw.assert_not_called()
        self.assertFalse(self.air.breaks.recent)

    def overlapping_bookings(self):
        self.use(timed_minutes=[])
        self.now = _kst_ts(16, 31)
        self.reel()
        self.campaign(minute=31)
        self.add_clip(StationClip("A", "A", "station-spot-a.mp3", 9, None, Rotation("ad", minute=30)))

    async def test_rotation_cannot_spend_a_later_booking_first(self):
        self.overlapping_bookings()
        due = self.observe().world.occurrence
        self.assertEqual(due.slot, _kst_ts(16, 30))
        # The first item in the reel belongs to the newer slot.
        with patch("station_breaks.secrets.choice", side_effect=lambda clips: clips[0]):
            await self.air.tick()
        self.assertEqual(self.store.last_station_slot("main"), due.slot)
        self.assertEqual(self.store.current_segment()["audio_file"], "station-spot-a.mp3")
        self.now += 10
        self.assertEqual(self.observe().world.occurrence.slot, _kst_ts(16, 31))
        await self.air.tick()
        self.assertEqual(self.store.current_segment()["audio_file"], "campaign.mp3")

    def test_rotation_accepts_a_preference_only_in_the_selected_minute(self):
        self.overlapping_bookings()
        self.add_clip(StationClip("B", "B", "station-spot-b.mp3", 10, None, Rotation("ad", minute=30)))
        service = StationService(self.store, "main", self.config.station, self.now)
        reel = self.air.breaks
        first = reel.by_filename["station-spot-a.mp3"]
        second = reel.by_filename["station-spot-b.mp3"]
        later = reel.by_filename["campaign.mp3"]
        self.assertIs(reel.choose_spot("main", service.playable(reel, None), second), second)
        reel.recent["main", False] = [first.filename]
        self.assertIs(reel.choose_spot("main", service.playable(reel, None), later), second)
        self.assertFalse(list(service.playable(reel, 8)))

    async def test_missing_material_cannot_block_a_later_booking(self):
        self.overlapping_bookings()
        (self.store.audio_dir / "station-spot-a.mp3").unlink()
        self.assertEqual(self.observe().world.occurrence.slot, _kst_ts(16, 31))
        await self.air.tick()
        self.assertEqual(self.store.last_station_slot("main"), _kst_ts(16, 31))

    async def test_private_wait_uses_the_same_first_booking(self):
        await self.waiting_panel(minute=31, timed=False, review=True)
        self.add_clip(StationClip("A", "A", "station-spot-a.mp3", 9, None, Rotation("ad", minute=30)))
        self.assertEqual(self.observe().world.occurrence.slot, _kst_ts(16, 30))
        with patch("station_breaks.secrets.choice", side_effect=lambda clips: clips[0]):
            await self.air.tick()
        self.assertEqual(self.store.last_station_slot("main"), _kst_ts(16, 30))

    def test_individual_booking_starts_at_the_first_valid_hour(self):
        self.use(timed_minutes=[])
        self.reel()
        self.now = _kst_ts(16, 30) - 10
        self.add_clip(StationClip("A", "A", "station-ad.mp3", 10, None,
                                  Rotation("ad", start=_kst_ts(17, 0), end=_kst_ts(20, 0), minute=30)))
        self.assertEqual(self.observe().world.left, _kst_ts(17, 30) - self.now)
        self.add_clip(StationClip("B", "B", "station-ad-b.mp3", 10, None,
                                  Rotation("ad", start=_kst_ts(17, 0), end=_kst_ts(20, 0), minute=0)))
        self.assertEqual(self.observe().world.left, _kst_ts(17, 0) - self.now)

    def test_individual_booking_stops_after_the_first_available_clip_in_the_slot(self):
        self.use(timed_minutes=[30])
        self.now = _kst_ts(16, 30)
        self.reel()
        self.campaign()
        self.add_clip(StationClip("A", "A", "station-other.mp3", 10, None, Rotation("ad", minute=30)))
        (self.store.audio_dir / "station-other.mp3").unlink()
        reel = self.air.breaks
        with patch.object(reel, "_master", wraps=reel._master) as check:
            self.assertTrue(self.observe().world.occurrence.paid)
        check.assert_not_called()

    def test_overlapping_local_minutes_keep_the_station_window_independent_of_clip_order(self):
        self.use(timed_minutes=[30, 59])
        path = self.home / "station.toml"
        path.write_text(path.read_text().replace("Asia/Seoul", "Australia/Lord_Howe"))
        self.config.reload_strict()
        now = datetime(2026, 10, 4, 2, 30, 5, tzinfo=self.config.station.tz())
        self.now = now.timestamp()
        self.reel()
        self.campaign(minute=30)
        self.add_clip(StationClip("A", "A", "station-spot-a.mp3", 9, None, Rotation("ad", minute=59)))
        reel = self.air.breaks
        self.assertEqual(len(list(reel.bookings("main", self.now, now.tzinfo,
                                               self.config.station.timed_window_seconds))), 2)
        for clips in [reel.short, list(reversed(reel.short))]:
            self.air.breaks = StationBreaks(self.store.audio_dir, clips + reel.music)
            reading = self.observe()
            self.assertEqual(reading.world.occurrence.slot, now.replace(second=0).timestamp())
            self.assertTrue(reading.world.occurrence.paid)
        # A spot booked for the earlier minute can start inside the newer
        # window. That start has served the station window as well.
        play = self.store.enqueue_segment(kind=SegmentKind.SPOT, speaker="station", duration=9,
                                          audio_file="station-spot-a.mp3", now=self.now)
        earlier = now.replace(hour=1, minute=59, second=0).timestamp()
        self.store.record_station_play(self.store.start_segment(play["id"], self.now), "ad", earlier, None)
        self.assertEqual(self.observe().served, now.replace(second=0).timestamp())

    def test_individual_bookings_only_count_the_fitting_occurrence(self):
        self.use(timed_minutes=[])
        self.now = _kst_ts(23, 59) + 51
        self.reel()
        self.add_clip(StationClip("A", "A", "station-spot-a.mp3", 10, None, Rotation("ad", minute=58)))
        self.campaign(minute=59)
        self.assertTrue(self.air.breaks.cached("station-spot-a.mp3"))
        self.assertEqual(self.observe().world.occurrence.slot, _kst_ts(23, 59))
        self.now += 0.01
        self.assertIsNone(self.observe().world.occurrence)

    async def test_private_panel_releases_the_single_song_slot_after_a_lost_introduction(self):
        self.configure(before_panel=True)
        await self.waiting_panel(missing=6, paired=296, timed=False)
        reading = self.observe()
        self.assertTrue(self.air.scripts.next_song_reserved("main"))
        self.assertTrue(reading.world.occurrence.paid)
        await self.air.tick()
        self.assertEqual(self.store.current_segment()["audio_file"], "campaign.mp3")
        self.assertIs(reading.world.head, Head.NONE)
        self.assertTrue(reading.asked_ahead)

    async def request_during_private_panel(self, *, at_expiry):
        self.configure(before_panel=True)
        await self.waiting_panel(missing=6, paired=296, timed=False)
        _, track, question = self.store.queued_segments()
        expiry = self.config.station.request_hold_seconds
        created = self.now - expiry if at_expiry else self.now - expiry + 1
        request = self.store.add_listener_request(listener_name="청취자", query_text="신청",
                                                  track_id=track["track_id"], now=created)
        self.store.attach_listener_request(request["id"], track)
        reading = self.observe()
        self.assertEqual(self.store.get_segment(track["id"])["status"], SegmentStatus.QUEUED)
        await self.air.tick()
        self.assertEqual(self.store.get_segment(track["id"])["status"], SegmentStatus.CANCELLED)
        return reading, question

    async def test_private_panel_releases_only_an_expired_request_with_a_cancelled_song(self):
        reading, _ = await self.request_during_private_panel(at_expiry=True)
        self.assertEqual(self.store.current_segment()["audio_file"], "campaign.mp3")
        self.assertFalse(reading.world.listener)
        self.assertIs(reading.world.head, Head.NONE)
        self.assertTrue(reading.asked_ahead)

    async def test_private_panel_preserves_the_live_request_after_a_cancelled_song(self):
        reading, question = await self.request_during_private_panel(at_expiry=False)
        self.assertEqual(self.store.current_segment()["id"], question["id"])
        self.assertTrue(reading.world.listener)
        self.assertIs(reading.world.head, Head.READY)
        self.assertFalse(reading.asked_ahead)

    async def test_a_turn_kept_for_an_answer_in_review_is_evidence_for_a_late_booking(self):
        # The station keeps the turn until the review ends. The model gives the request its hold and no more.
        self.use(timed_minutes=[30], request_hold_seconds=60)
        self.reel()
        self.campaign()
        self.now = _kst_ts(16, 28)
        request = self.store.add_listener_request(listener_name="청취자", query_text="신청", track_id=self.track["id"],
                                                  now=self.now)["id"]
        await self.air.speak(actor="host-a", channel="main", text="신청하신 {song}.", consent=True, delivery="scripted",
                             listen_for="첫 소절을 들어 보세요.", track_id=self.track["id"], request_id=request)
        reading = self.observe()
        self.assertEqual((reading.world.listener, reading.turn_held), (True, False))
        self.now = _kst_ts(16, 30)
        reading = self.observe()
        self.assertEqual((reading.world.listener, reading.turn_held), (False, True))
        self.assertTrue(reading.world.occurrence.paid)
        await self.air.tick()
        self.assertNotEqual((self.store.current_segment() or {}).get("audio_file"), "campaign.mp3")
        self.store.update_listener_request(request, status=RequestStatus.DISMISSED, now=self.now)
        self.assertFalse(self.observe().turn_held)

    async def test_private_panel_can_use_a_whole_notice_without_a_rotation_draw(self):
        await self.waiting_panel()
        self.reel()
        self.add_clip(StationClip("Promo", "Station", "station-promo.mp3", 9, None, Rotation("promo")))
        with patch("station_breaks.secrets.choice", wraps=secrets.choice) as draw:
            reading = self.observe()
        draw.assert_not_called()
        self.assertFalse(self.air.breaks.notice_order)
        await self.air.tick()
        self.assertEqual(self.store.current_segment()["audio_file"], "station-promo.mp3")
        self.assertIs(reading.world.head, Head.NONE)
        self.assertTrue(reading.asked_ahead)

    async def test_observed_panel_lead_already_reserves_the_queued_conversation(self):
        await self.waiting_panel()
        reading = self.observe()
        self.assertEqual(reading.world.left, 9)
        self.assertTrue(reading.world.occurrence.paid)
        self.now += 0.01
        self.assertIsNone(self.observe().world.occurrence)

    async def test_lost_recording_does_not_withdraw_submitted_reply_at_reconciliation(self):
        self.configure(before_panel=True)
        reply = await self.waiting_panel(missing=302, hour=23, minute=54, review=True)
        self.now += 1
        reading = self.observe()
        self.assertEqual(reading.bound, Deadline.ANSWER_WINDOW)
        self.assertTrue(reading.world.occurrence.paid)
        await self.air.tick()
        state, = self.store.db.execute("SELECT state FROM radio_scripts WHERE script_id=?",
                                       (reply["script_id"],)).fetchone()
        self.assertEqual(state, State.REVIEW)

    async def test_lost_recording_releases_its_paired_song_before_review_reconciliation(self):
        self.configure(before_panel=True)
        reply = await self.waiting_panel(missing=6, paired=296, hour=23, minute=54, review=True)
        self.now += 7
        reading = self.observe()
        self.assertTrue(reading.world.occurrence.paid)
        await self.air.tick()
        state, = self.store.db.execute("SELECT state FROM radio_scripts WHERE script_id=?",
                                       (reply["script_id"],)).fetchone()
        self.assertEqual(state, State.REVIEW)
        self.assertEqual(self.store.current_segment()["audio_file"], "campaign.mp3")

    async def test_restored_recording_cannot_reserve_an_already_played_song(self):
        self.configure(before_panel=True)
        reply = await self.waiting_panel(missing=6, paired=296, repeated=True, hour=23, minute=54, review=True)
        self.now += 7
        (self.store.audio_dir / "unavailable.mp3").write_bytes(b"ID3" + bytes(512))
        self.assertTrue(self.observe().world.occurrence.paid)
        await self.air.tick()
        state, = self.store.db.execute("SELECT state FROM radio_scripts WHERE script_id=?",
                                       (reply["script_id"],)).fetchone()
        self.assertEqual(state, State.REVIEW)
        self.assertEqual(self.store.current_segment()["audio_file"], "campaign.mp3")

    async def test_restored_recording_still_displaces_a_late_reply_before_handover(self):
        self.configure(before_panel=True)
        reply = await self.waiting_panel(missing=302, hour=23, minute=54, review=True)
        self.now += 1
        (self.store.audio_dir / "unavailable.mp3").write_bytes(b"ID3" + bytes(512))
        await self.air.tick()
        self.assertEqual(self.store.current_segment()["audio_file"], "unavailable.mp3")
        state, = self.store.db.execute("SELECT state FROM radio_scripts WHERE script_id=?",
                                       (reply["script_id"],)).fetchone()
        self.assertEqual(state, State.CANCELLED)

    async def test_observing_panel_room_leaves_the_playing_notice_cache_alone(self):
        await self.waiting_panel()
        self.check_playing_notice(9)

    async def test_observing_panel_room_preserves_the_cache_during_review(self):
        await self.waiting_panel(review=True)
        self.check_playing_notice(189)

    def check_playing_notice(self, left):
        audio = b"ID3" + bytes(512)
        digest = hashlib.sha256(audio).hexdigest()
        masters = self.home / "station-breaks"
        masters.mkdir()
        (masters / f"{digest}.mp3").write_bytes(audio)
        spot = StationClip("Notice", "News", f"station-{digest}.mp3", 5, None, Rotation("bumper"))
        reel = self.air.breaks = StationBreaks(self.store.audio_dir, [spot, *self.air.breaks.music], masters=masters)
        key = self.air._programme_key(self.member, self.now)
        current = self.store.enqueue_segment(kind=SegmentKind.SPOT, speaker="station", now=self.now,
                                             programme_key=key, duration=spot.duration, audio_file=spot.filename)
        self.store.start_segment(current["id"], self.now)
        self.assertFalse(reel.cached(spot.filename))
        reading = self.observe()
        self.assertEqual(reading.world.left, left)
        self.assertFalse(reel.cached(spot.filename))
        self.assertEqual(self.air.current_air(self.member, self.now)["id"], current["id"])
        self.assertTrue(reel.cached(spot.filename))

    def test_checking_for_a_notice_does_not_take_a_rotation_turn(self):
        self.use(timed_minutes=[30])
        self.now = _kst_ts(16, 30)
        self.reel()
        station = self.config.station
        self.air._idle_since[self.member.id] = self.now
        with patch("station_breaks.secrets.choice", wraps=secrets.choice) as draw:
            self.assertIsNone(self.air._waiting_for_notice(self.member, self.now))
            self.assertFalse(self.air.breaks.notice_order)
            self.campaign()
            self.assertIsNotNone(self.air._recent_notices(self.member, station, self.now))
        draw.assert_not_called()

    def test_observing_recoverable_material_neither_repairs_the_cache_nor_draws_a_clip(self):
        self.use(timed_minutes=[30])
        self.now = _kst_ts(16, 30)
        self.reel()
        masters = self.home / "station-breaks"
        masters.mkdir()
        clips = [*self.air.breaks.short]
        for kind, duration, lead, minute in (("campaign", 9, None, 30), ("original", 50, 2, None)):
            audio = b"ID3" + kind.encode() + bytes(512)
            digest = hashlib.sha256(audio).hexdigest()
            (masters / f"{digest}.mp3").write_bytes(audio)
            clips.append(StationClip(kind, kind, f"station-{digest}.mp3", duration, lead, Rotation(kind, minute=minute)))
        reel = self.air.breaks = StationBreaks(self.store.audio_dir, clips, masters=masters)
        before = set(self.store.audio_dir.iterdir())
        key = self.air._programme_key(self.member, self.now)
        queued = self.store.enqueue_segment(kind=SegmentKind.SPOT, speaker="station", now=self.now,
                                            programme_key=key, duration=9, audio_file=clips[1].filename)
        with patch("station_breaks.secrets.choice", wraps=secrets.choice) as draw:
            observed = self.observe()
        self.assertIs(observed.world.head, Head.READY)
        self.assertTrue(observed.world.occurrence.paid)
        self.assertEqual(observed.world.song, 50)
        self.assertEqual(set(self.store.audio_dir.iterdir()), before)
        self.assertEqual(reel.recent, {})
        draw.assert_not_called()
        # The playout path can still recover the master and start the booked spot.
        self.store.finish_segment(queued["id"], SegmentStatus.CANCELLED, self.now)
        end = self.member.current_show(self.now, self.config.station.tz())[2]
        started = self.air._start_station_break(self.member, self.config.station, self.now, key, end)
        self.assertEqual(started["audio_file"], clips[1].filename)
        self.assertTrue(reel.cached(clips[1].filename))

    async def test_a_campaign_waits_no_longer_than_the_window(self):
        await self.history()
        self.use(timed_minutes=[0, 30], timed_window_seconds=120)
        self.campaign()
        # A song holds the air from 16:29 to 16:33. The 16:30 window closed at 16:32.
        self.now = _kst_ts(16, 29) + 86400
        if current := self.store.current_segment():
            self.store.finish_segment(current["id"], now=self.now)
        key = self.air._programme_key(self.member, self.now)
        song = self.store.enqueue_segment(channel="main", kind=SegmentKind.TRACK, speaker="host-a",
                                          speaker_name="host-a", track_id=self.track["id"], duration=240,
                                          programme_key=key, now=self.now)
        self.assertIsNotNone(self.store.start_segment(song["id"], self.now))
        started = await self.broadcast(_kst_ts(16, 45) + 86400)
        self.assertNotIn("Campaign", [s["title"] for s in started])

    async def test_a_campaign_returns_after_its_rest(self):
        await self.history()
        self.use(timed_minutes=[0, 30], timed_rest_seconds=1800)
        self.campaign()
        started = await self.broadcast(_kst_ts(17, 40) + 86400)
        campaigns = [s for s in started if s["title"] == "Campaign"]
        self.assertEqual([m[:4] for m in self.minutes(campaigns)], ["16:3", "17:3"])

    def test_the_window_and_rest_are_read_in_seconds(self):
        self.use(timed_minutes=[0, 20, 40], timed_window_seconds=1000, timed_rest_seconds=0)
        self.assertEqual((self.config.station.timed_window_seconds, self.config.station.timed_rest_seconds), (1000, 0))
        for keys in ({"timed_minutes": [0, 15], "timed_window_seconds": 900},
                     {"timed_window_seconds": 59}, {"timed_window_seconds": 1801},
                     {"timed_rest_seconds": -1}, {"timed_rest_seconds": 86401}, {"timed_window_seconds": "480"}):
            with self.subTest(keys=keys), self.assertRaisesRegex(ValueError, "timed_"):
                self.use(**{k: f'"{v}"' if isinstance(v, str) else v for k, v in keys.items()})

    async def test_a_reel_must_book_its_campaigns_at_the_timed_minutes(self):
        import json
        from station_files import reload_station_breaks
        folder = self.home / "station-breaks"
        folder.mkdir(mode=0o700, exist_ok=True)
        rows = []
        for title, extra in (("ID", {"kind": "bumper"}), ("Song", {"kind": "original", "music_after": 4}),
                             ("Campaign", {"kind": "campaign", "minute": 15, "starts_at": "2026-01-01T00:00:00+09:00",
                                           "ends_at": "2027-01-01T00:00:00+09:00"})):
            raw = b"ID3" + title.encode()
            digest = hashlib.sha256(raw).hexdigest()
            (folder / f"{digest}.mp3").write_bytes(raw)
            rows.append({"title": title, "notice": title, "sha256": digest, "seconds": 9, **extra})
        (self.home / "station-breaks.json").write_text(json.dumps({"version": 2, "clips": rows}))
        with patch("station_breaks.probe_audio_duration", return_value=9):
            self.use(timed_minutes=[0, 15, 30])
            seen = await reload_station_breaks(self.air, self.home, None)
            self.assertFalse(self.air.breaks_error)
            # The file is the same. The new minutes alone send it back through the check.
            self.use(timed_minutes=[0, 30])
            await reload_station_breaks(self.air, self.home, seen)
            self.assertTrue(self.air.breaks_error)
            self.use(timed_minutes=[])
            seen = await reload_station_breaks(self.air, self.home, seen)
            self.assertFalse(self.air.breaks_error)
            # A locked store keeps the checked reel and the loop alive.
            def locked(_config):
                raise sqlite3.OperationalError("database is locked")

            with patch.object(type(self.air.config), "station", property(locked)):
                self.assertEqual(await reload_station_breaks(self.air, self.home, seen), seen)
            self.assertFalse(self.air.breaks_error)

    async def test_fallback_station_id_survives_mid_playback_tick_without_reel(self):
        await self.prepare_fallback_id()
        await self.air.tick()
        first = self.store.current_segment("main")
        self.assertIsNotNone(first)
        self.assertEqual(first["text"], self.config.station.name)
        self.now += 1
        await self.air.tick()
        still_playing = self.store.current_segment("main")
        self.assertIsNotNone(still_playing)
        self.assertEqual(still_playing["id"], first["id"])

    async def test_station_reel_clip_without_station_prefix_is_checked_by_category(self):
        for name in ("custom-promo.mp3", "custom-original.mp3"):
            (self.store.audio_dir / name).write_bytes(b"ID3" + bytes(512))
        self.air.breaks = StationBreaks(
            self.store.audio_dir,
            [
                StationClip("Promo", "Station", "custom-promo.mp3", 10, None, Rotation("promo")),
                StationClip("Song", "Station", "custom-original.mp3", 30, 4, Rotation("original")),
            ],
        )
        self.now = _kst_ts(16, 10)
        await self.air.tick()
        playing = self.store.current_segment("main")
        self.assertIsNotNone(playing)
        self.assertEqual(playing["audio_file"], "custom-promo.mp3")
        # Dropping the reel must stop the clip even though its filename does not start with "station-".
        self.air.breaks = None
        self.air.breaks_error = True
        self.now += 1
        await self.air.tick()
        self.assertIsNone(self.store.current_segment("main"))
        self.assertEqual(self.store.get_segment(playing["id"])["status"], SegmentStatus.SKIPPED)

    def test_station_reel_required_reads_durable_meta_only(self):
        seg = self.store.enqueue_segment(kind=SegmentKind.SPOT, duration=5, speaker="station",
                                         audio_file="station-legacy.mp3", now=self.now)
        self.store.start_segment(seg["id"], self.now)
        self.store.finish_segment(seg["id"], now=self.now + 5)
        self.assertFalse(self.store.station_reel_required())
        self.store.set_meta("station_reel_required", "yes")
        self.assertTrue(self.store.station_reel_required())


if __name__ == "__main__":
    unittest.main()
