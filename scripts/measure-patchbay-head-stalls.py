#!/usr/bin/env python3
# pyright: strict
"""Find where a patchbay store stood at its head, and whose events waited behind it.

docs/rfc/RFC-one-keepers-lasting-refusal-does-not-stop-the-others.md section 7.
The patchbay walks three ordered stores (the Task outbox, the webhook ingress
store, the Goal ledger) from the head, and stops at the first row it cannot
finish. This reads only records masc already keeps, so it runs on the past:

- passage records, <base>/.masc/patchbay-passages/YYYY-MM/DD.jsonl: one line
  per effect the engine tried, stamped with its round's time;
- webhook rows, <base>/.masc/lane-webhook-inbound.sqlite3: sequence and arrival;
- Goal ledger rows, <base>/.masc/goal_events.jsonl: place and time.

Rule 1: a head that stood. Its lines repeat in two rounds or more, more than
--stall-seconds apart, and at least one is Refused. Rule 2: who refused it, on
which cable, and why. A person reads the reasons. Rule 3: the rows behind it in
its store that came in before it passed and that another receiver got, and how
late. Rule 5: late events with no such head before them (a restart, a patch that
could not be read, a stall that wrote no line), and the oldest webhook row
still waiting.

Task events behind a head are not timed. The Task outbox deletes a row once it
is acknowledged and keeps no arrival time, so only rules 1 and 2 see a Task
head. The thresholds are for the person reading the report, not a gate.

Usage:
    python3 scripts/measure-patchbay-head-stalls.py --base /srv/masc
    MASC_BASE_PATH=/srv/masc python3 scripts/measure-patchbay-head-stalls.py --since 2026-12-16
"""

from __future__ import annotations

import argparse
import json
import re
import sqlite3
import sys
import time
from collections import defaultdict
from collections.abc import Iterable, Mapping
from dataclasses import dataclass
from datetime import date, datetime, timezone
from enum import Enum
from pathlib import Path
from typing import cast

sys.path.insert(0, str(Path(__file__).resolve().parent / "lib"))

import masc_base_path  # noqa: E402

# Patchbay_signal.is_webhook_event_id: "webhook:" and a lowercase sha256.
WEBHOOK_EVENT_ID = re.compile(r"webhook:[0-9a-f]{64}")
# Patchbay_first_class.module_addr_to_string of the sources the Task outbox and
# the Goal ledger emit (Patchbay_producer.task_voice, verdict_voice, goal_voice).
TASK_SOURCES = frozenset({"domain:tasks", "domain:verifier"})
GOAL_SOURCE_PREFIX = "goal:"
# Patchbay_passage.receiver_to_yojson: each kind and the fields that name it.
JACK = "cable_end"
RECEIVER_NAME_FIELDS: Mapping[str, tuple[str, ...]] = {
    "keeper": ("name",),
    "addon_refresh": ("installation_id",),
    "addon_act": ("installation_id", "action_id"),
    "fusion": ("preset",),
    JACK: ("jack",),
}
# Patchbay_passage.outcome_to_yojson: each kind and the field that says why.
REFUSED = "refused"
OUTCOME_DETAIL_FIELD: Mapping[str, str | None] = {
    "delivered": None,
    "already_held": None,
    REFUSED: "detail",
    "not_delivered": "reason",
}
HELD = frozenset({"delivered", "already_held"})
DEFAULT_STALL_SECONDS = 180.0
UNREAD_SHOWN = 5
TASK_NOT_TIMED = "Task outbox rows keep no arrival time"
STORE_UNREAD = "its store could not be read"
HEAD_NOT_PLACED = "the head has no row in its store"


class Store(Enum):
    WEBHOOK = "webhook"
    TASKS = "tasks"
    GOALS = "goals"


@dataclass(frozen=True, slots=True)
class Line:
    at: float
    event_id: str
    source: str
    cable_id: str
    receiver_kind: str
    receiver: str
    outcome: str
    detail: str


@dataclass(frozen=True, slots=True)
class Arrival:
    place: int  # the webhook row's sequence, or the Goal ledger line number
    at: float


@dataclass(frozen=True, slots=True)
class Event:
    store: Store
    event_id: str
    lines: tuple[Line, ...]

    @property
    def first(self) -> float:
        return min(line.at for line in self.lines)

    @property
    def last(self) -> float:
        return max(line.at for line in self.lines)

    @property
    def rounds(self) -> int:
        return len({line.at for line in self.lines})

    def held_by(self) -> frozenset[str]:
        """Receivers that got the event. A jack is not a receiver."""
        return frozenset(
            line.receiver for line in self.lines if line.outcome in HELD and line.receiver_kind != JACK
        )


