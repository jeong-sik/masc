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
