"""What the broadcast clock asks masc-radio-decide, and what it answers.

Stage 1 of the radio core RFC (#60381). The types mirror
lib/radio_clock_wire: each enum lists the OCaml constructors in order, and
each dataclass field is a key of the JSON line. `names()` is built from these
types, so it equals the decider's first line only while both sides agree.
"""
from __future__ import annotations

import json
from collections.abc import Callable
from dataclasses import asdict, dataclass, fields
from enum import StrEnum


class Regime(StrEnum):
    LIVE = "live"
    HELD = "held"
    OFF = "off"


class Slot(StrEnum):
    HOSTED = "hosted"
    READING = "reading"
    HOSTLESS = "hostless"


class Head(StrEnum):
    NONE = "none"
    READY = "ready"
    CONTINUES = "continues"


class Panel(StrEnum):
    NONE = "none"
    WAITING = "waiting"
    ANSWER_READY = "answer_ready"
    PICKUP = "pickup"


class Air(StrEnum):
    NOTHING = "nothing"
    AMBIENCE = "ambience"
    OPENING = "opening"
    QUEUE = "queue"
    PANEL = "panel"
    SONG = "song"
    TIMED = "timed"
    NEWS = "news"
    READING = "reading"
    REPORT = "report"


class Action(StrEnum):
    CONTINUE = "continue"
    STOP = "stop"
    SILENCE = "silence"
    AMBIENCE = "ambience"
    OPENING = "opening"
    TIMED = "timed"
    QUEUE = "queue"
    PANEL = "panel"
    REPORT = "report"
    SONG = "song"
    NEWS = "news"
    READ = "read"


def action_of(started: Air) -> Action:
    match started:
        case Air.NOTHING:
            return Action.SILENCE
        case Air.AMBIENCE:
            return Action.AMBIENCE
        case Air.OPENING:
            return Action.OPENING
        case Air.QUEUE:
            return Action.QUEUE
        case Air.PANEL:
            return Action.PANEL
        case Air.SONG:
            return Action.SONG
        case Air.TIMED:
            return Action.TIMED
        case Air.NEWS:
            return Action.NEWS
        case Air.READING:
            return Action.READ
        case Air.REPORT:
            return Action.REPORT


class Deadline(StrEnum):
    """Which end set `left` (RFC #60381 §3.1). Not sent to the model; the shadow log records it."""

    DAY_END = "day_end"
    SLOT_END = "slot_end"
    TIMED_MINUTE = "timed_minute"
    ANSWER_WINDOW = "answer_window"


def _seconds(value: int | None, name: str) -> None:
    if value is not None and value < 0:
        raise ValueError(f"{name} is negative")


@dataclass(frozen=True, slots=True)
class Occurrence:
    """A timed window that is open now and has a clip due."""

    slot: int
    paid: bool

    def __post_init__(self) -> None:
        _seconds(self.slot, "occurrence.slot")


@dataclass(frozen=True, slots=True)
class World:
    """One channel at the moment the clock chooses. Lengths and `left` are whole seconds."""

    regime: Regime
    occurrence: Occurrence | None
    slot: Slot
    head: Head
    turn: bool
    panel: Panel
    air: Air
    left: int
    opening: int | None
    song: int | None
    news: int | None
    report: int | None
    part: int | None
    ambience: bool
    listener: bool

    def __post_init__(self) -> None:
        for name, value in (("left", self.left), ("opening", self.opening), ("song", self.song),
                            ("news", self.news), ("report", self.report), ("part", self.part)):
            _seconds(value, f"world.{name}")

    def as_json(self) -> dict[str, object]:
        occurrence = None if self.occurrence is None else {"slot": self.occurrence.slot, "paid": self.occurrence.paid}
        return {"regime": self.regime.value, "occurrence": occurrence, "slot": self.slot.value,
                "head": self.head.value, "turn": self.turn, "panel": self.panel.value, "air": self.air.value,
                "left": self.left, "opening": self.opening, "song": self.song, "news": self.news,
                "report": self.report, "part": self.part, "ambience": self.ambience, "listener": self.listener}