@dataclass(frozen=True, slots=True)
class Refusal:
    receiver: str
    cable_id: str
    detail: str
    rounds: int


@dataclass(frozen=True, slots=True)
class Late:
    event_id: str
    receivers: tuple[str, ...]
    seconds: float


@dataclass(frozen=True, slots=True)
class Head:
    event: Event
    refusals: tuple[Refusal, ...]
    behind: tuple[Late, ...] | str  # str: why the rows behind it are not timed


@dataclass(frozen=True, slots=True)
class Report:
    heads: tuple[Head, ...]
    repeated: tuple[Event, ...]
    late_without_head: tuple[tuple[Event, Arrival, float], ...]
    outside: int
    unlinked: Mapping[Store, int]


def as_object(value: object) -> dict[str, object] | None:
    return cast("dict[str, object]", value) if isinstance(value, dict) else None


def as_text(fields: Mapping[str, object], key: str) -> str | None:
    value = fields.get(key)
    return value if isinstance(value, str) else None


def receiver_of(receiver: Mapping[str, object]) -> tuple[str, str] | None:
    kind = as_text(receiver, "kind")
    fields = RECEIVER_NAME_FIELDS.get(kind) if kind is not None else None
    if kind is None or fields is None:
        return None
    names: list[str] = []
    for field in fields:
        name = as_text(receiver, field)
        if name is None:
            return None
        names.append(name)
    return kind, " ".join([kind, *names])


def outcome_of(outcome: Mapping[str, object]) -> tuple[str, str] | None:
    kind = as_text(outcome, "kind")
    if kind is None or kind not in OUTCOME_DETAIL_FIELD:
        return None
    field = OUTCOME_DETAIL_FIELD[kind]
    detail = "" if field is None else as_text(outcome, field)
    return None if detail is None else (kind, detail)


def parse_line(raw: str) -> Line | str:
    """One passage line, or why it is not one this script knows."""
    try:
        decoded: object = json.loads(raw)
    except json.JSONDecodeError as error:
        return f"not JSON ({error.msg})"
    line = as_object(decoded)
    if line is None:
        return "not an object"
    at = line.get("at")
    event = as_object(line.get("event"))
    receiver = as_object(line.get("receiver"))
    outcome = as_object(line.get("outcome"))
    if isinstance(at, bool) or not isinstance(at, (int, float)) or event is None:
        return "no time or event"
    event_id, source, cable_id = as_text(event, "event_id"), as_text(event, "source"), as_text(line, "cable_id")
    to = receiver_of(receiver) if receiver is not None else None
    result = outcome_of(outcome) if outcome is not None else None
    if event_id is None or source is None or cable_id is None or to is None or result is None:
        return "an event, cable, receiver or outcome this script does not know"
    return Line(float(at), event_id, source, cable_id, to[0], to[1], result[0], result[1])


def store_of(line: Line) -> Store | None:
    if WEBHOOK_EVENT_ID.fullmatch(line.event_id):
        return Store.WEBHOOK
    if line.source in TASK_SOURCES:
        return Store.TASKS
    if line.source.startswith(GOAL_SOURCE_PREFIX):
        return Store.GOALS
    return None


def events_of(lines: Iterable[Line]) -> tuple[dict[str, Event], int]:
    """The three stores' events by id, and how many lines came from elsewhere."""
    grouped: defaultdict[str, list[Line]] = defaultdict(list)
    stores: dict[str, Store] = {}
    outside = 0
    for line in lines:
        store = store_of(line)
        if store is None:
            outside += 1
            continue
        grouped[line.event_id].append(line)
        stores.setdefault(line.event_id, store)
    return {key: Event(stores[key], key, tuple(found)) for key, found in grouped.items()}, outside


def refusals(event: Event) -> tuple[Refusal, ...]:
    """Rule 2: who refused the head, on which cable and why, and in how many rounds."""
    rounds: defaultdict[tuple[str, str, str], set[float]] = defaultdict(set)
    for line in event.lines:
        if line.outcome == REFUSED:
            rounds[(line.receiver, line.cable_id, line.detail)].add(line.at)
    return tuple(Refusal(who, cable, why, len(ats)) for (who, cable, why), ats in sorted(rounds.items()))


