"""Song timing and the complete greeting of masc-radio-decide.

Live playout asks only about songs. The greeting also names the requests
and actions used for archived decisions. The types mirror the constructor
and field order in lib/radio_clock_wire.
"""
from __future__ import annotations

import json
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


@dataclass(frozen=True, slots=True)
class Request:
    served: int
    world: World

    def __post_init__(self) -> None:
        _seconds(self.served, "served")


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
