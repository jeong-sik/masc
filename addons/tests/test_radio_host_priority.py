"""The station's clock keeps its turn on a busy Mac, and nothing it starts does."""
import subprocess
import sys
import unittest
from pathlib import Path

RADIO = Path(__file__).resolve().parents[1] / "radio"
PROBE = """
import ctypes
class Param(ctypes.Structure):
    _fields_ = [("priority", ctypes.c_int), ("opaque", ctypes.c_char * 4)]
def priority():
    libc, policy, param = ctypes.CDLL(None), ctypes.c_int(), Param()
    libc.pthread_self.restype = ctypes.c_void_p
    libc.pthread_getschedparam.argtypes = [ctypes.c_void_p, ctypes.c_void_p, ctypes.c_void_p]
    libc.pthread_getschedparam(libc.pthread_self(), ctypes.byref(policy), ctypes.byref(param))
    return param.priority
"""
STATION = PROBE + f"""
import asyncio, subprocess, sys
from host_priority import hold_clock_priority
def started():
    return int(subprocess.run([sys.executable, "-c", {PROBE + "print(priority())"!r}],
                              capture_output=True, text=True, check=True).stdout)
async def main():
    before = priority()
    hold_clock_priority()
    print(before, priority(), await asyncio.to_thread(priority), started(), await asyncio.to_thread(started))
asyncio.run(main())
"""


class HostPriorityTest(unittest.TestCase):
    def station(self):
        # In its own process, so the test runner keeps its priority.
        done = subprocess.run([sys.executable, "-c", STATION], cwd=RADIO, capture_output=True, text=True,
                              timeout=60, check=True)
        return [int(value) for value in done.stdout.split()]

    @unittest.skipUnless(sys.platform == "darwin", "macOS thread priorities")
    def test_the_loop_and_its_helpers_run_above_everything_they_start(self):
        before, loop, helper, by_loop, by_helper = self.station()
        self.assertGreater(loop, before)
        self.assertEqual(helper, loop)
        self.assertEqual((by_loop, by_helper), (before, before))

    @unittest.skipIf(sys.platform == "darwin", "every other system")
    def test_other_systems_keep_their_scheduler(self):
        self.assertEqual(len(set(self.station())), 1)


if __name__ == "__main__":
    unittest.main()
