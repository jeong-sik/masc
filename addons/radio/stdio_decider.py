"""Single-process NDJSON stdio line-protocol supervisor for awaited questions.

Process startup, greeting, retirement and serialized exchanges share the
station's event loop. A helper with work outside the request stream can also
be restarted on exit. The broadcast clock owns its own blocking exchange.
"""
from __future__ import annotations

import asyncio
from collections.abc import Callable
import contextlib
from enum import StrEnum
import errno
import logging
import math
from typing import Generic, TypeVar

RefusalT = TypeVar("RefusalT")


class ExchangeFailure(StrEnum):
    CLOSED = "closed"
    REFUSED = "refused"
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
        arguments: tuple[str, ...] = (),
        stream_limit: int = 64 * 1024,
        retry_incomplete_greeting: bool = False,
    ) -> None:
        self.program = program
        self._arguments = arguments
        self._stream_limit = stream_limit
        self._retry_incomplete_greeting = retry_incomplete_greeting
        self._name = name
        self._log = logger
        self.greeting_timeout = greeting_timeout
        self._same_names = same_names
        self._not_runnable = not_runnable
        self._other_names = other_names
        # One lifecycle task owns process creation, name negotiation and retirement.
        # `_process` is published only after greeting succeeds; `_launching` lets
        # `close()` terminate an in-flight spawn/handshake immediately.
        self._process: asyncio.subprocess.Process | None = None
        self._launching: asyncio.subprocess.Process | None = None
        self._transition: asyncio.Task[None] | None = None
        self._shutdown = asyncio.Event()
        self._supervisor: asyncio.Task[None] | None = None
        self._restart_after: float | None = None
        self._waiting_to_restart = False
        # One question at a time on the pipe: an answer belongs to the line written before it.
        self._lock = asyncio.Lock()
        # Set once and kept: another version or a missing program will not change by retrying.
        self._refused: RefusalT | None = None

    @property
    def _closed(self) -> bool:
        return self._shutdown.is_set()

    @property
    def refused(self) -> RefusalT | None:
        return self._refused

    @property
    def running(self) -> bool:
        """It has named its keys and has not stopped answering since."""
        return self._process is not None

    def start(self, *, restart_after: float | None = None) -> None:
        """Start now. Supervise helpers with independent work only when explicitly requested."""
        if self._closed or self._refused is not None:
            return
        if restart_after is not None and self._supervisor is None:
            if not math.isfinite(restart_after) or restart_after <= 0:
                raise ValueError("The restart delay must be positive and finite")
            self._restart_after = restart_after
            self._supervisor = asyncio.create_task(self._supervise())
        self._ensure_start()

    async def _supervise(self) -> None:
        while not self._closed and self._refused is None:
            pending = self._ensure_start()
            if pending is not None:
                await asyncio.shield(pending)
                continue
            process = self._process
            assert process is not None
            status = await process.wait()
            # An exchange may still be consuming the last line, or may have
            # arranged its own replacement. Only retire the child we waited for.
            async with self._lock:
                if not self._closed and self._process is process:
                    self._log.warning("%s exited (%s). Scheduling a restart.", self._name, status)
                    self._replace(process)

    def _ensure_start(self) -> asyncio.Task[None] | None:
        pending = self._transition
        if pending is not None and not pending.done():
            return pending
        if self._closed or self._refused is not None or self._process is not None:
            return None
        delay = self._restart_after if pending is not None else None
        self._schedule(delay=delay)
        return self._transition

    def _schedule(self, *, delay: float | None, previous: asyncio.subprocess.Process | None = None) -> None:
        # Publish the delay before scheduling. An incoming question can arrive
        # before the launch coroutine has had its first turn.
        self._waiting_to_restart = delay is not None
        self._transition = asyncio.create_task(self._launch(previous=previous, delay=delay))

    async def request_until(self, line: str, deadline: float) -> bytes | ExchangeFailure:
        """Send one line and read one complete newline-terminated reply before `deadline`."""
        loop = asyncio.get_running_loop()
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
                    if self._waiting_to_restart:
                        return ExchangeFailure.EXITED
                    if pending is not None:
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
                        reply = await exchange_line(process, line)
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
        self._schedule(previous=process, delay=self._restart_after)

    async def _launch(self, *, previous: asyncio.subprocess.Process | None = None, delay: float | None = None) -> None:
        if previous is not None:
            await end_process(previous)
        # A question during this delay cannot accelerate a retry or queue for it.
        if delay is not None and not self._closed:
            with contextlib.suppress(TimeoutError):
                await asyncio.wait_for(self._shutdown.wait(), delay)
        self._waiting_to_restart = False
        if self._closed:
            return
        try:
            process = await asyncio.create_subprocess_exec(
                self.program, *self._arguments, limit=self._stream_limit,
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
                self._log.warning("%s timed out naming its keys.", self._name)
                return
            except OSError as exc:
                self._log.warning("%s greeting failed (%s).", self._name, type(exc).__name__)
                return
            except ValueError:
                first = b""
            if self._closed:
                return
            if not first.endswith(b"\n"):
                self._log.error("%s did not supply a complete greeting.", self._name)
                if not self._retry_incomplete_greeting:
                    self._refused = self._not_runnable
            else:
                try:
                    greeting = first.decode("utf-8")
                except UnicodeDecodeError:
                    self._log.error("%s greeting is not valid UTF-8.", self._name)
                    self._refused = self._other_names
                    return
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
        self._shutdown.set()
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
        if self._supervisor is not None:
            await asyncio.shield(self._supervisor)
