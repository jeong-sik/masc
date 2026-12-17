"""One station notice at each booked minute. Songs cover a quiet presenter in between."""
from datetime import datetime
from pathlib import Path
import sys
import unittest

sys.path.insert(0, str(Path(__file__).resolve().parent))
from test_radio_addon import MULTI_CHANNEL_TOML, _kst_ts
import test_radio_reserve
from models import SegmentKind
from station_breaks import Rotation, StationBreaks, StationClip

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
            current = self.store.current_segment()
            if current and current["id"] != last:
                last = current["id"]
                started.append(current)
        return started

    def minutes(self, segments):
        tz = self.config.station.tz()
        return [datetime.fromtimestamp(s["started_at"], tz).strftime("%H:%M") for s in segments]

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


if __name__ == "__main__":
    unittest.main()
