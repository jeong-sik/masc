"""The lines of `clock-shadow.jsonl`, read back into the model's types.

clock_shadow.py writes the log; clock_report.py judges it. A line whose keys or
values are not the model's is `Unreadable`, never a default.
"""

from __future__ import annotations

from dataclasses import dataclass
from datetime import UTC, datetime
from enum import StrEnum
from pathlib import Path

from clock_decider import Unanswered
from clock_model import Action, Air, Deadline, Head, Occurrence, Panel, Refusal, Regime, Slot, World, action_of, decode
from models import slug


def crosses_timed_minute(world: World, bound: Deadline, choice: Action) -> bool:
    """The time-dependent part of §6.1 used both when recording and when reading a choice."""
    length = world.song if choice is Action.SONG else world.part if choice is Action.READ else None
    return bound is Deadline.TIMED_MINUTE and length is not None and length > world.left


@dataclass(frozen=True, slots=True)
class Started:
    """What the Python clock started, as the shadow named it."""

    air: Air
    station: str | None

    def matches(self, choice: Action) -> bool:
        # A queued item can play news or a song. If the material itself
        # identifies a panel or queue start, it must be the same one.
        material = action_of(self.air)
        return (choice is material or (choice in (Action.QUEUE, Action.PANEL)
                                       and material not in (Action.QUEUE, Action.PANEL)))


@dataclass(frozen=True, slots=True)
class Pair:
    number: int
    at: float
    channel: str
    served: int
    world: World
    bound: Deadline
    python: Action
    model: Action | Refusal | Unanswered
    started: Started | None
    cut: bool
    asked_ahead: bool


@dataclass(frozen=True, slots=True)
class Between:
    number: int
    channel: str


@dataclass(frozen=True, slots=True)
class Fault:
    number: int
    at: float
    channel: str
    error: str


@dataclass(frozen=True, slots=True)
class Unreadable:
    number: int
    reason: str


type Line = Pair | Between | Fault | Unreadable


def _member[E: StrEnum](kind: type[E], value: object) -> E | None:
    return next((member for member in kind if member.value == value), None)


def _whole(value: object) -> int | None:
    return value if isinstance(value, int) and not isinstance(value, bool) and value >= 0 else None


def _time(value: object) -> float | None:
    if isinstance(value, bool) or not isinstance(value, int | float):
        return None
    try:
        at = float(value)
        datetime.fromtimestamp(at, UTC)
        return at
    except (OverflowError, ValueError, OSError):
        return None


def _lengths_valid(*values: object) -> bool:
    return all(value is None or _whole(value) is not None for value in values)


def world_of(value: object) -> World | None:
    """The state as the shadow wrote it, or None when a key or a value is not the model's."""
    match value:
        case {"regime": regime, "occurrence": occurrence, "slot": slot, "head": head, "turn": bool(turn),
              "panel": panel, "air": air, "left": left, "opening": opening, "song": song, "news": news,
              "report": report, "part": part, "ambience": bool(ambience), "listener": bool(listener),
              **rest} if not rest:
            pass
        case _:
            return None
    match occurrence:
        case None:
            due = None
        case {"slot": at, "paid": bool(paid), **rest} if not rest and _whole(at) is not None:
            due = Occurrence(at, paid)
        case _:
            return None
    regime_, slot_, head_ = _member(Regime, regime), _member(Slot, slot), _member(Head, head)
    panel_, air_, left_ = _member(Panel, panel), _member(Air, air), _whole(left)
    if (regime_ is None or slot_ is None or head_ is None or panel_ is None or air_ is None or left_ is None
            or not _lengths_valid(opening, song, news, report, part)):
        return None
    return World(regime=regime_, occurrence=due, slot=slot_, head=head_, turn=turn, panel=panel_, air=air_,
                 left=left_, opening=_whole(opening), song=_whole(song), news=_whole(news),
                 report=_whole(report), part=_whole(part), ambience=ambience, listener=listener)


