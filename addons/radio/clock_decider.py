"""One masc-radio-decide process, asked one line at a time.

Stage 1 of the radio core RFC (#60381): the clock still chooses in Python and
only records what the model would choose. An answer that does not come within
`decide_timeout_seconds` is recorded as missing, and the process starts again
on the next question. A program whose first line names other keys or values
than clock_model is never asked: it was built from another version.
"""
from __future__ import annotations

import asyncio
import logging
from enum import StrEnum

from clock_model import Action, Refusal, Request, answer, same_names

LOG = logging.getLogger("radio.clock")


class Unanswered(StrEnum):
    STARTING = "starting"
    LATE = "late"
    EXITED = "exited"
    OTHER_NAMES = "other_names"
    NOT_RUNNABLE = "not_runnable"


class Decider:
    def __init__(self, program: str, timeout: float) -> None:
        self.program = program
        self.timeout = timeout
        self._process: asyncio.subprocess.Process | None = None
        self._starting: asyncio.Task[None] | None = None
        # Set once and kept: another version or a missing program will not change by retrying.
        self._refused: Unanswered | None = None

    async def ask(self, request: Request) -> Action | Refusal | Unanswered:
        if self._refused is not None:
            return self._refused
        process = self._process
        if process is None or process.stdin is None or process.stdout is None:
            if self._starting is None or self._starting.done():
                self._starting = asyncio.create_task(self.start())
            return Unanswered.STARTING
        try:
            process.stdin.write((request.line() + "\n").encode())
            await asyncio.wait_for(process.stdin.drain(), self.timeout)
            line = await asyncio.wait_for(process.stdout.readline(), self.timeout)
        except TimeoutError:
            LOG.warning("masc-radio-decide did not answer within %.3fs. Starting it again.", self.timeout)
            await self._stop()
            return Unanswered.LATE
        except (BrokenPipeError, ConnectionResetError):
            line = b""
        if not line:
            LOG.warning("masc-radio-decide exited. Starting it again.")
            await self._stop()
            return Unanswered.EXITED
        return answer(line.decode("utf-8", "replace"))

    async def start(self) -> None:
        """Run the program and read its names. Questions asked meanwhile are answered STARTING."""
        if self._process is not None or self._refused is not None:
            return
        try:
            process = await asyncio.create_subprocess_exec(
                self.program, stdin=asyncio.subprocess.PIPE, stdout=asyncio.subprocess.PIPE)
        except OSError as exc:
            LOG.error("masc-radio-decide cannot run (%s). The clock is not compared.", type(exc).__name__)
            self._refused = Unanswered.NOT_RUNNABLE
            return
        assert process.stdout is not None
        # Starting runs beside the clock, so it may take as long as the machine needs.
        first = await process.stdout.readline()
        if not first:
            LOG.error("masc-radio-decide exited before naming its keys. The clock is not compared.")
            self._refused = Unanswered.NOT_RUNNABLE
            await _end(process)
            return
        if not same_names(first.decode("utf-8", "replace")):
            LOG.error("masc-radio-decide names other keys or values than this worker. The clock is not compared.")
            self._refused = Unanswered.OTHER_NAMES
            await _end(process)
            return
        self._process = process

    async def _stop(self) -> None:
        process, self._process = self._process, None
        if process is not None:
            await _end(process)

    async def close(self) -> None:
        if self._starting is not None:
            self._starting.cancel()
        await self._stop()


async def _end(process: asyncio.subprocess.Process) -> None:
    if process.returncode is None:
        process.kill()
    await process.wait()
