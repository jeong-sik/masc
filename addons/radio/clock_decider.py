"""One masc-radio-decide process, asked one line at a time.

Live ticks prepare the program without sending a question. A song's timing
depends on the bookings at its start (RFC #60381 §3.6), so only the exchange
blocks the event loop, up to its timeout. If the program is still starting,
the song keeps its usual end.
"""
from __future__ import annotations

import asyncio
import contextlib
from dataclasses import asdict, dataclass, fields
from enum import StrEnum
import errno
import json
import logging
import socket
import subprocess
import time

from models import STATION_HANDSHAKE_TIMEOUT

LOG = logging.getLogger("radio.clock")

# Bound a complete reply, including the first line with the song and plan fields.
MAX_LINE_BYTES = 64 * 1024
# No later attempt can run a program that is missing or not executable.
NOT_RUNNABLE = frozenset({errno.ENOENT, errno.ENOTDIR, errno.EISDIR, errno.ENOEXEC, errno.EACCES, errno.EPERM})


@dataclass(frozen=True, slots=True)
class SongQuestion:
    """Where a presenter's song ends (RFC #60381 §3.6), in milliseconds."""

    now: int
    # The booked minute that aired last, 0 for none.
    served: int
    # The introduction that airs before the song, 0 for none.
    intro: int
    length: int
    # A booked minute that leaves the song less does not end it.
    least: int
    day: int
    closing: int | None
    # Booked minutes on the song's way that have a clip to air.
    booked: tuple[int, ...]

    def line(self) -> str:
        return json.dumps({"song": asdict(self)}, separators=(",", ":"), allow_nan=False)


@dataclass(frozen=True, slots=True)
class SongEnding:
    ends_at: int
    # The booked minute whose clip airs before the introduction and its song.
    clip: int | None


@dataclass(frozen=True, slots=True)
class Refusal:
    """The decider read the line and refused it, or answered something this side cannot read."""

    reason: str


class Unanswered(StrEnum):
    STARTING = "starting"
    LATE = "late"
    EXITED = "exited"
    OTHER_NAMES = "other_names"
    NOT_RUNNABLE = "not_runnable"


def names() -> dict[str, list[str]]:
    return {
        "song": [f.name for f in fields(SongQuestion)],
        "plan": [f.name for f in fields(SongEnding)],
    }


def names_line() -> str:
    return json.dumps({"names": names()}, separators=(",", ":"), allow_nan=False)


def _unique(pairs: list[tuple[str, object]]) -> dict[str, object]:
    # Escaped lone surrogates decode into strings that cannot be written to a UTF-8 log or report.
    for _, value in pairs:
        if isinstance(value, str):
            value.encode("utf-8")
    fields = dict(pairs)
    if len(fields) != len(pairs):
        raise ValueError("repeated key")
    return fields


def _invalid_number(name: str) -> None:
    raise ValueError(name)


def decode(line: str) -> object:
    """Use the same unambiguous JSON for the greeting and each answer."""
    return json.loads(line, object_pairs_hook=_unique, parse_constant=_invalid_number)


def same_names(line: str) -> bool:
    """Verify every name in the shared protocol before asking about a song."""
    try:
        return decode(line) == {"names": names()}
    except (ValueError, RecursionError):
        return False


def song_ending(line: str) -> SongEnding | Refusal:
    try:
        reply = decode(line)
    except (ValueError, RecursionError):
        return Refusal("the answer is not JSON")
    if isinstance(reply, dict) and len(reply) == 1:
        match next(iter(reply.items())):
            case "error", str(reason):
                return Refusal(reason)
            case "plan", {"ends_at": ends_at, "clip": clip, **rest} if not rest:
                # Booleans are int subclasses, but neither instant can be a boolean.
                if type(ends_at) is int and (clip is None or type(clip) is int):
                    return SongEnding(ends_at, clip)
    return Refusal("the answer is neither a plan nor an error")


@dataclass(frozen=True, slots=True)
class Child:
    process: subprocess.Popen[bytes]
    # The program's stdin and stdout. The event loop never reads it.
    link: socket.socket


@dataclass(frozen=True, slots=True)
class Greeting:
    """Started, but its list of names has not arrived whole."""

    child: Child
    until: float
    received: bytes = b""


@dataclass(frozen=True, slots=True)
class Ready:
    child: Child
    answered: bool = False


@dataclass(frozen=True, slots=True)
class AwaitingQuestion:
    """A failed warm start may only be retried for an actual question."""


def exchange(link: socket.socket, line: str, timeout: float) -> bytes:
    """Send one line and read up to the newline. A closed link ends the reply early.

    A program that has already written something is out of step: no reply is read from it.
    """
    until = time.monotonic() + timeout
    link.setblocking(False)
    with contextlib.suppress(BlockingIOError):
        link.recv(MAX_LINE_BYTES)
        return b""
    link.settimeout(timeout)
    link.sendall((line + "\n").encode("utf-8"))
    reply = b""
    while not reply.endswith(b"\n") and len(reply) <= MAX_LINE_BYTES:
        left = until - time.monotonic()
        if left <= 0:
            raise TimeoutError
        link.settimeout(left)
        part = link.recv(MAX_LINE_BYTES)
        if not part:
            break
        reply += part
    return reply