def behind(
    head: Event, refusing: frozenset[str], arrivals: Mapping[str, Arrival], events: Mapping[str, Event]
) -> tuple[tuple[Late, ...], frozenset[str]] | str:
    """Rule 3: rows after the head in its store that came in before it passed
    (all of them, and those another receiver got, with how late they were)."""
    mark = arrivals.get(head.event_id)
    if mark is None:
        return HEAD_NOT_PLACED
    late: list[Late] = []
    waited: set[str] = set()
    for event_id, arrival in sorted(arrivals.items(), key=lambda item: item[1].place):
        if arrival.place <= mark.place or arrival.at >= head.last:
            continue
        waited.add(event_id)
        event = events.get(event_id)
        if event is None:
            continue
        others = event.held_by() - refusing
        if others:
            late.append(Late(event_id, tuple(sorted(others)), event.first - arrival.at))
    return tuple(late), frozenset(waited)


def measure(
    lines: Iterable[Line],
    arrivals: Mapping[Store, Mapping[str, Arrival]],
    stall_seconds: float,
    window_start: float,
) -> Report:
    events, outside = events_of(lines)
    heads: list[Head] = []
    repeated: list[Event] = []
    covered: set[str] = set()
    for event in sorted(events.values(), key=lambda found: found.first):
        if event.rounds < 2 or event.last - event.first <= stall_seconds:
            continue
        found = refusals(event)
        if not found:
            repeated.append(event)
            continue
        store_rows = arrivals.get(event.store)
        refusing = frozenset(refusal.receiver for refusal in found)
        placed = (
            behind(event, refusing, store_rows, events) if store_rows is not None
            else TASK_NOT_TIMED if event.store is Store.TASKS
            else STORE_UNREAD
        )
        covered.add(event.event_id)
        if isinstance(placed, str):
            heads.append(Head(event, found, placed))
        else:
            heads.append(Head(event, found, placed[0]))
            covered |= placed[1]
    late: list[tuple[Event, Arrival, float]] = []
    unlinked: defaultdict[Store, int] = defaultdict(int)
    for event in events.values():
        store_rows = arrivals.get(event.store)
        if store_rows is None:
            continue
        arrival = store_rows.get(event.event_id)
        if arrival is None:
            unlinked[event.store] += 1
            continue
        seconds = event.first - arrival.at
        if (event.event_id not in covered and arrival.at >= window_start and event.held_by()
                and seconds > stall_seconds):
            late.append((event, arrival, seconds))
    late.sort(key=lambda item: item[1].at)
    return Report(tuple(heads), tuple(repeated), tuple(late), outside, dict(unlinked))


def passage_days(root: Path, since: date | None) -> tuple[list[tuple[date, Path]], list[str]]:
    days: list[tuple[date, Path]] = []
    unread: list[str] = []
    for path in sorted(root.glob("[0-9][0-9][0-9][0-9]-[0-9][0-9]/[0-9][0-9].jsonl")):
        try:
            day = date.fromisoformat(f"{path.parent.name}-{path.stem}")
        except ValueError:
            unread.append(f"{path}: not a calendar day")
            continue
        if since is None or day >= since:
            days.append((day, path))
    return days, unread


def read_passages(paths: Iterable[Path]) -> tuple[list[Line], list[str]]:
    lines: list[Line] = []
    unread: list[str] = []
    for path in paths:
        with path.open(encoding="utf-8", errors="replace") as handle:
            for number, raw in enumerate(handle, start=1):
                parsed = parse_line(raw) if raw.strip() else None
                if isinstance(parsed, str):
                    unread.append(f"{path}:{number}: {parsed}")
                elif parsed is not None:
                    lines.append(parsed)
    return lines, unread


def read_webhook_rows(path: Path) -> tuple[dict[str, Arrival], tuple[int, float] | None] | str:
    """Each webhook row's sequence and arrival, and the oldest row not yet taken."""
    if not path.is_file():
        return {}, None
    try:
        connection = sqlite3.connect(path.resolve().as_uri() + "?mode=ro", uri=True)
        try:
            rows = cast("list[tuple[int, str, float]]", connection.execute(
                "SELECT sequence, event, at FROM observations").fetchall())
            oldest = cast("tuple[int, float] | None", connection.execute(
                "SELECT sequence, at FROM observations WHERE accepted=0 ORDER BY sequence LIMIT 1").fetchone())
        finally:
            connection.close()
    except sqlite3.Error as error:
        return f"{path}: {error}"
    return {event: Arrival(sequence, at) for sequence, event, at in rows}, oldest


