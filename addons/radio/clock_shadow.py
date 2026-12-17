"""Stage 1 of the radio core RFC (#60381 §6): record the model's choice beside the clock's.

Nothing here starts, stops or delays audio. Before each channel's tick the
shadow builds the channel state and sends it to masc-radio-decide. After the
tick it reads what the Python clock did and writes one JSON line to the state
folder whenever the pair of choices changes. It also writes a line when the
segment on air changed between two ticks, which is a tool's cut or start.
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
from clock_state import elapsed, playing, taken, world

if TYPE_CHECKING:
    from air import AirEngine
    from models import ChannelConfig, StationConfig

LOG = logging.getLogger("radio.clock")
LOG_NAME = "clock-shadow.jsonl"


@dataclass(frozen=True, slots=True)
class Asked:
    channel: str
    served: int
    world: World
    before: dict | None
    answer: asyncio.Task[Action | Refusal | Unanswered]


def _model(answer: Action | Refusal | Unanswered) -> str | dict[str, str]:
    if isinstance(answer, Refusal):
        return {"refused": answer.reason}
    if isinstance(answer, Unanswered):
        return {"unanswered": answer.value}
    return answer.value


class ClockShadow:
    def __init__(self, decider: Decider, state_dir: Path) -> None:
        self.decider = decider
        self.path = state_dir / LOG_NAME
        self._file: TextIO | None = None
        self._pairs: dict[str, tuple[str, str]] = {}
        self._after: dict[str, str | None] = {}

    def _write(self, line: dict[str, object]) -> None:
        if self._file is None:
            self._file = self.path.open("a", encoding="utf-8")
        self._file.write(json.dumps(line, ensure_ascii=False, separators=(",", ":")) + "\n")
        self._file.flush()

    def before(self, air: AirEngine, ch: ChannelConfig, st: StationConfig, now: float) -> Asked | None:
        """Build the state the tick is about to decide on and send it. Never waits for the answer."""
        try:
            return self._ask(air, ch, st, now)
        # The shadow only observes. A fault in it is recorded and must never stop the broadcast.
        except Exception as exc:  # noqa: BLE001
            LOG.warning("Clock shadow could not read %s (%s)", ch.id, type(exc).__name__)
            self._error(now, ch.id, exc)
            return None

    def _error(self, now: float, channel: str, exc: Exception) -> None:
        self._pairs.pop(channel, None)
        try:
            self._write({"at": now, "channel": channel, "state_error": type(exc).__name__})
        except OSError:
            pass

    def _ask(self, air: AirEngine, ch: ChannelConfig, st: StationConfig, now: float) -> Asked:
        current = air.store.current_segment(ch.id)
        seen = self._after.get(ch.id, current["id"] if current else None)
        if (current["id"] if current else None) != seen:
            self._write({"at": now, "channel": ch.id, "between_ticks": {
                "was": seen, "now": current["id"] if current else None,
                "air": playing(air, current).value if current else None}})
        served, state = world(air, ch, st, now)
        request = Request(served, state)
        return Asked(ch.id, served, state, current,
                     asyncio.ensure_future(self.decider.ask(request, st.decide_timeout_seconds)))

    async def after(self, air: AirEngine, asked: Asked, now: float) -> None:
        """Read what the tick did, wait for the answer it was sent before, and record a changed pair."""
        try:
            await self._record(air, asked, now)
        except Exception as exc:  # noqa: BLE001
            LOG.warning("Clock shadow could not record %s (%s)", asked.channel, type(exc).__name__)
            self._error(now, asked.channel, exc)

    async def _record(self, air: AirEngine, asked: Asked, now: float) -> None:
        current = air.store.current_segment(asked.channel)
        python = taken(air, asked.before, current, now)
        self._after[asked.channel] = current["id"] if current else None
        model = _model(await asked.answer)
        pair = (python.value, json.dumps(model))
        if self._pairs.get(asked.channel) == pair:
            return
        self._pairs[asked.channel] = pair
        line: dict[str, object] = {"at": now, "channel": asked.channel, "served": asked.served,
                                   "world": asked.world.as_json(), "python": python.value, "model": model}
        if current is not None and python not in (Action.CONTINUE, Action.STOP, Action.SILENCE):
            line["started"] = {"id": current["id"], "kind": current["kind"], "title": current["title"]}
        if asked.before is not None and not elapsed(asked.before, now) and python is not Action.CONTINUE:
            line["cut"] = asked.before["id"]
        self._write(line)

    async def close(self) -> None:
        await self.decider.close()
        if self._file is not None:
            self._file.close()
            self._file = None
