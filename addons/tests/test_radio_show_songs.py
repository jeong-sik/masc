"""The songs a team chose for a show are the ones that play when nobody speaks."""

from __future__ import annotations

import asyncio
from pathlib import Path
import sys
import unittest
from unittest.mock import patch

TESTS_DIR = Path(__file__).resolve().parent
sys.path[:0] = [str(TESTS_DIR), str(TESTS_DIR.parent / "radio"), str(TESTS_DIR.parent)]

from radio_fixture import seed_request  # noqa: E402
from models import SegmentKind, TrackSource  # noqa: E402
import radio_script_desk_case as desk  # noqa: E402
from script_desk import Verdict  # noqa: E402
from search import TrackSearcher  # noqa: E402
from song_cards import NotesUnavailable, SongCards  # noqa: E402
from stdio_decider import exchange_line  # noqa: E402
from store import RadioStore  # noqa: E402
from test_radio_song_cards import StationCards  # noqa: E402
from station_breaks import Rotation, StationBreaks, StationClip  # noqa: E402
from worker import RadioWorker  # noqa: E402
# Kept as a module, so that this file does not run its tests again.
import test_radio_reserve as reserve  # noqa: E402

ISRC = "GBAKW8201005"
# A song starts well before this many cuts between station announcements.
MOST_CUTS = 12


