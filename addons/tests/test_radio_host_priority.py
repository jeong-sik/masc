"""The station's clock keeps its turn on a busy Mac, and nothing it starts does."""
import subprocess
import sys
import unittest
from pathlib import Path

KEPT = "keeps the priority it was started with"
RADIO = Path(__file__).resolve().parents[1] / "radio"
# What macOS holds for the thread, not what the thread last asked for.
PROBE = """
import sys
from host_priority import own_priority
def priority():
    return own_priority() if sys.platform == "darwin" else 0
"""
STATION = PROBE + f"""
import asyncio, subprocess
from host_priority import hold_clock_priority
def started():
    return int(subprocess.run([sys.executable, "-c", {PROBE + "print(priority())"!r}],
                              capture_output=True, text=True, check=True).stdout)
async def main():
    before = priority()
    hold_clock_priority()
    helpers = await asyncio.gather(*(asyncio.to_thread(priority) for _ in range(3)))
    print(before, priority(), *sorted(set(helpers)), started(), await asyncio.to_thread(started))
asyncio.run(main())
"""


class HostPriorityTest(unittest.TestCase):
    def station(self, *through):
        # In its own process, so the test runner keeps its priority.
        done = subprocess.run([*through, sys.executable, "-c", STATION], cwd=RADIO, capture_output=True, text=True,
                              timeout=60, check=True)
        return [int(value) for value in done.stdout.split()], done.stderr

    @unittest.skipUnless(sys.platform == "darwin", "macOS thread priorities")
    def test_the_loop_and_its_helpers_run_above_everything_they_start(self):
        (before, *held, by_loop, by_helper), said = self.station()
        if KEPT in said:
            # The runner of the tests was itself started lower, as GitHub's Macs are.
            self.assertEqual(held, [before, before], said)
        else:
            self.assertEqual(held, [37, 37], said)
        self.assertEqual((by_loop, by_helper), (before, before))

    @unittest.skipUnless(sys.platform == "darwin", "macOS thread priorities")
    def test_a_station_started_lower_keeps_its_priority_and_says_so_once(self):
        for through in (("/usr/bin/nice", "-n", "10"), ("/usr/sbin/taskpolicy", "-c", "utility")):
            with self.subTest(through[0]):
                priorities, said = self.station(*through)
                self.assertEqual(len(set(priorities)), 1, priorities)
                self.assertEqual(said.count(KEPT), 1, said)

    @unittest.skipIf(sys.platform == "darwin", "every other system")
    def test_other_systems_keep_their_scheduler(self):
        priorities, said = self.station()
        self.assertEqual((set(priorities), said), ({0}, ""))


if __name__ == "__main__":
    unittest.main()
