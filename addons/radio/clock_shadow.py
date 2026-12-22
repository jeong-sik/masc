"""Stage 1 of the radio core RFC (#60381 §6): record the model's choice beside the clock's.

Nothing here starts, stops or delays audio. At each channel's decision point
the shadow builds the channel state and sends it to masc-radio-decide. After
the tick it reads what the Python clock did and writes one JSON line to the
state folder whenever the pair of choices or the evidence for a difference
changes. Matching timed starts also retain their occurrence and material.
A tool's cut or start between ticks gets a separate line.
"""
from __future__ import annotations

import asyncio
from collections import deque
from collections.abc import Iterator
import contextlib
from dataclasses import dataclass
from functools import partial
import logging
import os
from pathlib import Path
from typing import TYPE_CHECKING, BinaryIO

from clock_decider import Decider
from clock_model import Action, Deadline, Observation, Refusal, Request, Start, Unanswered, World, log_line
from clock_state import playing, taken, world
from programme_music import MusicKind

if TYPE_CHECKING:
    from air import AirEngine
    from models import ChannelConfig, StationConfig

LOG = logging.getLogger("radio.clock")
LOG_NAME = "clock-shadow.jsonl"


@dataclass(frozen=True, slots=True)
class Asked:
    request: Request
    asked_ahead: bool
    bound: Deadline
    before: dict | None
    # The queue at the decision point. A start from it is the model's `queue` or `panel`.
    queued: frozenset[str]
    answer: asyncio.Task[Action | Refusal | Unanswered]


@dataclass(frozen=True, slots=True)
class Decision:
    at: float
    request: Request
    observation: Observation
    answer: asyncio.Task[Action | Refusal | Unanswered]


@dataclass(frozen=True, slots=True)
class BetweenTicks:
    at: float
    change: dict[str, object]


@dataclass(frozen=True, slots=True)
class Fault:
    at: float
    step: str
    reason: str


type Entry = Decision | BetweenTicks | Fault
type Evidence = tuple[int, Observation, dict[str, object], bool]
type Change = tuple[Action, Action | Refusal | Unanswered, Evidence | None]


def _deadline_key(world: World, bound: Deadline, choice: Action) -> bool:
    """Keep distinct countdown windows when compressing repeated observations.

    The report replays the actual seconds from each retained row.
    """
    length = world.song if choice is Action.SONG else world.part if choice is Action.READ else None
    return bound is Deadline.TIMED_MINUTE and length is not None and length > world.left


def _at_boundary(output: BinaryIO, encoded: bytes, *, fault: bool) -> bytes:
    """After a restart or failed append, keep a damaged tail separate from the next observation."""
    end = output.seek(0, os.SEEK_END)
    if not end:
        return encoded
    size = min(end, len(encoded) if fault else 1)
    output.seek(-size, os.SEEK_END)
    tail = output.read(size)
    if len(tail) != size:
        raise OSError("could not read clock log boundary")
    if tail.endswith(b"\n"):
        return encoded
    if fault:
        body = encoded[:-1]
        # All of a pending fault except its newline may already be present.
        if (end == len(body) and tail == body) or tail == b"\n" + body:
            return b"\n"
    return b"\n" + encoded


