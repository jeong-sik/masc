"""A booked ad airs on its minute: a presenter's song ends there, or waits for the ad (RFC #60381 §3.6)."""

from __future__ import annotations

import asyncio
import shutil
import time
import unittest
from dataclasses import replace

from radio_fixture import seed_request, _kst_ts
from radio_broadcast_case import BroadcastCase
from clock_decider import Child, Decider
from clock_model import Refusal, SongEnding, SongQuestion, Unanswered
from models import SONG_LEAST_SECONDS, RequestStatus, SegmentKind, TrackSource
from station_breaks import Rotation, StationBreaks, StationClip

MINUTE = int(_kst_ts(16, 30))
LINE_SECONDS = 6
SONG_SECONDS = 185
AD_SECONDS = 9
# A loaded CI machine may take longer than the clock tick the station allows.
PATIENCE_SECONDS = 30


class PatientDecider(Decider):
    def __init__(self, program):
        super().__init__(program, greeting_timeout=PATIENCE_SECONDS)
        self.exchanges: list[tuple[SongQuestion, SongEnding | Refusal | Unanswered]] = []

    def ask_song(self, question, timeout):
        answer = super().ask_song(question, PATIENCE_SECONDS)
        self.exchanges.append((question, answer))
        return answer


@unittest.skipUnless(shutil.which("masc-radio-decide"), "masc-radio-decide is not on PATH, and nothing else answers")
class SongEndings(BroadcastCase):
    async def asyncSetUp(self):
        await super().asyncSetUp()
        self.decider = PatientDecider(shutil.which("masc-radio-decide"))
        self.air.decider = self.decider
        until = time.monotonic() + PATIENCE_SECONDS
        while not isinstance(state := self.decider.ready(), Child):
            self.assertLess(time.monotonic(), until, state)
            await asyncio.sleep(0.05)

    def _book_ads(self, *names):
        """Ads of one minute, so that a second one could air if the first did not count.

        A reel needs a notice and announced music. These two are over, so only the ads can air.
        """
        self._add_breaks()
        over = [replace(clip, rotation=Rotation(clip.rotation.kind, end=MINUTE - 86400))
                for clip in (*self.air.breaks.short, *self.air.breaks.music)]
        ads = [StationClip(name, "Sponsor", f"station-{name}.mp3", AD_SECONDS, None,
                           Rotation("ad", channels=("main",), start=MINUTE - 3600, end=MINUTE + 3600,
                                    minute=30)) for name in names]
        for ad in ads:
            (self.store.audio_dir / ad.filename).write_bytes(b"ID3EXAMPLE")
        self.air.breaks = StationBreaks(self.store.audio_dir, [*over, *ads])

    async def _prepare(self, seconds_before, *, remark=None, **line):
        """The song before this one is ending `seconds_before` the minute, with the next introduction queued.

        `remark` is a line of the presenter's own before it.
        """
        self.now = MINUTE - seconds_before - SONG_SECONDS
        programme = self.air._programme_key(self.config.station.channel("main"), self.now)
        earlier = self.store.enqueue_segment(
            channel="main", kind=SegmentKind.TRACK, duration=SONG_SECONDS, speaker="host-a", title="앞 곡",
            track_id=self.track["id"], programme_key=programme, now=self.now)
        self.store.start_segment(earlier["id"], self.now)
        if remark:
            await self.air.speak(actor="host-a", text=remark, consent=True)
        await self.air.speak(actor="host-a", text="다음 곡 들려 드릴게요.", consent=True, track_id=self.track["id"], **line)
        self.assertEqual(self.store.current_segment("main")["id"], earlier["id"])
        self.now = MINUTE - seconds_before

    async def _introduce(self, seconds_before, **line):
        await self._prepare(seconds_before, **line)
        await self.air.tick(self.now)

    def _request(self, at):
        return seed_request(self.store, channel="main", listener_name="L", query_text="한 곡 부탁해요", now=at)

    async def _aired(self, count):
        """What airs from now on, as (what, seconds from the minute, seconds on air)."""
        seen = []
        for _ in range(count):
            current = self.store.current_segment("main")
            if current is None:
                break
            if current["kind"] == SegmentKind.SPOT:
                what, slot, _ = self.store.station_play(current["id"])
                self.assertEqual(slot, MINUTE)
            else:
                what = {SegmentKind.VOICE: "line", SegmentKind.TRACK: "song"}[current["kind"]]
            seen.append((what, current["started_at"] - MINUTE, current["ends_at"] - current["started_at"]))
            self.now = current["ends_at"]
            await self.air.tick(self.now)
        return seen

    def _check_introduction(self, seconds_before, expected):
        # The all-day main show closes at the next KST midnight.
        midnight = (int(_kst_ts(0, 0)) + 86400) * 1000
        question = SongQuestion(now=(MINUTE - seconds_before) * 1000, served=0, intro=LINE_SECONDS * 1000,
                                length=SONG_SECONDS * 1000, least=SONG_LEAST_SECONDS * 1000,
                                day=midnight, closing=midnight, booked=(MINUTE * 1000,))
        self.assertEqual(self.decider.exchanges, [(question, expected)])

    async def test_a_song_ends_on_the_minute_and_its_ad_airs_then(self):
        self._book_ads("first", "second")
        await self._introduce(120)
        self._check_introduction(120, SongEnding(ends_at=MINUTE * 1000, clip=None))
        self.assertEqual(await self._aired(3), [
            ("line", -120, LINE_SECONDS), ("song", -114, 114), ("ad", 0, AD_SECONDS)])

    async def test_an_ad_goes_first_when_its_minute_would_leave_the_song_too_short(self):
        self._book_ads("first", "second")
        start = -(LINE_SECONDS + SONG_LEAST_SECONDS - 1)
        await self._introduce(-start)
        self._check_introduction(-start, SongEnding(
            ends_at=(MINUTE + start + LINE_SECONDS + SONG_SECONDS) * 1000, clip=MINUTE * 1000))
        after = start + AD_SECONDS
        self.assertEqual(await self._aired(3), [
            ("ad", start, AD_SECONDS), ("line", after, LINE_SECONDS),
            ("song", after + LINE_SECONDS, SONG_SECONDS)])
        # The ad has served the minute the song played over, so neither ad follows it.
        slots = [slot for slot, in self.store.db.execute("SELECT slot FROM station_plays")]
        self.assertEqual(slots, [MINUTE])

    async def test_a_song_airs_whole_when_the_ad_can_no_longer_go_first(self):
        self._book_ads()
        await self._introduce(40)
        self.assertEqual(self.store.current_segment("main")["kind"], SegmentKind.VOICE)
        self._book_ads("late")
        song = -40 + LINE_SECONDS
        self.assertEqual(await self._aired(3), [
            ("line", -40, LINE_SECONDS), ("song", song, SONG_SECONDS), ("ad", song + SONG_SECONDS, AD_SECONDS)])

    async def test_an_ad_airs_before_a_song_that_has_no_introduction(self):
        self._book_ads("first", "second")
        await self._introduce(120)
        self.assertEqual(await self._aired(1), [("line", -120, LINE_SECONDS)])
        # Only the operator can queue one on a station with its own clips.
        song = self.store.upsert_track(track_id="LKJIHGFEDCB", source=TrackSource.YOUTUBE, artist="해변", title="물결",
                                       seconds=SONG_SECONDS)
        with self.assertRaises(ValueError):
            await self.air.play_track(actor="host-a", channel="main", track_id=song["id"])
        self.assertIsNone(self.store.next_queued("main"))
        queued = await self.air.play_track(actor=None, channel="main", track_id=song["id"])
        self.assertEqual(self.store.next_queued("main")["id"], queued["track_segment"]["id"])
        self.assertEqual(await self._aired(3), [
            ("song", -114, 114), ("ad", 0, AD_SECONDS), ("song", AD_SECONDS, SONG_SECONDS)])

    async def test_an_ad_airs_before_the_next_song_when_a_line_ran_over_its_minute(self):
        self._book_ads("first", "second")
        await self._introduce(3, remark="방금 곡은 여기까지예요.")
        over = LINE_SECONDS - 3
        self.assertEqual(await self._aired(4), [
            ("line", -3, LINE_SECONDS), ("ad", over, AD_SECONDS), ("line", over + AD_SECONDS, LINE_SECONDS),
            ("song", over + AD_SECONDS + LINE_SECONDS, SONG_SECONDS)])

    async def test_a_song_is_not_cut_for_an_ad_that_would_wait_for_a_listener(self):
        self._book_ads("first")
        await self._prepare(120)
        self._request(self.now)
        await self.air.tick(self.now)
        self.assertEqual(await self._aired(2), [("line", -120, LINE_SECONDS), ("song", -114, SONG_SECONDS)])

    async def _over_a_sounding_stage(self, seconds_before):
        self._book_ads("first")
        self.air.stage_active_fn = lambda channel, now: channel == "main"
        await self._introduce(seconds_before)
        return await self._aired(2)

    async def test_a_song_is_not_cut_for_an_ad_that_a_sounding_stage_keeps_off(self):
        self.assertEqual(await self._over_a_sounding_stage(120), [
            ("line", -120, LINE_SECONDS), ("song", -114, SONG_SECONDS)])

    async def test_no_ad_goes_first_over_a_sounding_stage(self):
        self.assertEqual(await self._over_a_sounding_stage(40), [
            ("line", -40, LINE_SECONDS), ("song", -34, SONG_SECONDS)])

    async def test_a_listeners_own_song_airs_whole(self):
        self._book_ads("first")
        asked = self._request(MINUTE - 120 - SONG_SECONDS)
        await self._introduce(120, request_id=asked["id"])
        self.assertEqual(await self._aired(3), [
            ("line", -120, LINE_SECONDS), ("song", -114, SONG_SECONDS), ("ad", -114 + SONG_SECONDS, AD_SECONDS)])
        self.assertEqual(self.decider.exchanges, [])
        request = self.store.get_listener_request(asked["id"])
        self.assertEqual(request["status"], RequestStatus.PLAYED)
        played = self.store.get_segment(request["reply_segment_id"])
        self.assertEqual((played["track_id"], played["started_at"]), (self.track["id"], MINUTE - 114))

    async def test_a_song_that_ends_before_the_minute_is_left_alone(self):
        self._book_ads("first")
        await self._introduce(300)
        self.assertEqual((await self._aired(2))[1], ("song", -300 + LINE_SECONDS, SONG_SECONDS))

    async def test_a_station_without_an_answer_plays_the_song_whole(self):
        self._book_ads("first")
        await self.decider.close()
        await self._introduce(120)
        self._check_introduction(120, Unanswered.EXITED)
        self.assertEqual(await self._aired(3), [
            ("line", -120, LINE_SECONDS), ("song", -114, SONG_SECONDS), ("ad", -114 + SONG_SECONDS, AD_SECONDS)])


if __name__ == "__main__":
    unittest.main()
