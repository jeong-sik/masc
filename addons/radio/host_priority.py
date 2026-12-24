"""Keep the station's clock on time while the Mac is busy."""
from __future__ import annotations

import asyncio
from concurrent.futures import ThreadPoolExecutor
import ctypes
import functools
import logging
import os
import sys

LOG = logging.getLogger("radio.priority")
# macOS starts every command-line thread at 31. Work a person asked for runs
# at 37, below the main threads of the application in front (46, 47).
_PRIORITY = 37
_SCHED_RR = 2
_THREAD_EXTENDED_INFO = 5


class _SchedParam(ctypes.Structure):
    _fields_ = [("sched_priority", ctypes.c_int), ("opaque", ctypes.c_char * 4)]


class _ThreadExtendedInfo(ctypes.Structure):
    """thread_extended_info of <mach/thread_info.h>."""
    _fields_ = [("user_time", ctypes.c_uint64), ("system_time", ctypes.c_uint64)] + [
        (name, ctypes.c_int32) for name in (
            "cpu_usage", "policy", "run_state", "flags", "sleep_time", "curpri", "priority", "maxpriority")
    ] + [("name", ctypes.c_char * 64)]


@functools.cache
def _system() -> ctypes.CDLL:
    libc = ctypes.CDLL(None)
    libc.pthread_self.restype = ctypes.c_void_p
    libc.pthread_getschedparam.argtypes = [
        ctypes.c_void_p, ctypes.POINTER(ctypes.c_int), ctypes.POINTER(_SchedParam)]
    libc.pthread_setschedparam.argtypes = [ctypes.c_void_p, ctypes.c_int, ctypes.POINTER(_SchedParam)]
    libc.mach_thread_self.restype = ctypes.c_uint32
    libc.thread_info.argtypes = [
        ctypes.c_uint32, ctypes.c_uint32, ctypes.POINTER(_ThreadExtendedInfo), ctypes.POINTER(ctypes.c_uint32)]
    libc.mach_port_deallocate.argtypes = [ctypes.c_uint32, ctypes.c_uint32]
    return libc


def own_priority() -> int | None:
    """The priority macOS holds for this thread, before its computing lowers it.

    pthread_getschedparam answers what was last asked for instead, also when
    macOS gave less.
    """
    libc, info = _system(), _ThreadExtendedInfo()
    count = ctypes.c_uint32(ctypes.sizeof(info) // ctypes.sizeof(ctypes.c_int32))
    thread = libc.mach_thread_self()
    failed = libc.thread_info(thread, _THREAD_EXTENDED_INFO, ctypes.byref(info), ctypes.byref(count))
    libc.mach_port_deallocate(ctypes.c_uint32.in_dll(libc, "mach_task_self_"), thread)
    return None if failed else info.priority


@functools.cache
def _warn_once(why: str) -> None:
    LOG.warning("The station's clock keeps the priority it was started with: %s. "
                "On a busy Mac it can wait for a processor.", why)


def _hold_thread() -> bool:
    # Under nice a change cannot be taken back: macOS adds the nice value to
    # every priority set after it, so at nice 10 a thread goes from 31 to 27,
    # and to 21 when 31 is set again.
    if os.getpriority(os.PRIO_PROCESS, 0) != 0:
        _warn_once("nice set it")
        return False
    if (own_priority() or 0) > _PRIORITY:
        return True
    libc = _system()
    thread, policy, before = libc.pthread_self(), ctypes.c_int(), _SchedParam()
    code = (libc.pthread_getschedparam(thread, ctypes.byref(policy), ctypes.byref(before))
            or libc.pthread_setschedparam(thread, _SCHED_RR, ctypes.byref(_SchedParam(_PRIORITY))))
    if code:
        _warn_once(os.strerror(code))
        return False
    # taskpolicy and launchd can hold a process below a priority. The call then
    # succeeds and changes nothing, so ask what macOS gave.
    if own_priority() == _PRIORITY:
        return True
    code = libc.pthread_setschedparam(thread, policy, ctypes.byref(before))
    _warn_once(os.strerror(code) if code else "macOS did not give it a higher one")
    return False


def hold_clock_priority() -> None:
    """Fix this event loop's thread and its helper threads at 37 on macOS.

    A due segment, a poll and a cue all run on the loop's thread, a few
    milliseconds at a time. At 31 that thread queued behind every compiler and
    fell further behind as it worked, and listeners heard the wait. A helper
    left at 31 can hold the interpreter lock while it queues, so the loop would
    still wait for it. Compilers, voice models and FFmpeg stay at 31, including
    the ones this process starts.

    A process that nice, taskpolicy or launchd holds lower keeps that priority.
    """
    if sys.platform == "darwin" and _hold_thread():
        asyncio.get_running_loop().set_default_executor(ThreadPoolExecutor(initializer=_hold_thread))
