"""One masc-radio-decide process, asked one line at a time.

Stage 1 of the radio core RFC (#60381): the clock still chooses in Python and
only records what the model would choose. Each question has one deadline.
An interrupted exchange retires its process before the next one can start.
A program with an incompatible greeting is never asked.
"""
from __future__ import annotations

import asyncio
from collections.abc import Coroutine
import logging

from clock_model import Action, Refusal, Request, Unanswered, answer, same_names
from models import STATION_HANDSHAKE_TIMEOUT
from stdio_decider import ExchangeFailure, StdioLineProcess, exchange_line as _exchange

LOG = logging.getLogger("radio.clock")


class Decider(StdioLineProcess[Unanswered]):
    def __init__(self, program: str, *, greeting_timeout: float = STATION_HANDSHAKE_TIMEOUT) -> None:
        super().__init__(
            program,
            name="masc-radio-decide",
            logger=LOG,
            greeting_timeout=greeting_timeout,
            same_names=same_names,
            not_runnable=Unanswered.NOT_RUNNABLE,
            other_names=Unanswered.OTHER_NAMES,
            strict_utf8_greeting=False,
            spawn_exec=lambda *args, **kwargs: asyncio.create_subprocess_exec(*args, **kwargs),
            exchange_fn=lambda process, line: _exchange(process, line),
        )

    def ask(self, request: Request, timeout: float) -> Coroutine[object, object, Action | Refusal | Unanswered]:
        """Anchor the budget at submission, before the station can run more work in the same tick."""
        return self._ask_until(request, asyncio.get_running_loop().time() + timeout)

    async def _ask_until(self, request: Request, deadline: float) -> Action | Refusal | Unanswered:
        reply = await self.request_until(request.line(), deadline, wait_for_start=False)
        if isinstance(reply, ExchangeFailure):
            if reply is ExchangeFailure.REFUSED:
                assert self._refused is not None
                return self._refused
            if reply is ExchangeFailure.STARTING:
                return Unanswered.STARTING
            if reply is ExchangeFailure.LATE:
                return Unanswered.LATE
            return Unanswered.EXITED
        return answer(reply.decode("utf-8", "replace"))
