"""Linux task observations used by the shim receipt and cleanup fixtures."""

import os
from pathlib import Path
import subprocess
import sys
import unittest

from linux_task_files import process_state, read_task_file


class TaskFiles(unittest.TestCase):
    def test_stat_held_across_reap(self) -> None:
        # Keep the old descriptor so a reused PID cannot affect this read.
        with subprocess.Popen([sys.executable, "-c", "pass"]) as child:
            with Path(f"/proc/{child.pid}/stat").open() as stat:
                self.assertEqual(child.wait(), 0)
                self.assertIsNone(read_task_file(stat.read))

    def test_live_task_is_not_stopped(self) -> None:
        self.assertNotIn(process_state(os.getpid()), (None, "Z"))

    def test_absence_and_denial_are_distinct(self) -> None:
        def denied() -> str:
            raise PermissionError("cannot inspect child")

        self.assertIsNone(process_state(0))
        with self.assertRaises(PermissionError):
            read_task_file(denied)


if __name__ == "__main__":
    unittest.main(verbosity=2)