def _model_of(value: object) -> Action | Refusal | Unanswered | None:
    match value:
        case str(name):
            return _member(Action, name)
        case {"refused": str(reason), **rest} if not rest:
            return Refusal(reason)
        case {"unanswered": str(name), **rest} if not rest:
            return _member(Unanswered, name)
        case _:
            return None


def _started_of(value: object, cut: object) -> Started | None:
    match value:
        case {"air": str(air), "station": str() | None as station, **rest} if rest.keys() <= {"id", "kind", "title"}:
            if "id" in rest:
                segment_id = rest["id"]
                if not isinstance(segment_id, str) or not segment_id.strip() or segment_id == cut:
                    return None
            kind = _member(Air, air)
            return None if kind is None or kind is Air.NOTHING else Started(kind, station)
        case _:
            return None


def read_line(number: int, text: str) -> Line:
    try:
        value = decode(text)
    except (ValueError, RecursionError):
        return Unreadable(number, "invalid or ambiguous JSON")
    match value:
        case {"at": at, "channel": str(channel), **rest} if channel:
            pass
        case _:
            return Unreadable(number, "no time or channel")
    try:
        slug(channel, "channel")
    except ValueError:
        return Unreadable(number, "invalid channel")
    when = _time(at)
    if when is None:
        return Unreadable(number, "invalid time")
    match rest:
        case {"between_ticks": {"was": str() | None as was, "now": str() | None as now, **extra}} if len(rest) == 1:
            if was == now or was == "" or now == "" or extra.keys() - {"air"}:
                return Unreadable(number, "invalid segment change")
            if "air" in extra:
                air = _member(Air, extra["air"])
                if ((now is None and extra["air"] is not None)
                        or (now is not None and (air is None or air is Air.NOTHING))):
                    return Unreadable(number, "air disagrees with the change between ticks")
            return Between(number, channel)
        case {"state_error": str(error)} if rest.keys() <= {"state_error", "step"}:
            return Fault(number, when, channel, error)
        case {"served": served, "world": world, "bound": bound, "python": str(python), "model": model, **extra}:
            if (extra.keys() - {"started", "cut", "asked_ahead"}
                    or ("cut" in extra and not (isinstance(extra["cut"], str) and extra["cut"].strip()))
                    or ("asked_ahead" in extra and not isinstance(extra["asked_ahead"], bool))):
                return Unreadable(number, "invalid pair evidence")
            state, chosen, answered = world_of(world), _member(Action, python), _model_of(model)
            served_, bound_ = _whole(served), _member(Deadline, bound)
            if state is None or chosen is None or answered is None or served_ is None or bound_ is None:
                return Unreadable(number, "a pair whose state or choices are not the model's")
            if chosen.starts != ("started" in extra):
                return Unreadable(number, "start disagrees with the clock choice")
            playing = state.air is not Air.NOTHING
            if (chosen in (Action.CONTINUE, Action.STOP) and not playing
                    or ("cut" in extra) != (playing and chosen is not Action.CONTINUE)):
                return Unreadable(number, "cut disagrees with the clock choice")
            started = None
            if chosen.starts:
                started = _started_of(extra["started"], extra.get("cut"))
                if started is None or not started.matches(chosen):
                    return Unreadable(number, "material on air disagrees with the start")
            return Pair(number, when, channel, served_, state, bound_, chosen, answered, started,
                        "cut" in rest, rest.get("asked_ahead") is True)
        case _:
            return Unreadable(number, "neither a pair, a tick change nor a state error")


def read(path: Path) -> list[Line]:
    lines: list[Line] = []
    with path.open("rb") as log:
        for number, raw in enumerate(log, start=1):
            if raw.strip():
                try:
                    lines.append(read_line(number, raw.decode("utf-8")))
                except UnicodeDecodeError:
                    lines.append(Unreadable(number, "invalid UTF-8"))
    return lines
