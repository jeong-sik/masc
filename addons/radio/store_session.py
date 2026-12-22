"""Connection and transaction boundaries shared by a station's store mixins."""

from __future__ import annotations

from collections.abc import Iterator
from contextlib import contextmanager
from pathlib import Path
import sqlite3
from typing import overload

from models import directory
from store_schema import UnreadReview


class StoreSession:
    def __init__(self, state_dir: Path):
        self.state_dir = directory(state_dir)
        self.audio_dir = directory(self.state_dir / "audio")
        self.db_path = self.state_dir / "radio.sqlite3"
        self._tx_depth = 0
        self._rollback_only = False
        # Track each host or guest invitation independently, only for the
        # lifetime of the station that observed it.
        self.unread_reviews: dict[str, UnreadReview] = {}
        self.db = sqlite3.connect(str(self.db_path), timeout=10.0, isolation_level=None)
        self.db.row_factory = sqlite3.Row

    @contextmanager
    def transaction(self) -> Iterator[None]:
        """Settle SQLite and the unread-review view at the same boundary.

        A failed RELEASE still has a live savepoint. Undo it before a caller
        can catch the error and commit its outer work. If that undo also
        fails the enclosing transaction must roll back, even when caught.
        """
        depth = self._tx_depth
        sp = f"sp_{depth}" if depth else None
        if self._rollback_only or (sp and not self.db.in_transaction):
            raise sqlite3.OperationalError("station transaction requires rollback")
        before = self.unread_reviews.copy() if self.unread_reviews else None
        self.db.execute(f"SAVEPOINT {sp}" if sp else "BEGIN IMMEDIATE")
        self._tx_depth += 1
        try:
            yield
            if self._rollback_only or not self.db.in_transaction:
                raise sqlite3.OperationalError("station transaction cannot commit")
            self.db.execute(f"RELEASE SAVEPOINT {sp}" if sp else "COMMIT")
        except BaseException as error:
            self.unread_reviews.clear()
            if before:
                self.unread_reviews.update(before)
            if self.db.in_transaction:
                try:
                    if sp:
                        self.db.execute(f"ROLLBACK TO SAVEPOINT {sp}")
                        self.db.execute(f"RELEASE SAVEPOINT {sp}")
                    else:
                        self.db.execute("ROLLBACK")
                except sqlite3.Error as failure:
                    self._rollback_only = True
                    error.add_note(f"station rollback failed ({type(failure).__name__})")
            raise
        finally:
            self._tx_depth = depth
            if not depth and not self.db.in_transaction:
                self._rollback_only = False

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
