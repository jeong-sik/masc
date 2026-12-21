"""Private arrangement requests shared between Studio and their assigned Keeper."""
from contextlib import closing
import json
import os
from pathlib import Path
import sqlite3
from uuid import uuid4

from keeper_access import PAGE_SIZE, enable_wal
from protocol import InvalidInput, decode_json, encode_output


def confirmed(result):
    return {"status": "confirmed", "result": result}


def rejected(code, message, status="failed_before_effect"):
    return {"status": status, "result": {"code": code, "message": message}}


def source_action(record, fields=None):
    paging = {key: fields[key] for key in ("offset", "timing_offset", "bars_offset") if fields and key in fields}
    source = {key: record[key] for key in ("part_id", "track_index") if key in record}
    return {"kind": "arrangement_source", "project_id": record["project_id"], "revision": record["expected_revision"],
            **source, "start_tick": record["start_tick"], "end_tick": record["end_tick"], **paging}


class ArrangementRequests:
    def __init__(self, project_root, frame_size, run):
        self.path = Path(project_root).absolute().parent / "keeper-arrangements" / "requests.sqlite3"
        # The host duplicates the result in a text receipt and structured data.
        # Reserve space for escaping, the source-note page and the MCP envelope.
        self.record_bytes = frame_size // 8
        self.run = run

    def call(self, kind, fields, keeper=None):
        readonly = kind in ("get_arrangement", "list_arrangements", "arrangement_source")
        def missing_store():
            if kind == "list_arrangements":
                return confirmed({"items": [], "total": 0, "offset": fields.get("offset", 0), "next_offset": None})
            return self.missing(keeper)
        try:
            if readonly:
                try:
                    self.path.stat()
                except FileNotFoundError:
                    return missing_store()
                try:
                    connection = sqlite3.connect(self.path.as_uri() + "?mode=ro", uri=True, timeout=5.0)
                except sqlite3.OperationalError:
                    try:
                        self.path.stat()
                    except FileNotFoundError:
                        return missing_store()
                    raise
            else:
                self.path.parent.mkdir(mode=0o700, parents=True, exist_ok=True)
                fd = os.open(self.path, os.O_WRONLY | os.O_CREAT | os.O_NOFOLLOW | os.O_NONBLOCK, 0o600)
                os.close(fd)
                connection = sqlite3.connect(self.path, timeout=5.0)
            with closing(connection) as db, db:
                db.execute("PRAGMA busy_timeout=5000")
                if not readonly:
                    enable_wal(db)
                    db.execute("PRAGMA synchronous=NORMAL")
                    db.execute("PRAGMA foreign_keys=ON")
                db.execute("BEGIN" if readonly else "BEGIN IMMEDIATE")
                if not readonly:
                    db.execute("""CREATE TABLE IF NOT EXISTS requests (
                        seq INTEGER PRIMARY KEY, project TEXT NOT NULL, id TEXT NOT NULL,
                        draft_part_id TEXT NOT NULL, document TEXT NOT NULL, UNIQUE(project, id))""")
                if kind == "list_arrangements":
                    return self.page(db, fields["project_id"], fields.get("offset", 0))
                return self.dispatch(db, kind, fields, keeper)
        except (OSError, sqlite3.Error, json.JSONDecodeError, InvalidInput):
            status = "failed_before_effect" if readonly else "outcome_unknown"
            return rejected("unavailable", "Read the arrangement before retrying. Its store is unavailable.", status)

    @staticmethod
    def missing(keeper):
        if keeper is not None:
            return rejected("forbidden", "This arrangement is not assigned to you")
        return rejected("missing", "Arrangement request not found")

    def page(self, db, project, offset):
        total, = db.execute("SELECT COUNT(*) FROM requests WHERE project = ?", (project,)).fetchone()
        items = []
        byte_count = 0
        for document, in db.execute("SELECT document FROM requests WHERE project = ? ORDER BY seq DESC LIMIT ? OFFSET ?",
                                    (project, PAGE_SIZE, offset)):
            summary = decode_json(document)
            summary.pop("notes", None)
            size = len(encode_output(summary).encode())
            if items and byte_count + size > self.record_bytes:
                break
            byte_count += size
            items.append(summary)
        following = offset + len(items)
        return confirmed({"items": items, "total": total, "offset": offset, "next_offset": following if following < total else None})

    def dispatch(self, db, kind, fields, keeper):
        key = (fields["project_id"], fields["request_id"])
        row = db.execute("SELECT draft_part_id, document FROM requests WHERE project = ? AND id = ?", key).fetchone()
        record = decode_json(row[1]) if row else None
        if kind == "request_arrangement":
            if ("part_id" in fields) == ("track_index" in fields):
                return rejected("invalid", "Choose a MIDI part or an audio track as the source")
            if record:
                if any(record.get(k) != v for k, v in fields.items()):
                    return rejected("conflict", "This request ID already belongs to another selection")
                return confirmed(record)
            if fields["end_tick"] <= fields["start_tick"]:
                return rejected("invalid", "Select a nonempty tick range")
            record = {**fields, "state": "requested"}
            if len(encode_output(record).encode()) > self.record_bytes:
                return rejected("invalid", "Arrangement instruction exceeds the Lane reply size")
            source = self.run(source_action(record))
            if source["status"] != "confirmed":
                return source
            db.execute("INSERT INTO requests(project,id,draft_part_id,document) VALUES (?,?,?,?)",
                       (*key, str(uuid4()), encode_output(record)))
            return confirmed(record)
        if record is None or (keeper is not None and keeper != record["keeper"]):
            return self.missing(keeper)
        if kind == "get_arrangement":
            return confirmed(record)
        state = record["state"]
        if kind == "arrangement_source":
            if state not in ("requested", "proposed"):
                return confirmed(record)
            source = self.run(source_action(record, fields))
            return confirmed({**record, "source": source["result"]}) if source["status"] == "confirmed" else source
        part_id = row[0]
        if kind == "propose_arrangement":
            notes, part = fields["notes"], fields["new_part"]
            if state != "requested":
                if state in ("proposed", "applying", "applied") and notes == record["notes"] and part == record["new_part"]:
                    return confirmed(record)
                return rejected("conflict", "This request is no longer awaiting a proposal")
            if any(n["tick"] < record["start_tick"] or n["tick"] + n["duration"] > record["end_tick"] for n in notes):
                return rejected("invalid", "Every note must fit inside the selected tick range")
            record.update(state="proposed", new_part=part, notes=notes)
            if len(encode_output(record).encode()) > self.record_bytes:
                return rejected("invalid", "Phrase exceeds the Lane reply size")
            view = self.run(self.phrase_action(record, part_id, "validate_phrase"))
            if view["status"] != "confirmed":
                return view
            record["channel"] = view["result"]["channel"]
        elif kind == "discard_arrangement":
            if state in ("applying", "applied"):
                return rejected("conflict", "This proposal already entered application. Check its result.")
            record["state"] = "discarded"
        elif kind == "apply_arrangement":
            if state == "applied":
                return confirmed(record)
            if state not in ("proposed", "applying"):
                return rejected("conflict", "Only a submitted phrase can be applied")
            if state == "proposed":
                # Persist intent before the project writer runs. A crashed worker
                # may leave its child finishing a CAS after the lock is released.
                record["state"] = "applying"
                self.update(db, key, record)
                db.commit()
                db.execute("BEGIN IMMEDIATE")
                record = decode_json(db.execute("SELECT document FROM requests WHERE project = ? AND id = ?", key).fetchone()[0])
                if record["state"] == "applied":
                    return confirmed(record)
                if record["state"] != "applying":
                    return rejected("conflict", "Arrangement state changed. Read it before retrying.")
            saved = self.run(self.phrase_action(record, part_id, "apply_phrase"))
            if saved["status"] != "confirmed":
                # Invalid/missing project storage is inconclusive after an earlier
                # uncertain write. Only a different immutable successor proves a loss.
                if saved["result"]["code"] == "conflict":
                    record["state"] = "proposed"
                    self.update(db, key, record)
                    return saved
                if state == "applying":
                    return rejected("unavailable", "Could not verify the previous save. Apply again to recover its receipt.", "outcome_unknown")
                return saved
            record.update(state="applied", applied_revision=saved["result"]["revision"])
        self.update(db, key, record)
        return confirmed(record)

    @staticmethod
    def update(db, key, record):
        db.execute("UPDATE requests SET document = ? WHERE project = ? AND id = ?", (encode_output(record), *key))

    @staticmethod
    def phrase_action(record, part_id, kind):
        return {"kind": kind, "project_id": record["project_id"], "revision": record["expected_revision"],
                "new_part": record["new_part"], "notes": record["notes"], "draft_part_id": part_id}
