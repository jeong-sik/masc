"""Stage 1 analysis of the radio core RFC (#60381 §6): is every difference a row of §6.1?

A station published with --decide writes `clock-shadow.jsonl` in its state
folder (see clock_shadow.py). Each pair line holds the state the model was asked
about, what the model chose and what the Python clock did. While the Python
clock keeps its own gates, the two may differ only as a row of §6.1 says. A
difference no row explains means the model or the state builder is wrong, and
so does a refused state, a state error or a line this reader cannot read.

    python3 clock_report.py <state>/clock-shadow.jsonl

The exit status is 0 only when the stage 1 condition is met: every difference
explained, nothing refused or unreadable, no state error, answers from the
model spanning 72 hours on each channel seen in the log. It is 1 otherwise, with the reasons printed.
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
from clock_log import Between, Fault, Line, Pair, Unreadable, read
from clock_model import Action, Air, Deadline, Head, Panel, Refusal, Slot
from programme_music import MusicKind

# The station's labels in `station_plays.category` that §6.1 names. Notices are
# the reel's spoken kinds (station_breaks.py). `fit_handover` swaps an ID the slot
# end would cut for the handover tone, so the tone is the same fill. A standby ID
# from spots.json has no label. Interludes are programme music.
IDS = frozenset({"bumper", "promo", "handover", None})
INTERLUDES = frozenset({MusicKind.SIGNAL.value, MusicKind.GAP.value})
# RFC #60381 §6 stage 1: three days of log.
GATE_HOURS = 72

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


def explains(row: Row, pair: Pair, model: Action) -> bool:
    """Whether `row` of §6.1 describes this difference between the Python clock and the model.

    Each predicate asks for what the row names on both sides. A loose one would
    explain a state builder's mistake away, so a row whose evidence the log does
    not carry stays narrow and the difference is left unexplained.
    """
    w, p, m = pair.world, pair.python, model
    started = pair.started.air if pair.started is not None else None
    station = pair.started.station if pair.started is not None else None
    due = w.occurrence is not None and w.occurrence.slot > pair.served
    an_id = p is Action.TIMED and station in IDS
    match row:
        case Row.NOTICE_FILLS:
            # A notice or an ID where no timed clip is due, or nothing while notices rest.
            return (an_id and not due and m in FILLS | HOLDS) or (p is Action.SILENCE and m in FILLS | {Action.AMBIENCE})
        case Row.INTERLUDE_AT_NOTICE:
            return (p is Action.SONG and station in INTERLUDES
                    and ((m is Action.TIMED and due) or m in (FILLS | HOLDS) - {Action.SONG}))
        case Row.FREE_TIMED_MINUTE:
            unpaid = m is Action.TIMED and due and w.occurrence is not None and not w.occurrence.paid
            length = w.song if p is Action.SONG else w.part if p is Action.READ else None
            crosses = (pair.bound is Deadline.TIMED_MINUTE and length is not None and length > w.left
                       and m in (FILLS | HOLDS) - {p})
            return (unpaid and p is not Action.TIMED) or crosses
        case Row.RESERVE_DEFERRED:
            # Deferring with a notice instead is the first row.
            return m is Action.SONG and p is Action.SILENCE
        case Row.MUSIC_CUT_FOR_LINE:
            return pair.cut and w.air is Air.SONG and m is Action.CONTINUE and p in (Action.QUEUE, Action.PANEL)
        case Row.FILL_WHILE_PANEL_WAITS:
            return w.panel is Panel.WAITING and (an_id or p is Action.REPORT) and m in HOLDS | {Action.TIMED}
        case Row.SONG_AFTER_DECLINE:
            return w.panel is Panel.PICKUP and p is Action.SONG and m in HOLDS
        case Row.NOTICES_AFTER_ANSWER:
            # After `panel_pickup_hold_seconds` the panel is `none` and a notice against a fill is the first row.
            return w.panel is Panel.PICKUP and an_id and m in HOLDS
        case Row.TIMED_WAITS_FOR_TURN:
            # 「대화가 열렸거나」 is the panel conversation; the presenter's turn lock alone changes nothing.
            return (m is Action.TIMED and p is not Action.TIMED
                    and (w.panel in (Panel.WAITING, Panel.PICKUP) or w.listener))
        case Row.STATION_AUDIO_FOR_LISTENER:
            return w.listener and (an_id or p is Action.SONG) and m in HOLDS
        case Row.TIMED_WAITS_FOR_NEWS:
            return m is Action.TIMED and p is Action.QUEUE and started is Air.NEWS and w.head is Head.READY
        case Row.TURN_KEPT_FOR_REQUEST:
            # The request hold keeps fills out, not the queue or the panel.
            return p is Action.SILENCE and not w.listener and m in FILLS
        case Row.OPENING_BLOCKED:
            return m is Action.OPENING and p in (Action.SILENCE, Action.TIMED, Action.QUEUE)
        case Row.REPORT_WAITS:
            return pair.asked_ahead and m is Action.REPORT and p in (Action.SILENCE, Action.TIMED, Action.SONG)
        case Row.NOTICE_FOR_PART:
            return w.slot is Slot.READING and an_id and m in HOLDS
        case Row.BOOK_FIRST:
            return p is Action.READ and m in (Action.REPORT, Action.SONG, Action.NEWS)
        case Row.HEAD_BEFORE_TIMED:
            return m is Action.TIMED and p is Action.QUEUE and w.head is Head.READY
        case Row.EDITED_NEWS_UNUSED:
            return m is Action.NEWS and p in (Action.SILENCE, Action.TIMED)
        case _:
            assert_never(row)


@dataclass(frozen=True, slots=True)
class Answers:
    first: float
    last: float
    count: int

    @property
    def hours(self) -> float:
        return (self.last - self.first) / 3600


@dataclass(frozen=True, slots=True)
class Report:
    lines: int
    same: int
    answered: Mapping[str, Answers]
    missing: tuple[str, ...]
    unanswered: Mapping[Unanswered, int]
    rows: Mapping[Row, tuple[int, ...]]
    unexplained: tuple[Pair, ...]
    refused: tuple[Pair, ...]
    faults: tuple[Fault, ...]
    unreadable: tuple[Unreadable, ...]
    between: int

    @property
    def different(self) -> int:
        return sum(span.count for span in self.answered.values()) - self.same

    def failures(self) -> tuple[str, ...]:
        """Why the log does not yet meet the stage 1 condition. Empty when it does."""
        never = sum(self.unanswered.get(reason, 0) for reason in (Unanswered.OTHER_NAMES, Unanswered.NOT_RUNNABLE))
        checks = (
            (bool(self.unexplained), f"{len(self.unexplained)} differences no row of §6.1 explains"),
            (bool(self.refused), f"{len(self.refused)} states the model refused"),
            (bool(self.faults), f"{len(self.faults)} state errors"),
            (bool(self.unreadable), f"{len(self.unreadable)} unreadable lines"),
            (never > 0, f"{never} lines where the model could not be asked at all"),
            (not self.answered, "no line the model answered"),
        )
        failures = [reason for failed, reason in checks if failed]
        failures.extend(f"{channel}: no line the model answered" for channel in self.missing)
        failures.extend(f"{channel}: {span.hours:.1f} of {GATE_HOURS} hours between answers"
                        for channel, span in self.answered.items() if span.hours < GATE_HOURS)
        return tuple(failures)


def report(lines: list[Line]) -> Report:
    channels: set[str] = set()
    rows: dict[Row, list[int]] = {row: [] for row in Row}
    unanswered: Counter[Unanswered] = Counter()
    answered: dict[str, Answers] = {}
    same = 0
    unexplained: list[Pair] = []
    refused: list[Pair] = []
    for line in lines:
        if not isinstance(line, Unreadable):
            channels.add(line.channel)
        if not isinstance(line, Pair):
            continue
        match line.model:
            case Unanswered() as reason:
                unanswered[reason] += 1
            case Refusal():
                refused.append(line)
            case Action() as model:
                span = answered.get(line.channel)
                answered[line.channel] = (Answers(line.at, line.at, 1) if span is None
                                          else Answers(min(line.at, span.first), max(line.at, span.last), span.count + 1))
                if model is line.python:
                    same += 1
                    continue
                matched = [row for row in Row if explains(row, line, model)]
                for row in matched:
                    rows[row].append(line.number)
                if not matched:
                    unexplained.append(line)
            case _:
                assert_never(line.model)
    return Report(
        lines=len(lines), same=same, answered=MappingProxyType(answered),
        missing=tuple(sorted(channels - answered.keys())),
        unanswered=MappingProxyType(dict(unanswered)),
        rows=MappingProxyType({row: tuple(numbers) for row, numbers in rows.items()}),
        unexplained=tuple(unexplained), refused=tuple(refused),
        faults=tuple(line for line in lines if isinstance(line, Fault)),
        unreadable=tuple(line for line in lines if isinstance(line, Unreadable)),
        between=sum(isinstance(line, Between) for line in lines),
    )


def _when(at: float) -> str:
    return datetime.fromtimestamp(at, UTC).strftime("%Y-%m-%d %H:%M:%SZ")


def _pair(pair: Pair) -> str:
    model = pair.model.value if isinstance(pair.model, Action | Unanswered) else f"refused: {pair.model.reason}"
    started = f" started={pair.started.air.value}/{pair.started.station}" if pair.started else ""
    return (f"  line {pair.number} {_when(pair.at)} {pair.channel} python={pair.python.value} model={model}"
            f"{started}{' cut' if pair.cut else ''} world={json.dumps(pair.world.as_json(), separators=(',', ':'))}")


def render(result: Report) -> str:
    differences = sum(len(numbers) for numbers in result.rows.values())
    out = [
        f"{result.lines} lines. Each interval spans the first and last answer recorded for that channel.",
        "The log records changes and cannot establish continuous uptime.",
        f"answered by the model: same {result.same}, different {result.different}",
        *(f"  {channel} {span.count} from {_when(span.first)} to {_when(span.last)} ({span.hours:.1f} hours)"
          for channel, span in sorted(result.answered.items())),
        f"model unanswered {sum(result.unanswered.values())} "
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
    failures = result.failures()
    out.append("stage 1 condition: met" if not failures else "stage 1 condition: not met")
    out.extend(f"  {reason}" for reason in failures)
    return "\n".join(out)


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description="Is every difference in a radio clock shadow log a row of RFC #60381 §6.1?")
    parser.add_argument("log", type=Path, help="clock-shadow.jsonl from the station's state folder")
    args = parser.parse_args(argv)
    result = report(read(args.log))
    print(render(result))
    return 0 if not result.failures() else 1


if __name__ == "__main__":
    sys.exit(main())