class Decider:
    def __init__(self, program: str, *, greeting_timeout: float = STATION_HANDSHAKE_TIMEOUT) -> None:
        self.program = program
        self.greeting_timeout = greeting_timeout
        # `Unanswered` is final: the program is missing, has other names, or this worker closed it.
        self._state: Greeting | Ready | AwaitingQuestion | Unanswered | None = None
        # Killed, not yet reaped.
        self._ended: list[subprocess.Popen[bytes]] = []

    def ready(self) -> Child | Unanswered:
        """Prepare between songs. A failed first start cannot spawn a child on every tick."""
        return self._prepare(for_question=False)

    def _prepare(self, *, for_question: bool) -> Child | Unanswered:
        self._ended = [process for process in self._ended if process.poll() is None]
        if isinstance(self._state, Greeting):
            self._state = self._greet(self._state)
        if isinstance(self._state, Ready) and (status := self._state.child.process.poll()) is not None:
            # The program can exit between songs. poll() has already reaped it.
            self._state.child.link.close()
            if self._state.answered:
                self._state = None
                LOG.warning("masc-radio-decide exited (%d). Starting it again.", status)
            else:
                self._state = AwaitingQuestion()
                LOG.warning("masc-radio-decide exited before its first answer (%d). Retry on demand.", status)
        if isinstance(self._state, AwaitingQuestion) and for_question:
            self._state = None
        if self._state is None:
            self._state = self._launch()
        match self._state:
            case Ready(child):
                return child
            case Unanswered():
                return self._state
            case AwaitingQuestion():
                return Unanswered.EXITED
            case Greeting():
                return Unanswered.STARTING

    def ask_song(self, question: SongQuestion, timeout: float) -> SongEnding | Refusal | Unanswered:
        line = question.line()
        child = self._prepare(for_question=True)
        if isinstance(child, Unanswered):
            return child
        try:
            reply = exchange(child.link, line, timeout)
        except TimeoutError:
            LOG.warning("masc-radio-decide did not answer within %g s. Starting it again.", timeout)
            missing = Unanswered.LATE
        except OSError as exc:
            LOG.warning("masc-radio-decide stopped answering (%s). Starting it again.", type(exc).__name__)
            missing = Unanswered.EXITED
        else:
            if reply.endswith(b"\n"):
                value = song_ending(reply.decode("utf-8", "replace"))
                self._state = Ready(child, answered=True)
                return value
            LOG.warning("masc-radio-decide stopped answering or wrote a line of its own. Starting it again.")
            missing = Unanswered.EXITED
        # Replies carry no number. What this program still sends would answer the next question.
        self._end(child)
        self._state = None
        return missing

    def _launch(self) -> Greeting | Unanswered | AwaitingQuestion:
        try:
            ours, theirs = socket.socketpair()
        except OSError as exc:
            LOG.warning("Cannot open a link to masc-radio-decide (%s).", type(exc).__name__)
            return AwaitingQuestion()
        with theirs:
            try:
                process = subprocess.Popen([self.program, "--songs"], stdin=theirs.fileno(), stdout=theirs.fileno())
            except OSError as exc:
                ours.close()
                LOG.error("masc-radio-decide cannot run (%s).", type(exc).__name__)
                return Unanswered.NOT_RUNNABLE if exc.errno in NOT_RUNNABLE else AwaitingQuestion()
        return Greeting(Child(process, ours), time.monotonic() + self.greeting_timeout)

    def _greet(self, greeting: Greeting) -> Greeting | Ready | Unanswered | AwaitingQuestion:
        """Read the part of the greeting that has arrived, without waiting for more."""
        child, received = greeting.child, greeting.received
        ended = False
        try:
            child.link.setblocking(False)
            while not received.endswith(b"\n") and len(received) <= MAX_LINE_BYTES and not ended:
                part = child.link.recv(MAX_LINE_BYTES)
                received += part
                ended = not part
        except BlockingIOError:
            if time.monotonic() < greeting.until:
                return Greeting(child, greeting.until, received)
            LOG.warning("masc-radio-decide timed out naming its keys. A later question can retry.")
            self._end(child)
            return AwaitingQuestion()
        except OSError as exc:
            LOG.warning("masc-radio-decide greeting failed (%s). A later question can retry.", type(exc).__name__)
            self._end(child)
            return AwaitingQuestion()
        if not received.endswith(b"\n"):
            LOG.error("masc-radio-decide did not supply a complete greeting.")
            self._end(child)
            return Unanswered.NOT_RUNNABLE
        if not same_names(received.decode("utf-8", "replace")):
            LOG.error("masc-radio-decide names other keys or values than this worker.")
            self._end(child)
            return Unanswered.OTHER_NAMES
        return Ready(child)

    def _end(self, child: Child) -> None:
        child.link.close()
        with contextlib.suppress(ProcessLookupError):
            child.process.kill()
        self._ended.append(child.process)

    async def close(self) -> None:
        if isinstance(self._state, Greeting | Ready):
            self._end(self._state.child)
        self._state = Unanswered.EXITED
        while self._ended:
            await asyncio.to_thread(self._ended.pop().wait)
