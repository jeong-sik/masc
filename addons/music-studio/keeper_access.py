"""Workspace-local project grants maintained by the Music Studio operator."""
from contextlib import closing, contextmanager
import os
from pathlib import Path
import sqlite3
import time


# Matches the project's paged track and library views.
PAGE_SIZE = 20


def page_window(items, offset, total):
    following = offset + len(items)
    return {"total": total, "offset": offset, "next_offset": following if following < total else None,
            "items": items}


def enable_wal(db, timeout=5.0):
    deadline = time.monotonic() + timeout
    while True:
        try:
            mode = db.execute("PRAGMA journal_mode").fetchone()
            if mode and str(mode[0]).lower() == "wal":
                return
            changed = db.execute("PRAGMA journal_mode=WAL").fetchone()
            if changed and str(changed[0]).lower() == "wal":
                return
        except sqlite3.OperationalError as error:
            code = getattr(error, "sqlite_errorcode", None)
            if code is None or (code & 0xFF) not in (sqlite3.SQLITE_BUSY, sqlite3.SQLITE_LOCKED):
                raise
        if time.monotonic() >= deadline:
            raise sqlite3.OperationalError("Could not enable WAL journal mode")
        time.sleep(0.01)


class KeeperAccess:
    def __init__(self, project_root):
        self.path = Path(project_root).absolute().parent / "keeper-access" / "grants.sqlite3"

    @contextmanager
    def _reader(self):
        try:
            self.path.stat()
        except FileNotFoundError:
            yield None
            return
        # An unavailable or damaged database must never authorize a project.
        # Propagate its error so callers can distinguish it from an empty grant list.
        with closing(sqlite3.connect(self.path.as_uri() + "?mode=ro", uri=True, timeout=5.0)) as db:
            db.execute("PRAGMA busy_timeout=5000")
            yield db

    def set_access(self, project_id, keeper, enabled):
        if type(enabled) is not bool:
            raise ValueError("Keeper access must be enabled or disabled with a boolean")
        self.path.parent.mkdir(mode=0o700, parents=True, exist_ok=True)
        fd = os.open(self.path, os.O_WRONLY | os.O_CREAT | os.O_NOFOLLOW | os.O_NONBLOCK, 0o600)
        os.close(fd)
        with closing(sqlite3.connect(self.path, timeout=5.0)) as db, db:
            db.execute("PRAGMA busy_timeout=5000")
            enable_wal(db)
            db.execute("PRAGMA synchronous=NORMAL")
            db.execute("PRAGMA foreign_keys=ON")
            db.execute("BEGIN IMMEDIATE")
            db.execute("""CREATE TABLE IF NOT EXISTS grants (
                project_id TEXT NOT NULL, keeper TEXT NOT NULL,
                PRIMARY KEY (project_id, keeper)) WITHOUT ROWID""")
            db.execute("CREATE INDEX IF NOT EXISTS grants_by_keeper ON grants(keeper, project_id)")
            if enabled:
                db.execute("""INSERT INTO grants(project_id, keeper) VALUES (?, ?)
                    ON CONFLICT(project_id, keeper) DO NOTHING""", (project_id, keeper))
            else:
                db.execute("DELETE FROM grants WHERE project_id = ? AND keeper = ?", (project_id, keeper))

    def allows(self, project_id, keeper):
        with self._reader() as db:
            if db is None:
                return False
            row = db.execute("SELECT 1 FROM grants WHERE project_id = ? AND keeper = ?",
                             (project_id, keeper)).fetchone()
            return row is not None

    def projects(self, keeper, offset=0):
        return self._page("project_id", "keeper", keeper, offset)

    def keepers(self, project_id, offset=0):
        return self._page("keeper", "project_id", project_id, offset)

    def _page(self, selected, matched, value, offset):
        with self._reader() as db:
            if db is None:
                return page_window([], offset, 0)
            # Both queries must see the same committed set of grants.
            db.execute("BEGIN")
            total, = db.execute(f"SELECT COUNT(*) FROM grants WHERE {matched} = ?", (value,)).fetchone()
            cursor = db.execute(f"SELECT {selected} FROM grants WHERE {matched} = ? "
                                f"ORDER BY {selected} LIMIT ? OFFSET ?", (value, PAGE_SIZE, offset))
            items = [row[0] for row in cursor]
        return page_window(items, offset, total)
