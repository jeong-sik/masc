"""Stage 1 of the radio core RFC (#60381 §6): record the model's choice beside the clock's.

Nothing here starts, stops or delays audio. At each channel's decision point
the shadow builds the channel state and sends it to masc-radio-decide. After
the tick it reads what the Python clock did and writes one JSON line to the
state folder whenever the pair of choices changes. It also writes a line when
the segment on air changed between two ticks, which is a tool's cut or start.
"""
from __future__ import annotations

import asyncio
import contextlib
from dataclasses import dataclass
import json
import logging
import os
from pathlib import Path
from typing import TYPE_CHECKING, BinaryIO

from clock_decider import Decider, Unanswered
from clock_model import Action, Deadline, Refusal, Request, World
from clock_state import playing, taken, world
from programme_music import MusicKind

if TYPE_CHECKING:
    from air import AirEngine
    from models import ChannelConfig, StationConfig

LOG = logging.getLogger("radio.clock")
LOG_NAME = "clock-shadow.jsonl"


@dataclass(frozen=True, slots=True)
class Asked:
    served: int
    world: World
    asked_ahead: bool
    bound: Deadline
    before: dict | None
    # The queue at the decision point. A start from it is the model's `queue` or `panel`.
    queued: frozenset[str]
    answer: asyncio.Task[Action | Refusal | Unanswered]


def _model(answer: Action | Refusal | Unanswered) -> str | dict[str, str]:
    if isinstance(answer, Refusal):
        return {"refused": answer.reason}
    if isinstance(answer, Unanswered):
        return {"unanswered": answer.value}
    return answer.value


type Choice = tuple[Action, Action | Refusal | Unanswered, dict[str, object] | None]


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
    """Three calls per channel tick: `between` at its start, `before` at the decision point, `after` at its end.

    The shadow only observes. A fault in it is recorded once and never stops the tick,
    so each call catches every exception. The tick never waits for the decider:
    `after` leaves the answer to a task that writes the line when it arrives.
    """

    def __init__(self, decider: Decider, state_dir: Path) -> None:
        self.decider = decider
        self.path = state_dir / LOG_NAME
        self._file: BinaryIO | None = None
        # The last line written per channel: a pair of choices or an error.
        self._last: dict[str, Choice | str] = {}
        # The first failure per channel during an outage of the shared log.
        self._gaps: dict[str, tuple[str, dict[str, object]]] = {}
        self._after: dict[str, str | None] = {}
        # Each channel's segment on air and its end when this shadow first saw it.
        # Only `AirEngine._music_exit` moves a playing segment's end earlier.
        self._first_end: dict[str, tuple[str, float | None]] = {}
        self._asked: dict[str, Asked] = {}
        self._records: set[asyncio.Task[None]] = set()

    def _write(self, line: dict[str, object]) -> None:
        encoded = (json.dumps(line, ensure_ascii=False, separators=(",", ":")) + "\n").encode("utf-8")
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

    def _error(self, now: float, channel: str, step: str, exc: Exception) -> None:
        key = f"error:{step}:{type(exc).__name__}"
        if self._last.get(channel) != key and channel not in self._gaps:
            LOG.warning("Clock shadow could not %s on %s (%s)", step, channel, type(exc).__name__)
            line: dict[str, object] = {"at": now, "channel": channel, "state_error": type(exc).__name__, "step": step}
            self._gaps[channel] = (key, line)
        with contextlib.suppress(OSError):
            self._flush_gaps()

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
                self._write({"at": now, "channel": channel, "between_ticks": {
                    "was": seen, "now": now_id, "air": playing(air, current).value if current else None}})
        except Exception as exc:  # noqa: BLE001
            self._error(now, channel, "between", exc)

    def before(self, air: AirEngine, ch: ChannelConfig, st: StationConfig, now: float, ended: dict | None) -> None:
        """At the decision point, after what had to end has ended: build the state and send it."""
        self._asked.pop(ch.id, None)
        try:
            kept = self._cut_short(air, ch.id, ended)
            reading = world(air, ch, st, now, ended, kept)
            request = Request(reading.served, reading.world)
            self._asked[ch.id] = Asked(
                reading.served, reading.world, reading.asked_ahead, reading.bound,
                reading.before, reading.queued,
                asyncio.create_task(self.decider.ask(request, st.decide_timeout_seconds)))
        except Exception as exc:  # noqa: BLE001
            self._error(now, ch.id, "read", exc)

    def after(self, air: AirEngine, channel: str, now: float) -> None:
        """At the end of the tick: read what the clock did and leave the answer to a recording task."""
        asked = self._asked.pop(channel, None)
        try:
            current = air.store.current_segment(channel)
            self._see(channel, current)
            self._after[channel] = current["id"] if current else None
            if asked is None:
                return
            python = taken(air, asked.before, current, now, asked.queued)
            line: dict[str, object] = {"served": asked.served, "bound": asked.bound.value, "python": python.value}
            if current is not None and python.starts:
                play = air.store.station_play(current["id"])
                line["started"] = {"id": current["id"], "kind": current["kind"], "title": current["title"],
                                   "air": playing(air, current).value, "station": play[0] if play else None}
            if asked.before is not None and python is not Action.CONTINUE:
                line["cut"] = asked.before["id"]
            if asked.asked_ahead:
                line["asked_ahead"] = True
        except Exception as exc:  # noqa: BLE001
            self._error(now, channel, "record", exc)
            return
        task = asyncio.create_task(self._record(channel, asked, python, line, now))
        self._records.add(task)
        task.add_done_callback(self._records.discard)

    async def _record(self, channel: str, asked: Asked, python: Action, line: dict[str, object], now: float) -> None:
        try:
            model = await asked.answer
            self._flush_gaps()
            # Retain the countdown only where a change can alter §6.1's verdict.
            evidence = None
            if model is not python:
                state = asked.world.as_json()
                del state["left"]
                evidence = {**line, "world": state, "crosses": _deadline_key(asked.world, asked.bound, python)}
            key = (python, model, evidence)
            if self._last.get(channel) == key:
                return
            self._write({**line, "at": now, "channel": channel, "world": asked.world.as_json(), "model": _model(model)})
            self._last[channel] = key
        except Exception as exc:  # noqa: BLE001
            self._error(now, channel, "record", exc)

    async def settled(self) -> None:
        """Wait until every answer already asked for is written."""
        while self._records:
            await asyncio.gather(*self._records, return_exceptions=True)

    async def close(self) -> None:
        for asked in self._asked.values():
            asked.answer.cancel()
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