@dataclass(frozen=True, slots=True)
class Request:
    served: int
    world: World

    def __post_init__(self) -> None:
        _seconds(self.served, "served")

    def as_json(self) -> dict[str, object]:
        return {"served": self.served, "world": self.world.as_json()}

    def line(self) -> str:
        return json.dumps(self.as_json(), separators=(",", ":"), allow_nan=False)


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


@dataclass(frozen=True, slots=True)
class Start:
    id: str
    kind: str
    title: str | None
    air: Air
    station: str | None

    def as_json(self) -> dict[str, object]:
        return {"id": self.id, "kind": self.kind, "title": self.title, "air": self.air.value,
                "station": self.station}


@dataclass(frozen=True, slots=True)
class Observation:
    """What the station did on a single model request."""
    choice: Action
    bound: Deadline
    started: Start | None
    cut: str | None
    asked_ahead: bool
    turn_held: bool

    def record(self, request: Request, model: Action | Refusal | Unanswered, *,
               at: float, channel: str) -> dict[str, object]:
        if isinstance(model, Refusal):
            answer = {"refused": model.reason}
        elif isinstance(model, Unanswered):
            answer = {"unanswered": model.value}
        else:
            answer = model.value
        row = {**request.as_json(), "at": at, "channel": channel, "model": answer,
               "bound": self.bound.value, "python": self.choice.value}
        if self.started is not None:
            row["started"] = self.started.as_json()
        if self.cut is not None:
            row["cut"] = self.cut
        if self.asked_ahead:
            row["asked_ahead"] = True
        if self.turn_held:
            row["turn_held"] = True
        return row


def log_line(event: dict[str, object]) -> bytes:
    return (json.dumps(event, ensure_ascii=False, separators=(",", ":"), allow_nan=False) + "\n").encode("utf-8")


def names() -> dict[str, list[str]]:
    return {
        "request": [f.name for f in fields(Request)],
        "world": [f.name for f in fields(World)],
        "occurrence": [f.name for f in fields(Occurrence)],
        "regime": [m.value for m in Regime],
        "slot": [m.value for m in Slot],
        "head": [m.value for m in Head],
        "panel": [m.value for m in Panel],
        "air": [m.value for m in Air],
        "action": [m.value for m in Action],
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
    """Use the same unambiguous JSON for the greeting, the answer and the log."""
    return json.loads(line, object_pairs_hook=_unique, parse_constant=_invalid_number)


def same_names(line: str) -> bool:
    """True when the decider's first line names exactly the keys and values this side writes."""
    try:
        return decode(line) == {"names": names()}
    except (ValueError, RecursionError):
        return False


_ACTIONS = {action.value: action for action in Action}


def _answer[T](line: str, read: Callable[[str, object], T | None], expected: str) -> T | Refusal:
    try:
        reply: object = decode(line)
    except (ValueError, RecursionError):
        return Refusal("the answer is not JSON")
    if isinstance(reply, dict) and len(reply) == 1:
        key, value = next(iter(reply.items()))
        if key == "error" and isinstance(value, str):
            return Refusal(value)
        if (found := read(key, value)) is not None:
            return found
    return Refusal(f"the answer is neither {expected} nor an error")


def _action(key: str, value: object) -> Action | None:
    return _ACTIONS.get(value) if key == "action" and isinstance(value, str) else None


def answer(line: str) -> Action | Refusal:
    return _answer(line, _action, "an action")


def _ending(key: str, value: object) -> SongEnding | None:
    match key, value:
        # bool is an int to Python, and no instant is true or false.
        case "plan", {"ends_at": int(ends_at), "clip": int() | None as clip, **rest} if not rest:
            return None if isinstance(ends_at, bool) or isinstance(clip, bool) else SongEnding(ends_at, clip)
        case _:
            return None


def song_ending(line: str) -> SongEnding | Refusal:
    return _answer(line, _ending, "a plan")
