"""Stage 1 of the radio core RFC (#60381 §6): record the model's choice beside the clock's.

Nothing here starts, stops or delays audio. At each channel's decision point
the shadow builds the channel state and sends it to masc-radio-decide. After
the tick it reads what the Python clock did and writes one JSON line to the
state folder whenever the pair of choices changes. It also writes a line when
the segment on air changed between two ticks, which is a tool's cut or start.
"""
from __future__ import annotations

import asyncio
from dataclasses import dataclass
import json
import logging
from pathlib import Path
from typing import TYPE_CHECKING, TextIO

from clock_decider import Decider, Unanswered
from clock_model import Action, Refusal, Request, World
from clock_state import QUEUE_LOOKAHEAD, playing, taken, world

if TYPE_CHECKING:
    from air import AirEngine
    from models import ChannelConfig, StationConfig

LOG = logging.getLogger("radio.clock")
LOG_NAME = "clock-shadow.jsonl"


@dataclass(frozen=True, slots=True)
class Asked:
    served: int
    world: World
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


class ClockShadow:
    """Three calls per channel tick: `between` at its start, `before` at the decision point, `after` at its end.

    The shadow only observes. A fault in it is recorded once and never stops the tick,
    so each call catches every exception. The tick never waits for the decider:
    `after` leaves the answer to a task that writes the line when it arrives.
    """

    def __init__(self, decider: Decider, state_dir: Path) -> None:
        self.decider = decider
        self.path = state_dir / LOG_NAME
        self._file: TextIO | None = None
        # The last line written per channel: a pair of choices or an error.
        self._last: dict[str, str] = {}
        self._after: dict[str, str | None] = {}
        self._asked: dict[str, Asked] = {}
        self._records: set[asyncio.Task[None]] = set()

    def _write(self, line: dict[str, object]) -> None:
        if self._file is None:
            self._file = self.path.open("a", encoding="utf-8")
        self._file.write(json.dumps(line, ensure_ascii=False, separators=(",", ":")) + "\n")
        self._file.flush()

    def _error(self, now: float, channel: str, step: str, exc: Exception) -> None:
        key = f"error:{step}:{type(exc).__name__}"
        if self._last.get(channel) == key:
            return
        self._last[channel] = key
        LOG.warning("Clock shadow could not %s on %s (%s)", step, channel, type(exc).__name__)
        try:
            self._write({"at": now, "channel": channel, "state_error": type(exc).__name__, "step": step})
        except OSError:
            pass

    def between(self, air: AirEngine, channel: str, now: float) -> None:
        """At the start of the tick: record a segment that changed since the last tick ended."""
        try:
            current = air.store.current_segment(channel)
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
            served, state = world(air, ch, st, now, ended)
            queued = frozenset(seg["id"] for seg in air.store.queued_segments(ch.id, limit=QUEUE_LOOKAHEAD))
            self._asked[ch.id] = Asked(
                served, state, air.store.current_segment(ch.id), queued,
                asyncio.create_task(self.decider.ask(Request(served, state), st.decide_timeout_seconds)))
        except Exception as exc:  # noqa: BLE001
            self._error(now, ch.id, "read", exc)

    def after(self, air: AirEngine, channel: str, now: float) -> None:
        """At the end of the tick: read what the clock did and leave the answer to a recording task."""
        asked = self._asked.pop(channel, None)
        try:
            current = air.store.current_segment(channel)
            self._after[channel] = current["id"] if current else None
            if asked is None:
                return
            python = taken(air, asked.before, current, now, asked.queued)
            line: dict[str, object] = {"at": now, "channel": channel, "served": asked.served,
                                       "world": asked.world.as_json(), "python": python.value}
            if current is not None and python not in (Action.CONTINUE, Action.STOP, Action.SILENCE):
                line["started"] = {"id": current["id"], "kind": current["kind"], "title": current["title"]}
            if asked.before is not None and python is not Action.CONTINUE:
                line["cut"] = asked.before["id"]
        except Exception as exc:  # noqa: BLE001
            self._error(now, channel, "record", exc)
            return
        task = asyncio.create_task(self._record(channel, asked.answer, python, line, now))
        self._records.add(task)
        task.add_done_callback(self._records.discard)

    async def _record(self, channel: str, answer: asyncio.Task[Action | Refusal | Unanswered],
                      python: Action, line: dict[str, object], now: float) -> None:
        try:
            model = _model(await answer)
            key = json.dumps([python.value, model])
            if self._last.get(channel) == key:
                return
            self._last[channel] = key
            self._write({**line, "model": model})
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
        if self._file is not None:
            self._file.close()
            self._file = None
