"""A booked ad airs on its minute: a presenter's song ends there, or waits for the ad (RFC #60381 §3.6)."""

from __future__ import annotations

import asyncio
import json
import shutil
import time
import unittest

from radio_fixture import _kst_ts
from radio_broadcast_case import BroadcastCase
from clock_decider import Child, Decider
from clock_shadow import ClockShadow
from models import SONG_LEAST_SECONDS, SegmentKind
from station_breaks import Rotation, StationBreaks, StationClip

MINUTE = int(_kst_ts(16, 30))
INTRO_SECONDS = 6
SONG_SECONDS = 185
AD_SECONDS = 9
# A loaded CI machine may take longer than the clock tick the station allows.
PATIENCE_SECONDS = 30


class PatientDecider(Decider):
    def ask(self, request, timeout):
        return super().ask(request, PATIENCE_SECONDS)

    def ask_song(self, question, timeout):
        return super().ask_song(question, PATIENCE_SECONDS)


@unittest.skipUnless(shutil.which("masc-radio-decide"), "masc-radio-decide is not on PATH, and nothing else answers")
class SongEndings(BroadcastCase):
    async def asyncSetUp(self):
        await super().asyncSetUp()
        decider = PatientDecider(shutil.which("masc-radio-decide"), greeting_timeout=PATIENCE_SECONDS)
        self.air.decider = decider
        self.air.shadow = ClockShadow(decider, self.root)
        until = time.monotonic() + PATIENCE_SECONDS
        while not isinstance(state := decider.ready(), Child):
            self.assertLess(time.monotonic(), until, state)
            await asyncio.sleep(0.05)

    def _book_ads(self, *names):
        """Ads of one minute, so that a second one could air if the first did not count."""
        ads = [StationClip(name, "Sponsor", f"station-{name}.mp3", AD_SECONDS, None,
                           Rotation("ad", start=MINUTE - 3600, end=MINUTE + 3600, minute=30)) for name in names]
        for ad in ads:
            (self.store.audio_dir / ad.filename).write_bytes(b"ID3EXAMPLE")
        self.air.breaks = StationBreaks(self.store.audio_dir, ads)

    async def _prepare(self, seconds_before, **line):
        """The song before this one is ending `seconds_before` the minute, with the next introduction queued."""
        self.now = MINUTE - seconds_before - SONG_SECONDS
        programme = self.air._programme_key(self.config.station.channel("main"), self.now)
        earlier = self.store.enqueue_segment(
            channel="main", kind=SegmentKind.TRACK, duration=SONG_SECONDS, speaker="host-a", title="앞 곡",
            track_id=self.track["id"], programme_key=programme, now=self.now)
        self.store.start_segment(earlier["id"], self.now)
        await self.air.speak(actor="host-a", text="다음 곡 들려 드릴게요.", consent=True, track_id=self.track["id"], **line)
        self.assertEqual(self.store.current_segment("main")["id"], earlier["id"])
        self.now = MINUTE - seconds_before

    async def _introduce(self, seconds_before, **line):
        await self._prepare(seconds_before, **line)
        await self.air.tick(self.now)

    def _request(self, at):
        return self.store.add_listener_request(channel="main", listener_name="L", query_text="한 곡 부탁해요", now=at)

    async def _aired(self, count):
        """What airs from now on, as (what, seconds from the minute, seconds on air)."""
        seen = []
        for _ in range(count):
            current = self.store.current_segment("main")
            if current is None:
                break
            what = {SegmentKind.VOICE: "intro", SegmentKind.TRACK: "song", SegmentKind.SPOT: "ad"}[current["kind"]]
            seen.append((what, round(current["started_at"] - MINUTE), round(current["ends_at"] - current["started_at"])))
            self.now = current["ends_at"]
            await self.air.tick(self.now)
        return seen

    def _choices(self):
        return [(row["python"], row["model"]) for row in map(json.loads, (self.root / "clock-shadow.jsonl").open())
                if row["channel"] == "main" and "started" in row]

    async def test_a_song_ends_on_the_minute_and_its_ad_airs_then(self):
        self._book_ads("first", "second")
        await self._introduce(120)
        self.assertEqual(await self._aired(4), [
            ("intro", -120, INTRO_SECONDS), ("song", -114, 114), ("ad", 0, AD_SECONDS)])

    async def test_an_ad_goes_first_when_its_minute_would_leave_the_song_too_short(self):
        self._book_ads("first", "second")
        start = -(INTRO_SECONDS + SONG_LEAST_SECONDS - 1)
        await self._introduce(-start)
        after = start + AD_SECONDS
        # The ad has served the minute the song plays over, so neither ad follows it.
        self.assertEqual(await self._aired(4), [
            ("ad", start, AD_SECONDS), ("intro", after, INTRO_SECONDS),
            ("song", after + INTRO_SECONDS, SONG_SECONDS)])
        slot, = self.store.db.execute("SELECT slot FROM station_plays").fetchone()
        self.assertEqual(slot, MINUTE)
        self.assertEqual(self._choices()[0], ("timed", "timed"))

    async def test_a_song_airs_whole_when_the_ad_can_no_longer_go_first(self):
        self.air.breaks = StationBreaks(self.store.audio_dir, [])
        await self._introduce(40)
        self.assertEqual(self.store.current_segment("main")["kind"], SegmentKind.VOICE)
        self._book_ads("late")
        song = -40 + INTRO_SECONDS
        self.assertEqual(await self._aired(3), [
            ("intro", -40, INTRO_SECONDS), ("song", song, SONG_SECONDS), ("ad", song + SONG_SECONDS, AD_SECONDS)])

    async def test_an_ad_airs_before_a_song_that_has_no_introduction(self):
        self._book_ads("first", "second")
        await self._introduce(120)
        intro, = await self._aired(1)
        self.assertEqual(intro, ("intro", -120, INTRO_SECONDS))
        await self.air.play_track(actor="host-a", track_id=self.track["id"])
        self.assertEqual(await self._aired(3), [
            ("song", -114, 114), ("ad", 0, AD_SECONDS), ("song", AD_SECONDS, SONG_SECONDS)])

    async def test_a_song_is_not_cut_for_an_ad_that_would_wait_for_a_listener(self):
        self._book_ads("first")
        await self._prepare(120)
        self._request(self.now)
        await self.air.tick(self.now)
        self.assertEqual(await self._aired(2), [("intro", -120, INTRO_SECONDS), ("song", -114, SONG_SECONDS)])

    async def test_a_listeners_own_song_airs_whole(self):
        self._book_ads("first")
        asked = self._request(MINUTE - 120 - SONG_SECONDS)
        await self._introduce(120, request_id=asked["id"])
        self.assertEqual(await self._aired(3), [
            ("intro", -120, INTRO_SECONDS), ("song", -114, SONG_SECONDS), ("ad", -114 + SONG_SECONDS, AD_SECONDS)])

    async def test_a_song_that_ends_before_the_minute_is_left_alone(self):
        self._book_ads("first")
        await self._introduce(300)
        self.assertEqual((await self._aired(2))[1], ("song", -300 + INTRO_SECONDS, SONG_SECONDS))

    async def test_a_station_without_an_answer_plays_the_song_whole(self):
        self._book_ads("first")
        await self.air.decider.close()
        with self.assertLogs("radio.air", "WARNING"):
            await self._introduce(120)
            aired = await self._aired(3)
        self.assertEqual(aired, [
            ("intro", -120, INTRO_SECONDS), ("song", -114, SONG_SECONDS), ("ad", -114 + SONG_SECONDS, AD_SECONDS)])


if __name__ == "__main__":
    unittest.main()
