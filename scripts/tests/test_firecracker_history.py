"""Read a worker again after restart, without opening a dashboard or booting a guest."""

from contextlib import closing
from pathlib import Path
import sqlite3
import sys
from tempfile import TemporaryDirectory
import unittest
from unittest.mock import patch

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / "tools/firecracker"))

from workspace_history import History, HOUR, HOURS  # noqa: E402


class UsageWindow(unittest.TestCase):
    def test_closed_hours_survive_restart_and_expire_at_the_window_boundary(self):
        folder = Path(self.enterContext(TemporaryDirectory()))
        start = HOUR * 1000
        with patch("workspace_history.time") as wall:
            wall.time.return_value = start - 3
            with closing(History(folder)) as log:
                log.booted()
                log.handoff(0.45, probe=False)
                wall.time.return_value = start + 2
                log.span(5, idle=False)
            with closing(History(folder)) as report:
                result = report.snapshot([])
                self.assertIsNotNone(result)
                assert result is not None
                self.assertIsNone(result["interrupted"])
                before, after = result["hours"]
                self.assertEqual((before["boots"], before["wait_ms"], before["busy_ms"]), (1, 450, 3000))
                self.assertEqual((after["boots"], after["busy_ms"]), (0, 2000))
                wall.time.return_value = start + (HOURS - 1) * HOUR
                report.handoff(0, probe=True)
                current = report.snapshot([])
                assert current is not None
                self.assertEqual([row["at"] for row in current["hours"]], [start, wall.time.return_value])
                # Simulate a process loss before a final return.
                assert report.db is not None
                report.db.close()
                report.db = None
            with closing(History(folder)) as third:
                resumed = third.snapshot([])
                assert resumed is not None
                self.assertEqual(resumed["interrupted"], wall.time.return_value)

    def test_failed_observation_is_not_a_zero(self):
        folder = Path(self.enterContext(TemporaryDirectory()))
        with closing(History(folder)) as history, closing(sqlite3.connect(folder / "workspace-usage.sqlite3")) as conn:
            conn.execute("DROP TABLE workspace_hours")
            with self.assertLogs(level="ERROR"):
                history.handoff(1, probe=False)
            self.assertIsNone(history.snapshot([]))

    def test_a_real_event_reopens_after_a_lock_without_dashboard_writes(self):
        folder = Path(self.enterContext(TemporaryDirectory()))
        start = HOUR * 5000
        with patch("workspace_history.time") as wall:
            wall.time.return_value = start
            with closing(History(folder)) as history, closing(sqlite3.connect(history.path)) as other:
                history.booted()
                other.execute("BEGIN IMMEDIATE")
                with self.assertLogs(level="ERROR"):
                    history.handoff(0.3, probe=False)
                other.rollback()
                history.handoff(0.4, probe=False)
                self.assertIsNone(history.snapshot([]))
                wall.time.return_value += HOUR
                self.assertIsNone(history.snapshot([]))
                history.handoff(0.1, probe=False)
                sample = history.snapshot([])
                assert sample is not None
                self.assertEqual(sample["interrupted"], start + HOUR)
                self.assertEqual(sum(h["boots"] for h in sample["hours"]), 1)
                self.assertEqual(sum(h["requests"] for h in sample["hours"]), 1)
                self.assertEqual(sum(h["wait_ms"] for h in sample["hours"]), 100)

    def test_corrupt_metadata_cannot_prevent_starting_and_serving(self):
        folder = Path(self.enterContext(TemporaryDirectory()))
        with closing(History(folder)) as original:
            original.booted()
        with closing(sqlite3.connect(original.path)) as other, other:
            other.execute("UPDATE workspace_observation SET since='bad clock'")
        with self.assertLogs(level="ERROR"), closing(History(folder)) as history:
            history.handoff(0.1, probe=False)
            self.assertIsNone(history.snapshot([]))

    def test_a_brief_clock_jump_during_a_read_does_not_schedule_a_purge(self):
        folder = Path(self.enterContext(TemporaryDirectory()))
        start = HOUR * 5000
        with patch("workspace_history.time") as wall:
            wall.time.return_value = start
            with closing(History(folder)) as history:
                history.booted()
                wall.time.return_value -= 72 * HOUR
                sample = history.snapshot([])
                assert sample is not None
                self.assertEqual(sample["interrupted"], start - 72 * HOUR)
                self.assertFalse(sample["hours"])
                wall.time.return_value = start + 30
                history.handoff(0.1, probe=False)
            with closing(History(folder)) as history:
                sample = history.snapshot([])
                assert sample is not None
                self.assertEqual(sum(h["boots"] for h in sample["hours"]), 1)
                self.assertEqual(sum(h["wait_ms"] for h in sample["hours"]), 100)
                self.assertIsNone(sample["interrupted"])

    def test_live_duration_across_a_recording_boundary_survives_release_and_restart(self):
        folder = Path(self.enterContext(TemporaryDirectory()))
        start = HOUR * 5000
        with patch("workspace_history.time") as wall:
            wall.time.return_value = start + 1
            with closing(History(folder)) as history:
                current = history.snapshot([(4.0, True)])
                assert current is not None
                self.assertEqual(current["since"], start - 3)
                self.assertEqual([h["idle_ms"] for h in current["hours"]], [3000, 1000])
                history.span(4.0, idle=True)
            with closing(History(folder)) as history:
                self.assertEqual(history.snapshot([]), current)

    def test_clock_correction_at_a_write_never_replays_future_counts(self):
        folder = Path(self.enterContext(TemporaryDirectory()))
        start = HOUR * 5000
        with patch("workspace_history.time") as wall:
            wall.time.return_value = start
            with closing(History(folder)) as history:
                history.booted()
                wall.time.return_value += 2 * HOUR
                history.handoff(10, probe=False)
                assert history.db is not None
                before = history.db.total_changes
                wall.time.return_value -= HOUR
                sample = history.snapshot([])
                assert sample is not None
                self.assertEqual(sample["interrupted"], start + HOUR)
                self.assertEqual(sum(h["requests"] for h in sample["hours"]), 0)
                self.assertEqual(history.db.total_changes, before)
                history.handoff(0, probe=True)
                wall.time.return_value += HOUR
                history.handoff(0.1, probe=False)
            with closing(History(folder)) as history:
                sample = history.snapshot([])
                assert sample is not None
                self.assertEqual(sample["interrupted"], start + 2 * HOUR)
                self.assertEqual(sum(h["wait_ms"] for h in sample["hours"]), 100)
                self.assertEqual(sum(h["boots"] for h in sample["hours"]), 1)

    def test_corrected_clock_at_clean_restart_bounds_the_observation_origin(self):
        folder = Path(self.enterContext(TemporaryDirectory()))
        start = HOUR * 5000
        with patch("workspace_history.time") as wall:
            wall.time.return_value = start + 2 * HOUR
            with closing(History(folder)) as history:
                history.booted()
            wall.time.return_value = start
            with closing(History(folder)) as history:
                sample = history.snapshot([])
                assert sample is not None
                self.assertEqual(sample["since"], start)
                self.assertEqual(sample["interrupted"], start)
                self.assertFalse(sample["hours"])

    def test_a_far_future_clock_does_not_keep_extending_the_gap_after_a_full_new_window(self):
        folder = Path(self.enterContext(TemporaryDirectory()))
        start = HOUR * 5000
        with patch("workspace_history.time") as wall:
            wall.time.return_value = start + 3 * 365 * 24 * HOUR
            with closing(History(folder)) as history:
                history.booted()
                wall.time.return_value = start
                history.handoff(0.12, probe=False)
                sample = history.snapshot([])
                assert sample is not None
                self.assertEqual(sample["interrupted"], start)
                self.assertEqual(sum(h["boots"] for h in sample["hours"]), 0)
            wall.time.return_value = start + HOURS * HOUR
            with closing(History(folder)) as history:
                history.booted()
                sample = history.snapshot([])
                assert sample is not None
                self.assertEqual(sample["interrupted"], start)
                self.assertLess(sample["interrupted"], sample["as_of"] - (HOURS - 1) * HOUR)
                self.assertEqual(sum(h["boots"] for h in sample["hours"]), 1)
