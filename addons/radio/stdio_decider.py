"""Shared single-process NDJSON stdio line-protocol supervisor.

Used by both clock_decider (masc-radio-decide) and recording_decider
(masc-radio-recording) so process spawn, greeting handshake, retirement, drain,
and serialized single-line exchanges live in one place.
"""
from __future__ import annotations

import asyncio
from collections.abc import Awaitable, Callable
import contextlib
from enum import StrEnum
import errno
import logging
from typing import Generic, TypeVar

RefusalT = TypeVar("RefusalT")


class ExchangeFailure(StrEnum):
    CLOSED = "closed"
    REFUSED = "refused"
    STARTING = "starting"
    LATE = "late"
    EXITED = "exited"


async def exchange_line(process: asyncio.subprocess.Process, line: str) -> bytes:
    assert process.stdin is not None and process.stdout is not None
    process.stdin.write((line + "\n").encode("utf-8"))
    await process.stdin.drain()
    return await process.stdout.readline()


def kill_process(process: asyncio.subprocess.Process) -> None:
    if process.returncode is None:
        with contextlib.suppress(ProcessLookupError):
            process.kill()


async def end_process(process: asyncio.subprocess.Process) -> None:
    kill_process(process)
    # Drain after stopping the writer so an oversized buffered reply cannot block reaping.
    try:
        await process.communicate()
    except OSError:
        await process.wait()


