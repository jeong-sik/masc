"""Service-side workspace counters. No arguments, content, IDs or Keeper names on disk."""

from __future__ import annotations

from collections.abc import Iterable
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
        try:
            db = sqlite3.connect(state / "workspace-usage.sqlite3", timeout=0, check_same_thread=False)
            self.db = db
            db.execute("PRAGMA journal_mode=WAL")
            db.execute("PRAGMA synchronous=NORMAL")
            now = int(time.time())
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
                db.execute("""
                    INSERT INTO workspace_observation VALUES(1,?,NULL,1)
                    ON CONFLICT(singleton) DO UPDATE SET
                        interrupted=CASE WHEN recording=1 THEN ? ELSE interrupted END, recording=1
                """, (now, now))
                db.execute("DELETE FROM workspace_hours WHERE hour < ?", (oldest(now),))
        except sqlite3.Error:
            self.failed()

    def failed(self) -> None:
        logging.exception("Workspace usage history unavailable")
        if self.db is not None:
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
        if self.db is None or not rows:
            return
        try:
            with self.db:
                self.db.execute("DELETE FROM workspace_hours WHERE hour < ?", (oldest(now),))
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
            rows = {r[0]: Hour(*r[1:]) for r in self.db.execute(
                "SELECT * FROM workspace_hours WHERE hour BETWEEN ? AND ?", (oldest(now), hour(now))
            )}
        except sqlite3.Error:
            self.failed()
            return None
        for elapsed, idle in spans:
            add_span(rows, now, elapsed, idle=idle)
        return {"since": since, "as_of": int(now), "interrupted": interrupted,
                "hours": [{"at": key, **vars(rows[key])} for key in sorted(rows)]}
