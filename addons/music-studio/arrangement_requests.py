"""Private arrangement requests shared between Studio and their assigned Keeper."""
from contextlib import closing
import json
import os
from pathlib import Path
import sqlite3
from uuid import uuid4

from keeper_access import enable_wal
from studio_pages import PAGE_SIZE, page_window
from lane_worker_wire import WIDEST_HOST_ID
from protocol import Frame, InvalidInput, decode_json, encode_output
from studio_reply import StudioReply, confirmed, refused


READ_ONLY = frozenset({"get_arrangement", "list_arrangements", "arrangement_source"})


def source_action(record, fields=None):
    paging = {key: fields[key] for key in ("offset", "timing_offset", "bars_offset") if fields and key in fields}
    source = {key: record[key] for key in ("part_id", "track_index") if key in record}
    return {"kind": "arrangement_source", "project_id": record["project_id"], "revision": record["expected_revision"],
            **source, "start_tick": record["start_tick"], "end_tick": record["end_tick"], **paging}


class ArrangementRequests:
    def __init__(self, project_root, frame_size, run):
        self.path = Path(project_root).absolute().parent / "keeper-arrangements" / "requests.sqlite3"
        self.host_frame = Frame(WIDEST_HOST_ID, frame_size)
        self.keeper_reply = StudioReply("lane_call", self.host_frame)
        self.run = run

    def call(self, kind, fields, keeper=None, *, reply=None):
        if reply is None:
            reply = StudioReply("lane_operator" if keeper is None else "lane_call", self.host_frame)
        readonly = kind in READ_ONLY
        def missing_store():
            if kind == "list_arrangements":
                return reply.page(page_window([], fields.get("offset", 0), 0))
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
                    return reply.page(self.page(db, fields["project_id"], fields.get("offset", 0)))
                return self.dispatch(db, kind, fields, keeper, reply)
        except (OSError, sqlite3.Error, json.JSONDecodeError, InvalidInput):
            status = "failed_before_effect" if readonly else "outcome_unknown"
            return refused("unavailable", "Read the arrangement before retrying. Its store is unavailable.", status)

    @staticmethod
    def missing(keeper):
        if keeper is not None:
            return refused("forbidden", "This arrangement is not assigned to you")
        return refused("missing", "Arrangement request not found")

    def page(self, db, project, offset):
        total, = db.execute("SELECT COUNT(*) FROM requests WHERE project = ?", (project,)).fetchone()
        items = []
        for document, in db.execute("SELECT document FROM requests WHERE project = ? ORDER BY seq DESC LIMIT ? OFFSET ?",
                                    (project, PAGE_SIZE, offset)):
            summary = decode_json(document)
            summary.pop("notes", None)
            items.append(summary)
        return page_window(items, offset, total)

    def check_selection(self, record, reply):
        # The assigned Keeper must be able to open the source together
        # with this request, including the channel chosen by the editor.
        if not reply.fits(confirmed(record)):
            return refused("invalid", "Arrangement receipt exceeds the Lane reply size")
        source = self.run({**source_action(record), "check_windows": True})
        if source["status"] != "confirmed":
            return source
        if not self.keeper_reply.fits(confirmed({**record, "source": source["result"]})):
            return refused("invalid", "Arrangement and source exceed the Keeper reply size")
        return None

    @staticmethod
    def claim_application(db, part_id):
        # Committing the intent must release SQLite's write lock before
        # sending anything to Studio. A recovery can run in that gap and
        # leave exactly the same "applying" document after a lost answer.
        # Give each attempt a durable claim. A later attempt replaces it.
        db.execute("""CREATE TABLE IF NOT EXISTS applying (
            draft_part_id TEXT PRIMARY KEY, attempt TEXT NOT NULL) WITHOUT ROWID""")
        attempt = str(uuid4())
        db.execute("INSERT OR REPLACE INTO applying VALUES (?, ?)", (part_id, attempt))
        db.commit()
        db.execute("BEGIN IMMEDIATE")
        # The caller keeps this transaction until the final state is saved.
        return db.execute("DELETE FROM applying WHERE draft_part_id = ? AND attempt = ?",
                          (part_id, attempt)).rowcount == 1

    def dispatch(self, db, kind, fields, keeper, reply):
        key = (fields["project_id"], fields["request_id"])
        row = db.execute("SELECT draft_part_id, document FROM requests WHERE project = ? AND id = ?", key).fetchone()
        record = decode_json(row[1]) if row else None
        if kind == "request_arrangement":
            if ("part_id" in fields) == ("track_index" in fields):
                return refused("invalid", "Choose a MIDI part or an audio track as the source")
            if record:
                if any(record.get(k) != v for k, v in fields.items()):
                    return refused("conflict", "This request ID already belongs to another selection")
                return confirmed(record)
            if fields["end_tick"] <= fields["start_tick"]:
                return refused("invalid", "Select a nonempty tick range")
            record = {**fields, "state": "requested"}
            failure = self.check_selection(record, reply)
            if failure:
                return failure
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
            return reply.page({**record, "source": source["result"]}) if source["status"] == "confirmed" else source
        part_id = row[0]
        if kind == "propose_arrangement":
            notes, part = fields["notes"], fields["new_part"]
            if state != "requested":
                if state in ("proposed", "applying", "applied") and notes == record["notes"] and part == record["new_part"]:
                    return confirmed(record)
                return refused("conflict", "This request is no longer awaiting a proposal")
            if any(n["tick"] < record["start_tick"] or n["tick"] + n["duration"] > record["end_tick"] for n in notes):
                return refused("invalid", "Every note must fit inside the selected tick range")
            record.update(state="proposed", new_part=part, notes=notes)
            view = self.run(self.phrase_action(record, part_id, "validate_phrase"))
            if view["status"] != "confirmed":
                return view
            record["channel"] = view["result"]["channel"]
            failure = self.check_selection(record, reply)
            if failure:
                return failure
        elif kind == "discard_arrangement":
            if state in ("applying", "applied"):
                return refused("conflict", "This proposal already entered application. Check its result.")
            record["state"] = "discarded"
            if not reply.fits(confirmed(record)):
                return refused("invalid", "Discard receipt exceeds the Lane reply size")
        elif kind == "apply_arrangement":
            if state == "applied":
                return confirmed(record)
            if state not in ("proposed", "applying"):
                return refused("conflict", "Only a submitted phrase can be applied")
            # Both revisions are hashes from the same Studio writer.
            applied = {**record, "state": "applied", "applied_revision": record["expected_revision"]}
            if not reply.fits(confirmed(applied)):
                if state == "applying":
                    return refused("unavailable", "Recover the previous save with a larger reply frame.", "outcome_unknown")
                return refused("invalid", "Apply receipt exceeds the Lane reply size")
            if state == "proposed":
                record["state"] = "applying"
                self.update(db, key, record)
            if not self.claim_application(db, part_id):
                current = decode_json(db.execute("SELECT document FROM requests WHERE project = ? AND id = ?", key).fetchone()[0])
                if current["state"] == "applied":
                    return confirmed(current)
                if current["state"] == "applying":
                    return refused("unavailable", "Another worker attempted the save. Recover its receipt.", "outcome_unknown")
                return refused("conflict", "Arrangement state changed. Read it before retrying.")
            saved = self.run(self.phrase_action(record, part_id, "apply_phrase"))
            if saved["status"] != "confirmed":
                # A proven first refusal clears our intent. After an uncertain
                # attempt only a different immutable successor proves a loss.
                if saved["status"] == "failed_before_effect" and (
                        state == "proposed" or saved["result"]["code"] == "conflict"):
                    record["state"] = "proposed"
                    self.update(db, key, record)
                    return saved
                if state == "applying":
                    return refused("unavailable", "Could not verify the previous save. Apply again to recover its receipt.", "outcome_unknown")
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
