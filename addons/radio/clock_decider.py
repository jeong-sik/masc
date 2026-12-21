"""One masc-radio-decide process, asked one line at a time.

Stage 1 of the radio core RFC (#60381): the clock still chooses in Python and
only records what the model would choose. Each question has one deadline.
An interrupted exchange retires its process before the next one can start.
A program with an incompatible greeting is never asked.
"""
from __future__ import annotations

import asyncio
from collections.abc import Coroutine
import contextlib
import errno
import logging

from clock_model import Action, Refusal, Request, Unanswered, answer, same_names
from models import STATION_HANDSHAKE_TIMEOUT

LOG = logging.getLogger("radio.clock")


class Decider:
    def __init__(self, program: str, *, greeting_timeout: float = STATION_HANDSHAKE_TIMEOUT) -> None:
        self.program = program
        self.greeting_timeout = greeting_timeout
        # One lifecycle task owns process creation, name negotiation and retirement.
        # A child is available only after that task completes successfully.
        self._process: asyncio.subprocess.Process | None = None
        self._transition: asyncio.Task[None] | None = None
        self._closed = False
        # One question at a time on the pipe: an answer belongs to the line written before it.
        self._lock = asyncio.Lock()
        # Set once and kept: another version or a missing program will not change by retrying.
        self._refused: Unanswered | None = None

    def ask(self, request: Request, timeout: float) -> Coroutine[object, object, Action | Refusal | Unanswered]:
        """Anchor the budget at submission, before the station can run more work in the same tick."""
        return self._ask_until(request, asyncio.get_running_loop().time() + timeout)

    async def _ask_until(self, request: Request, deadline: float) -> Action | Refusal | Unanswered:
        loop = asyncio.get_running_loop()
        try:
            async with asyncio.timeout_at(deadline):
                async with self._lock:
                    if self._closed:
                        return Unanswered.EXITED
                    if self._refused is not None:
                        return self._refused
                    if loop.time() >= deadline:
                        return Unanswered.LATE
                    if self._ensure_start() is not None:
                        return Unanswered.STARTING
                    process = self._process
                    assert process is not None
                    try:
                        line = await _exchange(process, request.line())
                    except asyncio.CancelledError:
                        # There are no request IDs. Only the owner of an interrupted
                        # exchange must discard its pipe before releasing the lock.
                        self._replace(process)
                        raise
                    except (OSError, ValueError):
                        line = b""
                    if not line.endswith(b"\n"):
                        LOG.warning("masc-radio-decide stopped answering. Starting it again.")
                        self._replace(process)
                        return Unanswered.EXITED
                    if loop.time() >= deadline:
                        # A whole reply was consumed even if the event loop resumed late.
                        return Unanswered.LATE
                    return answer(line.decode("utf-8", "replace"))
        except TimeoutError:
            LOG.warning("Radio clock deadline expired while waiting for a reply.")
            return Unanswered.LATE

    def _ensure_start(self) -> asyncio.Task[None] | None:
        pending = self._transition
        if pending is not None and not pending.done():
            return pending
        if self._closed or self._refused is not None or self._process is not None:
            return None
        self._transition = asyncio.create_task(self._launch())
        return self._transition

    async def start(self) -> None:
        """Join any in-progress start without letting one waiter cancel another."""
        pending = self._ensure_start()
        if pending is not None:
            await asyncio.shield(pending)

    def _replace(self, process: asyncio.subprocess.Process) -> None:
        # Detach synchronously before unlocking the exchange. The station never waits
        # for a dead child's pipes or startup of its replacement.
        self._process = None
        self._transition = asyncio.create_task(self._launch(previous=process))

    async def _launch(self, *, previous: asyncio.subprocess.Process | None = None) -> None:
        if previous is not None:
            await _end(previous)
        if self._closed:
            return
        try:
            process = await asyncio.create_subprocess_exec(
                self.program, stdin=asyncio.subprocess.PIPE, stdout=asyncio.subprocess.PIPE)
        except OSError as exc:
            if exc.errno in (errno.ENOENT, errno.ENOTDIR, errno.ENOEXEC, errno.EACCES, errno.EPERM):
                self._refused = Unanswered.NOT_RUNNABLE
            LOG.error("masc-radio-decide cannot run (%s).", type(exc).__name__)
            return
        self._process = process
        ready = False
        try:
            if self._closed:
                return
            assert process.stdout is not None
            try:
                async with asyncio.timeout(self.greeting_timeout):
                    first = await process.stdout.readline()
            except TimeoutError:
                LOG.warning("masc-radio-decide timed out naming its keys. A later question can retry.")
                return
            except OSError as exc:
                LOG.warning("masc-radio-decide greeting failed (%s). A later question can retry.", type(exc).__name__)
                return
            except ValueError:
                first = b""
            if self._closed:
                return
            if not first.endswith(b"\n"):
                LOG.error("masc-radio-decide did not supply a complete greeting.")
                self._refused = Unanswered.NOT_RUNNABLE
            elif not same_names(first.decode("utf-8", "replace")):
                LOG.error("masc-radio-decide names other keys or values than this worker.")
                self._refused = Unanswered.OTHER_NAMES
            else:
                ready = True
        finally:
            if not ready:
                self._process = None
                await _end(process)

    async def close(self) -> None:
        self._closed = True
        if self._process is not None:
            _kill(self._process)
        async with self._lock:
            if self._transition is not None:
                await asyncio.shield(self._transition)
            if self._process is not None:
                self._replace(self._process)
                assert self._transition is not None
                await asyncio.shield(self._transition)


async def _exchange(process: asyncio.subprocess.Process, line: str) -> bytes:
    assert process.stdin is not None and process.stdout is not None
    process.stdin.write((line + "\n").encode())
    await process.stdin.drain()
    return await process.stdout.readline()


def _kill(process: asyncio.subprocess.Process) -> None:
    if process.returncode is None:
        with contextlib.suppress(ProcessLookupError):
            process.kill()


async def _end(process: asyncio.subprocess.Process) -> None:
    _kill(process)
    # The child can have filled stdout with an oversized line. Drain after
    # stopping the writer so flow control cannot prevent reaping it.
    try:
        await process.communicate()
    except OSError:
        # A failed reader also reports its original fault during the drain.
        await process.wait()
