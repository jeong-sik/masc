"""Keep the station's clock on time while the Mac is busy."""
from __future__ import annotations

import asyncio
from concurrent.futures import ThreadPoolExecutor
import ctypes
import logging
import os
import sys

LOG = logging.getLogger("radio.priority")
# macOS starts every command-line thread at 31. Work a person asked for runs
# at 37, below the main threads of the application in front (46, 47).
_PRIORITY = 37
_SCHED_RR = 2


class _SchedParam(ctypes.Structure):
    _fields_ = [("sched_priority", ctypes.c_int), ("opaque", ctypes.c_char * 4)]


def _hold_thread() -> None:
    libc = ctypes.CDLL(None)
    libc.pthread_self.restype = ctypes.c_void_p
    libc.pthread_setschedparam.argtypes = [ctypes.c_void_p, ctypes.c_int, ctypes.POINTER(_SchedParam)]
    code = libc.pthread_setschedparam(libc.pthread_self(), _SCHED_RR, ctypes.byref(_SchedParam(_PRIORITY)))
    if code:
        LOG.warning("Cannot raise the station clock's priority: %s", os.strerror(code))


def hold_clock_priority() -> None:
    """Fix this event loop's thread and its helper threads at 37 on macOS.

    A due segment, a poll and a cue all run on the loop's thread, a few
    milliseconds at a time. At 31 that thread queued behind every compiler and
    fell further behind as it worked, and listeners heard the wait. A helper
    left at 31 can hold the interpreter lock while it queues, so the loop would
    still wait for it. Compilers, voice models and FFmpeg stay at 31, including
    the ones this process starts.
    """
    if sys.platform != "darwin":
        return
    _hold_thread()
    asyncio.get_running_loop().set_default_executor(ThreadPoolExecutor(initializer=_hold_thread))
