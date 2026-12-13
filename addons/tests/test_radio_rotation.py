"""Capacity of timed radio spots over real on-air hours."""

from datetime import date, datetime
from pathlib import Path
from types import SimpleNamespace
import sys
import unittest
from zoneinfo import ZoneInfo

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "radio"))
from editorial import _preview
from station_breaks import Rotation, StationClip


class TimedRotationTests(unittest.TestCase):
    seoul = ZoneInfo("Asia/Seoul")

    def clip(self, name, *, minute=0, kind="campaign", months=(), channels=(), start=None, end=None):
        return StationClip(name, "Station", name + ".mp3", 20, None,
                           Rotation(kind, months, channels, start, end, minute))

    def months(self, clips, *, periods=(), day=date(2026, 12, 14), tz=None, missing=()):
        shows = [SimpleNamespace(start_hour=a, end_hour=b) for a, b in periods]
        station = SimpleNamespace(id="main", shows=shows)
        return _preview(station, tz or self.seoul, day, clips, {c.filename for c in clips} - set(missing))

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