def read_goal_rows(path: Path) -> tuple[dict[str, Arrival], list[str]]:
    rows: dict[str, Arrival] = {}
    unread: list[str] = []
    if not path.is_file():
        return rows, unread
    with path.open(encoding="utf-8", errors="replace") as handle:
        for number, raw in enumerate(handle, start=1):
            if not raw.strip():
                continue
            try:
                row = as_object(cast(object, json.loads(raw)))
                event_id, ts = (as_text(row, "event_id"), as_text(row, "ts")) if row is not None else (None, None)
                at = datetime.fromisoformat(ts) if ts is not None else None
            except ValueError as error:  # json.JSONDecodeError is a ValueError
                unread.append(f"{path}:{number}: {error}")
                continue
            if event_id is None or at is None or at.tzinfo is None:
                unread.append(f"{path}:{number}: no event_id or zoned ts")
                continue
            rows[event_id] = Arrival(number, at.timestamp())
    return rows, unread


def iso(seconds: float) -> str:
    return datetime.fromtimestamp(seconds, timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")


def render(report: Report) -> list[str]:
    out = [f"rule 1, heads that stood with a refusal: {len(report.heads)}"]
    for head in report.heads:
        e = head.event
        out.append(f"  {e.store.value} {e.event_id}  {iso(e.first)} .. {iso(e.last)}"
                   f"  {e.last - e.first:.0f}s in {e.rounds} rounds")
        out.extend(f"    rule 2, {r.receiver} refused on cable {r.cable_id} in {r.rounds} rounds:"
                   f" {' '.join(r.detail.split())}" for r in head.refusals)
        if isinstance(head.behind, str):
            out.append(f"    rule 3, not timed: {head.behind}")
            continue
        out.append(f"    rule 3, late behind it: {len(head.behind)}")
        out.extend(f"      {late.event_id} -> {', '.join(late.receivers)}: {late.seconds:.0f}s"
                   for late in head.behind)
    out.append(f"heads that repeated with no refusal: {len(report.repeated)}")
    out.extend(f"  {e.store.value} {e.event_id}  {iso(e.first)} .. {iso(e.last)} in {e.rounds} rounds"
               for e in report.repeated)
    out.append(f"rule 5, late with no head before it: {len(report.late_without_head)}")
    out.extend(f"  {e.store.value} {e.event_id}  arrived {iso(a.at)}, first line {iso(e.first)}: {s:.0f}s"
               for e, a, s in report.late_without_head)
    out.append(f"lines from outside the three stores (Add-on and Fusion host signals, schedules): {report.outside}")
    out.extend(f"{store.value} events with no row in their store: {count}"
               for store, count in sorted(report.unlinked.items(), key=lambda item: item[0].value))
    return out


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--base", default=None, help="MASC base path (default: MASC_BASE_PATH)")
    parser.add_argument("--since", type=date.fromisoformat, default=None,
                        help="first UTC day of passage records to read (default: every day kept)")
    parser.add_argument("--stall-seconds", type=float, default=DEFAULT_STALL_SECONDS,
                        help=f"how long a head stands before it counts (default: {DEFAULT_STALL_SECONDS:g})")
    args = parser.parse_args()
    since = cast("date | None", args.since)
    stall_seconds = cast(float, args.stall_seconds)
    masc = masc_base_path.require(parser, cast("str | None", args.base), "--base") / ".masc"

    days, unread = passage_days(masc / "patchbay-passages", since)
    if not days:
        print(f"no passage records under {masc / 'patchbay-passages'}", file=sys.stderr)
        return 2
    lines, unread_lines = read_passages(path for _, path in days)
    webhook = read_webhook_rows(masc / "lane-webhook-inbound.sqlite3")
    goals, unread_goals = read_goal_rows(masc / "goal_events.jsonl")
    arrivals: dict[Store, Mapping[str, Arrival]] = {Store.GOALS: goals}
    if not isinstance(webhook, str):
        arrivals[Store.WEBHOOK] = webhook[0]
    first = days[0][0]
    window_start = datetime(first.year, first.month, first.day, tzinfo=timezone.utc).timestamp()
    report = measure(lines, arrivals, stall_seconds, window_start)

    print(f"passage records: {days[0][0]} .. {days[-1][0]}, {len(days)} days, {len(lines)} lines")
    print(f"a head counts once it stands longer than {stall_seconds:g}s")
    for note in (*unread, *unread_lines, *unread_goals)[:UNREAD_SHOWN]:
        print(f"unread: {note}")
    print(f"unread lines in all: {len(unread) + len(unread_lines) + len(unread_goals)}")
    if isinstance(webhook, str):
        print(f"webhook store unreadable, webhook rows are not placed: {webhook}")
    elif webhook[1] is not None:
        sequence, at = webhook[1]
        print(f"webhook store now: row {sequence} waiting since {iso(at)}, {time.time() - at:.0f}s")
    else:
        print("webhook store now: no row waiting")
    print()
    print("\n".join(render(report)))
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