class StdioLineProcess(Generic[RefusalT]):
    """Lifecycle and serialized single-line exchange owner for a stdio helper binary."""

    def __init__(
        self,
        program: str,
        *,
        name: str,
        logger: logging.Logger,
        greeting_timeout: float,
        same_names: Callable[[str], bool],
        not_runnable: RefusalT,
        other_names: RefusalT,
        strict_utf8_greeting: bool = False,
        spawn_exec: Callable[..., Awaitable[asyncio.subprocess.Process]] | None = None,
        exchange_fn: Callable[[asyncio.subprocess.Process, str], Awaitable[bytes]] | None = None,
    ) -> None:
        self.program = program
        self._name = name
        self._log = logger
        self.greeting_timeout = greeting_timeout
        self._same_names = same_names
        self._not_runnable = not_runnable
        self._other_names = other_names
        self._strict_utf8_greeting = strict_utf8_greeting
        self._spawn_exec = spawn_exec
        self._exchange_fn = exchange_fn
        # One lifecycle task owns process creation, name negotiation and retirement.
        # `_process` is published only after greeting succeeds; `_launching` lets
        # `close()` terminate an in-flight spawn/handshake immediately.
        self._process: asyncio.subprocess.Process | None = None
        self._launching: asyncio.subprocess.Process | None = None
        self._transition: asyncio.Task[None] | None = None
        self._closed = False
        # One question at a time on the pipe: an answer belongs to the line written before it.
        self._lock = asyncio.Lock()
        # Set once and kept: another version or a missing program will not change by retrying.
        self._refused: RefusalT | None = None

    @property
    def refused(self) -> RefusalT | None:
        return self._refused

    def _ensure_start(self) -> asyncio.Task[None] | None:
        pending = self._transition
        if pending is not None and not pending.done():
            return pending
        if self._closed or self._refused is not None or self._process is not None:
            return None
        self._transition = asyncio.create_task(self._launch())
        return self._transition

    async def start(self) -> bool:
        """Join any in-progress start without letting one waiter cancel another."""
        if self._closed or self._refused is not None:
            return False
        pending = self._ensure_start()
        if pending is not None:
            await asyncio.shield(pending)
        return not self._closed and self._refused is None and self._process is not None

    async def request_until(
        self,
        line: str,
        deadline: float,
        *,
        wait_for_start: bool = False,
    ) -> bytes | ExchangeFailure:
        """Send one line and read one complete newline-terminated reply before `deadline`."""
        loop = asyncio.get_running_loop()
        exchange = self._exchange_fn or exchange_line
        try:
            async with asyncio.timeout_at(deadline):
                async with self._lock:
                    if self._closed:
                        return ExchangeFailure.CLOSED
                    if self._refused is not None:
                        return ExchangeFailure.REFUSED
                    if loop.time() >= deadline:
                        return ExchangeFailure.LATE
                    pending = self._ensure_start()
                    if pending is not None:
                        if not wait_for_start:
                            return ExchangeFailure.STARTING
                        await asyncio.shield(pending)
                        if self._closed:
                            return ExchangeFailure.CLOSED
                        if self._refused is not None:
                            return ExchangeFailure.REFUSED
                        if loop.time() >= deadline:
                            return ExchangeFailure.LATE
                    process = self._process
                    if process is None:
                        return ExchangeFailure.EXITED
                    try:
                        reply = await exchange(process, line)
                    except asyncio.CancelledError:
                        # No request IDs on the pipe: retire before releasing the lock.
                        self._replace(process)
                        raise
                    except (OSError, ValueError):
                        reply = b""
                    if not reply.endswith(b"\n"):
                        self._log.warning("%s stopped answering. Starting it again.", self._name)
                        self._replace(process)
                        return ExchangeFailure.EXITED
                    if loop.time() >= deadline:
                        # A whole reply was consumed even if the event loop resumed late.
                        return ExchangeFailure.LATE
                    return reply
        except TimeoutError:
            self._log.warning("%s deadline expired while waiting for a reply.", self._name)
            return ExchangeFailure.LATE

    def _replace(self, process: asyncio.subprocess.Process) -> None:
        # Detach synchronously before unlocking the exchange.
        self._process = None
        self._transition = asyncio.create_task(self._launch(previous=process))

    async def _launch(self, *, previous: asyncio.subprocess.Process | None = None) -> None:
        if previous is not None:
            await end_process(previous)
        if self._closed:
            return
        spawn = self._spawn_exec or asyncio.create_subprocess_exec
        try:
            process = await spawn(
                self.program,
                stdin=asyncio.subprocess.PIPE,
                stdout=asyncio.subprocess.PIPE,
            )
        except OSError as exc:
            if exc.errno in (
                errno.ENOENT,
                errno.ENOTDIR,
                errno.EISDIR,
                errno.ENOEXEC,
                errno.EACCES,
                errno.EPERM,
            ):
                self._refused = self._not_runnable
            self._log.error("%s cannot run (%s).", self._name, type(exc).__name__)
            return
        self._launching = process
        ready = False
        try:
            if self._closed:
                return
            assert process.stdout is not None
            try:
                async with asyncio.timeout(self.greeting_timeout):
                    first = await process.stdout.readline()
            except TimeoutError:
                self._log.warning("%s timed out naming its keys. A later question can retry.", self._name)
                return
            except OSError as exc:
                self._log.warning("%s greeting failed (%s). A later question can retry.", self._name, type(exc).__name__)
                return
            except ValueError:
                first = b""
            if self._closed:
                return
            if not first.endswith(b"\n"):
                self._log.error("%s did not supply a complete greeting.", self._name)
                self._refused = self._not_runnable
            else:
                if self._strict_utf8_greeting:
                    try:
                        greeting = first.decode("utf-8")
                    except UnicodeDecodeError:
                        self._log.error("%s greeting is not valid UTF-8.", self._name)
                        self._refused = self._other_names
                        return
                else:
                    greeting = first.decode("utf-8", "replace")
                if not self._same_names(greeting):
                    self._log.error("%s names other keys or values than this worker.", self._name)
                    self._refused = self._other_names
                else:
                    self._process = process
                    ready = True
        finally:
            self._launching = None
            if not ready:
                self._process = None
                await end_process(process)

    async def close(self) -> None:
        self._closed = True
        if self._launching is not None:
            kill_process(self._launching)
        if self._process is not None:
            kill_process(self._process)
        async with self._lock:
            if self._transition is not None:
                await asyncio.shield(self._transition)
            if self._process is not None:
                self._replace(self._process)
                assert self._transition is not None
                await asyncio.shield(self._transition)
