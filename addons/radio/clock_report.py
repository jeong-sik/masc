"""Stage 1 analysis of the radio core RFC (#60381 §6): is every difference a row of §6.1?

A station published with --decide writes `clock-shadow.jsonl` in its state
folder (see clock_shadow.py). Each pair line holds the state the model was asked
about, what the model chose and what the Python clock did. While the Python
clock keeps its own gates, the two may differ only as a row of §6.1 says. A
difference no row explains means the model or the state builder is wrong, and
so does a refused state, a state error or a line this reader cannot read.

    python3 clock_report.py <state>/clock-shadow.jsonl

The exit status is 0 when nothing is left unexplained and 1 otherwise.
"""

from __future__ import annotations

import argparse
from collections import Counter
from collections.abc import Mapping
from dataclasses import dataclass
from datetime import UTC, datetime
from enum import StrEnum
import json
from pathlib import Path
import sys
from types import MappingProxyType
from typing import assert_never

from clock_decider import Unanswered
from clock_model import Action, Air, Head, Occurrence, Panel, Refusal, Regime, Slot, World
from programme_music import MusicKind

# The station's labels in `station_plays.category` that §6.1 names.
# Notices are the reel's spoken kinds (station_breaks.py); interludes are programme music.
NOTICES = frozenset({"bumper", "promo"})
INTERLUDES = frozenset({MusicKind.SIGNAL.value, MusicKind.GAP.value})

FILLS = frozenset({Action.REPORT, Action.SONG, Action.NEWS, Action.READ})
HOLDS = frozenset({Action.AMBIENCE, Action.SILENCE})


class Row(StrEnum):
    """The rows of RFC #60381 §6.1 in the table's order, named by what the Python clock does."""

    NOTICE_FILLS = "notice-fills"
    INTERLUDE_AT_NOTICE = "interlude-at-notice"
    FREE_TIMED_MINUTE = "free-timed-minute"
    RESERVE_DEFERRED = "reserve-deferred"
    MUSIC_CUT_FOR_LINE = "music-cut-for-line"
    FILL_WHILE_PANEL_WAITS = "fill-while-panel-waits"
    SONG_AFTER_DECLINE = "song-after-decline"
    NOTICES_AFTER_ANSWER = "notices-after-answer"
    TIMED_WAITS_FOR_TURN = "timed-waits-for-turn"
    STATION_AUDIO_FOR_LISTENER = "station-audio-for-listener"
    TIMED_WAITS_FOR_NEWS = "timed-waits-for-news"
    TURN_KEPT_FOR_REQUEST = "turn-kept-for-request"
    OPENING_BLOCKED = "opening-blocked"
    REPORT_WAITS = "report-waits"
    NOTICE_FOR_PART = "notice-for-part"
    BOOK_FIRST = "book-first"
    HEAD_BEFORE_TIMED = "head-before-timed"
    EDITED_NEWS_UNUSED = "edited-news-unused"


@dataclass(frozen=True, slots=True)
class Started:
    """What the Python clock started, as the shadow named it."""

    air: Air
    station: str | None


@dataclass(frozen=True, slots=True)
class Pair:
    number: int
    at: float
    channel: str
    world: World
    python: Action
    model: Action | Refusal | Unanswered
    started: Started | None
    cut: bool
    asked_ahead: bool


@dataclass(frozen=True, slots=True)
class Between:
    number: int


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
    return float(value) if isinstance(value, int | float) and not isinstance(value, bool) else None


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


def _started_of(value: object) -> Started | None:
    match value:
        case {"air": str(air), "station": str() | None as station}:
            kind = _member(Air, air)
            return None if kind is None else Started(kind, station)
        case _:
            return None


def read_line(number: int, text: str) -> Line:
    try:
        value: object = json.loads(text)
    except ValueError:
        return Unreadable(number, "not JSON")
    match value:
        case {"between_ticks": dict()}:
            return Between(number)
        case {"at": at, "channel": str(channel), **rest}:
            pass
        case _:
            return Unreadable(number, "no time or channel")
    when = _time(at)
    if when is None:
        return Unreadable(number, "no time or channel")
    match rest:
        case {"state_error": str(error)}:
            return Fault(number, when, channel, error)
        case {"world": world, "python": str(python), "model": model}:
            state, chosen, answered = world_of(world), _member(Action, python), _model_of(model)
            if state is None or chosen is None or answered is None:
                return Unreadable(number, "a pair whose state or choices are not the model's")
            started = None
            if "started" in rest:
                started = _started_of(rest["started"])
                if started is None:
                    return Unreadable(number, "a start without its kind")
            return Pair(number, when, channel, state, chosen, answered, started,
                        "cut" in rest, rest.get("asked_ahead") is True)
        case _:
            return Unreadable(number, "neither a pair, a tick change nor a state error")