class ClockShadow:
    """Observe each channel tick around the decision point where `before` asks the model.

    The shadow only observes. A fault in it is recorded once and never stops the tick,
    so each call catches every exception. The tick never waits for the decider:
    each channel publishes its ready prefix when an answer arrives.
    """

    def __init__(self, decider: Decider, state_dir: Path) -> None:
        self.decider = decider
        self.path = state_dir / LOG_NAME
        self._file: BinaryIO | None = None
        # The last line written per channel: a pair of choices or an error.
        self._last: dict[str, Change | str] = {}
        # The first failure per channel during an outage of the shared log.
        self._gaps: dict[str, tuple[str, dict[str, object]]] = {}
        self._after: dict[str, str | None] = {}
        # Each channel's segment on air and its end when this shadow first saw it.
        # Only `AirEngine._music_exit` moves a playing segment's end earlier.
        self._first_end: dict[str, tuple[str, float | None]] = {}
        self._asked: dict[str, Asked] = {}
        self._records: set[asyncio.Task[object]] = set()
        self._pending: dict[str, deque[Entry]] = {}

    def _discard(self, asked: Asked | None) -> None:
        """An answer without an observation cannot be attributed to a later tick."""
        if asked is None:
            return
        task = asked.answer
        task.cancel()
        self._records.add(task)
        task.add_done_callback(self._retired)

    def _retired(self, task: asyncio.Task[object]) -> None:
        self._records.discard(task)
        if not task.cancelled():
            # The answer may already have failed before observation was lost.
            task.exception()

    @contextlib.contextmanager
    def observing(self, air: AirEngine, channel: str, now: float) -> Iterator[None]:
        """Own the question until the channel finishes, fails or is cancelled."""
        self.between(air, channel, now)
        # Consume the last observation. Only a successful end read can
        # establish a new baseline, including an observed silent channel.
        self._after.pop(channel, None)
        try:
            yield
        except (Exception, asyncio.CancelledError) as exc:
            self._discard(self._asked.pop(channel, None))
            self._error(now, channel, "tick", exc)
            raise
        else:
            self.after(air, channel, now)

    def _write(self, line: dict[str, object]) -> None:
        encoded = log_line(line)
        output = self._file
        try:
            if output is None:
                output = self.path.open("a+b", buffering=0)
                encoded = _at_boundary(output, encoded, fault="state_error" in line)
                self._file = output
            remaining = memoryview(encoded)
            while remaining:
                written = output.write(remaining)
                if not written:
                    raise OSError("clock log write made no progress")
                remaining = remaining[written:]
        except OSError:
            self._file = None
            if output is not None:
                with contextlib.suppress(OSError):
                    output.close()
            raise

    def _flush_gaps(self) -> None:
        """Publish missing evidence ahead of subsequent observations, including on another channel."""
        while self._gaps:
            channel = next(iter(self._gaps))
            key, line = self._gaps[channel]
            self._write(line)
            del self._gaps[channel]
            self._last[channel] = key

    def _error(self, now: float, channel: str, step: str, exc: Exception | asyncio.CancelledError) -> None:
        self._enqueue(channel, Fault(now, step, type(exc).__name__))

    def _publish_fault(self, channel: str, fault: Fault) -> None:
        key = f"error:{fault.step}:{fault.reason}"
        if self._last.get(channel) != key and channel not in self._gaps:
            LOG.warning("Clock shadow could not %s on %s (%s)", fault.step, channel, fault.reason)
            line: dict[str, object] = {"at": fault.at, "channel": channel,
                                       "state_error": fault.reason, "step": fault.step}
            self._gaps[channel] = (key, line)
        with contextlib.suppress(OSError):
            self._flush_gaps()

    def _enqueue(self, channel: str, entry: Entry) -> None:
        # An answer may arrive after a later answer, cut or fault. Append in
        # tick order and keep the answers concurrent. No other channel waits.
        queue = self._pending.get(channel)
        if queue is None:
            self._pending[channel] = queue = deque()
        queue.append(entry)
        if isinstance(entry, Decision):
            self._records.add(entry.answer)
            entry.answer.add_done_callback(partial(self._answered, channel))
        else:
            self._publish_ready(channel)

    def _answered(self, channel: str, answer: asyncio.Task[object]) -> None:
        self._retired(answer)
        self._publish_ready(channel)

    def _publish_ready(self, channel: str) -> None:
        queue = self._pending.get(channel)
        while queue:
            entry = queue[0]
            if isinstance(entry, Decision) and not entry.answer.done():
                return
            queue.popleft()
            if isinstance(entry, Fault):
                self._publish_fault(channel, entry)
                continue
            try:
                self._flush_gaps()
                if isinstance(entry, BetweenTicks):
                    self._write({"at": entry.at, "channel": channel, "between_ticks": entry.change})
                else:
                    self._record(channel, entry)
            except (Exception, asyncio.CancelledError) as exc:
                step = "between" if isinstance(entry, BetweenTicks) else "record"
                self._publish_fault(channel, Fault(entry.at, step, type(exc).__name__))
        self._pending.pop(channel, None)

    def _see(self, channel: str, segment: dict | None) -> None:
        if segment is not None and self._first_end.get(channel, ("", None))[0] != segment["id"]:
            self._first_end[channel] = (segment["id"], segment["ends_at"])

    def _cut_short(self, air: AirEngine, channel: str, ended: dict | None) -> dict | None:
        """A `[[gap]]` song that ended in this tick because the clock had moved its end earlier.

        The opening and the signal keep their beat exits under the model (RFC #60381 §3.5).
        """
        if ended is None or (first := self._first_end.get(channel)) is None or first[0] != ended["id"]:
            return None
        planned, end = first[1], ended["ends_at"]
        play = air.store.station_play(ended["id"])
        return (ended if planned is not None and end is not None and end < planned
                and play is not None and play[0] == MusicKind.GAP.value else None)

    def between(self, air: AirEngine, channel: str, now: float) -> None:
        """At the start of the tick: record a segment that changed since the last tick ended."""
        try:
            self._flush_gaps()
            current = air.store.current_segment(channel)
            self._see(channel, current)
            now_id = current["id"] if current else None
            seen = self._after.get(channel, now_id)
            if now_id != seen:
                self._enqueue(channel, BetweenTicks(now, {
                    "was": seen, "now": now_id, "air": playing(air, current).air.value if current else None}))
        except Exception as exc:  # noqa: BLE001
            self._error(now, channel, "between", exc)

    def before(self, air: AirEngine, ch: ChannelConfig, st: StationConfig, now: float, ended: dict | None) -> None:
        """At the decision point, after what had to end has ended: build the state and send it."""
        self._discard(self._asked.pop(ch.id, None))
        try:
            kept = self._cut_short(air, ch.id, ended)
            reading = world(air, ch, st, now, ended, kept)
            request = Request(reading.served, reading.world)
            self._asked[ch.id] = Asked(
                request, reading.asked_ahead, reading.bound,
                reading.before, reading.queued,
                asyncio.create_task(self.decider.ask(request, st.decide_timeout_seconds)))
        except Exception as exc:  # noqa: BLE001
            self._error(now, ch.id, "read", exc)

    def after(self, air: AirEngine, channel: str, now: float) -> None:
        """Capture what aired at this cut. Its answer can still be in flight."""
        asked = self._asked.pop(channel, None)
        try:
            current = air.store.current_segment(channel)
            self._see(channel, current)
            self._after[channel] = current["id"] if current else None
            if asked is None:
                return
            python, started = taken(air, asked.before, current, now, asked.queued)
            item = None
            if started is not None:
                assert current is not None
                item = Start(current["id"], current["kind"], current["title"], started.air, started.station)
            cut = asked.before["id"] if asked.before is not None and python is not Action.CONTINUE else None
            observation = Observation(python, asked.bound, item, cut, asked.asked_ahead)
        except Exception as exc:  # noqa: BLE001
            self._discard(asked)
            self._error(now, channel, "record", exc)
            return
        self._enqueue(channel, Decision(now, asked.request, observation, asked.answer))

    def _record(self, channel: str, entry: Decision) -> None:
        request, observation = entry.request, entry.observation
        model = entry.answer.result()
        # Retain the countdown only where a change can alter §6.1's verdict.
        evidence = None
        # Two starts can both say "timed" and still disagree on the
        # booking. Preserve the occurrence, served slot and actual start.
        if model is not observation.choice or model is Action.TIMED:
            state = request.world.as_json()
            del state["left"]
            evidence = (request.served, observation, state,
                        _deadline_key(request.world, observation.bound, observation.choice))
        key = (observation.choice, model, evidence)
        if self._last.get(channel) == key:
            return
        self._write(observation.record(request, model, at=entry.at, channel=channel))
        self._last[channel] = key

    async def settled(self) -> None:
        """Wait until every answer already asked for is written."""
        while self._records:
            # Cancelling a waiter must not cancel the records. A completed
            # task can still have its removal callback waiting for a turn.
            done, _ = await asyncio.wait(self._records)
            self._records.difference_update(done)
        # Completion callbacks can still be queued for already finished answers.
        for channel in tuple(self._pending):
            self._publish_ready(channel)

    async def close(self) -> None:
        for asked in self._asked.values():
            self._discard(asked)
        self._asked.clear()
        await self.settled()
        await self.decider.close()
        try:
            self._flush_gaps()
        except OSError:
            LOG.warning("Clock log closed with unpublished failures on %s", ", ".join(self._gaps))
        if self._file is not None:
            try:
                self._file.close()
            except OSError as exc:
                LOG.warning("Could not close clock log (%s)", type(exc).__name__)
            self._file = None
