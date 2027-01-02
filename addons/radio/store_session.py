"""Connection and transaction boundaries shared by a station's store mixins."""

from __future__ import annotations

from collections.abc import Iterator
from contextlib import contextmanager
from dataclasses import dataclass
from pathlib import Path
import sqlite3
from typing import overload

from models import directory


@dataclass(frozen=True)
class UnreadReview:
    channel: str
    revision: int
    delivery: str
    retained_by: int | None = None


def _check_statement(connection: sqlite3.Connection, *, script: bool = False) -> None:
    if not isinstance(connection, _StationConnection):
        raise sqlite3.ProgrammingError("foreign station cursor")
    if connection._depth and (connection._rollback_only or not connection.in_transaction):
        raise sqlite3.OperationalError("station transaction requires rollback")
    if script and connection._depth:
        # executescript implicitly commits an existing transaction.
        raise sqlite3.ProgrammingError("cannot run a script inside a station transaction")


class _StationCursor(sqlite3.Cursor):
    """Cursors obtained before a nested failure still belong to the same connection."""

    def execute(self, sql, parameters=(), /):
        _check_statement(self.connection)
        return sqlite3.Cursor.execute(self, sql, parameters)

    def executemany(self, sql, seq_of_parameters, /):
        _check_statement(self.connection)
        return sqlite3.Cursor.executemany(self, sql, seq_of_parameters)

    def executescript(self, sql_script, /):
        _check_statement(self.connection, script=True)
        return sqlite3.Cursor.executescript(self, sql_script)


class _StationConnection(sqlite3.Connection):
    """A statement may proceed only while its enclosing transaction is alive.

    SQLite can roll back the whole transaction on a single statement. If the
    caller catches that error, later writes would otherwise commit immediately.
    All users of this connection, including those holding a reference before
    the failure, must see the same state.
    """

    _depth = 0
    _rollback_only = False

    def cursor(self, factory=None):
        if factory is None or factory is sqlite3.Cursor:
            return sqlite3.Connection.cursor(self, _StationCursor)
        return sqlite3.Connection.cursor(self, factory)

    def execute(self, sql, parameters=(), /):
        return self.cursor().execute(sql, parameters)

    def executemany(self, sql, parameters, /):
        return self.cursor().executemany(sql, parameters)

    def executescript(self, sql_script, /):
        return self.cursor().executescript(sql_script)

    def commit(self) -> None:
        if self._depth:
            raise sqlite3.ProgrammingError("store transaction owns this commit")
        super().commit()

    def __exit__(self, exc_type, exc_value, traceback, /):
        if not self._depth:
            return super().__exit__(exc_type, exc_value, traceback)
        # An inner "with db" must not publish the enclosing transaction.
        if exc_type is not None:
            self._rollback_only = True
        return False

    def _undo(self, sp: str | None, original: BaseException) -> None:
        if not self.in_transaction:
            return
        try:
            if sp is not None:
                super().execute(f"ROLLBACK TO SAVEPOINT {sp}")
                super().execute(f"RELEASE SAVEPOINT {sp}")
            else:
                super().execute("ROLLBACK")
        except sqlite3.Error as failure:
            original.add_note(f"station rollback failed ({type(failure).__name__})")
            if sp is not None:
                self._rollback_only = True
                return
            # Never hand an unresolved outer transaction back to readers.
            try:
                self.rollback()
            except sqlite3.Error as failure:
                original.add_note(f"connection rollback failed ({type(failure).__name__})")
            if self.in_transaction:
                self.close()

    @contextmanager
    def atomic(self, *, snapshot: bool) -> Iterator[None]:
        """A failed RELEASE still has a live savepoint. Undo it before a
        caller can catch the error and commit its outer work."""
        _check_statement(self)
        depth = self._depth
        # An outer SAVEPOINT starts a deferred read snapshot. Queue
        # inspection must allow a concurrent writer to advance in WAL mode.
        owns_transaction = not self.in_transaction
        sp = f"sp_{depth}" if depth or snapshot else None
        super().execute(f"SAVEPOINT {sp}" if sp else "BEGIN IMMEDIATE")
        self._depth += 1
        try:
            yield
            _check_statement(self)
            super().execute(f"RELEASE SAVEPOINT {sp}" if sp else "COMMIT")
        except BaseException as error:
            self._undo(None if owns_transaction else sp, error)
            raise
        finally:
            self._depth = depth
            if not depth:
                self._rollback_only = False


class StoreSession:
    def __init__(self, state_dir: Path):
        self.state_dir = directory(state_dir)
        self.audio_dir = directory(self.state_dir / "audio")
        self.db_path = self.state_dir / "radio.sqlite3"
        # Track each host or guest invitation independently, only for the
        # lifetime of the station that observed it.
        self.unread_reviews: dict[str, UnreadReview] = {}
        self.db = _StationConnection(str(self.db_path), timeout=10.0, isolation_level=None)
        self.db.row_factory = sqlite3.Row

    @contextmanager
    def transaction(self, *, snapshot: bool = False) -> Iterator[None]:
        """Settle SQLite and unread reviews at the same boundary."""
        before = self.unread_reviews.copy() if self.unread_reviews else None
        try:
            with self.db.atomic(snapshot=snapshot):
                yield
        except BaseException:
            self.unread_reviews.clear()
            if before:
                self.unread_reviews.update(before)
            raise

    @overload
    def get_meta(self, key: str, default: str) -> str: ...

    @overload
    def get_meta(self, key: str, default: str | None = None) -> str | None: ...

    def get_meta(self, key: str, default: str | None = None) -> str | None:
        row = self.db.execute("SELECT value FROM meta WHERE key = ?", (key,)).fetchone()
        return row["value"] if row else default

    def set_meta(self, key: str, value: str):
        with self.transaction():
            self.db.execute(
                "INSERT INTO meta(key, value) VALUES(?, ?) "
                "ON CONFLICT(key) DO UPDATE SET value = excluded.value",
                (key, value),
            )
