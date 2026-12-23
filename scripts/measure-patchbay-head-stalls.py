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

--since and --until take a UTC day (2026-12-16) or a time with its zone
(2026-12-16T09:30:00+09:00). Exit 1 means a passage line, a day file or a store
could not be read, so the report is partial. Exit 2 means no passage records
in the selected window or invalid arguments.

Usage:
    python3 scripts/measure-patchbay-head-stalls.py --base /srv/masc --until 2026-12-16T09:30:00+09:00
    python3 scripts/measure-patchbay-head-stalls.py --base /srv/masc --since 2026-12-16T09:30:00+09:00
"""

from __future__ import annotations

import argparse
import json
import math
import re
import sqlite3
import sys
import time
from collections import defaultdict
from collections.abc import Iterable, Mapping, Sequence
from dataclasses import dataclass
from datetime import date, datetime, timezone
from enum import Enum
from pathlib import Path
from typing import cast

if sys.version_info < (3, 11):  # datetime.fromisoformat reads RFC 3339's trailing Z from 3.11 on
    raise SystemExit("measure-patchbay-head-stalls.py needs Python 3.11 or newer")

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
    "addon_refresh": ("run_id", "installation_id"),
    "addon_act": ("run_id", "installation_id", "action_id"),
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
EXIT_PARTIAL = 1
EXIT_NO_RECORDS = 2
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

    def ends_refused(self) -> bool:
        """Its last round refused it: it may still stand when the records end."""
        last = self.last
        return any(line.outcome == REFUSED and line.at == last for line in self.lines)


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
    late_behind: int  # events late behind any head, each counted once
    late_without_head: tuple[tuple[Event, Arrival, float], ...]
    unplaced: int  # heads with no row in their store
    unlinked: Mapping[Store, int]


@dataclass(frozen=True, slots=True)
class Passages:
    lines: tuple[Line, ...]  # the three stores' lines in the window
    read: int  # every line in the window
    outside: int  # lines of events from outside the three stores
    unread: tuple[str, ...]
    whole: bool  # every day file could be opened


@dataclass(frozen=True, slots=True)
class GoalRows:
    rows: Mapping[str, Arrival]
    not_json: int  # lines that are not a JSON object; the ledger keeps older ones byte for byte
    no_identity: int  # objects with no event_id or no zoned ts
    failure: str | None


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
    # Cable IDs are local to a patch. Keep a bare ID on older lines without a patch.
    patch = as_text(line, "patch_id")
    cable = f"{patch}/{cable_id}" if patch is not None else cable_id
    return Line(float(at), event_id, source, cable, to[0], to[1], result[0], result[1])


def store_of(line: Line) -> Store | None:
    if WEBHOOK_EVENT_ID.fullmatch(line.event_id):
        return Store.WEBHOOK
    if line.source in TASK_SOURCES:
        return Store.TASKS
    if line.source.startswith(GOAL_SOURCE_PREFIX):
        return Store.GOALS
    return None


def events_of(lines: Iterable[Line]) -> dict[str, Event]:
    grouped: defaultdict[str, list[Line]] = defaultdict(list)
    stores: dict[str, Store] = {}
    for line in lines:
        store = store_of(line)
        if store is None:
            continue
        grouped[line.event_id].append(line)
        stores.setdefault(line.event_id, store)
    return {key: Event(stores[key], key, tuple(found)) for key, found in grouped.items()}


def refusals(event: Event) -> tuple[Refusal, ...]:
    """Rule 2: who refused the head, on which cable and why, and in how many rounds."""
    rounds: defaultdict[tuple[str, str, str], set[float]] = defaultdict(set)
    for line in event.lines:
        if line.outcome == REFUSED:
            rounds[(line.receiver, line.cable_id, line.detail)].add(line.at)
    return tuple(Refusal(who, cable, why, len(ats)) for (who, cable, why), ats in sorted(rounds.items()))


def behind(
    head: Event,
    refusing: frozenset[str],
    rows: Mapping[str, Arrival],
    ordered: Sequence[tuple[str, Arrival]],
    events: Mapping[str, Event],
) -> tuple[tuple[Late, ...], frozenset[str]] | None:
    """Rule 3: rows after the head in its store that came in before it passed
    (all of them, and those another receiver got, with how late they were).
    None when the head has no row in its store."""
    mark = rows.get(head.event_id)
    if mark is None:
        return None
    late: list[Late] = []
    waited: set[str] = set()
    for event_id, arrival in ordered:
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
    events = events_of(lines)
    ordered = {store: sorted(rows.items(), key=lambda item: item[1].place) for store, rows in arrivals.items()}
    heads: list[Head] = []
    repeated: list[Event] = []
    covered: set[str] = set()
    late_ids: set[str] = set()
    unplaced = 0
    for event in sorted(events.values(), key=lambda found: found.first):
        if event.rounds < 2 or event.last - event.first <= stall_seconds:
            continue
        found = refusals(event)
        if not found:
            repeated.append(event)
            continue
        rows = arrivals.get(event.store)
        if rows is None:
            heads.append(Head(event, found, TASK_NOT_TIMED if event.store is Store.TASKS else STORE_UNREAD))
            continue
        placed = behind(event, frozenset(r.receiver for r in found), rows, ordered[event.store], events)
        if placed is None:
            unplaced += 1
            heads.append(Head(event, found, HEAD_NOT_PLACED))
            continue
        heads.append(Head(event, found, placed[0]))
        # Only an earlier row can explain the wait before this event's first pass.
        covered |= placed[1]
        late_ids.update(item.event_id for item in placed[0])
    late: list[tuple[Event, Arrival, float]] = []
    unlinked: defaultdict[Store, int] = defaultdict(int)
    for event in events.values():
        rows = arrivals.get(event.store)
        if rows is None:
            continue
        arrival = rows.get(event.event_id)
        if arrival is None:
            unlinked[event.store] += 1
            continue
        seconds = event.first - arrival.at
        if (event.event_id not in covered and arrival.at >= window_start and event.held_by()
                and seconds > stall_seconds):
            late.append((event, arrival, seconds))
    late.sort(key=lambda item: item[1].at)
    return Report(tuple(heads), tuple(repeated), len(late_ids), tuple(late), unplaced, dict(unlinked))


def midnight(day: date) -> float:
    return datetime(day.year, day.month, day.day, tzinfo=timezone.utc).timestamp()


def moment(raw: str) -> float:
    """A UTC day (2026-12-16) or a time with its zone (2026-12-16T09:30:00+09:00), in Unix seconds."""
    try:
        day = date.fromisoformat(raw)
    except ValueError:
        day = None
    if day is not None:
        return midnight(day)
    parsed = datetime.fromisoformat(raw)  # a ValueError here: argparse calls the value invalid
    if parsed.tzinfo is None:
        raise argparse.ArgumentTypeError(f"{raw!r} has no zone: write it like 2026-12-16T09:30:00+09:00")
    return parsed.timestamp()


def utc_day(seconds: float) -> date:
    return datetime.fromtimestamp(seconds, timezone.utc).date()


def passage_days(root: Path, first: date | None, until: float | None) -> tuple[list[tuple[date, Path]], list[str]]:
    days: list[tuple[date, Path]] = []
    unread: list[str] = []
    for path in sorted(root.glob("[0-9][0-9][0-9][0-9]-[0-9][0-9]/[0-9][0-9].jsonl")):
        try:
            day = date.fromisoformat(f"{path.parent.name}-{path.stem}")
        except ValueError:
            unread.append(f"{path}: not a calendar day")
            continue
        if (first is None or day >= first) and (until is None or midnight(day) < until):
            days.append((day, path))
    return days, unread


def read_passages(paths: Iterable[Path], since: float, until: float) -> Passages:
    kept: list[Line] = []
    unread: list[str] = []
    read = outside = 0
    whole = True
    for path in paths:
        try:
            with path.open(encoding="utf-8", errors="replace") as handle:
                for number, raw in enumerate(handle, start=1):
                    parsed = parse_line(raw) if raw.strip() else None
                    if isinstance(parsed, str):
                        unread.append(f"{path}:{number}: {parsed}")
                    elif parsed is not None and since <= parsed.at < until:
                        read += 1
                        if store_of(parsed) is None:
                            outside += 1
                        else:
                            kept.append(parsed)
        except OSError as error:
            unread.append(f"{path}: {error}")
            whole = False
    return Passages(tuple(kept), read, outside, tuple(unread), whole)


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


def goal_arrival(row: Mapping[str, object], number: int) -> tuple[str, Arrival] | None:
    event_id, ts = as_text(row, "event_id"), as_text(row, "ts")
    if event_id is None or ts is None:
        return None
    try:
        at = datetime.fromisoformat(ts)
    except ValueError:
        return None
    return None if at.tzinfo is None else (event_id, Arrival(number, at.timestamp()))


def read_goal_rows(path: Path) -> GoalRows:
    rows: dict[str, Arrival] = {}
    not_json = no_identity = 0
    if not path.is_file():
        return GoalRows(rows, 0, 0, None)
    try:
        with path.open(encoding="utf-8", errors="replace") as handle:
            for number, raw in enumerate(handle, start=1):
                if not raw.strip():
                    continue
                try:
                    row = as_object(cast(object, json.loads(raw)))
                except json.JSONDecodeError:
                    row = None
                placed = goal_arrival(row, number) if row is not None else None
                if row is None:
                    not_json += 1
                elif placed is None:
                    no_identity += 1
                else:
                    rows[placed[0]] = placed[1]
    except OSError as error:
        return GoalRows(rows, not_json, no_identity, f"{path}: {error}")
    return GoalRows(rows, not_json, no_identity, None)


def iso(seconds: float) -> str:
    return datetime.fromtimestamp(seconds, timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")


def render(report: Report) -> list[str]:
    out = [f"rule 1, heads that stood with a refusal: {len(report.heads)}"]
    for head in report.heads:
        e = head.event
        out.append(f"  {e.store.value} {e.event_id}  {iso(e.first)} .. {iso(e.last)}"
                   f"  {e.last - e.first:.0f}s in {e.rounds} rounds")
        if e.ends_refused():
            out.append("    its last round refused it: it may still stand, and rows behind it may have no line yet")
        out.extend(f"    rule 2, {r.receiver} refused on cable {r.cable_id} in {r.rounds} rounds:"
                   f" {' '.join(r.detail.split())}" for r in head.refusals)
        if isinstance(head.behind, str):
            out.append(f"    rule 3, not timed: {head.behind}")
            continue
        out.append(f"    rule 3, late behind it: {len(head.behind)}")
        out.extend(f"      {late.event_id} -> {', '.join(late.receivers)}: {late.seconds:.0f}s"
                   for late in head.behind)
    out.append(f"rule 3, events late behind a head, each counted once: {report.late_behind}")
    out.append(f"heads that repeated with no refusal: {len(report.repeated)}")
    out.extend(f"  {e.store.value} {e.event_id}  {iso(e.first)} .. {iso(e.last)} in {e.rounds} rounds"
               for e in report.repeated)
    out.append(f"rule 5, late with no head before it: {len(report.late_without_head)}")
    if report.unplaced:
        out.append(f"  heads with no row in their store: {report.unplaced}; rows that waited behind them may be listed here")
    out.extend(f"  {e.store.value} {e.event_id}  arrived {iso(a.at)}, first line {iso(e.first)}: {s:.0f}s"
               for e, a, s in report.late_without_head)
    out.extend(f"{store.value} events with no row in their store: {count}"
               for store, count in sorted(report.unlinked.items(), key=lambda item: item[0].value))
    return out


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--base", default=None, help="MASC base path: the directory that contains .masc")
    parser.add_argument("--since", type=moment, default=None,
                        help="read lines from this UTC day or zoned time (default: the first day kept)")
    parser.add_argument("--until", type=moment, default=None,
                        help="read lines before this UTC day or zoned time (default: the last line)")
    parser.add_argument("--stall-seconds", type=float, default=DEFAULT_STALL_SECONDS,
                        help=f"how long a head stands before it counts (default: {DEFAULT_STALL_SECONDS:g})")
    args = parser.parse_args()
    since = cast("float | None", args.since)
    until = cast("float | None", args.until)
    stall_seconds = cast(float, args.stall_seconds)
    masc = masc_base_path.require(parser, cast("str | None", args.base), "--base") / ".masc"

    root = masc / "patchbay-passages"
    window = (f"{iso(since) if since is not None else 'the first day kept'}"
              f" .. {iso(until) if until is not None else 'the last line'}")
    days, bad_days = passage_days(root, utc_day(since) if since is not None else None, until)
    if not days:
        print(f"no passage records under {root} for {window}", file=sys.stderr)
        return EXIT_NO_RECORDS
    window_start = since if since is not None else midnight(days[0][0])
    passages = read_passages((path for _, path in days), window_start, until if until is not None else math.inf)
    if not passages.read and not (bad_days or passages.unread):
        print(f"no passage records under {root} for {window}", file=sys.stderr)
        return EXIT_NO_RECORDS
    webhook = read_webhook_rows(masc / "lane-webhook-inbound.sqlite3")
    goals = read_goal_rows(masc / "goal_events.jsonl")
    arrivals: dict[Store, Mapping[str, Arrival]] = {Store.GOALS: goals.rows}
    if not isinstance(webhook, str):
        arrivals[Store.WEBHOOK] = webhook[0]
    report = measure(passages.lines, arrivals, stall_seconds, window_start)

    unread = (*bad_days, *passages.unread)
    print(f"passage records: {days[0][0]} .. {days[-1][0]}, window {window}")
    print(f"lines in the window: {passages.read}, of events outside the three stores: {passages.outside}")
    print(f"a head counts once it stands longer than {stall_seconds:g}s")
    print(f"passage lines unread: {len(unread)}")
    for note in unread[:UNREAD_SHOWN]:
        print(f"  {note}")
    print(f"Goal ledger rows: {len(goals.rows)} placed, {goals.not_json} not a JSON object,"
          f" {goals.no_identity} with no event_id or zoned ts")
    if goals.failure is not None:
        print(f"Goal ledger unreadable, Goal rows are not all placed: {goals.failure}")
    if isinstance(webhook, str):
        print(f"webhook store unreadable, webhook rows are not placed: {webhook}")
    elif webhook[1] is not None:
        sequence, at = webhook[1]
        print(f"webhook store now: row {sequence} waiting since {iso(at)}, {time.time() - at:.0f}s")
    else:
        print("webhook store now: no row waiting")
    print()
    print("\n".join(render(report)))
    whole = passages.whole and not unread and goals.failure is None and not isinstance(webhook, str)
    if not whole:
        print("an input could not be read whole: the report is partial", file=sys.stderr)
    return 0 if whole else EXIT_PARTIAL


if __name__ == "__main__":
    raise SystemExit(main())