def explains(row: Row, pair: Pair, model: Action) -> bool:
    """Whether `row` of §6.1 describes this difference between the Python clock and the model."""
    w, p, m = pair.world, pair.python, model
    started = pair.started.air if pair.started is not None else None
    station = pair.started.station if pair.started is not None else None
    match row:
        case Row.NOTICE_FILLS:
            # A notice or a standby ID where no timed clip was due, or nothing while notices rest.
            notice = p is Action.TIMED and w.occurrence is None and (station in NOTICES or station is None)
            return (notice or p is Action.SILENCE) and m in FILLS | {Action.AMBIENCE}
        case Row.INTERLUDE_AT_NOTICE:
            return (p is Action.SONG and station in INTERLUDES
                    and ((m is Action.TIMED and w.occurrence is not None) or m in (FILLS | HOLDS) - {Action.SONG}))
        case Row.FREE_TIMED_MINUTE:
            no_notice = (m is Action.TIMED and w.occurrence is not None and not w.occurrence.paid
                         and p is not Action.TIMED)
            crosses = ((p is Action.SONG and w.song is not None and w.song > w.left)
                       or (p is Action.READ and w.part is not None and w.part > w.left))
            return no_notice or crosses
        case Row.RESERVE_DEFERRED:
            # Deferring with a notice instead is the first row.
            return m is Action.SONG and p is Action.SILENCE
        case Row.MUSIC_CUT_FOR_LINE:
            return (pair.cut and w.air in (Air.SONG, Air.OPENING) and m is Action.CONTINUE
                    and p in (Action.QUEUE, Action.PANEL))
        case Row.FILL_WHILE_PANEL_WAITS:
            return w.panel is Panel.WAITING and p in (Action.TIMED, Action.REPORT) and m in HOLDS | {Action.TIMED}
        case Row.SONG_AFTER_DECLINE:
            return w.panel is Panel.PICKUP and p is Action.SONG and m in HOLDS
        case Row.NOTICES_AFTER_ANSWER:
            # After `panel_pickup_hold_seconds` the panel is `none` and a notice against a fill is the first row.
            return p is Action.TIMED and w.panel is Panel.PICKUP and m in HOLDS
        case Row.TIMED_WAITS_FOR_TURN:
            return m is Action.TIMED and p is not Action.TIMED and (w.turn or w.listener)
        case Row.STATION_AUDIO_FOR_LISTENER:
            return w.listener and p in (Action.TIMED, Action.SONG) and m in HOLDS
        case Row.TIMED_WAITS_FOR_NEWS:
            return m is Action.TIMED and p is Action.QUEUE and started is Air.NEWS
        case Row.TURN_KEPT_FOR_REQUEST:
            return p is Action.SILENCE and not w.listener and m not in HOLDS
        case Row.OPENING_BLOCKED:
            return m is Action.OPENING and p is not Action.OPENING
        case Row.REPORT_WAITS:
            return pair.asked_ahead and m is Action.REPORT and p is not Action.REPORT
        case Row.NOTICE_FOR_PART:
            return w.slot is Slot.READING and p is Action.TIMED and m in HOLDS
        case Row.BOOK_FIRST:
            return p is Action.READ and m in (Action.REPORT, Action.SONG, Action.NEWS)
        case Row.HEAD_BEFORE_TIMED:
            return m is Action.TIMED and p is Action.QUEUE
        case Row.EDITED_NEWS_UNUSED:
            return m is Action.NEWS and p is not Action.NEWS
        case _:
            assert_never(row)


@dataclass(frozen=True, slots=True)
class Report:
    lines: int
    first: float | None
    last: float | None
    same: int
    unanswered: Mapping[Unanswered, int]
    rows: Mapping[Row, tuple[int, ...]]
    unexplained: tuple[Pair, ...]
    refused: tuple[Pair, ...]
    faults: tuple[Fault, ...]
    unreadable: tuple[Unreadable, ...]
    between: int

    @property
    def explained(self) -> bool:
        return not (self.unexplained or self.refused or self.faults or self.unreadable)


