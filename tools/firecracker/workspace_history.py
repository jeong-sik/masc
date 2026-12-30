"""Service-side workspace counters. No arguments, content, IDs or Keeper names on disk."""

from __future__ import annotations

from collections.abc import Iterable
from contextlib import suppress
from dataclasses import astuple, dataclass
import logging
from pathlib import Path
import sqlite3
import time


HOUR = 60 * 60
HOURS = 7 * 24


@dataclass
class Hour:
    boots: int = 0
    requests: int = 0
    probes: int = 0
    wait_ms: int = 0
    busy_ms: int = 0
    idle_ms: int = 0


def hour(at: float) -> int:
    return int(at) // HOUR * HOUR


def oldest(at: float) -> int:
    return hour(at) - (HOURS - 1) * HOUR


def checked(value: int) -> int:
    # SQLite integer affinity also admits text and real values in old files.
    # A corrupt telemetry record cannot reject a workspace lease.
    if type(value) is not int or value < 0:
        raise sqlite3.DataError("invalid workspace history counter")
    return value


def add_span(rows: dict[int, Hour], now: float, elapsed: float, *, idle: bool) -> None:
    """An interval contributes once per VM, even if two users overlapped.

    Measure elapsed time with the monotonic clock. Anchor it at the end of
    the interval in UTC so a wall clock jump never creates extra hours.
    """
    end = int(now * 1000)
    start = max(end - round(elapsed * 1000), oldest(now) * 1000)
    while start < end:
        bucket = start // (1000 * HOUR) * HOUR
        stop = min(end, (bucket + HOUR) * 1000)
        row = rows.setdefault(bucket, Hour())
        if idle:
            row.idle_ms += stop - start
        else:
            row.busy_ms += stop - start
        start = stop


