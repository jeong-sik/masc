"""How often a song may return, and how many songs a presenter may hold ahead."""

import asyncio
import json
from pathlib import Path
import sys
from unittest.mock import patch

sys.path.insert(0, str(Path(__file__).resolve().parent))
from radio_fixture import _kst_ts
from radio_script_desk_case import EDITOR, NOTE, REVISION, STATION, ScriptDeskCase
import radio_mcp
from models import (PlaybackMode, PresenterReview, RequestStatus,
                    SegmentKind, SegmentStatus, TrackSource)
from station_breaks import Rotation, StationBreaks, StationClip


class SongRotation(ScriptDeskCase):
    async def test_daily_request_holds_its_original_while_waiting_for_review(self):
        self.daily_request_reel()
        await self.air.tick()
        rid = self.request()
        ref = await self.draft(request_id=rid)
        self.assertEqual((await self.next_daily_item())["title"], "Notice")
        result = await self.review(EDITOR, **ref, decision="approve")
        self.assertEqual((await self.next_daily_item())["id"], result["voice_segment_id"])
        self.assertEqual((await self.next_daily_item())["id"], result["track_segment_id"])
        self.assertEqual(self.store.get_listener_request(rid)["status"], "played")

    async def test_daily_request_crosses_midnight_until_cancelled(self):
        self.daily_request_reel(continuous=True)
        self.now = _kst_ts(23, 59) + 49
        await self.air.tick()
        ref = await self.draft(request_id=self.request())
        # A theme introduced at 23:59:57 would start playing at 00:00:03.
        self.assertEqual((await self.next_daily_item())["title"], "Notice")
        self.now += 4
        await self.call("host-a", "radio_script_cancel", **ref)
        self.assertEqual((await self.next_daily_item())["title"], "Theme")

    async def test_daily_intro_holds_the_song_without_spending_it(self):
        self.daily_request_reel()
        await self.air.tick()
        intro = await self.next_daily_item()
        self.assertEqual(intro["title"], "Theme")
        self.assertFalse(self.air.scripts.played_recently("main", self.track["id"], self.now))
        await self.call("host-a", "radio_speak", **self.speech, rejected=True)
        self.now += 2
        self.store.finish_segment(intro["id"], SegmentStatus.SKIPPED, self.now)
        await self.air.tick()
        await self.draft()

    def song_limit(self, hours=48, *, daily=True):
        rule = f"song_cooldown_hours = {hours}\none_play_per_day = {str(daily).lower()}"
        self.cfg.write_text(STATION.replace(
            "[station]", f"[station]\n{rule}\nauto_dj_enabled = false", 1))
        self.cfg_live.reload_strict()

    async def test_rotation_label_sees_the_same_song_under_different_subtitle_credits(self):
        self.song_limit(30)
        self.now = started = _kst_ts(1)
        await self.call("host-a", "radio_play", track_id=self.track["id"])
        self.now += 74 * 60
        await self.air.tick()
        title = "먼 바다 [LYRIC VIDEO Spanish / English] Subtitulado Español"
        item = self.store.upsert_track(track_id="ZZZZZZZZZZZ", source=TrackSource.YOUTUBE,
                                       artist="하늘", title=title, seconds=181)
        hit = (await self.call("host-a", "radio_search", query=item["id"], channel="main"))["tracks"][0]
        self.assertTrue(hit["recently_played"])
        self.assertEqual(hit["airplay"]["starts"], 1)
        self.assertEqual(hit["title"], title)
        self.assertFalse(self.air.scripts.played_recently("cinema", item["id"], self.now))
        await self.call("host-a", "radio_play", track_id=item["id"], rejected=True)
        self.now = started + 30 * 3600
        self.assertFalse(self.air.scripts.played_recently("main", item["id"], self.now))

    async def test_rotation_label_survives_a_catalog_edit_without_publishing_an_upload(self):
        self.song_limit()
        self.now = _kst_ts(1)
        self.store.upsert_track(track_id=self.track["id"], source=TrackSource.YOUTUBE,
                                artist="하늘", title="먼 바다 (Official Music Video)", seconds=181)
        await self.call("host-a", "radio_play", track_id=self.track["id"])
        self.now += 3600
        await self.air.tick()
        self.store.upsert_track(track_id=self.track["id"], source=TrackSource.YOUTUBE,
                                artist="새 표기", title="수정한 제목", seconds=181)
        await self.air.shutdown()
        self.store.close()
        self.open_worker()
        held = self.air.scripts.reserved_tracks("main", self.now, previews={
            "JJJJJJJJJJJ": {"artist": "하늘", "title": "먼 바다 [한글 자막]"},
            "KKKKKKKKKKK": {"artist": "하늘", "title": "먼 바다 (Live)"},
        })
        self.assertIn("JJJJJJJJJJJ", held)
        self.assertNotIn("KKKKKKKKKKK", held)
        self.assertIsNone(self.store.get_track("JJJJJJJJJJJ"))
        item = self.store.upsert_track(track_id="ZZZZZZZZZZZ", source=TrackSource.YOUTUBE,
                                       artist="하늘", title="먼 바다", seconds=181)
        hit = (await self.call("host-a", "radio_search", query=item["id"], channel="main"))["tracks"][0]
        self.assertTrue(hit["recently_played"])
        self.assertEqual(hit["airplay"]["starts"], 1)

    def test_rotation_label_only_removes_unambiguous_presentation_tags(self):
        variants = ["먼 바다", "[MV] 먼 바다", "먼 바다 (Official Audio)", "먼 바다 [가사]",
                    "먼 바다 (Lyrics) [Official Video]", "먼 바다 (Audio)"]
        other = ["먼 바다 (Live)", "먼 바다 [Live Video]", "먼 바다 (Remix) [Lyrics]", "먼 바다 (feat. 바람)",
                 "먼 바다 [2절]", "먼 바다 (영화)", "먼 바다 Lyrics", "먼 바다 (Official Live)",
                 "먼 바다 (Live / Lyrics)", "먼 바다 [Lyrics] cover", "먼 바다 2"]
        for n, title in enumerate(variants + other):
            self.store.upsert_track(track_id=f"Song{n:07}", source=TrackSource.YOUTUBE,
                                    artist="하늘", title=title, seconds=181)
        self.store.upsert_track(track_id="ZZZZZZZZZZZ", source=TrackSource.YOUTUBE,
                                artist="다른 가수", title="먼 바다 [가사]", seconds=181)
        self.assertEqual(self.store.same_song_ids({self.track["id"]}),
                         {self.track["id"]} | {f"Song{n:07}" for n in range(len(variants))})

    def test_rotation_label_batches_artists_without_swapping_their_song_titles(self):
        tracks = [("East", "Blue"), ("West", "Gold"), ("EAST", "blue [Lyrics]"),
                  ("West", "Blue (Official Audio)"), ("East", "Gold"), ("West", "GOLD [MV]")]
        ids = [self.store.upsert_track(track_id=f"Song{n:07}", source=TrackSource.YOUTUBE,
                                       artist=artist, title=title, seconds=181)["id"]
               for n, (artist, title) in enumerate(tracks)]
        self.assertEqual(self.store.same_song_ids(set(ids[:2])), {ids[0], ids[1], ids[2], ids[5]})
        previews = {key: {"artist": artist, "title": title} for key, (artist, title) in zip(ids, tracks)}
        self.assertEqual(self.store.used_uploads("main", self.now - 1, self.now, set(ids[:2]), previews),
                         {ids[0], ids[1], ids[2], ids[5]})

    async def test_song_cooldown_follows_actual_credits_across_midnights_and_services(self):
        self.song_limit()
        self.now = _kst_ts(1) + 0.375
        started = self.now
        other = self.store.upsert_track(
            track_id="apple:1440857781", source=TrackSource.APPLE_MUSIC,
            artist=self.track["artist"], title=self.track["title"], seconds=183,
        )
        cover = self.store.upsert_track(track_id="ZZZZZZZZZZZ", source=TrackSource.YOUTUBE,
                                         artist="바람", title=self.track["title"], seconds=181)
        await self.call("host-a", "radio_play", track_id=self.track["id"])
        self.now = started + 86400
        await self.air.tick()
        view = (await self.call("host-a", "radio_status", channel="main"))["channel"]
        self.assertEqual(view["song_cooldown_hours"], 48)
        self.assertEqual([t["id"] for t in view["suggested_tracks"]], [cover["id"]])
        found = await self.call("host-a", "radio_search", query=other["id"], channel="main")
        self.assertTrue(found["tracks"][0]["recently_played"])
        await self.call("host-a", "radio_play", track_id=other["id"], rejected=True)
        await self.call("host-a", "radio_speak", **self.speech, rejected=True)
        self.assertFalse(self.air.scripts.played_recently("cinema", other["id"], self.now))
        self.now = started + 48 * 3600 - .001
        await self.air.tick()
        await self.call("host-a", "radio_play", track_id=other["id"], rejected=True)
        self.now = started + 48 * 3600
        await self.call("host-a", "radio_play", track_id=other["id"])
        self.assertEqual(self.store.current_segment()["track_id"], other["id"])

    async def test_song_cooldown_retains_the_original_when_an_intro_spans_midnight(self):
        self.song_limit()
        self.now = _kst_ts(1)
        await self.call("host-a", "radio_play", track_id=self.track["id"])
        self.now += self.track["seconds"]
        await self.air.tick()
        self.daily_request_reel(continuous=True)
        self.cfg.write_text(self.cfg.read_text().replace("[station]", "[station]\nsong_cooldown_hours = 48", 1))
        self.cfg_live.reload_strict()
        self.now = _kst_ts(23, 59) + 49
        # The next notice ends at 23:59:57. The theme's music would start at 00:00:03.
        await self.air.tick()
        self.assertEqual(self.store.current_segment("main")["title"], "Notice")
        self.assertEqual((await self.next_daily_item())["title"], "Notice")

    async def test_song_cooldown_keeps_airtime_credits_on_restart_and_unseen_uploads(self):
        self.song_limit()
        self.now = _kst_ts(1)
        await self.call("host-a", "radio_play", track_id=self.track["id"])
        self.now += 86400
        await self.air.tick()
        self.store.upsert_track(track_id=self.track["id"], source=TrackSource.YOUTUBE,
                                artist="새 표기", title="수정한 제목", seconds=181)
        await self.air.shutdown()
        self.store.close()
        self.open_worker()
        upload = {"artist": "하늘", "title": "먼 바다"}
        held = self.air.scripts.reserved_tracks("main", self.now, previews={"JJJJJJJJJJJ": upload})
        self.assertIn("JJJJJJJJJJJ", held)
        self.assertIsNone(self.store.get_track("JJJJJJJJJJJ"))
        self.assertIn(self.track["id"], held)

    async def test_song_cooldown_can_stand_alone_or_extend_the_station_day(self):
        self.song_limit(2, daily=False)
        self.now = _kst_ts(1)
        await self.call("host-a", "radio_play", track_id=self.track["id"])
        self.now += 3600
        await self.air.tick()
        await self.call("host-a", "radio_play", track_id=self.track["id"], rejected=True)
        self.now += 3600
        self.assertFalse(self.air.scripts.played_recently("main", self.track["id"], self.now))
        self.song_limit(2)
        self.assertTrue(self.air.scripts.played_recently("main", self.track["id"], self.now))

    async def test_song_cooldown_survives_clock_correction_across_station_midnight(self):
        self.song_limit()
        self.now = _kst_ts(0, 1)
        await self.call("host-a", "radio_play", track_id=self.track["id"])
        self.now += 200
        await self.air.tick()
        self.now -= 620
        await self.air.tick()
        await self.call("host-a", "radio_play", track_id=self.track["id"], rejected=True)
        self.assertTrue(self.air.scripts.played_recently("main", self.track["id"], self.now))

    async def test_song_cooldown_keeps_music_in_progress_across_a_rollback_at_midnight(self):
        self.song_limit()
        self.now = _kst_ts(0, 1)
        await self.call("host-a", "radio_play", track_id=self.track["id"])
        track = self.store.current_segment("main")
        self.now += 30
        await self.air.tick()
        heard = self.now
        self.now -= 120
        await self.air.tick()
        await self.call("host-a", "radio_play", track_id=self.track["id"], rejected=True)
        self.assertEqual(self.store.get_segment(track["id"])["ends_at"], heard)

    async def test_song_cooldown_keeps_observed_play_on_skip_after_restart_and_clock_change(self):
        self.song_limit()
        await self.call("host-a", "radio_play", track_id=self.track["id"])
        track = self.store.current_segment("main")
        self.now += 15
        await self.air.tick()
        await self.air.shutdown()
        self.open_worker()
        self.now -= 30
        self.air.reconcile_on_boot()
        await self.call(None, "radio_control", command="skip", channel="main")
        self.assertTrue(self.air.scripts.played_recently("main", self.track["id"], self.now))
        self.assertGreater(self.store.get_segment(track["id"])["ends_at"], track["started_at"])

    async def test_song_cooldown_keeps_a_theme_when_the_clock_returns_to_its_intro(self):
        await self.next_morning_before_theme()
        intro = await self.next_daily_item()
        self.now += 8
        await self.air.tick()
        self.now -= 5
        self.extend_music_hold()
        await self.air.tick()
        self.assertEqual(self.store.current_segment("main")["id"], intro["id"])
        await self.call(None, "radio_control", command="pause")
        self.assertFalse(self.store.interlude_cut_before_music(intro["id"]))
        self.assertEqual(self.store.station_music_since("main", self.now - 10, self.now + 10, self.now),
                         [(intro["audio_file"], "a" * 64)])

    async def test_song_cooldown_keeps_an_unheard_theme_out_after_rollback(self):
        self.daily_request_reel(continuous=True)
        await self.air.tick()
        intro = await self.next_daily_item()
        self.now += 4
        await self.air.tick()
        self.now -= 2
        await self.call(None, "radio_control", command="pause")
        self.assertTrue(self.store.interlude_cut_before_music(intro["id"]))
        self.assertFalse(self.air.scripts.played_recently("main", self.track["id"], self.now))

    async def test_song_cooldown_grants_only_the_theme_whose_first_note_is_late_enough(self):
        self.song_limit()
        self.now = _kst_ts(1)
        await self.call("host-a", "radio_play", track_id=self.track["id"])
        started = self.now
        self.now += self.track["seconds"]
        await self.air.tick()
        self.daily_request_reel(continuous=True)
        self.extend_music_hold()
        short = self.air.breaks.music[0]
        long = StationClip("Long intro", "Intro", "station-longer.mp3", 38, 7,
                           Rotation("original"), short.original_sha256)
        (self.store.audio_dir / long.filename).write_bytes(b"ID3EXAMPLE")
        self.air.breaks = StationBreaks(self.store.audio_dir, self.air.breaks.short + [short, long])
        self.now = started + 48 * 3600 - 15
        await self.air.tick()
        # The short credit would end one second early. The long one ends
        # exactly on the boundary and must be eligible in the same selection.
        self.assertEqual(self.store.current_segment("main")["title"], "Notice")
        self.assertEqual((await self.next_daily_item())["title"], "Long intro")

    async def test_song_cooldown_does_not_count_the_current_intro_against_itself(self):
        self.daily_request_reel(continuous=True)
        await self.air.tick()
        intro = await self.next_daily_item()
        self.assertEqual(intro["title"], "Theme")
        self.now += 1
        self.extend_music_hold()
        await self.air.tick()
        self.assertEqual(self.store.current_segment("main")["id"], intro["id"])
        self.now += 6
        await self.air.tick()
        self.assertTrue(self.air.scripts.played_recently("main", self.track["id"], self.now))

    async def next_morning_before_theme(self):
        self.daily_request_reel(continuous=True)
        await self.air.tick()
        self.assertEqual((await self.next_daily_item())["title"], "Theme")
        self.now += 86400
        await self.air.tick()
        self.assertEqual(self.store.current_segment("main")["title"], "Notice")

    def extend_music_hold(self):
        self.cfg.write_text(self.cfg.read_text().replace("[station]", "[station]\nsong_cooldown_hours = 48", 1))
        self.cfg_live.reload_strict()

    async def test_song_cooldown_withdraws_an_unheard_theme_during_its_introduction(self):
        await self.next_morning_before_theme()
        intro = await self.next_daily_item()
        self.assertEqual(intro["title"], "Theme")
        self.now += 1
        self.extend_music_hold()
        await self.air.tick()
        self.assertNotEqual(self.store.current_segment("main")["id"], intro["id"])
        self.assertTrue(self.store.interlude_cut_before_music(intro["id"]))

    async def test_song_cooldown_does_not_cut_music_that_has_already_started(self):
        await self.next_morning_before_theme()
        intro = await self.next_daily_item()
        self.assertEqual(intro["title"], "Theme")
        self.now += 7
        self.extend_music_hold()
        await self.air.tick()
        self.assertEqual(self.store.current_segment("main")["id"], intro["id"])

    async def reject_during_the_last_tick_of_the_theme_credit(self):
        await self.next_morning_before_theme()
        intro = await self.next_daily_item()
        self.assertEqual(intro["title"], "Theme")
        self.now += 5.9
        self.extend_music_hold()
        first = self.now
        self.assertIsNone(self.air.public_on_air("main")["playing"])
        self.now += .14
        return intro, first

    async def test_song_cooldown_does_not_resurrect_a_withdrawn_credit_between_ticks(self):
        intro, stop = await self.reject_during_the_last_tick_of_the_theme_credit()
        self.assertIsNone(self.air.public_on_air("main")["playing"])
        self.assertNotIn(intro["id"], [s["id"] for s in self.store.playlist("main", now=self.now)])
        await self.air.tick()
        self.assertNotEqual(self.store.current_segment("main")["id"], intro["id"])
        self.assertEqual(self.store.get_segment(intro["id"])["ends_at"], stop)
        self.assertEqual(self.store.station_music_since("main", stop - 10, stop + 10, self.now), [])

    async def test_song_cooldown_settles_a_withdrawn_credit_as_skipped_on_restart(self):
        intro, stop = await self.reject_during_the_last_tick_of_the_theme_credit()
        await self.air.shutdown()
        self.open_worker()
        self.air.reconcile_on_boot()
        settled = self.store.get_segment(intro["id"])
        self.assertEqual((settled["status"], settled["ends_at"]), (SegmentStatus.SKIPPED, stop))
        self.assertEqual(self.store.station_music_since("main", stop - 10, stop + 10, self.now), [])

    async def test_song_cooldown_keeps_the_original_cut_when_skip_arrives_late(self):
        intro, stop = await self.reject_during_the_last_tick_of_the_theme_credit()
        self.store.finish_segment(intro["id"], SegmentStatus.SKIPPED, self.now)
        self.assertEqual(self.store.get_segment(intro["id"])["ends_at"], stop)
        self.assertTrue(self.store.interlude_cut_before_music(intro["id"]))

    def replace_theme_metadata(self, offset, digest):
        self.air.breaks = StationBreaks(self.store.audio_dir, self.air.breaks.short + [
            StationClip("Theme", "Intro", "station-theme.mp3", 37, offset, Rotation("original"), digest)
        ])
        self.extend_music_hold()

    async def test_song_cooldown_uses_the_issued_music_time_and_master_when_the_reel_changes(self):
        self.song_limit()
        await self.call("host-a", "radio_play", track_id=self.track["id"])
        self.now += 86400
        await self.air.tick()
        self.daily_request_reel(continuous=True)
        await self.air.tick()
        intro = await self.next_daily_item()
        self.assertEqual(intro["title"], "Theme")
        self.now += 4
        self.replace_theme_metadata(2, "b" * 64)
        await self.air.tick()
        self.assertTrue(self.store.interlude_cut_before_music(intro["id"]))

    async def test_song_cooldown_does_not_cut_the_music_if_the_new_edition_has_a_longer_intro(self):
        await self.next_morning_before_theme()
        intro = await self.next_daily_item()
        self.assertEqual(intro["title"], "Theme")
        self.now += 7
        self.replace_theme_metadata(9, "a" * 64)
        await self.air.tick()
        self.assertEqual(self.store.current_segment("main")["id"], intro["id"])

    async def test_song_cooldown_invalidates_the_previous_theme_hint_before_the_cut(self):
        await self.next_morning_before_theme()
        self.now += 1
        await self.air.tick()
        current = self.store.current_segment("main")

        def hint():
            st = self.cfg_live.station
            ch = next(c for c in st.channels if c.id == "main")
            return self.air.next_station_voice(ch, st, self.now, current)

        before = hint()
        self.assertEqual(before[1], "station-theme.mp3")
        self.extend_music_hold()
        self.assertNotEqual(hint(), before)
        await self.air.tick()
        self.assertNotEqual(hint(), before)
        self.assertEqual((await self.next_daily_item())["title"], "Notice")

    def test_song_cooldown_rejects_ambiguous_values(self):
        for value in ("true", "-1", "1.5", '"48"', "9" * 350):
            with self.subTest(value=value), self.assertRaisesRegex(ValueError, "song_cooldown_hours"):
                self.song_limit(value)

    async def test_daily_rotation_blocks_other_releases_until_local_midnight(self):
        self.daily_rotation()
        self.now = _kst_ts(1)
        second = self.store.upsert_track(
            track_id="apple:1440857781", source=TrackSource.APPLE_MUSIC,
            artist=self.track["artist"], title=self.track["title"], seconds=183,
        )
        cover = self.store.upsert_track(track_id="ZZZZZZZZZZZ", source=TrackSource.YOUTUBE,
                                         artist="바람", title=self.track["title"], seconds=181)
        await self.call("host-a", "radio_play", track_id=self.track["id"])
        await self.call("host-a", "radio_speak", **self.speech, rejected=True)
        self.now = _kst_ts(16, 15)
        await self.air.tick()
        status = (await self.call("host-a", "radio_status", channel="main"))["channel"]
        self.assertEqual([t["id"] for t in status["suggested_tracks"]], [cover["id"]])
        hit = await self.call("host-a", "radio_search", query=second["id"], channel="main")
        self.assertTrue(hit["tracks"][0]["recently_played"])
        await self.call("host-a", "radio_play", track_id=second["id"], rejected=True)
        await self.call("host-a", "radio_speak", delivery="ad_lib", rejected=True, **self.speech)
        await self.call("host-b", "radio_play", channel="cinema", track_id=second["id"])
        self.assertEqual(self.store.current_segment("cinema")["track_id"], second["id"])
        self.now = _kst_ts(23, 59) + 60
        await self.air.tick()
        await self.call("host-a", "radio_play", track_id=second["id"])
        self.assertEqual(self.store.current_segment("main")["track_id"], second["id"])

    async def test_daily_reservation_released_on_cancellation_not_approval(self):
        self.daily_rotation()
        ref = await self.draft()
        await self.call("host-a", "radio_speak", **self.speech, rejected=True)
        await self.call("host-a", "radio_script_cancel", **ref)
        new = await self.draft()
        await self.review(EDITOR, **new, decision="approve")
        await self.call("host-a", "radio_play", track_id=self.track["id"], rejected=True)
        self.now = self.store.current_segment("main")["ends_at"]
        await self.air.tick()
        self.assertEqual(self.store.current_segment("main")["track_id"], self.track["id"])

    async def test_enabling_daily_rotation_retires_duplicate_intro_before_its_song(self):
        await self.call("host-a", "radio_play", track_id=self.track["id"])
        await self.call("host-a", "radio_speak", **self.speech, delivery="ad_lib")
        intro, repeat = self.store.queued_segments("main")
        self.daily_rotation()
        self.now = self.store.current_segment("main")["ends_at"]
        await self.air.tick()
        for seg in (intro, repeat):
            cancelled = self.store.get_segment(seg["id"])
            self.assertEqual(cancelled["status"], "cancelled")
            self.assertIsNone(cancelled["started_at"])

    async def test_auto_dj_cannot_recycle_the_only_song_today(self):
        self.cfg.write_text(STATION.replace("[station]", "[station]\none_play_per_day = true", 1))
        self.cfg_live.reload_strict()
        await self.call("host-a", "radio_play", track_id=self.track["id"])
        self.now = self.store.current_segment("main")["ends_at"]
        await self.air.tick()
        self.assertIsNone(self.store.current_segment("main"))
        self.assertEqual(len(self.store.playlist("main", now=self.now)), 1)

    async def test_daily_rotation_keeps_airtime_credits_across_catalog_and_clock_corrections(self):
        self.daily_rotation()
        played = self.track["id"]
        alias = "JJJJJJJJJJJ"
        translated = "apple:1440857781"
        self.cfg.write_text(self.cfg.read_text() + f'\n[[recordings]]\ntracks = ["{alias}", "{translated}"]\n')
        self.cfg_live.reload_strict()
        await self.call("host-a", "radio_play", track_id=played)
        self.now = self.store.current_segment("main")["ends_at"]
        await self.air.tick()
        self.store.upsert_track(track_id=played, source=TrackSource.YOUTUBE,
                                artist="새 표기", title="수정한 제목", seconds=181)
        self.store.upsert_track(track_id=alias, source=TrackSource.YOUTUBE,
                                artist="하늘", title="먼 바다", seconds=180)
        self.store.upsert_track(track_id=translated, source=TrackSource.APPLE_MUSIC,
                                artist="Sky", title="Distant sea", seconds=180)
        self.now = _kst_ts(15, 55)
        for tid in (played, alias, translated):
            self.assertTrue(self.air.scripts.played_recently("main", tid, self.now))
        # Exclusion cannot grant permission to substitute this recording.
        self.assertEqual(self.air.scripts.recording_ids({played}), {played})

    async def test_daily_rotation_filters_before_the_catalog_page_and_search_limit(self):
        self.daily_rotation()
        fresh = self.store.upsert_track(track_id="KKKKKKKKKKK", source=TrackSource.YOUTUBE,
                                         artist="바람", title="먼 바다", seconds=181, now=1)
        for index in range(32):
            self.store.upsert_track(track_id=f"release{index:04}", source=TrackSource.YOUTUBE,
                                    artist="하늘", title="먼 바다", seconds=181, now=index + 2)
        await self.call("host-a", "radio_play", track_id=self.track["id"])
        result = await self.call("host-a", "radio_search", channel="main", query="먼 바다", source="catalog", limit=1)
        self.assertEqual([t["id"] for t in result["tracks"]], [fresh["id"]])
        status = await self.call("host-a", "radio_status", channel="main")
        self.assertEqual([t["id"] for t in status["channel"]["suggested_tracks"]], [fresh["id"]])

    async def test_one_song_ahead_separates_a_presenter_pick_from_an_old_unmatched_request(self):
        self.next_song_policy()
        self.cfg.write_text(self.cfg.read_text().replace('[participants]', '[participants]\nnewsroom = ["copy-editor"]'))
        self.cfg_live.reload_strict()
        await self.air.tick()
        ch = self.cfg_live.station.channel("main")
        _, start, _ = ch.current_show(self.now, self.cfg_live.station.tz())
        request = self.store.add_listener_request(
            channel="main", listener_name="Private name", query_text="Unmatched text", now=start - 1,
        )
        ref = await self.draft()
        await self.review(EDITOR, **ref, decision="revise", feedback=NOTE)
        await self.call("host-a", "radio_script_revise", **ref, text=REVISION, consent=True)
        ref["revision"] += 1
        review = await self.call(EDITOR, "radio_scripts", grant=self.event(ref))
        self.assertTrue(review["next_for_review"])
        self.assertEqual(review["revision"], 2)
        self.assertEqual(review["song_reservation"], "presenter_pick")
        history = await self.call("host-a", "radio_scripts", script_id=ref["script_id"], before_revision=2)
        self.assertNotIn("song_reservation", history)
        for who in ("host-a", EDITOR):
            channel = (await self.call(who, "radio_status", channel="main", discussion=True))["channel"]
            self.assertEqual(channel["pending_request_count"], 1)
            self.assertEqual(channel["next_break"]["state"], "at_mic")
            self.assertTrue(channel["next_break"]["song_reserved"])
            self.assertFalse(channel["next_break"]["request_holds_fill"])
            for private in (request["id"], request["listener_name"], request["query_text"]):
                self.assertNotIn(private, json.dumps([channel, review]))
        item = await self.review(EDITOR, **ref, decision="approve")
        self.now = self.store.current_segment()["ends_at"]
        await self.air.tick()
        self.assertEqual(self.store.current_segment()["id"], item["track_segment_id"])
        self.assertEqual(self.store.get_listener_request(request["id"]), request)
        archived = await self.call("host-a", "radio_scripts", script_id=ref["script_id"])
        self.assertNotIn("song_reservation", archived)

    async def test_one_song_ahead_holds_the_request_through_rewrite_and_releases_on_air(self):
        second = self.next_song_policy(daily=True)
        rid = self.request()
        ref = await self.draft(request_id=rid)
        review = await self.call(EDITOR, "radio_scripts", grant=self.event(ref))
        self.assertEqual(review["song_reservation"], "listener_request")
        await self.call("host-a", "radio_play", channel="main", track_id=second, rejected=True)
        await self.review(EDITOR, **ref, decision="revise", feedback=NOTE)
        await self.call("host-a", "radio_speak", **{**self.speech, "track_id": second}, rejected=True)
        await self.call("host-a", "radio_script_revise", **ref, text=REVISION, consent=True)
        self.assertFalse(self.voice.calls)
        ref["revision"] += 1
        item = await self.review(EDITOR, **ref, decision="approve")
        self.assertEqual(self.store.current_segment()["id"], item["voice_segment_id"])
        self.open_worker()
        await self.call("host-a", "radio_play", channel="main", track_id=second,
                        intro="A second song.", consent=True, delivery="ad_lib", rejected=True)
        self.assertEqual([q["id"] for q in self.store.queued_segments()], [item["track_segment_id"]])
        status = (await self.call("host-a", "radio_status", channel="main"))["channel"]
        self.assertTrue(status["next_break"]["song_reserved"])
        self.now = self.store.current_segment()["ends_at"]
        await self.air.tick()
        self.assertEqual(self.store.get_listener_request(rid)["status"], "played")
        self.assertEqual(self.store.current_segment()["id"], item["track_segment_id"])
        status = (await self.call("host-a", "radio_status", channel="main"))["channel"]
        self.assertFalse(status["next_break"]["song_reserved"])
        await self.draft(track_id=second)

    async def test_one_song_ahead_stops_approval_chains_without_blocking_speech_or_another_channel(self):
        second = self.next_song_policy()
        await self.call("host-a", "radio_play", channel="main", track_id=second)
        ref = await self.draft()
        item = await self.review(EDITOR, **ref, decision="approve")
        self.assertEqual(item["voice_status"], "queued")
        await self.call("host-a", "radio_speak", **{**self.speech, "track_id": second}, rejected=True)
        await self.call("host-a", "radio_play", channel="main", track_id=second, rejected=True)
        self.assertEqual([q["id"] for q in self.store.queued_segments()],
                         [item["voice_segment_id"], item["track_segment_id"]])
        await self.call("host-b", "radio_play", channel="cinema", track_id=second)
        await self.draft(track_id=None, text="Would you move to a smaller table?", ask_guest="guest-c")
        self.assertEqual(self.store.current_segment("cinema")["track_id"], second)
        self.assertEqual(self.store.current_segment("main")["track_id"], second)

    def another_song(self):
        return self.store.upsert_track(track_id="ZZYYXXWWVVU", source=TrackSource.YOUTUBE,
                                       artist="노을", title="골목", seconds=140)["id"]

    def queue(self):
        return [segment["id"] for segment in self.store.queued_segments()]

    def live_request_show(self):
        """The next song is booked one ahead, and the show reviews its music breaks."""
        second = self.next_song_policy()
        self.cfg.write_text(self.cfg.read_text().replace(
            'title = "All-Day Main"', 'title = "All-Day Main"\n  review_music_breaks = true'))
        self.cfg_live.reload_strict()
        return second

    async def booked_pick(self, track_id, **extra):
        ref = await self.draft(track_id=track_id, break_note=NOTE, **extra)
        return await self.review(EDITOR, **ref, decision="approve")

    async def test_a_listener_song_airs_unreviewed_ahead_of_the_presenters_booked_pick(self):
        second = self.live_request_show()
        await self.call("host-a", "radio_speak", channel="main", text="먼저 소식입니다.", consent=True,
                        delivery="ad_lib")
        pick = await self.booked_pick(second)
        rid = self.request()
        inbox = await self.call("host-a", "radio_requests", channel="main")
        request = next(r for r in inbox["requests"] if r["request_id"] == rid)
        self.assertEqual(request["track"]["id"], self.track["id"])
        booked = [pick["voice_segment_id"], pick["track_segment_id"]]
        await self.call("host-a", "radio_speak", **self.speech, delivery="ad_lib", rejected=True)
        self.assertEqual(self.queue(), booked)
        answer = await self.call("host-a", "radio_speak", **self.speech, delivery="ad_lib", request_id=rid)
        pair = [answer["voice_segment"]["id"], answer["track_segment"]["id"]]
        self.assertEqual(self.queue(), pair + booked)
        for segment in pair + booked:
            self.assertEqual(await self.next_item(), segment)
        self.assertEqual(self.store.get_listener_request(rid)["status"], "played")

    async def test_radio_play_can_retry_the_same_request_with_a_live_intro(self):
        self.live_request_show()
        rid = self.request()
        song = dict(channel="main", track_id=self.track["id"], request_id=rid)
        await self.call("host-a", "radio_play", **song, rejected=True)
        self.assertIsNone(self.store.current_segment())
        self.assertEqual(self.queue(), [])
        self.assertEqual(self.store.get_listener_request(rid)["status"], "pending")

        answer = await self.call("host-a", "radio_play", **song, intro=REVISION, consent=True, delivery="ad_lib")
        self.assertEqual(self.store.current_segment()["id"], answer["voice_segment"]["id"])
        self.assertEqual(self.store.get_listener_request(rid)["status"], "pending")
        self.assertEqual(await self.next_item(), answer["track_segment"]["id"])
        request = self.store.get_listener_request(rid)
        self.assertEqual((request["status"], request["reply_segment_id"]), ("played", answer["track_segment"]["id"]))

    async def test_a_listener_song_is_sent_while_the_presenters_pick_is_in_review(self):
        second = self.live_request_show()
        ref = await self.draft(track_id=second, break_note=NOTE)
        answer = await self.call("host-a", "radio_speak", **self.speech, delivery="ad_lib", request_id=self.request())
        pick = await self.review(EDITOR, **ref, decision="approve")
        self.assertEqual(self.store.current_segment()["id"], answer["voice_segment"]["id"])
        self.assertEqual(self.queue(), [answer["track_segment"]["id"],
                                          pick["voice_segment_id"], pick["track_segment_id"]])

    async def test_a_listener_song_waits_for_an_introduction_already_on_air(self):
        second = self.live_request_show()
        pick = await self.booked_pick(second)
        self.assertEqual(self.store.current_segment()["id"], pick["voice_segment_id"])
        answer = await self.call("host-a", "radio_speak", **self.speech, delivery="ad_lib", request_id=self.request())
        pair = [answer["voice_segment"]["id"], answer["track_segment"]["id"]]
        self.assertEqual(self.queue(), [pick["track_segment_id"], *pair])
        self.assertEqual(await self.next_item(), pick["track_segment_id"])

    async def test_only_one_listener_song_goes_ahead_at_a_time(self):
        second = self.live_request_show()
        await self.call("host-a", "radio_speak", channel="main", text="먼저 소식입니다.", consent=True,
                        delivery="ad_lib")
        await self.call("host-a", "radio_speak", **self.speech, delivery="ad_lib", request_id=self.request())
        later = self.store.add_listener_request(listener_name="other", query_text="구름", track_id=second,
                                                now=self.now)["id"]
        speech = {**self.speech, "track_id": second}
        result = await self.call("host-a", "radio_speak", **speech, delivery="ad_lib", request_id=later, rejected=True)
        self.assertEqual(result["code"], "next_song_reserved")
        self.assertEqual(self.store.get_listener_request(later)["status"], "pending")
        await self.next_item()
        await self.next_item()
        await self.call("host-a", "radio_speak", **speech, delivery="ad_lib", request_id=later)

    def title_only_request(self):
        return self.store.add_listener_request(channel="main", listener_name="listener",
                                               query_text="하늘 - 먼 바다", now=self.now)["id"]

    async def request_search(self, rid, **extra):
        return await self.call("host-a", "radio_search", channel="main",
                               request_id=rid, source="catalog", **extra)

    def choice(self, page, track_id=None):
        selected = self.track["id"] if track_id is None else track_id
        return next(row["request_choice_id"] for row in page["tracks"] if row["id"] == selected)

    async def refused_intro(self, rid, **extra):
        result = await self.call("host-a", "radio_speak", **{**self.speech, **extra},
                                 request_id=rid, delivery="ad_lib", rejected=True)
        self.assertEqual(result["code"], "request_search_required")
        self.assertIsNone(self.store.get_listener_request(rid)["reply_segment_id"])
        self.assertEqual(self.queue(), [])
        self.assertIsNone(self.store.current_segment())

    async def test_a_title_only_request_airs_unreviewed_ahead_of_the_presenters_pick(self):
        second = self.live_request_show()
        own = await self.draft(track_id=second, break_note=NOTE)
        await self.review(EDITOR, **own, decision="revise", feedback=NOTE)
        rid = self.title_only_request()
        inbox = await self.call("host-a", "radio_requests", channel="main")
        request = next(r for r in inbox["requests"] if r["request_id"] == rid)
        self.assertIsNone(request["track"])
        page = await self.request_search(rid)
        self.assertEqual((page["query"], page["request_id"]), (request["query_text"], rid))
        answer = await self.call("host-a", "radio_speak", **self.speech, request_id=rid, delivery="ad_lib",
                                 request_choice_id=self.choice(page))
        self.assertEqual(self.store.current_segment()["id"], answer["voice_segment"]["id"])
        self.assertEqual(self.store.get_listener_request(rid)["status"], "pending")
        self.assertEqual(await self.next_item(), answer["track_segment"]["id"])
        self.assertEqual(self.store.get_listener_request(rid)["status"], "played")

    async def test_a_message_and_a_catalogue_hit_do_not_authorize_an_arbitrary_song(self):
        other = self.live_request_show()
        message = self.store.add_listener_request(channel="main", listener_name="listener",
                                                  query_text="좋은 방송 부탁해요", note="먼 바다", now=self.now)["id"]
        first, second = self.title_only_request(), self.title_only_request()
        await self.refused_intro(message)
        await self.request_search(message, query="먼 바다", rejected=True)
        await self.request_search(message, compare_with="먼 바다", rejected=True)
        # Even if a search service suggests a song for a greeting, the
        # search and the track id together are not a presenter decision.
        with patch.object(self.worker.search, "search", return_value=[self.track]):
            suggestion = self.choice(await self.request_search(message))
        await self.refused_intro(message)
        general = await self.call("host-a", "radio_search", channel="main", query="하늘", source="catalog")
        self.assertTrue(general["tracks"])
        for row in general["tracks"]:
            self.assertNotIn("request_choice_id", row)
        await self.refused_intro(first)
        choice = self.choice(await self.request_search(first))
        await self.request_search(second)
        await self.refused_intro(first, request_choice_id=suggestion)
        await self.refused_intro(second, request_choice_id=choice)
        await self.refused_intro(first, track_id=other, request_choice_id=choice)
        await self.call("host-b", "radio_search", channel="main", request_id=second,
                        source="catalog", rejected=True)
        await self.call("host-b", "radio_search", channel="cinema", request_id=first,
                        source="catalog", rejected=True)
        await self.request_search(self.request(), rejected=True)
        self.assertFalse(self.voice.calls)
        reply = await self.call("host-a", "radio_speak", channel="main", text="고맙습니다.",
                                consent=True, delivery="ad_lib", request_id=message)
        self.assertEqual(self.store.current_segment()["id"], reply["voice_segment"]["id"])
        self.assertEqual(self.store.get_listener_request(message)["status"], "replied")

    async def test_rank_and_identical_labels_never_select_a_recording(self):
        other = self.live_request_show()
        rid = self.title_only_request()
        self.store.db.execute("UPDATE tracks SET artist=?,title=? WHERE id=?",
                              (self.track["artist"], self.track["title"], other))
        different_edit = self.store.get_track(other)
        with patch.object(self.worker.search, "search",
                          side_effect=[[self.track, different_edit], [different_edit, self.track]]):
            old = await self.request_search(rid)
            page = await self.request_search(rid)
        await self.refused_intro(rid)
        await self.refused_intro(rid, request_choice_id=self.choice(old))
        await self.refused_intro(rid, request_choice_id=self.choice(page, other))
        await self.refused_intro(rid, track_id=other, request_choice_id=self.choice(page))
        self.assertFalse(self.voice.calls)
        answer = await self.call("host-a", "radio_speak", **self.speech, request_id=rid, delivery="ad_lib",
                                 request_choice_id=self.choice(page))
        self.assertEqual(await self.next_item(), answer["track_segment"]["id"])
        self.assertEqual(self.store.current_segment()["track_id"], self.track["id"])

    async def test_a_choice_only_belongs_to_a_written_live_introduction(self):
        self.live_request_show()
        rid = self.title_only_request()
        choice = self.choice(await self.request_search(rid))
        for requested, delivery in ((rid, "scripted"), (self.request(), "ad_lib")):
            await self.call("host-a", "radio_speak", **self.speech, request_id=requested, delivery=delivery,
                            request_choice_id=choice, rejected=True)
        await self.call("host-a", "radio_speak", **self.speech, delivery="ad_lib",
                        request_choice_id=choice, rejected=True)
        await self.call("host-a", "radio_speak", channel="main", text=REVISION, consent=True,
                        delivery="ad_lib", request_id=rid, request_choice_id=choice, rejected=True)
        await self.call("host-a", "radio_play", channel="main", track_id=self.track["id"],
                        request_id=rid, request_choice_id=choice, rejected=True)
        self.assertFalse(self.voice.calls)
        self.assertIsNone(self.store.get_listener_request(rid)["reply_segment_id"])

    async def test_only_a_delivered_page_on_this_controller_allows_a_live_song(self):
        self.live_request_show()
        rid = self.title_only_request()
        args = {"tool": "radio_search", "arguments": {"request_id": rid, "channel": "main", "source": "catalog"},
                "caller": {"kind": "keeper", "name": "host-a"}}
        rpc = {"jsonrpc": "2.0", "id": 1, "method": "tools/call",
               "params": {"name": "lane_call", "arguments": args}}
        frames = []

        async def serve(send, limit=524288):
            reader = asyncio.StreamReader()
            reader.feed_data(radio_mcp.frame_bytes(rpc))
            reader.feed_eof()
            await radio_mcp.serve_frames(reader, send, self.worker, limit, "radio", "test")

        async def read(frame):
            frames.append(json.loads(frame))

        async def lost(frame):
            await read(frame)
            raise BrokenPipeError

        def returned_choice():
            return self.choice(frames[-1]["result"]["structuredContent"])

        await serve(lost)
        undelivered = returned_choice()
        await self.refused_intro(rid, request_choice_id=undelivered)
        await serve(read, limit=160)
        self.assertIn("error", frames[-1])
        await self.refused_intro(rid, request_choice_id=undelivered)
        await serve(read)
        disconnected = returned_choice()
        self.air.controller_attached()
        await self.refused_intro(rid, request_choice_id=disconnected)
        await serve(read)
        self.assertFalse(self.voice.calls)
        answer = await self.call("host-a", "radio_play", channel="main", track_id=self.track["id"],
                                 request_id=rid, request_choice_id=returned_choice(), intro=REVISION,
                                 consent=True, delivery="ad_lib")
        self.assertEqual(await self.next_item(), answer["track_segment"]["id"])

    async def test_a_written_request_rechecks_the_page_before_queuing_the_recording(self):
        self.live_request_show()
        rid = self.title_only_request()
        choice = self.choice(await self.request_search(rid))
        self.voice.on_before_finish = lambda: self.store.db.execute(
            "UPDATE listener_requests SET query_text=? WHERE id=?", ("다른 판본", rid))
        await self.refused_intro(rid, request_choice_id=choice)
        self.assertTrue(self.voice.calls)
        self.assertFalse(list(self.store.audio_dir.iterdir()))
        self.assertEqual(self.store.get_listener_request(rid)["status"], "pending")

    async def test_a_changed_request_and_a_reopened_worker_need_a_new_search(self):
        self.live_request_show()
        rid = self.title_only_request()
        original = self.choice(await self.request_search(rid))
        self.store.db.execute("UPDATE listener_requests SET query_text=? WHERE id=?", ("먼 바다", rid))
        await self.refused_intro(rid, request_choice_id=original)
        latest = self.choice(await self.request_search(rid))
        self.open_worker()
        await self.refused_intro(rid, request_choice_id=latest)
        self.assertFalse(self.voice.calls)

    async def test_the_page_cannot_be_reused_for_a_different_recording_at_the_same_id(self):
        self.live_request_show()
        rid = self.title_only_request()
        choice = self.choice(await self.request_search(rid))
        self.store.db.execute("UPDATE tracks SET title=? WHERE id=?", ("다른 판본", self.track["id"]))
        await self.refused_intro(rid, request_choice_id=choice)
        with patch.object(self.worker.search, "search", return_value=[]):
            self.assertFalse((await self.request_search(rid))["tracks"])
        self.store.db.execute("UPDATE tracks SET artist=?, title=? WHERE id=?",
                              (self.track["artist"], self.track["title"], self.track["id"]))
        await self.refused_intro(rid, request_choice_id=choice)
        self.assertFalse(self.voice.calls)

    async def test_a_presenter_can_still_send_a_title_only_request_for_review(self):
        self.live_request_show()
        rid = self.title_only_request()
        ref = await self.draft(request_id=rid)
        self.assertIsNotNone(self.event(ref))
        self.assertIsNone(self.store.current_segment())
        approved = await self.review(EDITOR, **ref, decision="approve")
        self.assertEqual(self.store.current_segment()["id"], approved["voice_segment_id"])
        self.assertEqual(await self.next_item(), approved["track_segment_id"])
        self.assertEqual(self.store.get_listener_request(rid)["status"], "played")

    async def test_a_listener_selection_does_not_allow_another_song_or_an_invitation(self):
        other = self.live_request_show()
        rid = self.request()
        await self.call("host-a", "radio_speak", **{**self.speech, "track_id": other},
                        delivery="ad_lib", request_id=rid, rejected=True)
        await self.call("host-a", "radio_speak", **self.speech, delivery="ad_lib", request_id=rid,
                        ask_guest="guest-c", rejected=True)
        self.assertFalse(self.voice.calls)
        self.assertEqual(self.store.get_listener_request(rid)["status"], "pending")
        ref = await self.draft(request_id=rid)
        self.assertIsNotNone(self.event(ref))
        self.assertIsNone(self.store.current_segment())

    async def test_a_live_introduction_rechecks_the_recording_on_the_request(self):
        other = self.live_request_show()
        rid = self.request()
        self.voice.on_before_finish = lambda: self.store.db.execute(
            "UPDATE listener_requests SET track_id=? WHERE id=?", (other, rid))
        await self.call("host-a", "radio_speak", **self.speech, request_id=rid, delivery="ad_lib", rejected=True)
        self.assertTrue(self.voice.calls)
        self.assertFalse(list(self.store.audio_dir.iterdir()))
        self.assertEqual(self.queue(), [])
        self.assertIsNone(self.store.current_segment())
        self.assertEqual(self.store.get_listener_request(rid)["status"], "pending")

    async def test_an_introduction_on_air_keeps_its_song_before_the_listeners_song(self):
        second = self.next_song_policy()
        own = await self.draft(track_id=self.another_song())
        picked = await self.review(EDITOR, **own, decision="approve")
        rid = self.request()
        ref = await self.draft(request_id=rid)
        item = await self.review(EDITOR, **ref, decision="approve")
        self.assertEqual(self.store.current_segment()["id"], picked["voice_segment_id"])
        self.assertEqual(self.queue(), [picked["track_segment_id"], item["voice_segment_id"], item["track_segment_id"]])
        self.now = self.store.current_segment()["ends_at"]
        await self.air.tick()
        result = await self.call("host-a", "radio_speak", **{**self.speech, "track_id": second}, rejected=True)
        self.assertEqual(result["code"], "next_song_reserved")

    async def test_a_queued_pick_follows_the_listeners_song(self):
        on_air = self.next_song_policy()
        await self.call("host-a", "radio_play", channel="main", track_id=on_air)
        own = await self.draft(track_id=self.another_song())
        picked = await self.review(EDITOR, **own, decision="approve")
        rid = self.request()
        ref = await self.draft(request_id=rid)
        item = await self.review(EDITOR, **ref, decision="approve")
        order = [item["voice_segment_id"], item["track_segment_id"],
                 picked["voice_segment_id"], picked["track_segment_id"]]
        self.assertEqual(self.queue(), order)
        self.assertEqual([s["id"] for s in self.store.queued_segments(limit=2, offset=1)], order[1:3])
        self.assertEqual([s["id"] for s in self.store.queued_segments(only_ids=tuple(order[1:]))], order[1:])
        for index, segment in enumerate(order):
            self.now = self.store.current_segment()["ends_at"]
            await self.air.tick()
            self.assertEqual(self.store.current_segment()["id"], segment)
            if index == 0:
                self.open_worker()
                self.assertEqual(self.queue(), order[1:])
        self.assertEqual(self.store.get_listener_request(rid)["status"], "played")

    async def next_item(self):
        self.now = self.store.current_segment()["ends_at"]
        await self.air.tick()
        return self.store.current_segment()["id"]

    async def test_cancelling_the_displaced_pick_cannot_split_the_announced_request(self):
        second = self.next_song_policy()
        await self.call("host-a", "radio_speak", channel="main", text="먼저 소식입니다.", consent=True,
                        delivery="ad_lib")
        own = await self.draft(track_id=second)
        pick = await self.review(EDITOR, **own, decision="approve")
        line = await self.call("host-a", "radio_speak", channel="main", text="잠시 뒤에 다시 만나요.",
                               consent=True, delivery="ad_lib")
        rid = self.request()
        answer = await self.call("host-a", "radio_speak", **self.speech, delivery="ad_lib", request_id=rid)
        self.assertEqual(await self.next_item(), answer["voice_segment"]["id"])
        self.air.scripts.cancel_unplayed(pick["voice_segment_id"], "withdrawn", self.now)
        song = answer["track_segment"]["id"]
        self.assertEqual(self.queue(), [song, line["voice_segment"]["id"]])
        self.open_worker()
        self.assertEqual(await self.next_item(), song)
        self.assertEqual(self.store.get_listener_request(rid)["status"], "played")
        self.assertEqual(await self.next_item(), line["voice_segment"]["id"])

    async def test_closing_a_request_during_its_introduction_preserves_the_pair(self):
        on_air = self.next_song_policy()
        await self.call("host-a", "radio_play", channel="main", track_id=on_air)
        own = await self.draft(track_id=self.another_song())
        pick = await self.review(EDITOR, **own, decision="approve")
        rid = self.request()
        answer = await self.call("host-a", "radio_speak", **self.speech, delivery="ad_lib", request_id=rid)
        self.assertEqual(await self.next_item(), answer["voice_segment"]["id"])
        self.store.update_listener_request(rid, status=RequestStatus.DISMISSED, now=self.now)
        self.assertEqual(self.queue(), [answer["track_segment"]["id"],
                                        pick["voice_segment_id"], pick["track_segment_id"]])

    async def test_a_listener_song_does_not_part_a_back_announcement_from_its_song(self):
        second = self.next_song_policy()
        third = self.store.upsert_track(track_id="ZYXWVUTSRQP", source=TrackSource.YOUTUBE,
                                        artist="바람", title="등대", seconds=168)["id"]
        await self.call("host-a", "radio_play", channel="main", track_id=third)
        ref = await self.draft(track_id=second, text="방금 {previous_song}였습니다. 이어서 {song}.")
        pick = await self.review(EDITOR, **ref, decision="approve")
        answer = await self.call("host-a", "radio_speak", **self.speech, delivery="ad_lib", request_id=self.request())
        self.assertEqual(self.queue(), [pick["voice_segment_id"], pick["track_segment_id"],
                                          answer["voice_segment"]["id"], answer["track_segment"]["id"]])

    async def test_a_listeners_song_is_reviewed_while_the_presenters_pick_is_rewritten(self):
        on_air = self.next_song_policy()
        await self.call("host-a", "radio_play", channel="main", track_id=on_air)
        own = await self.draft(track_id=self.another_song())
        rid = self.request()
        ref = await self.draft(request_id=rid)
        # The editor already has the presenter's pick.
        self.assertIsNone(self.event(ref))
        await self.review(EDITOR, **own, decision="revise", feedback=NOTE)
        self.assertIsNotNone(self.event(ref))
        edit = await self.call("host-a", "radio_script_revise", **own, text="골목을 걷던 저녁입니다. 노을의 골목.", consent=True)
        own["revision"] = edit["revision"]
        self.assertFalse(edit["next_for_review"])
        self.assertIsNone(self.event(own))
        item = await self.review(EDITOR, **ref, decision="approve")
        self.assertIsNotNone(self.event(own))
        picked = await self.review(EDITOR, **own, decision="approve")
        self.assertEqual(self.queue(), [item["voice_segment_id"], item["track_segment_id"],
                                        picked["voice_segment_id"], picked["track_segment_id"]])

    async def test_a_request_with_the_patch_does_not_take_the_editors_invitation(self):
        self.next_song_policy()
        own = await self.draft(track_id=self.another_song())
        self.air.scripts.presenter_review = PresenterReview.PATCH
        request = await self.draft(request_id=self.request())
        self.assertIsNone(self.event(request))
        await self.review(EDITOR, **own, decision="revise", feedback=NOTE)
        self.assertIsNone(self.event(request))

        # Only the new revision needs an invitation after the station switches back.
        self.air.scripts.presenter_review = PresenterReview.INVITATION
        edit = await self.call("host-a", "radio_script_revise", **own,
                               text="골목을 걷던 저녁입니다. 노을의 골목.", consent=True)
        own["revision"] = edit["revision"]
        self.assertTrue(edit["next_for_review"])
        self.assertIsNotNone(self.event(own))
        self.assertIsNone(self.event(request))

    async def test_a_sent_back_pick_does_not_hold_a_new_request(self):
        self.next_song_policy()
        own = await self.draft(track_id=self.another_song())
        await self.review(EDITOR, **own, decision="revise", feedback=NOTE)
        ref = await self.draft(request_id=self.request())
        self.assertIsNotNone(self.event(ref))
        item = await self.review(EDITOR, **ref, decision="approve")
        self.assertEqual(self.store.current_segment()["id"], item["voice_segment_id"])

    async def test_one_listeners_song_is_booked_at_a_time(self):
        second = self.next_song_policy()
        first, later = self.request(), self.request()
        ref = await self.draft(request_id=first)
        for args in (dict(request_id=later), dict(track_id=second)):
            result = await self.call("host-a", "radio_speak", **{**self.speech, **args}, rejected=True)
            self.assertEqual(result["code"], "next_song_reserved")
        self.assertEqual(self.store.get_listener_request(later)["status"], "pending")
        await self.call("host-a", "radio_script_cancel", **ref)
        await self.draft(request_id=later)

    async def test_a_listeners_song_enters_a_show_that_plans_its_music_breaks(self):
        self.next_song_policy()
        self.cfg.write_text(self.cfg.read_text().replace(
            'title = "All-Day Main"', 'title = "All-Day Main"\n  review_music_breaks = true'))
        self.cfg_live.reload_strict()
        note = "이야기를 마친 뒤에 듣습니다."
        own = await self.draft(track_id=self.another_song(), break_note=note)
        first, later = self.request(), self.request()
        await self.review(EDITOR, **own, decision="revise", feedback=NOTE)
        ref = await self.draft(request_id=first, break_note=note)
        self.assertIsNotNone(self.event(ref))
        result = await self.call("host-a", "radio_speak", **self.speech, request_id=later, break_note=note, rejected=True)
        self.assertEqual(result["code"], "next_song_reserved")

    async def test_a_queued_conversation_separates_the_two_songs(self):
        on_air = self.next_song_policy()
        await self.call("host-a", "radio_play", channel="main", track_id=on_air)
        own = await self.draft(track_id=self.another_song())
        pick = await self.review(EDITOR, **own, decision="approve")
        question = self.store.enqueue_segment(channel="main", kind=SegmentKind.VOICE, speaker="host-a",
                                              duration=9, thread_id="conversation", now=self.now)["id"]
        ref = await self.draft(request_id=self.request())
        item = await self.review(EDITOR, **ref, decision="approve")
        self.assertEqual(self.queue(), [pick["voice_segment_id"], pick["track_segment_id"], question,
                                        item["voice_segment_id"], item["track_segment_id"]])

    async def test_a_later_conversation_does_not_undo_the_booking(self):
        on_air = self.next_song_policy()
        await self.call("host-a", "radio_play", channel="main", track_id=on_air)
        own = await self.draft(track_id=self.another_song())
        pick = await self.review(EDITOR, **own, decision="approve")
        asked = await self.draft(request_id=self.request())
        item = await self.review(EDITOR, **asked, decision="approve")
        question = self.store.enqueue_segment(channel="main", kind=SegmentKind.VOICE, speaker="host-a",
                                              duration=9, thread_id="conversation", now=self.now)["id"]
        self.assertEqual(self.queue(), [item["voice_segment_id"], item["track_segment_id"],
                                        pick["voice_segment_id"], pick["track_segment_id"], question])

    async def test_an_unreviewed_introduction_and_a_conversation_keep_their_songs(self):
        on_air = self.next_song_policy()
        await self.call("host-a", "radio_play", channel="main", track_id=on_air)
        for thread in (None, "conversation"):
            with self.subTest(thread=thread):
                own = self.another_song()
                intro = self.store.enqueue_segment(channel="main", kind=SegmentKind.VOICE, speaker="host-a",
                                                   duration=9, thread_id=thread, now=self.now)["id"]
                track = self.store.enqueue_segment(channel="main", kind=SegmentKind.TRACK, speaker="host-a",
                                                   duration=140, track_id=own, thread_id=thread, now=self.now)["id"]
                self.store.attach_intro(track, intro)
                asked = self.store.enqueue_segment(channel="main", kind=SegmentKind.TRACK, speaker="host-a",
                                                   duration=181, track_id=self.track["id"], now=self.now)
                self.store.attach_listener_request(self.request(), asked)
                self.assertEqual(self.queue()[-3:], [intro, track, asked["id"]])

    async def test_a_booked_pick_does_not_use_up_the_time_left_for_a_listener_song(self):
        second = self.next_song_policy()
        _, _, end = self.cfg_live.station.channel("main").current_show(self.now, self.cfg_live.station.tz())
        # Room for the listener's song, and not for both songs.
        self.now = end - self.track["seconds"] - 60
        await self.call("host-a", "radio_speak", channel="main", text="먼저 소식입니다.", consent=True,
                        delivery="ad_lib")
        own = await self.draft(track_id=second)
        pick = await self.review(EDITOR, **own, decision="approve")
        answer = await self.call("host-a", "radio_speak", **self.speech, delivery="ad_lib", request_id=self.request())
        self.assertEqual(self.queue()[:2], [answer["voice_segment"]["id"], answer["track_segment"]["id"]])
        self.assertIn(pick["voice_segment_id"], self.queue())

    async def test_one_song_ahead_serializes_two_picks_and_counts_direct_playback(self):
        second = self.next_song_policy()
        await self.call("host-a", "radio_play", channel="main", track_id=self.track["id"])

        async def pick(tid):
            return await self.air.play_track(actor="host-a", channel="main", track_id=tid)

        outcomes = await asyncio.gather(pick(second), pick(self.track["id"]), return_exceptions=True)
        self.assertEqual(sum(isinstance(result, ValueError) for result in outcomes), 1, outcomes)
        self.assertEqual(len(self.store.queued_segments()), 1)
        await self.call("host-a", "radio_speak", **self.speech, rejected=True)
        self.now = self.store.current_segment()["ends_at"]
        await self.air.tick()
        await self.draft()

    async def test_one_song_ahead_preserves_existing_reservations_and_default(self):
        await self.call("host-a", "radio_play", channel="main", track_id=self.track["id"])
        for _ in range(2):
            await self.call("host-a", "radio_play", channel="main", track_id=self.track["id"])
        queued = [s["id"] for s in self.store.queued_segments()]
        self.assertEqual(len(queued), 2)
        second = self.next_song_policy()
        await self.air.tick()
        self.assertEqual([s["id"] for s in self.store.queued_segments()], queued)
        await self.call("host-a", "radio_play", channel="main", track_id=second, rejected=True)
        self.cfg.write_text(STATION)
        self.cfg_live.reload_strict()
        await self.call("host-a", "radio_play", channel="main", track_id=second)
        self.assertEqual(len(self.store.queued_segments()), 3)

    async def test_one_song_ahead_rechecks_during_synthesis_and_cleans_up_unaired_copy(self):
        second = self.next_song_policy()
        rid, earlier = self.request(), self.store.add_listener_request(
            listener_name="another", query_text="아침", track_id=second, now=self.now)["id"]

        def another_listeners_song():
            song = self.store.enqueue_segment(
                channel="main", kind=SegmentKind.TRACK, speaker="host-a", duration=125, track_id=second,
                programme_key=self.air._programme_key(self.cfg_live.station.channel("main"), self.now), now=self.now)
            self.store.attach_listener_request(earlier, song)

        self.voice.on_before_finish = another_listeners_song
        result = await self.call("host-a", "radio_speak", **self.speech, delivery="ad_lib",
                                 request_id=rid, rejected=True)
        self.assertEqual(result["code"], "next_song_reserved")
        self.assertFalse(list(self.store.audio_dir.iterdir()))
        self.assertEqual([s["track_id"] for s in self.store.queued_segments()], [second])
        self.assertEqual(self.store.get_listener_request(rid)["status"], "pending")

    async def test_one_song_ahead_releases_on_actual_withdrawal_at_handover(self):
        second = self.next_song_policy()
        await self.call("host-a", "radio_speak", delivery="ad_lib", consent=True, text="Welcome")
        ref = await self.draft()
        await self.review(EDITOR, **ref, decision="approve")
        self.cfg.write_text(self.cfg.read_text().replace("All-Day Main", "Late edition"))
        self.cfg_live.reload_strict()
        await self.call("host-a", "radio_play", channel="main", track_id=second, rejected=True)
        await self.air.tick()
        await self.draft(track_id=second)

    async def test_one_song_ahead_keeps_an_approval_while_language_changes_and_returns(self):
        second = self.next_song_policy()
        await self.call("host-a", "radio_play", channel="main", track_id=second)
        ref = await self.draft()
        item = await self.review(EDITOR, **ref, decision="approve")
        original = self.cfg.read_text()
        language = self.cfg_live.station.language
        self.cfg.write_text(original.replace('language = "ko"', 'language = "en"', 1))
        self.cfg_live.reload_strict()
        self.assertNotEqual(language, self.cfg_live.station.language)
        await self.call("host-a", "radio_play", channel="main", track_id=second, rejected=True)
        self.cfg.write_text(original)
        self.cfg_live.reload_strict()
        await self.air.tick()
        self.assertEqual([s["id"] for s in self.store.queued_segments()],
                         [item["voice_segment_id"], item["track_segment_id"]])

    async def test_one_song_ahead_waits_for_withdrawal_during_a_temporary_catalog_change(self):
        second = self.next_song_policy()
        await self.call("host-a", "radio_play", channel="main", track_id=second)
        ref = await self.draft()
        for title in ("먼 바다 (Live)", "먼 바다"):
            self.store.upsert_track(track_id=self.track["id"], source=TrackSource.YOUTUBE,
                                    artist="하늘", title=title, seconds=181)
            result = await self.call("host-a", "radio_speak", **{**self.speech, "track_id": second},
                                     rejected=True)
            self.assertEqual(result["code"], "next_song_reserved")
        await self.air.tick()
        item = await self.review(EDITOR, **ref, decision="approve")
        self.assertEqual([s["id"] for s in self.store.queued_segments()],
                         [item["voice_segment_id"], item["track_segment_id"]])

    async def test_one_song_ahead_rejects_non_boolean_and_does_not_suppress_rehearsal(self):
        second = self.next_song_policy()
        await self.draft()
        self.store.set_mode(PlaybackMode.REHEARSAL)
        trial = await self.call("host-a", "radio_play", channel="main", track_id=second)
        self.assertTrue(trial["rehearsal"])
        self.assertFalse(self.store.queued_segments())
        self.cfg.write_text(STATION.replace("[station]", "[station]\none_song_ahead = 1", 1))
        with self.assertRaises(ValueError):
            self.cfg_live.reload_strict()
