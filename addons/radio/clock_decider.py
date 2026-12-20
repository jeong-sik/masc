"""One masc-radio-decide process, asked one line at a time.

Stage 1 of the radio core RFC (#60381): the clock still chooses in Python and
only records what the model would choose. An answer that does not come within
`decide_timeout_seconds` is recorded as missing, and the process starts again
on the next question. A program whose first line names other keys or values
than clock_model is never asked: it was built from another version.
"""
from __future__ import annotations

import asyncio
from collections.abc import Coroutine
import contextlib
import logging

from clock_model import Action, Refusal, Request, Unanswered, answer, same_names

LOG = logging.getLogger("radio.clock")


class Decider:
    def __init__(self, program: str) -> None:
        self.program = program
        # The process that answers, once its names matched.
        self._process: asyncio.subprocess.Process | None = None
        # Any process this client started and has not ended, named or not.
        self._child: asyncio.subprocess.Process | None = None
        self._starting: asyncio.Task[None] | None = None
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
                    if self._refused is not None:
                        return self._refused
                    if loop.time() >= deadline:
                        return Unanswered.LATE
                    process = self._process
                    if process is None:
                        if self._starting is None or self._starting.done():
                            self._starting = asyncio.create_task(self.start())
                        return Unanswered.STARTING
                    try:
                        line = await _exchange(process, request.line())
                    except asyncio.CancelledError:
                        # There are no request IDs. Only the owner of an interrupted
                        # exchange must discard its pipe before releasing the lock.
                        await self._stop()
                        raise
                    except (OSError, ValueError):
                        line = b""
                    if not line.endswith(b"\n"):
                        LOG.warning("masc-radio-decide stopped answering. Starting it again.")
                        await self._stop()
                        return Unanswered.EXITED
                    if loop.time() >= deadline:
                        # A whole reply was consumed even if the event loop resumed late.
                        return Unanswered.LATE
                    return answer(line.decode("utf-8", "replace"))
        except TimeoutError:
            LOG.warning("Radio clock deadline expired while waiting for a reply.")
            return Unanswered.LATE

    async def start(self) -> None:
        """Run the program and read its names. Questions asked meanwhile are answered STARTING."""
        if self._child is not None or self._refused is not None:
            return
        try:
            process = await asyncio.create_subprocess_exec(
                self.program, stdin=asyncio.subprocess.PIPE, stdout=asyncio.subprocess.PIPE)
        except OSError as exc:
            LOG.error("masc-radio-decide cannot run (%s). The clock is not compared.", type(exc).__name__)
            self._refused = Unanswered.NOT_RUNNABLE
            return
        self._child = process
        assert process.stdout is not None
        # Starting runs beside the clock, so it may take as long as the machine needs.
        try:
            first = await process.stdout.readline()
        except ValueError:
            first = b"a first line longer than the stream limit"
        if not first:
            LOG.error("masc-radio-decide exited before naming its keys. The clock is not compared.")
            self._refused = Unanswered.NOT_RUNNABLE
        elif not same_names(first.decode("utf-8", "replace")):
            LOG.error("masc-radio-decide names other keys or values than this worker. The clock is not compared.")
            self._refused = Unanswered.OTHER_NAMES
        else:
            self._process = process
            return
        await self._stop()

    async def _stop(self) -> None:
        child, self._child, self._process = self._child, None, None
        if child is not None:
            await _end(child)

    async def close(self) -> None:
        if self._starting is not None and not self._starting.done():
            self._starting.cancel()
            with contextlib.suppress(asyncio.CancelledError):
                await self._starting
        await self._stop()


async def _exchange(process: asyncio.subprocess.Process, line: str) -> bytes:
    assert process.stdin is not None and process.stdout is not None
    process.stdin.write((line + "\n").encode())
    await process.stdin.drain()
    return await process.stdout.readline()


async def _end(process: asyncio.subprocess.Process) -> None:
    if process.returncode is None:
        with contextlib.suppress(ProcessLookupError):
            process.kill()
    await process.wait()