class ShowSongTests(reserve.ReserveStation):
    async def asyncSetUp(self):
        self.station = self.home / "station.toml"
        self.rewrite("[participants]", '[participants]\nnewsroom = ["editor"]')
        names = (("하늘", "먼 바다"), ("여울", "막차"), ("노을", "둘째 장"))
        ids = (self.track["id"], "BCDEFGHIJKL", "CDEFGHIJKLM")
        self.sea, self.train, self.page = (
            self.store.upsert_track(track_id=track, source=TrackSource.YOUTUBE, artist=artist, title=title, seconds=221)
            for track, (artist, title) in zip(ids, names, strict=True))
        self.new = self.store.upsert_track(track_id="DEFGHIJKLMN", source=TrackSource.YOUTUBE, artist="새벽",
                                           title="처음 듣는 노래", seconds=221, isrc=ISRC)
        # Without a reel the station fills each gap with a song that it picks at random.
        self.reel()
        self.worker = RadioWorker(self.store, self.config,
                                  TrackSearcher(self.store, allow_youtube=False, allow_live_network=False), self.air)

    def rewrite(self, old, new):
        text = self.station.read_text()
        self.assertIn(old, text)
        self.station.write_text(text.replace(old, new, 1))
        self.config.reload_strict()

    async def call(self, actor, tool, *, refused=False, **args):
        reply = await self.worker.call("lane_call", {
            "tool": tool, "arguments": args, "caller": {"kind": "keeper", "name": actor}})
        self.assertEqual(bool(reply.get("isError")), refused, reply)
        return reply["structuredContent"]

    async def until(self, wanted):
        """The first segment after this one that is wanted. The station looks for music at each cut."""
        for _ in range(MOST_CUTS):
            if wanted(segment := await self.boundary()):
                return segment
            await self.prepare()
        self.fail("The station never played it")

    async def introduce(self, *tracks):
        """A presenter introduced each song in an approved script, and it played to its end."""
        for track in tracks:
            draft = await self.air.speak(actor="host-a", channel="main", text=f"{track['title']} 이야기입니다. {{song}}.",
                                         consent=True, delivery="scripted", track_id=track["id"])
            event, = self.store.db.execute("SELECT review_event_id FROM radio_script_versions WHERE script_id=?",
                                           (draft["script_id"],)).fetchone()
            await self.air.scripts.review("editor", draft["script_id"], 1, Verdict.APPROVE, None, None, event, None)
            await self.air.tick()
            await self.until(lambda segment: segment["track_id"] == track["id"])
            await self.boundary()

    async def next_day(self):
        self.now += 86400
        self.configure()
        await self.air.tick()

    def show_at(self, at):
        return self.config.station.channel("main").current_show(at, self.config.station.tz())[1]

    async def choose(self, *tracks, actor="editor", at=None, refused=False):
        slot = {"channel": "main", "slot_start": self.show_at(at or self.now)}
        brief = await self.call("editor", "radio_newsroom", action="brief", **slot)
        songs = [{"track_id": track["id"], "reason": f"{track['title']}에서 북소리가 처음 바뀝니다."} for track in tracks]
        return await self.call(actor, "radio_newsroom", refused=refused, action="choose_songs",
                               brief_revision=brief["brief_revision"], songs=songs, **slot)

    async def fill(self):
        """The next song that the station plays without its presenter."""
        return (await self.until(lambda segment: segment["kind"] == SegmentKind.TRACK))["track_id"]

    async def test_the_station_plays_the_list_in_its_order_and_then_any_free_song(self):
        await self.introduce(self.sea, self.train, self.page)
        await self.next_day()
        await self.choose(self.page, self.sea)
        self.assertEqual([await self.fill() for _ in range(3)],
                         [self.page["id"], self.sea["id"], self.train["id"]])

    async def test_a_song_that_no_presenter_introduced_waits_for_one(self):
        await self.introduce(self.sea)
        await self.next_day()
        chosen = await self.choose(self.new, self.sea)
        self.assertEqual([(song["track_id"], song["plays_without_a_presenter"]) for song in chosen["song_list"]],
                         [(self.new["id"], False), (self.sea["id"], True)])
        self.assertEqual(await self.fill(), self.sea["id"])

    async def before_campaign(self, room, *, repeat=False, delay=1, last_delay=None, guest=None):
        """The editor's first choice lasts 221 s. The next one lasts 183 s."""
        short = self.store.upsert_track(track_id="EFGHIJKLMNO", source=TrackSource.YOUTUBE,
                                        artist="여울", title="강가", seconds=183)
        if repeat:
            # Two approved introductions for the same recording, on separate days.
            yesterday = self.now
            self.now -= 86400
            await self.introduce(self.sea)
            self.now = yesterday
            await self.air.tick()
        await self.introduce(self.sea, short)
        if repeat:
            # Both recent songs must go through the longest-rested selection.
            self.rewrite("[station]", "[station]\nsong_cooldown_hours = 30")
        self.rewrite("[station]", "[station]\ntimed_minutes = [0, 30]")
        self.configure(after_seconds=delay)
        booked = reserve._kst_ts(16, 30) + 86400
        ad = StationClip("Campaign", "Spot", "spot-1630.mp3", 12, None,
                         Rotation("ad", minute=30, start=booked, end=booked + 60, channels=("main",)))
        (self.store.audio_dir / ad.filename).write_bytes(b"ID3" + bytes(512))
        reel = self.air.breaks
        self.air.breaks = StationBreaks(self.store.audio_dir, [*reel.short, *reel.music, ad])
        self.assertTrue(self.air.breaks.available(ad.filename))
        if last_delay is not None:
            self.rewrite("[station]", "[station]\ntimed_rest_seconds = 3600")
            if playing := self.store.current_segment():
                self.store.finish_segment(playing["id"], now=playing["ends_at"])
            previous = booked - 3600
            at = previous + last_delay
            prior = self.store.enqueue_segment(kind=SegmentKind.SPOT, speaker="station", duration=ad.duration,
                                               audio_file=ad.filename, now=at)
            self.store.record_station_play(self.store.start_segment(prior["id"], at), "ad", previous, None)
            self.store.finish_segment(prior["id"], now=at + ad.duration)
        # A six-second presenter intro and a full song precede the open interval.
        self.now = booked - room - 6 - self.train["seconds"]
        await self.air.tick()
        await self.choose(self.sea, short)
        intro = "어떤 장면이 떠오르세요? {song}." if guest else "다음 곡입니다. {song}."
        draft = await self.air.speak(actor="host-a", channel="main", text=intro, ask_guest=guest,
                                     consent=True, delivery="scripted", track_id=self.train["id"])
        event, = self.store.db.execute("SELECT review_event_id FROM radio_script_versions WHERE script_id=?",
                                       (draft["script_id"],)).fetchone()
        await self.air.scripts.review("editor", draft["script_id"], 1, Verdict.APPROVE, None, None, event, None)
        await self.air.tick()
        playing = await self.boundary()
        self.assertEqual((playing["track_id"], playing["ends_at"]), (self.train["id"], booked - room))
        await self.prepare()
        self.now += 5
        await self.prepare()
        self.assertEqual(self.store.current_segment()["id"], playing["id"])
        return booked, short

    async def test_song_list_uses_only_time_after_the_current_song(self):
        booked, short = await self.before_campaign(200)
        playing = self.store.current_segment()["id"]
        for view in ({}, {"discussion": True}, {"music_reserve_only": True}):
            status = await self.call("host-a", "radio_status", channel="main", **view)
            cue = status["channel"]["next_break"]["timed_notice"]
            self.assertEqual((cue["opens_at"], cue["seconds_after_track"]), (booked, 200))
            self.now += 0.25
        for actor in ("guest-c", "editor", "host-b"):
            status = await self.call(actor, "radio_status", channel="main", discussion=True)
            self.assertNotIn("timed_notice", status["channel"]["next_break"])
        self.assertEqual(self.store.current_segment()["id"], playing)
        self.assertFalse(self.store.next_queued("main"))
        intro = await self.boundary()
        self.assertEqual(intro["started_at"], booked - 200)
        song = await self.boundary()
        self.assertEqual((song["track_id"], song["duration"]), (short["id"], short["seconds"]))
        self.assertLessEqual(song["ends_at"], booked)
        self.now = booked
        await self.air.tick()
        spot = self.store.current_segment()
        self.assertEqual((spot["audio_file"], spot["started_at"]), ("spot-1630.mp3", booked))

    async def test_search_compares_the_whole_song_against_the_same_notice_on_both_pages(self):
        booked, short = await self.before_campaign(200)
        playing = self.store.current_segment()["id"]
        ask = dict(channel="main", source="catalog", query="먼 바다")
        # A broken feed must not take the presenter's local clock down with it.
        with patch("station_status.active_sources", side_effect=OSError("feed unavailable")):
            one = await self.call("host-a", "radio_search", **ask)
        self.assertEqual(one["timed_notice"], {"opens_at": booked, "seconds_after_track": 200})
        self.assertEqual((one["tracks"][0]["id"], one["tracks"][0]["notice_margin_seconds"]),
                         (self.sea["id"], -21))
        self.assertNotIn("music_context", one)
        both = await self.call("host-a", "radio_search", **ask, compare_with="강가")
        self.assertEqual(both["timed_notice"], one["timed_notice"])
        self.assertEqual(both["tracks"][0]["notice_margin_seconds"], -21)
        alternative = both["comparison"]["tracks"][0]
        self.assertEqual((alternative["id"], alternative["notice_margin_seconds"]), (short["id"], 17))
        midnight = reserve._kst_ts(23, 59) + 60 + 86400
        self.assertEqual(one["programme_end"], both["programme_end"])
        self.assertEqual(alternative["handover_margin_seconds"], midnight - booked + 17)
        for actor in ("editor", "host-b", "guest-c"):
            outside = await self.call(actor, "radio_search", **ask, compare_with="강가")
            self.assertNotIn("timed_notice", outside)
            self.assertNotIn("programme_end", outside)
            for page in (outside, outside["comparison"]):
                self.assertTrue(page["tracks"])
                self.assertNotIn("notice_margin_seconds", page["tracks"][0])
                self.assertNotIn("handover_margin_seconds", page["tracks"][0])
        self.assertEqual(self.store.current_segment()["id"], playing)
        self.assertFalse(self.store.next_queued("main"))

    async def last_track(self, room):
        end = reserve._kst_ts(23, 59) + 60
        self.now = end - room - self.train["seconds"] - 6
        await self.air.speak(actor="host-a", channel="main", text="저녁 막차입니다. {song}.",
                             track_id=self.train["id"], consent=True)
        track = await self.boundary()
        self.assertEqual((track["track_id"], track["ends_at"]), (self.train["id"], end - room))
        return end, track

    async def test_the_last_track_leaves_a_different_introduction_for_each_recording_without_a_reel(self):
        self.air.breaks = None
        end, track = await self.last_track(181.397)
        short = self.store.upsert_track(track_id="EFGHIJKLMNO", source=TrackSource.YOUTUBE,
                                        artist="여울", title="강가", seconds=146)
        self.now = track["ends_at"] - 1
        status = await self.call("host-a", "radio_status", channel="main", discussion=True)
        after = status["channel"]["next_break"]["programme_end"]
        self.assertEqual((after["ends_at"], after["seconds_after_track"]), (end, 181))
        ask = dict(channel="main", source="catalog", query="먼 바다")
        page = await self.call("host-a", "radio_search", **ask, compare_with="강가")
        self.assertNotIn("timed_notice", page)
        self.assertEqual(page["programme_end"], after)
        self.assertEqual(page["tracks"][0]["handover_margin_seconds"], -40)
        other = page["comparison"]["tracks"][0]
        self.assertEqual((other["id"], other["handover_margin_seconds"]), (short["id"], 35))
        self.assertFalse(self.store.next_queued("main"))
        await self.air.speak(actor="host-a", channel="main", text="여울의 강가입니다. {song}.",
                             track_id=short["id"], consent=True)
        reserved = await self.call("host-a", "radio_search", **ask)
        self.assertNotIn("programme_end", reserved)
        self.assertNotIn("handover_margin_seconds", reserved["tracks"][0])

    async def test_the_playing_song_can_reach_the_programme_end_during_the_last_provider_check(self):
        end, _ = await self.last_track(0)
        ask = dict(channel="main", source="catalog", query="먼 바다")
        last = await self.call("host-a", "radio_search", **ask)
        self.assertEqual(last["programme_end"]["seconds_after_track"], 0)
        self.assertEqual(last["tracks"][0]["handover_margin_seconds"], -self.sea["seconds"])

        async def change_slot(*_args, **_kwargs):
            self.now = end
            await self.air.tick()

        with patch("song_search._can_cross_link", return_value=True), patch(
                "song_search._cross_link_top", side_effect=change_slot):
            result = await self.call("host-a", "radio_search", **ask)
        self.assertNotIn("programme_end", result)
        self.assertNotIn("handover_margin_seconds", result["tracks"][0])

    async def test_request_during_the_last_provider_check_suppresses_timing(self):
        await self.before_campaign(200)

        async def on_lookup(*_args, **_kwargs):
            seed_request(self.store, channel="main", listener_name="L", query_text="신청", now=self.now)

        with patch("song_search._can_cross_link", return_value=True), patch(
                "song_search._cross_link_top", side_effect=on_lookup):
            found = await self.call("host-a", "radio_search", channel="main", source="catalog", query="강가")
        self.assertEqual(self.store.count_pending_requests("main"), 1)
        self.assertNotIn("timed_notice", found)
        self.assertNotIn("programme_end", found)
        self.assertNotIn("notice_margin_seconds", found["tracks"][0])
        self.assertNotIn("handover_margin_seconds", found["tracks"][0])

    async def test_search_keeps_the_microphone_for_a_guest_who_has_already_been_invited(self):
        self.rewrite("[station]", "[station]\npanel_ask_timeout_seconds = 300")
        await self.before_campaign(200, guest="guest-c")
        ask, = self.store.open_panel_asks(channel="main")
        self.assertTrue(self.air.question_live(ask, self.now))
        found = await self.call("host-a", "radio_search", channel="main", source="catalog",
                                query="강가", compare_with="먼 바다")
        self.assertNotIn("timed_notice", found)
        for page in (found, found["comparison"]):
            self.assertNotIn("notice_margin_seconds", page["tracks"][0])
            self.assertNotIn("handover_margin_seconds", page["tracks"][0])
        self.assertTrue(self.air.question_live(self.store.get_panel_ask(ask["id"]), self.now))

    async def test_search_drops_the_time_when_a_new_line_is_in_review(self):
        await self.before_campaign(183)
        fields = dict(channel="main", query="강가", source="catalog")
        first = await self.call("host-a", "radio_search", **fields)
        self.assertEqual(first["tracks"][0]["notice_margin_seconds"], 0)
        await self.air.speak(actor="host-a", channel="main", text="여기서 한 번 멈춰 볼게요.",
                             delivery="scripted", consent=True)
        pending = await self.call("host-a", "radio_search", **fields)
        self.assertNotIn("timed_notice", pending)
        self.assertNotIn("programme_end", pending)
        self.assertNotIn("notice_margin_seconds", pending["tracks"][0])

    async def test_notice_window_already_open_at_song_end_leaves_no_room_for_another_song(self):
        booked, _ = await self.before_campaign(-10)
        status = await self.call("host-a", "radio_status", channel="main", discussion=True)
        cue = status["channel"]["next_break"]["timed_notice"]
        self.assertEqual((cue["opens_at"], cue["seconds_after_track"]), (booked, 0))
        self.assertEqual(self.store.current_segment()["ends_at"], booked + 10)
        spot = await self.boundary()
        self.assertEqual((spot["audio_file"], spot["started_at"]), ("spot-1630.mp3", booked + 10))

    async def later_conversation(self):
        booked, _ = await self.before_campaign(-10)
        self.air.prepare_panel = True
        intro = await self.air.speak(actor="host-a", channel="main", text="이어서 듣습니다. {song}.",
                                     consent=True, track_id=self.page["id"])
        turn = await self.air.speak(actor="host-a", channel="main", text="저는 막차보다 첫차가 더 떠올라요.",
                                    consent=True, ask_guest="guest-c")
        self.assertEqual(self.store.count_open_panel_asks("main"), 1)
        self.assertIsNone(self.store.get_segment(turn["voice_segment"]["id"])["started_at"])
        self.assertEqual(self.store.next_queued("main")["id"], intro["voice_segment"]["id"])
        return booked, intro, turn

    async def test_a_later_private_invitation_does_not_delay_a_campaign_behind_an_unrelated_song(self):
        booked, intro, turn = await self.later_conversation()
        spot = await self.boundary()
        self.assertEqual((spot["audio_file"], spot["started_at"]), ("spot-1630.mp3", booked + 10))
        self.assertEqual(self.store.next_queued("main")["id"], intro["voice_segment"]["id"])
        answer = await self.air.panel_reply(actor="guest-c", ask_id=turn["panel_ask"]["ask_id"],
                                            decision="accept", text="늦게 퇴근하는 사람에게는 같지요.", consent=True)
        for segment in (intro["voice_segment"], intro["track_segment"], turn["voice_segment"], answer["segment"]):
            self.assertEqual((await self.boundary())["id"], segment["id"])

    async def test_pending_listener_still_takes_priority_over_a_booking_before_a_private_turn(self):
        _, intro, _ = await self.later_conversation()
        self.now = self.store.current_segment()["ends_at"] - 1
        seed_request(self.store, channel="main", listener_name="L", query_text="신청", now=self.now)
        self.assertEqual((await self.boundary())["id"], intro["voice_segment"]["id"])
        self.assertEqual(self.store.count_pending_requests("main"), 1)

    async def test_an_invitation_aired_with_the_current_song_still_holds_the_floor(self):
        # Leave the guest a real turn after the six-second line and 221-second song.
        self.rewrite("[station]", "[station]\npanel_ask_timeout_seconds = 300")
        await self.before_campaign(-10, guest="guest-c")
        self.air.prepare_panel = True
        intro = await self.air.speak(actor="host-a", channel="main", text="이어서 듣습니다. {song}.",
                                     consent=True, track_id=self.page["id"])
        ask, = self.store.open_panel_asks(channel="main")
        self.assertTrue(self.air.question_live(ask, self.now))
        self.assertEqual((await self.boundary())["id"], intro["voice_segment"]["id"])
        self.assertTrue(self.air.question_live(self.store.get_panel_ask(ask["id"]), self.now))

    async def test_the_host_sees_no_notice_room_when_the_listener_has_priority(self):
        await self.before_campaign(200)

        async def moment():
            info = await self.call("host-a", "radio_status", channel="main")
            return info["channel"]["next_break"]

        self.assertIn("timed_notice", await moment())
        seed_request(self.store, channel="main", listener_name="L", query_text="신청", now=self.now)
        held = await moment()
        self.assertTrue(held["request_holds_fill"])
        self.assertNotIn("timed_notice", held)
        self.assertEqual(self.store.count_pending_requests("main"), 1)

    async def test_an_unavailable_booking_is_not_a_deadline_for_the_presenter(self):
        await self.before_campaign(200)
        (self.store.audio_dir / "spot-1630.mp3").unlink()
        status = await self.call("host-a", "radio_status", channel="main", discussion=True)
        self.assertNotIn("timed_notice", status["channel"]["next_break"])

    async def test_a_campaign_with_its_own_minute_still_gives_the_presenter_a_cut(self):
        booked, _ = await self.before_campaign(200)
        self.rewrite("timed_minutes = [0, 30]\n", "")
        self.assertFalse(self.config.station.timed_minutes)
        view = await self.call("host-a", "radio_status", channel="main", discussion=True)
        self.assertEqual(view["channel"]["next_break"]["timed_notice"],
                         {"opens_at": booked, "seconds_after_track": 200})

    async def test_an_ad_that_becomes_playable_partway_through_its_window_keeps_its_original_minute(self):
        booked, _ = await self.before_campaign(200, last_delay=30)
        view = await self.call("host-a", "radio_status", channel="main", discussion=True)
        self.assertEqual(view["channel"]["next_break"]["timed_notice"],
                         {"opens_at": booked, "seconds_after_track": 200})
        self.now = booked + 30
        await self.air.tick()
        self.assertEqual(self.store.current_segment()["audio_file"], "spot-1630.mp3")

    async def test_a_repeat_limit_that_leaves_no_time_to_finish_the_ad_suppresses_the_hint(self):
        await self.before_campaign(200, last_delay=53)
        view = await self.call("host-a", "radio_status", channel="main", discussion=True)
        self.assertNotIn("timed_notice", view["channel"]["next_break"])

    async def test_measured_introduction_moves_to_the_next_choice_without_waiting_for_the_cut(self):
        # The first song alone fits. Its recorded introduction makes the pair too long.
        booked, short = await self.before_campaign(224)
        intro = await self.boundary()
        self.assertEqual(intro["started_at"], booked - 224)
        self.assertEqual((await self.boundary())["track_id"], short["id"])

    async def test_the_first_choice_keeps_its_place_when_the_whole_pair_fits(self):
        await self.before_campaign(230)
        await self.boundary()
        self.assertEqual((await self.boundary())["track_id"], self.sea["id"])

    async def test_older_scripts_for_a_returning_song_do_not_spend_the_next_cut(self):
        booked, short = await self.before_campaign(224, repeat=True, delay=60)
        introduced = [words for speaker, words in self.voice.calls if speaker == "station"]
        self.assertEqual(len(introduced), 2)
        self.assertIn(self.sea["title"], introduced[0])
        self.assertIn(short["title"], introduced[1])
        self.assertEqual((await self.boundary())["started_at"], booked - 224)
        self.assertEqual((await self.boundary())["track_id"], short["id"])

    async def test_an_overrun_waits_for_more_room_without_repeating_the_introduction(self):
        _, short = await self.before_campaign(184)
        for _ in range(3):
            self.now += 5
            await self.prepare()
        self.assertIsNone(self.air.reserve.hint(self.air, "main", self.now))
        self.assertEqual(sum(speaker == "station" for speaker, _ in self.voice.calls), 1)
        self.reel()  # The fixed-time campaign is no longer booked.
        await self.choose(short)
        self.now += 5
        await self.prepare()
        await self.boundary()
        self.assertEqual((await self.boundary())["track_id"], short["id"])

    async def test_an_introduction_kept_from_the_last_show_gives_way_to_the_next_shows_list(self):
        self.rewrite("  start_hour = 0\n  end_hour = 24\n", "  start_hour = 0\n  end_hour = 17\n")
        self.rewrite('[[channels]]\nid = "cinema"', '''  [[channels.shows]]
  start_hour = 17
  end_hour = 24
  title = "Evening Main"
  host = "host-a"
  concept = "One band's second album"

[[channels]]
id = "cinema"''')
        await self.introduce(self.sea, self.train)
        await self.next_day()
        await self.choose(self.sea)
        await self.gap()
        kept = self.air.reserve.prepared["main"]
        self.assertEqual(kept.recording.track_id, self.sea["id"])

        self.now = self.show_at(self.now + 3600) + 60
        await self.air.tick()
        main = self.config.station.channel("main")
        for _ in range(MOST_CUTS):
            if opening := self.air.reserve._opening(self.air, main, self.now):
                break
            await self.boundary()
        self.assertNotEqual(opening.programme, kept.window.programme)
        self.assertIsNotNone(self.air.reserve._reopen(self.air, main, kept, opening, self.now))
        await self.choose(self.train)
        opening = self.air.reserve._opening(self.air, main, self.now)
        self.assertIsNone(self.air.reserve._reopen(self.air, main, kept, opening, self.now))
        self.assertEqual(await self.fill(), self.train["id"])

    async def test_a_new_list_retires_an_introduction_that_is_still_waiting(self):
        await self.introduce(self.sea, self.train)
        await self.next_day()
        await self.choose(self.sea)
        await self.gap()
        self.assertEqual(self.air.reserve.prepared["main"].recording.track_id, self.sea["id"])
        await self.choose(self.train)
        self.assertEqual(await self.fill(), self.train["id"])

    async def test_the_team_reads_the_list_and_listeners_do_not(self):
        await self.choose(self.sea, self.new)
        for actor in ("host-a", "guest-c", "editor"):
            show = (await self.call(actor, "radio_status", channel="main"))["channel"]["show"]
            self.assertEqual([song["title"] for song in show["song_list"]], ["먼 바다", "처음 듣는 노래"])
            self.assertEqual(show["song_list"][0]["chosen_by"], "editor")
        self.assertNotIn("북소리", str(self.air.public_on_air("main")))
        self.assertNotIn("song_list", str(await self.call("host-b", "radio_status", channel="cinema")))

        await self.choose(self.new, actor="host-a")
        await self.choose()
        self.assertNotIn("song_list", (await self.call("host-a", "radio_status", channel="main"))["channel"]["show"])

    async def test_a_presenter_cannot_erase_an_editors_later_choices(self):
        slot = {"channel": "main", "slot_start": self.show_at(self.now)}

        async def read():
            return await self.call("host-a", "radio_newsroom", action="brief", **slot)

        async def replace(revision, songs, *, refused=False):
            return await self.call("host-a", "radio_newsroom", action="choose_songs", **slot,
                                   brief_revision=revision, songs=songs, refused=refused)

        empty = await read()
        await self.choose(self.sea, self.train)
        old = await read()
        await self.choose(self.train, self.sea)
        for earlier in (empty, old):
            error = await replace(earlier["brief_revision"], [], refused=True)
            self.assertEqual(error["code"], "stale_brief")
        live = await read()
        self.assertEqual([item["track_id"] for item in live["song_list"]], [self.train["id"], self.sea["id"]])
        songs = [{"track_id": item["track_id"], "reason": item["reason"]} for item in live["song_list"]]
        await replace(live["brief_revision"], songs)
        adopted = await read()
        self.assertTrue(all(item["chosen_by"] == "host-a" for item in adopted["song_list"]))
        await replace(live["brief_revision"], [], refused=True)
        songs[0]["reason"] = "두 번째 후렴부터 들리는 기타"
        await replace(adopted["brief_revision"], songs)
        await replace(adopted["brief_revision"], [], refused=True)
        kept = await read()
        self.assertEqual(kept["song_list"][0]["reason"], songs[0]["reason"])
        await replace(kept["brief_revision"], [])
        self.assertNotIn("song_list", await read())

    async def test_playback_changes_do_not_cancel_an_edit_in_progress(self):
        self.configure()
        await self.prepare()
        await self.choose(self.sea)
        slot = {"channel": "main", "slot_start": self.show_at(self.now)}
        before = await self.call("editor", "radio_newsroom", action="brief", **slot)
        self.assertFalse(before["song_list"][0]["plays_without_a_presenter"])
        await self.introduce(self.sea)
        current = await self.call("editor", "radio_newsroom", action="brief", **slot)
        self.assertTrue(current["song_list"][0]["plays_without_a_presenter"])
        await self.call("editor", "radio_newsroom", action="choose_songs", **slot,
                        brief_revision=before["brief_revision"], songs=[])

    async def test_a_refused_list_leaves_the_last_one(self):
        await self.choose(self.sea)
        unknown = {"id": "ZZZZZZZZZZZ", "title": "모르는 곡"}
        self.assertIn("ZZZZZZZZZZZ", str(await self.choose(self.train, unknown, refused=True)))
        self.assertIn("once", str(await self.choose(self.train, self.train, refused=True)))
        await self.choose(self.train, actor="guest-c", refused=True)
        slot = {"channel": "main", "slot_start": self.show_at(self.now)}
        await self.call("editor", "radio_newsroom", refused=True, action="choose_songs", brief_revision="0" * 64,
                        songs=[], **slot)
        await self.call("editor", "radio_newsroom", refused=True, action="list", channel="main", songs=[])
        brief = await self.call("editor", "radio_newsroom", action="brief", **slot)
        self.assertEqual([song["track_id"] for song in brief["song_list"]], [self.sea["id"]])

    async def test_reading_the_private_catalogue_never_enqueues_a_lookup(self):
        # No queue, playout, show lists or search requests at this station.
        # Exercise the published process with its real clock and an empty shelf.
        records = RadioStore(self.home / "empty-state")
        self.addCleanup(records.close)
        track = records.upsert_track(track_id="DEFGHIJKLMN", source=TrackSource.YOUTUBE,
                                     artist="새벽", title="처음 듣는 노래", seconds=221, isrc=ISRC)
        directory = self.home / "empty-notes"
        for mode in (0o755, 0o750):
            directory.mkdir(exist_ok=True)
            directory.chmod(mode)
            cards = SongCards("masc-addon-worker", records.state_dir, directory, "ko-KR")
            try:
                cards.start()
                self.assertEqual(await cards.card(track["id"], whole=True), {
                    "track_id": track["id"], "artist": track["artist"], "title": track["title"],
                    "state": "not_looked_up",
                })
                self.assertEqual(await cards.recent("main"), [])
                self.assertIsNone(await cards.card("ZZZZZZZZZZZ"))
                self.assertEqual((directory / "song-notes.sqlite3").stat().st_mode & 0o777, 0o600)
                self.assertEqual(directory.stat().st_mode & 0o777, mode)
            finally:
                await cards.close()

    async def test_the_researcher_restarts_without_a_search_and_never_replays_a_lost_request(self):
        # This station has no tracks to fetch, even after the researcher reopens the queue.
        records = RadioStore(self.home / "silent-station")
        self.addCleanup(records.close)
        directory = self.home / "silent-notes"
        directory.mkdir(mode=0o700)
        cards = SongCards("masc-addon-worker", records.state_dir, directory, "ko-KR")
        self.addAsyncCleanup(cards.close)
        greeted = asyncio.Queue()
        accepts = cards._same_names

        def observe(line):
            if not accepts(line):
                return False
            greeted.put_nowait(cards._launching)
            return True

        async def lose_reply(process, line):
            await exchange_line(process, line)
            process.kill()
            await process.wait()
            return b""

        async with asyncio.timeout(20):
            with patch.object(cards, "_same_names", observe):
                cards.start(restart_after=0.05)
                first = await greeted.get()
                first.kill()
                await first.wait()
                second = await greeted.get()
                self.assertIsNot(second, first)
                self.assertIs(cards._process, second)
                # Now the exchange and the supervisor both observe the same exit.
                with patch("stdio_decider.exchange_line", side_effect=lose_reply) as send:
                    with self.assertRaises(NotesUnavailable):
                        await cards.recent("main")
                    third = await greeted.get()
                    send.assert_awaited_once()
                self.assertIsNot(third, second)
                self.assertEqual(await cards.recent("main"), [])
                self.assertIs(cards._process, third)
                await cards.close()
                self.assertIsNotNone(third.returncode)
                self.assertFalse(cards.running)
                self.assertTrue(cards._supervisor.done())
                self.assertTrue(greeted.empty())

    async def test_shutdown_interrupts_a_pending_restart_after_incomplete_startup(self):
        # A missing catalogue makes the real researcher exit before its greeting.
        cards = SongCards("masc-addon-worker", self.home / "no-catalogue", self.home, "ko-KR")
        self.addAsyncCleanup(cards.close)
        waiting = asyncio.Event()
        stopped = cards._shutdown.wait

        async def observe_wait():
            waiting.set()
            await stopped()

        async with asyncio.timeout(10):
            with (patch.object(cards._shutdown, "wait", observe_wait),
                  patch("asyncio.create_subprocess_exec", wraps=asyncio.create_subprocess_exec) as launch):
                cards.start(restart_after=60.0)  # Longer than the test, unless shutdown wakes it.
                await waiting.wait()
                for channel in ("main", "cinema"):
                    with self.assertRaises(NotesUnavailable):
                        await cards.recent(channel)
                await cards.look_for([])
                await cards.close()
                launch.assert_awaited_once()

    async def test_notes_are_collected_for_the_list_until_its_show_ends(self):
        clock = self.now
        cards = StationCards(self.store.state_dir, self.home, lambda: clock)
        self.addAsyncCleanup(cards.close)
        self.assertEqual((await cards.card(self.new["id"]))["state"], "not_looked_up")
        await self.choose(self.new)
        self.assertEqual((await cards.card(self.new["id"]))["state"], "looking_up")
        _, _, end = self.config.station.channel("main").current_show(self.now, self.config.station.tz())
        clock = end - 1
        self.assertEqual((await cards.card(self.new["id"]))["state"], "looking_up")
        clock = end
        self.assertEqual((await cards.card(self.new["id"]))["state"], "not_looked_up")


