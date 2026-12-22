"""Capacity of timed radio spots over real on-air hours."""

from datetime import date, datetime, timedelta
import math
from pathlib import Path
from types import SimpleNamespace
import sys
import unittest
from zoneinfo import ZoneInfo

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "radio"))
from editorial import _preview
from models import TIMED_REST_SECONDS, TIMED_WINDOW_SECONDS
from station_breaks import Rotation, StationBreaks, StationClip, next_timed_minute, timed_slot


class TimedRotationTests(unittest.TestCase):
    seoul = ZoneInfo("Asia/Seoul")

    def clip(self, name, *, minute=0, kind="campaign", months=(), channels=(), start=None, end=None):
        return StationClip(name, "Station", name + ".mp3", 20, None,
                           Rotation(kind, months, channels, start, end, minute))

    def months(self, clips, *, periods=(), day=date(2026, 12, 14), tz=None, missing=()):
        shows = [SimpleNamespace(start_hour=a, end_hour=b) for a, b in periods]
        station = SimpleNamespace(id="main", shows=shows)
        return _preview(station, tz or self.seoul, TIMED_WINDOW_SECONDS, TIMED_REST_SECONDS, day, clips, {c.filename for c in clips} - set(missing))

    def test_month_end_is_exclusive_at_the_last_representable_instant(self):
        at = datetime(2027, 1, 1, tzinfo=self.seoul).timestamp()
        rule = Rotation(months=(12,))
        start = at - 3
        for end, allowed in ((math.nextafter(at, -math.inf), True), (at, True),
                             (math.nextafter(at, math.inf), False), (at + 0.00005, False)):
            with self.subTest(end=end):
                self.assertEqual(rule.eligible("main", start, self.seoul, end - start), allowed)
        # Datetime rounds a float timestamp to microseconds. Neither endpoint
        # can be rounded out of this final fraction of a second.
        last = math.nextafter(at, -math.inf)
        self.assertTrue(rule.eligible("main", last, self.seoul, at - last))
        self.assertFalse(Rotation(months=(1,)).eligible("main", last, self.seoul, 1))

    def test_an_interval_cannot_skip_a_disallowed_month(self):
        start = datetime(2026, 12, 31, tzinfo=self.seoul).timestamp()
        end = datetime(2027, 2, 1, 1, tzinfo=self.seoul).timestamp()
        self.assertFalse(Rotation(months=(12, 2)).eligible("main", start, self.seoul, end - start))
        self.assertTrue(Rotation(months=(12, 1, 2)).eligible("main", start, self.seoul, end - start))

    def test_quiet_hourly_gap_with_two_approved_campaigns(self):
        clips = [self.clip("winter"), self.clip("december", months=(12,))]
        clips += [self.clip(f"ad-{n}", kind="ad", minute=30) for n in range(5)]
        december, january, _ = self.months(clips)
        self.assertNotIn("campaign", december["first_day_without_material"])
        shortage, = december["timed_shortages"]
        self.assertEqual((shortage["minute"], shortage["slots"], shortage["recordings"]), (0, 4, 2))
        self.assertEqual(shortage["first_slot"], "2026-12-14T00:00:00+09:00")
        self.assertEqual(shortage["last_slot"], "2026-12-14T03:00:00+09:00")
        self.assertEqual(january["timed_shortages"][0]["recordings"], 1)
        self.assertFalse(self.months(clips, periods=[(16, 18)])[0]["timed_shortages"])

    def test_rest_boundary_and_a_missing_recording(self):
        clips = [self.clip(str(n)) for n in range(4)]
        self.assertFalse(self.months(clips)[0]["timed_shortages"])
        self.assertEqual(self.months(clips, missing=["3.mp3"])[0]["timed_shortages"][0]["recordings"], 3)
        self.assertFalse(self.months(clips[:1], periods=[(1, 2), (5, 6)])[0]["timed_shortages"])

    def test_different_minutes_are_separate_and_one_minute_is_one_slot(self):
        clips = [self.clip("campaign"), self.clip("advert", kind="ad"),
                 self.clip("other", kind="ad", minute=30), self.clip("excluded", channels=("lounge",))]
        early, late = self.months(clips)[0]["timed_shortages"]
        self.assertEqual(early["kinds"], ["ad", "campaign"])
        self.assertEqual((early["minute"], early["slots"], early["missing"]), (0, 4, 2))
        self.assertEqual((late["minute"], late["slots"], late["missing"]), (30, 4, 3))

    def test_two_date_windows_supply_distinct_recordings(self):
        first = datetime(2026, 12, 19, 18, tzinfo=self.seoul).timestamp()
        clips = [self.clip("one", start=first, end=first + 3600),
                 self.clip("two", start=first + 3600, end=first + 7200)]
        december = self.months(clips, periods=[(18, 20)])[0]
        self.assertFalse(december["timed_shortages"])
        self.assertEqual(december["first_day_without_material"]["campaign"], "2026-12-14")

    def test_real_elapsed_time_across_midnight_and_new_year(self):
        start = datetime(2026, 12, 31, 23, tzinfo=self.seoul).timestamp()
        clips = [self.clip("new-year", start=start, end=start + 7200)]
        december, january, _ = self.months(clips, periods=[(0, 2), (22, 24)])
        self.assertFalse(december["timed_shortages"])
        hit, = january["timed_shortages"]
        self.assertEqual((hit["first_slot"], hit["last_slot"]),
                         ("2026-12-31T23:00:00+09:00", "2027-01-01T00:00:00+09:00"))
        self.assertEqual(hit["missing"], 1)
        separate = [self.clip("winter", months=(12,)), self.clip("new", months=(1,), end=start + 7200)]
        jan = self.months(separate, periods=[(0, 1), (23, 24)], day=date(2026, 12, 31))[1]
        self.assertFalse(jan["timed_shortages"])

    def test_spring_skips_an_hour_and_autumn_repeats_one(self):
        tz = ZoneInfo("America/New_York")
        start = datetime(2026, 3, 8, 0, tzinfo=tz).timestamp()
        clips = [self.clip(str(i), start=start, end=start + 3 * 3600) for i in range(3)]
        march = self.months(clips, day=date(2026, 3, 8), tz=tz, periods=[(0, 4)])[0]
        self.assertFalse(march["timed_shortages"])
        november = self.months([self.clip("autumn")], day=date(2026, 11, 1), tz=tz, periods=[(1, 2)])[0]
        hit, = november["timed_shortages"]
        self.assertEqual((hit["first_slot"], hit["last_slot"]),
                         ("2026-11-01T01:00:00-04:00", "2026-11-01T01:00:00-05:00"))

    def test_playout_and_forecast_share_real_minutes_across_clock_changes(self):
        tz = ZoneInfo("Australia/Lord_Howe")
        for day, minute, expected in [(date(2026, 10, 4), 10, (3, 10, 0)),
                                      (date(2026, 10, 4), 40, (2, 40, 0)),
                                      (date(2026, 4, 5), 10, (2, 10, 0)),
                                      (date(2026, 4, 5), 40, (1, 40, 1))]:
            with self.subTest(day=day, minute=minute):
                start = datetime(2026, day.month, day.day, 1, 55, tzinfo=tz)
                now = start.timestamp()
                hour, wall_minute, fold = expected
                opens = start.replace(hour=hour, minute=wall_minute, fold=fold).timestamp()
                clip = self.clip("local", minute=minute, start=now, end=start.replace(hour=4).timestamp())
                reel = StationBreaks(Path("."), [clip, StationClip("Song", "", "song.mp3", 60, 2)])
                self.assertEqual(reel.next_timed_at("main", now, tz, TIMED_WINDOW_SECONDS), opens)
                self.assertEqual(next_timed_minute((minute,), now, tz), opens)
                self.assertEqual(timed_slot((minute,), opens, tz, TIMED_WINDOW_SECONDS), opens)
                self.assertEqual(clip.rotation.due_at(opens, tz, TIMED_WINDOW_SECONDS), opens)
                self.assertGreater(next_timed_minute((minute,), opens, tz), opens)

    def test_the_window_crosses_a_gap_without_inventing_a_missing_local_minute(self):
        tz = ZoneInfo("Australia/Lord_Howe")
        now = datetime(2026, 10, 4, 2, 30, 5, tzinfo=tz).timestamp()
        first = datetime(2026, 10, 4, 1, 59, tzinfo=tz).timestamp()
        self.assertEqual(timed_slot((59,), now, tz, TIMED_WINDOW_SECONDS), first)
        self.assertEqual(Rotation(minute=59).due_at(now, tz, TIMED_WINDOW_SECONDS), first)
        self.assertIsNone(timed_slot((29,), now, tz, TIMED_WINDOW_SECONDS))
        self.assertIsNone(Rotation(minute=29).due_at(now, tz, TIMED_WINDOW_SECONDS))
        self.assertIsNone(timed_slot((59,), first + TIMED_WINDOW_SECONDS, tz, TIMED_WINDOW_SECONDS))

    def test_inventory_and_shortage_use_the_same_local_minutes_after_a_half_hour_change(self):
        tz = ZoneInfo("Australia/Lord_Howe")
        for day, minute, first in [(date(2026, 10, 4), 10, "03:10"),
                                   (date(2026, 10, 4), 40, "02:40"),
                                   (date(2026, 4, 5), 10, "02:10")]:
            with self.subTest(day=day, minute=minute):
                start = datetime(2026, day.month, day.day, 1, 55, tzinfo=tz)
                end = start.replace(hour=4)
                clip = self.clip("local", minute=minute, start=start.timestamp(), end=end.timestamp())
                month = self.months([clip], day=day, tz=tz, periods=[(1, 5)])[0]
                hit, = month["timed_shortages"]
                self.assertEqual(datetime.fromisoformat(hit["first_slot"]).strftime("%H:%M"), first)
                self.assertEqual(month["inventory"].get("campaign", 0), hit["recordings"])
                self.assertEqual(month["materials"][0]["first_playable_on"], day.isoformat())
                self.assertEqual(month["first_day_without_material"]["campaign"], (day + timedelta(days=1)).isoformat())

    def test_programme_can_join_a_grace_window_but_a_new_campaign_cannot_backdate(self):
        start = datetime(2026, 12, 14, 1, tzinfo=self.seoul).timestamp()
        old = self.clip("approved", minute=55, start=start - 300, end=start + 60)
        new = self.clip("later", minute=55, start=start, end=start + 60)
        month = self.months([old, new], periods=[(1, 2)])[0]
        self.assertEqual(month["inventory"]["campaign"], 1)
        dates = {row["title"]: row["first_playable_on"] for row in month["materials"]}
        self.assertEqual(dates, {"approved": "2026-12-14", "later": None})
        self.assertFalse(month["timed_shortages"])
