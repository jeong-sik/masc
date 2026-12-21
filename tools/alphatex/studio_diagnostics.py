"""Bounded, content-free Studio interaction history consumed by the Music Lane."""
from contextlib import closing
import json
import math
import os
from pathlib import Path
import sqlite3
import stat
import sys
import time
import uuid


# This whole history fits in one Music Lane observation (manifest frame 256 KiB).
HISTORY_SIZE = 256
ARRANGEMENTS = {
    "request_arrangement": ("lane", "Request arrangement"),
    "propose_arrangement": ("keeper", "Submit arrangement"),
    "apply_arrangement": ("lane", "Apply arrangement"),
    "discard_arrangement": ("lane", "Discard arrangement"),
}
LABELS = {
    **{event: label for event, (_, label) in ARRANGEMENTS.items()},
    "cpr_open": "Open Cubase project",
    "note_drag": "Drag note",
    "track_drag": "Drag track",
    "context_menu": "Open context menu",
    "project_save": "Save project",
}
REASONS = {
    **{event: {"ok": {"confirmed"}, "error": {"conflict", "rejected"}, "outcome_unknown": {"receipt_unconfirmed"}}
       for event in ARRANGEMENTS},
    "cpr_open": {
        "ok": {"inspected"},
        "partial": {"partial_tracks", "partial_timeline"},
        "error": {"invalid_container", "invalid_form", "missing_arrangement", "unreadable_layout", "read_failed"},
    },
    "note_drag": {"ok": {"draft_changed"}, "ignored": {"read_only", "unchanged"}, "error": {"invalid_edit"}},
    "track_drag": {"unsupported": {"not_implemented"}},
    "context_menu": {"unsupported": {"not_implemented"}, "ok": {"arrangement_selection"}},
    "project_save": {"ok": {"saved"}, "error": {"conflict", "save_rejected"}, "outcome_unknown": {"receipt_unconfirmed"}},
}
FIELDS = ("surface", "event", "outcome", "reason")


def validate(fields):
    if not isinstance(fields, dict) or set(fields) != set(FIELDS) or not all(isinstance(v, str) for v in fields.values()):
        raise ValueError("Invalid Studio diagnostic fields")
    surface, event, outcome, reason = (fields[key] for key in FIELDS)
    if event in ARRANGEMENTS:
        allowed_surface = surface == ARRANGEMENTS[event][0]
    else:
        allowed_surface = surface == "dashboard" or surface == "tui" and event in {"cpr_open", "project_save"}
    if not allowed_surface or reason not in REASONS.get(event, {}).get(outcome, ()):
        raise ValueError("Unsupported Studio diagnostic")
    return surface, event, outcome, reason


def _enable_wal(db, timeout=5.0):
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


class StudioDiagnostics:
    def __init__(self, project_root):
        self.directory = Path(project_root) / ".studio-diagnostics"
        self.path = self.directory / "events.sqlite3"

    def _check_path(self):
        for directory in (self.directory.parent, self.directory):
            try:
                mode = directory.lstat().st_mode
            except FileNotFoundError:
                return
            if not stat.S_ISDIR(mode):
                raise OSError("Invalid Music Studio diagnostic directory")
        # SQLite opens the named database and any recovery files separately.
        for suffix in ("", "-journal", "-wal", "-shm"):
            try:
                info = self.path.with_name(self.path.name + suffix).lstat()
            except FileNotFoundError:
                continue
            if not stat.S_ISREG(info.st_mode) or info.st_nlink != 1:
                raise OSError("Invalid Music Studio diagnostic file")

    def record(self, fields):
        values = validate(fields)
        self._check_path()
        self.directory.parent.mkdir(mode=0o700, parents=True, exist_ok=True)
        self.directory.mkdir(mode=0o700, exist_ok=True)
        # Create the database privately before SQLite opens it by name.
        fd = os.open(self.path, os.O_WRONLY | os.O_CREAT | os.O_NOFOLLOW | os.O_NONBLOCK, 0o600)
        os.close(fd)
        self._check_path()
        with closing(sqlite3.connect(self.path, timeout=5.0)) as db, db:
            db.execute("PRAGMA busy_timeout=5000")
            _enable_wal(db)
            db.execute("PRAGMA synchronous=NORMAL")
            db.execute("PRAGMA foreign_keys=ON")
            db.execute("BEGIN IMMEDIATE")
            db.execute("""CREATE TABLE IF NOT EXISTS events (
                sequence INTEGER PRIMARY KEY, id BLOB NOT NULL UNIQUE, observed_at REAL NOT NULL,
                surface TEXT NOT NULL, event TEXT NOT NULL, outcome TEXT NOT NULL, reason TEXT NOT NULL)""")
            db.execute("""INSERT INTO events (id, observed_at, surface, event, outcome, reason)
                          VALUES (?, ?, ?, ?, ?, ?)""", (uuid.uuid4().bytes, time.time(), *values))
            db.execute("""DELETE FROM events WHERE sequence <= (
                SELECT sequence FROM events ORDER BY sequence DESC LIMIT 1 OFFSET ?)""", (HISTORY_SIZE,))

    def rows(self):
        self._check_path()
        try:
            self.path.stat()
        except FileNotFoundError:
            return []
        with closing(sqlite3.connect(self.path.absolute().as_uri() + "?mode=ro", uri=True, timeout=5.0)) as db:
            db.execute("PRAGMA busy_timeout=5000")
            db.execute("BEGIN")
            # Another process can have created the file without committing its first row yet.
            if not db.execute("SELECT 1 FROM sqlite_master WHERE type = 'table' AND name = 'events'").fetchone():
                return []
            rows = []
            for event_id, when, *values in db.execute(
                    """SELECT id, observed_at, surface, event, outcome, reason
                       FROM events ORDER BY sequence DESC LIMIT ?""", (HISTORY_SIZE,)):
                fields = dict(zip(FIELDS, values, strict=True))
                _, event, _, _ = validate(fields)
                if not isinstance(event_id, bytes) or len(event_id) != 16 or not isinstance(when, (int, float)) or not math.isfinite(when):
                    raise ValueError("Invalid Studio diagnostic record")
                rows.append({"id": str(uuid.UUID(bytes=event_id)), "lane_id": "music/diagnostics", "kind": "event",
                             "subject_id": event, "title": LABELS[event], "observed_at": when, "fields": fields,
                             "clock": None, "actor": None, "evidence": [], "related_ids": []})
            return rows


def _reject_nonfinite(token: str):
    raise ValueError(f"Non-finite JSON constant: {token}")


def _decode_json_strict(raw: str):
    return json.loads(raw, parse_constant=_reject_nonfinite)


if __name__ == "__main__":
    if len(sys.argv) != 2 or not Path(sys.argv[1]).is_absolute():
        sys.exit("An absolute Music Studio project root is required")
    os.umask(0o077)
    try:
        StudioDiagnostics(sys.argv[1]).record(_decode_json_strict(sys.stdin.read()))
    except ValueError:
        print("Invalid Music Studio diagnostic", file=sys.stderr)
        sys.exit(2)
    except (OSError, sqlite3.Error):
        sys.exit("Could not record Music Studio diagnostic")
    print('{"ok":true}')