class ClosingIntroduction(desk.ScriptDeskCase):
    async def introduction(self, *, room=86.346, requested=False):
        self.next_song_policy()
        self.track = self.store.upsert_track(track_id=self.track["id"], source=TrackSource.YOUTUBE,
                                            artist="하늘", title="먼 바다", seconds=140)
        end = reserve._kst_ts(23, 59) + 60
        self.now = end - room - self.track["seconds"] - 6
        ref = await self.draft(text="바다에서 온 편지입니다. {song}.",
                               **({"request_id": self.request()} if requested else {}))
        await self.review(desk.EDITOR, **ref, decision="approve")
        await self.air.tick()
        intro = self.store.current_segment()
        self.assertEqual(intro["kind"], SegmentKind.VOICE)
        self.assertEqual(self.store.next_queued("main")["track_id"], self.track["id"])
        return end, intro

    async def test_only_the_host_can_plan_one_last_thought_while_introducing_a_reserved_song(self):
        end, intro = await self.introduction()
        self.now = intro["ends_at"] - 1
        estimate = {"ends_at": end, "seconds_after_track": 86}
        full = await self.call("host-a", "radio_status", channel="main")
        cue = full["my_active_shift"]["next_break"]
        self.assertEqual(cue["after_introduction"], estimate)
        self.assertEqual((await self.story_break(discussion=True))["after_introduction"], estimate)
        self.assertTrue(cue["song_reserved"])
        self.assertNotIn("programme_end", cue)
        for other in (None, "host-b", "guest-c"):
            self.assertNotIn("after_introduction", await self.story_break(other, discussion=True))
        denied = await self.call(desk.EDITOR, "radio_status", channel="main", discussion=True, rejected=True)
        self.assertEqual(denied["code"], "unauthorized_participant")
        self.assertNotIn("after_introduction", await self.story_break(queue_offset=1))
        public = self.air.public_on_air("main")
        self.assertEqual(public["up_next"][0]["id"], self.store.next_queued("main")["id"])
        self.assertNotIn("after_introduction", str(public))
        picks = await self.call("host-a", "radio_search", channel="main", source="catalog", query="아침")
        self.assertNotIn("after_introduction", picks)
        self.assertNotIn("handover_margin_seconds", picks["tracks"][0])
        other = await self.call("host-a", "radio_speak", rejected=True,
                                **{**self.speech, "track_id": picks["tracks"][0]["id"]})
        self.assertEqual(other["code"], "next_song_reserved")
        # A delayed song start consumes more time than the one tick in the estimate.
        self.now = intro["ends_at"] + .6
        await self.air.tick()
        song = self.store.current_segment()
        self.assertEqual(song["track_id"], self.track["id"])
        actual = await self.story_break(discussion=True)
        self.assertNotIn("after_introduction", actual)
        self.assertEqual(actual["programme_end"], {"ends_at": end, "seconds_after_track": 85})
        last = await self.draft(text="그 봉투에 남은 소금기가 제일 늦게 마르더라고요.", track_id=None)
        approved = await self.review(desk.EDITOR, **last, decision="approve")
        line = await self.next_daily_item()
        self.assertEqual((line["id"], line["started_at"]), (approved["voice_segment_id"], song["ends_at"]))
        self.assertLess(line["ends_at"], end)
        await self.next_daily_item()
        self.assertEqual(self.store.get_segment(line["id"])["status"], "finished")

    async def test_a_request_takes_priority_even_after_the_estimate(self):
        await self.introduction()
        self.assertIn("after_introduction", await self.story_break())
        self.request()
        cue = await self.story_break()
        self.assertTrue(cue["request_holds_fill"])
        self.assertNotIn("after_introduction", cue)

    async def test_the_estimate_excludes_a_listeners_song(self):
        await self.introduction(requested=True)
        self.assertNotIn("after_introduction", await self.story_break())

    async def test_a_song_outside_the_closing_window_gets_no_estimate(self):
        await self.introduction(room=110)
        self.assertNotIn("after_introduction", await self.story_break())

    async def test_the_whole_recording_and_the_transition_must_fit(self):
        await self.introduction(room=.1)
        self.assertNotIn("after_introduction", await self.story_break())

    async def test_the_only_song_in_the_queue_must_still_belong_to_the_introduction(self):
        _, intro = await self.introduction()
        self.assertIn("after_introduction", await self.story_break())
        self.store.db.execute("DELETE FROM track_intros WHERE intro_segment_id=?", (intro["id"],))
        self.assertTrue((await self.story_break())["song_reserved"])
        self.assertNotIn("after_introduction", await self.story_break())

    async def test_the_next_script_or_a_new_queue_retires_the_estimate(self):
        await self.introduction()
        with patch.object(self.air, "stage_active_fn", return_value=True):
            self.assertNotIn("after_introduction", await self.story_break())
        self.assertIn("after_introduction", await self.story_break())
        last = await self.draft(text="이름만 남은 편지를 한 통 더 찾았어요.", track_id=None)
        self.assertNotIn("after_introduction", await self.story_break())
        await self.review(desk.EDITOR, **last, decision="approve")
        self.assertEqual(len(self.store.queued_segments()), 2)
        self.assertNotIn("after_introduction", await self.story_break())