class History:
    """All accesses are serialized by the Jobs condition.

    Only finish intervals at actual lease transitions. Reads project the
    still-open intervals without writing them. If the service dies while
    an interval is open, mark the subsequent window incomplete.
    """

    def __init__(self, state: Path):
        # Observations cannot commit, roll back, or stall a transaction in
        # jobs.sqlite3. Only this service writes this separate, bounded DB.
        self.db: sqlite3.Connection | None = None
        self.path = state / "workspace-usage.sqlite3"
        self.failed_hour: int | None = None
        self.since = 0
        self.latest = 0
        self.rewind: int | None = None
        self._open(int(time.time()))

    def _open(self, now: int) -> None:
        try:
            db = sqlite3.connect(self.path, timeout=0, check_same_thread=False)
            self.db = db
            db.execute("PRAGMA journal_mode=WAL")
            db.execute("PRAGMA synchronous=NORMAL")
            with db:
                db.execute("""
                    CREATE TABLE IF NOT EXISTS workspace_hours(
                        hour INTEGER PRIMARY KEY, boots INTEGER NOT NULL, requests INTEGER NOT NULL,
                        probes INTEGER NOT NULL, wait_ms INTEGER NOT NULL,
                        busy_ms INTEGER NOT NULL, idle_ms INTEGER NOT NULL)
                """)
                db.execute("""
                    CREATE TABLE IF NOT EXISTS workspace_observation(
                        singleton INTEGER PRIMARY KEY CHECK (singleton=1),
                        since INTEGER NOT NULL, interrupted INTEGER, recording INTEGER NOT NULL)
                """)
                interrupted = now if self.failed_hour is not None else None
                db.execute("""
                    INSERT INTO workspace_observation VALUES(1,?,?,1)
                    ON CONFLICT(singleton) DO UPDATE SET
                        interrupted=CASE WHEN recording=1 OR excluded.interrupted IS NOT NULL
                            THEN excluded.since ELSE interrupted END, recording=1
                """, (now, interrupted))
                self.since, prior = db.execute(
                    "SELECT since, interrupted FROM workspace_observation WHERE singleton=1"
                ).fetchone()
                last, = db.execute("SELECT MAX(hour) FROM workspace_hours").fetchone()
                self.latest = max(checked(self.since), checked(prior) if prior is not None else 0,
                                  checked(last) if last is not None else 0)
                self._observe_clock(now)
                self._correct_clock(db)
                db.execute("DELETE FROM workspace_hours WHERE hour < ?", (oldest(now),))
            self.failed_hour = None
        except sqlite3.Error:
            self.failed()

    def _observe_clock(self, now: float) -> None:
        # Never merge a future bucket with real work once its hour arrives.
        # A dashboard read only marks the cutoff in memory until a write.
        if int(now) < self.latest:
            self.rewind = min(int(now), self.rewind or int(now))
        self.latest = int(now)

    def _correct_clock(self, db: sqlite3.Connection) -> None:
        if self.rewind is None:
            return
        self.since = min(self.since, self.rewind)
        db.execute("DELETE FROM workspace_hours WHERE hour > ?", (hour(self.rewind),))
        db.execute("UPDATE workspace_observation SET since=?, interrupted=?", (self.since, self.rewind))
        self.rewind = None

    def failed(self) -> None:
        logging.exception("Workspace usage history unavailable")
        self.failed_hour = hour(time.time())
        if self.db is not None:
            with suppress(sqlite3.Error):
                self.db.close()
            self.db = None

    def close(self) -> None:
        if self.db is not None:
            try:
                with self.db:
                    self._correct_clock(self.db)
                    self.db.execute("UPDATE workspace_observation SET recording=0")
                self.db.close()
                self.db = None
            except sqlite3.Error:
                self.failed()
        self.failed_hour = None

    def booted(self) -> None:
        now = time.time()
        self._persist(now, {hour(now): Hour(boots=1)})

    def handoff(self, wait: float, *, probe: bool) -> None:
        now = time.time()
        event = Hour(probes=1) if probe else Hour(requests=1, wait_ms=round(wait * 1000))
        self._persist(now, {hour(now): event})

    def span(self, elapsed: float, *, idle: bool) -> None:
        now = time.time()
        rows: dict[int, Hour] = {}
        add_span(rows, now, elapsed, idle=idle)
        self._persist(now, rows)

    def _persist(self, now: float, rows: dict[int, Hour]) -> None:
        # Only a real event may retry. A locked/full volume cannot cause
        # every connection or dashboard refresh to open a new database.
        if rows and self.failed_hour is not None and hour(now) != self.failed_hour:
            self._open(int(now))
        if self.db is None or not rows:
            return
        self._observe_clock(now)
        try:
            with self.db:
                self._correct_clock(self.db)
                self.db.execute("DELETE FROM workspace_hours WHERE hour < ?", (oldest(now),))
                self.db.executemany("""
                    INSERT INTO workspace_hours VALUES(?,?,?,?,?,?,?)
                    ON CONFLICT(hour) DO UPDATE SET
                        boots=boots+excluded.boots, requests=requests+excluded.requests,
                        probes=probes+excluded.probes, wait_ms=wait_ms+excluded.wait_ms,
                        busy_ms=busy_ms+excluded.busy_ms, idle_ms=idle_ms+excluded.idle_ms
                """, [(key, *astuple(delta)) for key, delta in rows.items() if key + HOUR > self.since])
        except sqlite3.Error:
            self.failed()

    def snapshot(self, spans: Iterable[tuple[float, bool]]) -> dict | None:
        if self.db is None:
            return None
        now = time.time()
        self._observe_clock(now)
        try:
            observation = self.db.execute(
                "SELECT since, interrupted FROM workspace_observation WHERE singleton=1"
            ).fetchone()
            if observation is None:
                raise sqlite3.DatabaseError("missing workspace observation origin")
            since, interrupted = observation
            checked(since)
            if interrupted is not None:
                checked(interrupted)
            if self.rewind is not None:
                since = min(since, self.rewind)
                interrupted = self.rewind
            rows = {checked(r[0]): Hour(*map(checked, r[1:])) for r in self.db.execute(
                "SELECT hour, boots, requests, probes, wait_ms, busy_ms, idle_ms FROM workspace_hours "
                "WHERE hour BETWEEN ? AND ?", (oldest(now), hour(self.rewind or now))
            )}
        except sqlite3.Error:
            self.failed()
            return None
        for elapsed, idle in spans:
            add_span(rows, now, min(elapsed, now - since), idle=idle)
        return {"since": since, "as_of": int(now), "interrupted": interrupted,
                "hours": [{"at": key, **vars(rows[key])} for key in sorted(rows)]}
