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


def add_span(rows: dict[int, Hour], now: float, elapsed: float, *, idle: bool) -> int:
    """An interval contributes once per VM, even if two users overlapped.

    Measure elapsed time with the monotonic clock. Anchor it at the end of
    the interval in UTC so a wall clock jump never creates extra hours.
    """
    end = int(now * 1000)
    start = max(end - round(elapsed * 1000), oldest(now) * 1000)
    since = start // 1000
    while start < end:
        bucket = start // (1000 * HOUR) * HOUR
        stop = min(end, (bucket + HOUR) * 1000)
        row = rows.setdefault(bucket, Hour())
        if idle:
            row.idle_ms += stop - start
        else:
            row.busy_ms += stop - start
        start = stop
    return since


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
        self.interrupted = 0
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
                            THEN MAX(COALESCE(interrupted,0),excluded.since) ELSE interrupted END, recording=1
                """, (now, interrupted))
                self.since, prior = db.execute(
                    "SELECT since, interrupted FROM workspace_observation WHERE singleton=1"
                ).fetchone()
                last, = db.execute("SELECT MAX(hour) FROM workspace_hours").fetchone()
                self.interrupted = checked(prior) if prior is not None else 0
                self.latest = max(checked(self.since), self.interrupted, checked(last) if last is not None else 0)
                self._window(db, now)
            self.failed_hour = None
        except sqlite3.Error:
            self.failed()

    def _window(self, db: sqlite3.Connection, now: int) -> None:
        # Only the clock on a write can retire buckets. A transient jump
        # during a read must not schedule a later deletion. Cover the full
        # affected interval in subsequent warnings, even if time jumps back.
        if now < self.latest:
            self.since = min(self.since, now)
            # Remember the affected interval only if the two clocks have
            # overlapping history. A bogus date years ahead must not keep
            # advancing the warning after an entire new window is recorded.
            end = max(self.interrupted, self.latest)
            self.interrupted = now if oldest(end) > hour(now) else end
            db.execute("DELETE FROM workspace_hours WHERE hour > ?", (hour(now),))
            db.execute("UPDATE workspace_observation SET since=?, interrupted=?", (self.since, self.interrupted))
        db.execute("DELETE FROM workspace_hours WHERE hour < ?", (oldest(now),))
        self.latest = now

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
        since = add_span(rows, now, elapsed, idle=idle)
        self._persist(now, rows, since=since)

    def _persist(self, now: float, rows: dict[int, Hour], *, since: int | None = None) -> None:
        # Only a real event may retry. A locked/full volume cannot cause
        # every connection or dashboard refresh to open a new database.
        if rows and self.failed_hour is not None and hour(now) != self.failed_hour:
            self._open(int(now))
        if self.db is None or not rows:
            return
        try:
            with self.db:
                self._window(self.db, int(now))
                # The monotonic lease can predate the current recording
                # origin after recovery. Preserve it across UTC boundaries.
                if since is not None and since < self.since:
                    self.since = since
                    self.db.execute("UPDATE workspace_observation SET since=?", (since,))
                self.db.executemany("""
                    INSERT INTO workspace_hours VALUES(?,?,?,?,?,?,?)
                    ON CONFLICT(hour) DO UPDATE SET
                        boots=boots+excluded.boots, requests=requests+excluded.requests,
                        probes=probes+excluded.probes, wait_ms=wait_ms+excluded.wait_ms,
                        busy_ms=busy_ms+excluded.busy_ms, idle_ms=idle_ms+excluded.idle_ms
                """, [(key, *astuple(delta)) for key, delta in rows.items()])
        except sqlite3.Error:
            self.failed()

    def snapshot(self, spans: Iterable[tuple[float, bool]]) -> dict | None:
        if self.db is None:
            return None
        now = time.time()
        try:
            observation = self.db.execute(
                "SELECT since, interrupted FROM workspace_observation WHERE singleton=1"
            ).fetchone()
            if observation is None:
                raise sqlite3.DatabaseError("missing workspace observation origin")
            since, interrupted = observation
            checked(since)
            if interrupted is not None:
                interrupted = min(checked(interrupted), int(now))
            if int(now) < self.latest:
                since = min(since, int(now))
                interrupted = int(now)
            rows = {checked(r[0]): Hour(*map(checked, r[1:])) for r in self.db.execute(
                "SELECT hour, boots, requests, probes, wait_ms, busy_ms, idle_ms FROM workspace_hours "
                "WHERE hour BETWEEN ? AND ?", (oldest(now), hour(now))
            )}
        except sqlite3.Error:
            self.failed()
            return None
        for elapsed, idle in spans:
            since = min(since, add_span(rows, now, elapsed, idle=idle))
        return {"since": since, "as_of": int(now), "interrupted": interrupted,
                "hours": [{"at": key, **vars(rows[key])} for key in sorted(rows)]}