def report(lines: list[Line]) -> Report:
    times = [line.at for line in lines if isinstance(line, Pair | Fault)]
    rows: dict[Row, list[int]] = {row: [] for row in Row}
    unanswered: Counter[Unanswered] = Counter()
    same = 0
    unexplained: list[Pair] = []
    refused: list[Pair] = []
    for line in lines:
        if not isinstance(line, Pair):
            continue
        match line.model:
            case Unanswered() as reason:
                unanswered[reason] += 1
            case Refusal():
                refused.append(line)
            case Action() as model if model is line.python:
                same += 1
            case Action() as model:
                matched = [row for row in Row if explains(row, line, model)]
                for row in matched:
                    rows[row].append(line.number)
                if not matched:
                    unexplained.append(line)
            case _:
                assert_never(line.model)
    return Report(
        lines=len(lines), first=min(times, default=None), last=max(times, default=None), same=same,
        unanswered=MappingProxyType(dict(unanswered)),
        rows=MappingProxyType({row: tuple(numbers) for row, numbers in rows.items()}),
        unexplained=tuple(unexplained), refused=tuple(refused),
        faults=tuple(line for line in lines if isinstance(line, Fault)),
        unreadable=tuple(line for line in lines if isinstance(line, Unreadable)),
        between=sum(isinstance(line, Between) for line in lines),
    )


def _when(at: float | None) -> str:
    return "-" if at is None else datetime.fromtimestamp(at, UTC).strftime("%Y-%m-%d %H:%M:%SZ")


def _pair(pair: Pair) -> str:
    model = pair.model.value if isinstance(pair.model, Action | Unanswered) else f"refused: {pair.model.reason}"
    started = f" started={pair.started.air.value}/{pair.started.station}" if pair.started else ""
    return (f"  line {pair.number} {_when(pair.at)} {pair.channel} python={pair.python.value} model={model}"
            f"{started}{' cut' if pair.cut else ''} world={json.dumps(pair.world.as_json(), separators=(',', ':'))}")


def render(result: Report) -> str:
    span = 0.0 if result.first is None or result.last is None else (result.last - result.first) / 3600
    differences = sum(len(numbers) for numbers in result.rows.values())
    out = [
        f"{result.lines} lines, {_when(result.first)} to {_when(result.last)} ({span:.1f} hours)",
        "Each pair line is a change of the two choices, not a tick.",
        f"same choice {result.same}, model unanswered {sum(result.unanswered.values())} "
        + ", ".join(f"{reason.value} {count}" for reason, count in sorted(result.unanswered.items())),
        f"between ticks {result.between}",
        f"explained by RFC #60381 §6.1 ({differences} matches; a line may match more than one row):",
    ]
    for index, (row, numbers) in enumerate(result.rows.items(), start=1):
        out.append(f"  {index:2d} {row.value:28s} {len(numbers):6d}" + (f"  first line {numbers[0]}" if numbers else ""))
    out.append(f"not explained {len(result.unexplained)}")
    out.extend(_pair(pair) for pair in result.unexplained)
    out.append(f"refused by the model {len(result.refused)}")
    out.extend(_pair(pair) for pair in result.refused)
    out.append(f"state errors {len(result.faults)}")
    out.extend(f"  line {fault.number} {_when(fault.at)} {fault.channel} {fault.error}" for fault in result.faults)
    out.append(f"unreadable lines {len(result.unreadable)}")
    out.extend(f"  line {bad.number} {bad.reason}" for bad in result.unreadable)
    return "\n".join(out)


def read(path: Path) -> list[Line]:
    with path.open(encoding="utf-8") as log:
        return [read_line(number, text) for number, text in enumerate(log, start=1) if text.strip()]


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description="Is every difference in a radio clock shadow log a row of RFC #60381 §6.1?")
    parser.add_argument("log", type=Path, help="clock-shadow.jsonl from the station's state folder")
    args = parser.parse_args(argv)
    result = report(read(args.log))
    print(render(result))
    return 0 if result.explained else 1


if __name__ == "__main__":
    sys.exit(main())