class DiscussionTiming(desk.ScriptDeskCase):
    async def song_before_notice(self, room):
        at = reserve._kst_ts(16, 30)
        self.now = at - room - self.track["seconds"] - 6
        clip = StationClip("Campaign", "Interview", "spot-1630.mp3", 15, None,
                           Rotation("campaign", minute=30, start=at, end=at + 480, channels=("main",)))
        other = StationClip("Theme", "Intro", "station-theme.mp3", 37, 6,
                            Rotation("original", channels=("cinema",)), "a" * 64)
        for item in (clip, other):
            (self.store.audio_dir / item.filename).write_bytes(b"ID3" + bytes(512))
        self.air.breaks = StationBreaks(self.store.audio_dir, [clip, other])
        self.cfg.write_text(desk.STATION.replace(
            "[station]", "[station]\ntimed_minutes = [0, 30]\none_song_ahead = true\nreview_prepared_replies = true"))
        self.cfg_live.reload_strict()
        self.air.prepare_panel = True
        self.air.wired_outputs.add("mic-host-a")
        intro = await self.draft(text="같이 들어요. {song}.")
        await self.review(desk.EDITOR, **intro, decision="approve", feedback="곡을 소개합니다.")
        await self.air.tick()
        song = await self.next_daily_item()
        self.assertEqual((song["track_id"], song["ends_at"]), (self.track["id"], at - room))
        return at

    async def conversation_before_notice(self, room):
        at = await self.song_before_notice(room)
        start = await self.draft(track_id=None, text="저는 저녁만 되면 북소리가 들려요.", ask_guest="guest-c")
        await self.review(desk.EDITOR, **start, decision="approve", feedback="패널에게 차례가 갑니다.")
        invitation, = (await self.call("guest-c", "radio_inbox"))["questions"]
        answer = await self.answer_draft(invitation, text="윗집에서 들으면 발소리 같아요.")
        reply = await self.review(desk.EDITOR, **answer, decision="approve", feedback="소리의 위치가 분명합니다.")
        self.assertNotIn("after_discussion", await self.next_discussion())
        closing = await self.draft(track_id=None, text="저는 한 층 아래서 기다려 볼게요.",
                                   thread_id=invitation["thread_id"], no_reply=True)
        self.assertNotIn("after_discussion", await self.next_discussion())
        comment = await self.review(desk.EDITOR, **closing, decision="approve", feedback="자기 생각으로 끝납니다.")
        return at, invitation, reply["voice_segment_id"], comment["voice_segment_id"]

    async def next_discussion(self, actor="host-a", **page):
        view = await self.call(actor, "radio_status", channel="main", discussion=True, **page)
        return view["channel"]["next_break"]

    async def solo_before_notice(self, room):
        at = await self.song_before_notice(room)
        start = await self.draft(track_id=None, text="손님은 맞은편 찻잔부터 데웠습니다.")
        first = await self.review(desk.EDITOR, **start, decision="approve", feedback="객잔의 장면입니다.")
        return at, first["voice_segment_id"]

    async def test_a_presenter_can_place_a_second_thought_before_the_booking(self):
        at, first = await self.solo_before_notice(61.69)
        full = await self.call("host-a", "radio_status", channel="main")
        timing = {"notice_at": at, "seconds_before_notice": 55}
        self.assertEqual(full["my_active_shift"]["next_break"]["after_solo"], timing)
        self.assertEqual((await self.next_discussion())["after_solo"], timing)
        self.assertNotIn("timed_notice", full["channel"]["next_break"])
        self.assertNotIn("programme_end", full["channel"]["next_break"])
        self.assertNotIn("after_solo", await self.next_discussion(queue_offset=1))
        for other in (None, "host-b", "guest-c"):
            self.assertNotIn("after_solo", await self.next_discussion(other))
        more = await self.draft(track_id=None, text="맞은편에 선 사람은 여전히 앉지 못합니다.")
        self.assertNotIn("after_solo", await self.next_discussion())
        second = await self.review(desk.EDITOR, **more, decision="approve", feedback="남은 장면입니다.")
        self.assertNotIn("after_solo", await self.next_discussion())
        self.assertEqual((await self.next_daily_item())["id"], first)
        last = await self.next_daily_item()
        self.assertEqual(last["id"], second["voice_segment_id"])
        self.assertLess(last["ends_at"], at)
        self.now = at
        await self.air.tick()
        self.assertEqual(self.store.current_segment("main")["title"], "Campaign")

    async def test_actual_solo_cut_replaces_the_estimate_for_the_host_and_both_search_columns(self):
        at, first = await self.solo_before_notice(61.1)
        self.assertEqual((await self.next_discussion())["after_solo"]["seconds_before_notice"], 54)
        self.store.upsert_track(track_id="KJIHGFEDCBA", source=TrackSource.YOUTUBE,
                                artist="여울", title="강가", seconds=48)
        search = dict(channel="main", source="catalog", query="먼 바다", compare_with="강가")
        self.assertNotIn("after_solo", await self.call("host-a", "radio_search", **search))
        self.assertEqual((await self.next_daily_item())["id"], first)
        self.now += 1.4
        actual = {"notice_at": at, "seconds_before_notice": 55}
        self.assertEqual((await self.next_discussion())["after_solo"], actual)
        self.assertNotIn("after_solo", await self.next_discussion(queue_offset=1))
        full = await self.call("host-a", "radio_status", channel="main")
        self.assertEqual(full["my_active_shift"]["next_break"]["after_solo"], actual)
        page = await self.call("host-a", "radio_search", **search)
        self.assertEqual(page["after_solo"], actual)
        self.assertEqual(page["tracks"][0]["notice_margin_seconds"], -126)
        self.assertEqual(page["comparison"]["tracks"][0]["notice_margin_seconds"], 7)
        self.assertNotIn("timed_notice", page)
        self.assertNotIn("handover_margin_seconds", page["tracks"][0])
        self.assertNotIn("after_solo", str(self.air.public_on_air("main")))
        for other in ("guest-c", "host-b"):
            self.assertNotIn("after_solo", await self.next_discussion(other))
            elsewhere = await self.call(other, "radio_search", **search)
            self.assertNotIn("notice_margin_seconds", elsewhere["tracks"][0])
        self.assertFalse(self.store.next_queued("main"))
        seed_request(self.store, channel="main", listener_name="Lee", query_text="신청", now=self.now)
        self.assertNotIn("after_solo", await self.next_discussion())
        self.assertNotIn("after_solo", await self.call("host-a", "radio_search", **search))

    async def test_playing_solo_shows_zero_when_due_and_stops_advising_during_review(self):
        at, first = await self.solo_before_notice(4)
        line = await self.next_daily_item()
        self.assertEqual(line["id"], first)
        self.assertGreater(line["ends_at"], at)
        self.assertEqual((await self.next_discussion())["after_solo"],
                         {"notice_at": at, "seconds_before_notice": 0})
        await self.draft(track_id=None, text="늦은 편지에 대해 한 가지 더 떠올랐어요.")
        self.assertNotIn("after_solo", await self.next_discussion())
        self.assertEqual((await self.next_daily_item())["title"], "Campaign")

    async def test_solo_timing_cannot_extend_the_window_or_displace_a_listener(self):
        at, first = await self.solo_before_notice(6.1)
        self.assertEqual((await self.next_discussion())["after_solo"],
                         {"notice_at": at, "seconds_before_notice": 0})
        audio = self.store.audio_dir / self.store.get_segment(first)["audio_file"]
        sound = audio.read_bytes()
        audio.unlink()
        self.assertNotIn("after_solo", await self.next_discussion())
        audio.write_bytes(sound)
        self.assertIn("after_solo", await self.next_discussion())
        seed_request(self.store, channel="main", listener_name="Lee", query_text="신청", now=self.now)
        self.assertNotIn("after_solo", await self.next_discussion())
        self.assertEqual(self.store.count_pending_requests("main"), 1)

    async def test_presenter_can_budget_an_extra_line_after_the_recorded_conversation(self):
        at, _, reply, comment = await self.conversation_before_notice(124.5)
        status = await self.next_discussion()
        self.assertTrue(status["script_ready"])
        self.assertNotIn("timed_notice", status)
        # Three six-second voices and a .2 s allowance at each cut.
        self.assertEqual(status["after_discussion"], {"notice_at": at, "seconds_before_notice": 105})
        found = await self.call("host-a", "radio_search", channel="main", source="catalog", query=self.track["title"])
        self.assertNotIn("timed_notice", found)
        self.assertNotIn("after_discussion", found)
        self.assertNotIn("programme_end", found)
        self.assertNotIn("notice_margin_seconds", found["tracks"][0])
        for caller in (None, "guest-c", "host-b"):
            self.assertNotIn("after_discussion", await self.next_discussion(caller))
        # A script review grant does not add the reviewer to this station's roster.
        denied = await self.call(desk.EDITOR, "radio_status", channel="main", discussion=True, rejected=True)
        self.assertEqual(denied["code"], "unauthorized_participant")
        self.assertNotIn("after_discussion", await self.next_discussion(queue_offset=1))
        lead = await self.draft(track_id=None, text="한 층 내려가니 북소리 대신 문 닫는 소리가 남았어요.")
        self.assertNotIn("after_discussion", await self.next_discussion())
        extra = await self.review(desk.EDITOR, **lead, decision="approve", feedback="새 장면으로 넘어갑니다.")
        self.assertNotIn("after_discussion", await self.next_discussion())
        played = [await self.next_daily_item() for _ in range(4)]
        self.assertEqual([s["speaker"] for s in played], ["host-a", "guest-c", "host-a", "host-a"])
        self.assertEqual([s["id"] for s in played[1:]], [reply, comment, extra["voice_segment_id"]])
        self.assertLess(played[-1]["ends_at"], at)

    async def test_notice_reached_during_the_exchange_gives_zero_and_withdrawal_cancels_the_hint(self):
        at, invitation, _, _ = await self.conversation_before_notice(15)
        self.assertEqual((await self.next_discussion())["after_discussion"],
                         {"notice_at": at, "seconds_before_notice": 0})
        await self.call("guest-c", "radio_panel_withdraw", ask_id=invitation["ask_id"])
        self.assertNotIn("after_discussion", await self.next_discussion())

    async def test_after_discussion_rechecks_the_recording_and_the_listener_hold(self):
        _, _, _, comment = await self.conversation_before_notice(124.5)
        self.assertIn("after_discussion", await self.next_discussion())
        path = self.store.audio_dir / self.store.get_segment(comment)["audio_file"]
        audio = path.read_bytes()
        path.unlink()
        self.assertNotIn("after_discussion", await self.next_discussion())
        path.write_bytes(audio)
        self.assertIn("after_discussion", await self.next_discussion())
        seed_request(self.store, channel="main", listener_name="Lee", query_text="신청", now=self.now)
        host = await self.next_discussion()
        self.assertTrue(host["request_holds_fill"])
        self.assertNotIn("after_discussion", host)
        self.assertEqual(self.store.count_pending_requests("main"), 1)


if __name__ == "__main__":
    unittest.main()
