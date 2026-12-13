"""Durable turns for a personal Radio DJ conversation. Only the host sees the transcript."""

from dataclasses import dataclass
from itertools import groupby
import sqlite3
import sys

from inputs import Refusal, fields, text
from protocol import InvalidInput


def spoken_reply(reply):
    """Keep a verbatim contribution. A separate paragraph may be a private production note."""
    original = text(reply["text"], "reply.text")
    groups = groupby(original.splitlines(keepends=True), key=lambda line: bool(line.strip()))
    paragraphs = ["".join(lines).strip() for present, lines in groups if present]
    if "spoken" not in reply:
        if len(paragraphs) > 1:
            raise Refusal("speech_review_required", "Check every paragraph. Set reply.spoken to the exact "
                          "broadcast paragraph, or the full text only if all of it belongs on air")
        return original
    spoken = text(reply["spoken"], "reply.spoken")
    if spoken != original and spoken not in paragraphs:
        raise InvalidInput("Use an unedited complete paragraph from the guest reply")
    return spoken


@dataclass(frozen=True)
class Place:
    request_id: str
    track_index: int | None = None
    message_id: str | None = None

    @classmethod
    def read(cls, args):
        request = text(args["request_id"], "request_id", 128)
        if ("track_index" in args) == ("message_id" in args):
            raise InvalidInput("Choose a track_index or a listener message_id")
        if "message_id" in args:
            return cls(request, message_id=text(args["message_id"], "message_id", 128))
        index = args["track_index"]
        # Bind only representable list indices to SQLite's signed INTEGER.
        if type(index) is not int or not 0 <= index <= sys.maxsize:
            raise InvalidInput("track_index is a zero-based position in the saved panel plan")
        return cls(request, track_index=index)


class Dialogues:
    def __init__(self, db: sqlite3.Connection, keeper: str):
        self.db = db
        self.keeper = keeper
        db.execute("""
            CREATE TABLE IF NOT EXISTS radio_turns (
                operation_id TEXT PRIMARY KEY, keeper TEXT NOT NULL, request_id TEXT NOT NULL,
                track_index INTEGER, message_id TEXT, speaker TEXT NOT NULL, question TEXT NOT NULL,
                after_operation_id TEXT UNIQUE, reply_id TEXT, words TEXT, unavailable INTEGER NOT NULL DEFAULT 0,
                CHECK ((track_index IS NULL) != (message_id IS NULL)),
                UNIQUE (speaker, reply_id)
            )
        """)
        db.execute("""CREATE INDEX IF NOT EXISTS radio_turn_place
                      ON radio_turns(keeper, request_id, track_index, message_id)""")

    def find(self, operation):
        return self.db.execute("SELECT * FROM radio_turns WHERE keeper = ? AND operation_id = ?",
                               (self.keeper, operation)).fetchone()

    def _rows(self, place, *, latest=False):
        order = "ORDER BY rowid DESC LIMIT 1" if latest else "ORDER BY rowid"
        return self.db.execute("""
            SELECT * FROM radio_turns
            WHERE keeper = ? AND request_id = ? AND track_index IS ? AND message_id IS ?
        """ + order, (self.keeper, place.request_id, place.track_index, place.message_id)).fetchall()

    def _view(self, row):
        if row is None:
            return {"state": "not_found"}
        result = {key: row[key] for key in ("request_id", "track_index", "message_id", "speaker",
                                             "question", "operation_id", "after_operation_id") if row[key] is not None}
        following = self.db.execute("SELECT operation_id FROM radio_turns WHERE after_operation_id = ? AND keeper = ?",
                                    (row["operation_id"], self.keeper)).fetchone()
        if following is not None:
            result["next_operation_id"] = following["operation_id"]
        if row["unavailable"]:
            result["state"] = "unavailable"
        elif row["reply_id"] is None:
            result["state"] = "awaiting_reply"
        else:
            result["state"] = "answered"
            result["reply"] = {"message_id": row["reply_id"], "text": row["words"]}
        return result

    def handle(self, args, check, ensure_readable):
        if not ("ask" in args or "reply" in args or "unavailable" in args):
            return self._handle(args, check)
        # Receipts uses autocommit. A failed frame check must undo the write,
        # including the link that now appears in the previous turn's view.
        with self.db:
            self.db.execute("BEGIN IMMEDIATE")
            result = self._handle(args, check)
            ensure_readable(result)
            if "ask" in args and "after_operation_id" in result:
                ensure_readable(self._view(self.find(result["after_operation_id"])))
            return result

    def _handle(self, args, check):
        if "operation_id" in args:
            fields(args, ("operation_id",), ("reply", "unavailable"))
            operation = text(args["operation_id"], "operation_id", 128)
            row = self.find(operation)
            if len(args) == 1:
                return self._view(row)
            if row is None:
                raise Refusal("panel_invite_missing", "Record the delegate operation before its answer")
            if "reply" in args:
                fields(args, ("operation_id", "reply"))
                reply = fields(args["reply"], ("message_id", "text"), ("spoken",))
                reply_id = text(reply["message_id"], "reply.message_id", 128)
                if "spoken" not in reply and (row["reply_id"], row["words"]) == (reply_id, reply["text"]):
                    return self._view(row)
                words = spoken_reply(reply)
            elif args["unavailable"] is True:
                reply_id = words = None
            else:
                raise InvalidInput("Use unavailable=true only for a terminal delegation without a reply")
            if row["reply_id"] is not None or row["unavailable"]:
                if (row["reply_id"], row["words"]) != (reply_id, words):
                    raise Refusal("answer_conflict", "This delegation already has a different result")
                return self._view(row)
            check(Place(row["request_id"], row["track_index"], row["message_id"]), row["speaker"],
                  inviting=False, reply_id=reply_id)
            try:
                self.db.execute("UPDATE radio_turns SET reply_id = ?, words = ?, unavailable = ? WHERE operation_id = ?",
                                (reply_id, words, int(reply_id is None), operation))
            except sqlite3.IntegrityError:
                raise Refusal("answer_conflict", "This guest reply already belongs to a turn") from None
            return self._view(self.find(operation))

        fields(args, ("request_id",), ("track_index", "message_id", "ask"))
        place = Place.read(args)
        rows = self._rows(place, latest=True)
        last = rows[-1] if rows else None
        if "ask" not in args:
            return self._view(last)
        ask = fields(args["ask"], ("speaker", "operation_id", "question"), ("after_operation_id",))
        operation = text(ask["operation_id"], "operation_id", 128)
        speaker = text(ask["speaker"], "speaker")
        question = text(ask["question"], "question")
        after = text(ask["after_operation_id"], "after_operation_id", 128) if "after_operation_id" in ask else None
        prior = self.find(operation)
        values = (place.request_id, place.track_index, place.message_id, speaker, question, after)
        if prior is not None:
            if tuple(prior[key] for key in ("request_id", "track_index", "message_id", "speaker",
                                            "question", "after_operation_id")) != values:
                raise Refusal("panel_invite_conflict", "This operation already belongs to another question")
            return self._view(prior)
        check(place, speaker, inviting=True)
        if last is not None and last["reply_id"] is None and not last["unavailable"]:
            raise Refusal("panel_replies_pending", "Read the last delegation result before asking the next question")
        if after != (last["operation_id"] if last is not None else None):
            raise Refusal("dialogue_changed", "Read the latest turn for this conversation and use its operation ID")
        if self.db.execute("SELECT 1 FROM panel_invites WHERE operation_id = ?", (operation,)).fetchone():
            raise Refusal("panel_invite_conflict", "This operation already belongs to a panel invitation")
        try:
            self.db.execute("""INSERT INTO radio_turns
                (keeper, operation_id, request_id, track_index, message_id, speaker, question, after_operation_id)
                VALUES (?, ?, ?, ?, ?, ?, ?, ?)""", (self.keeper, operation, *values))
        except sqlite3.IntegrityError:
            raise Refusal("panel_invite_conflict", "Use a fresh operation for a new question") from None
        return self._view(self.find(operation))

    def resolve(self, place, last_operation_id):
        rows = self._rows(place)
        if not rows or rows[-1]["operation_id"] != text(last_operation_id, "last_operation_id", 128):
            raise Refusal("dialogue_changed", "Use the latest operation at this position in this show")
        if any(row["reply_id"] is None and not row["unavailable"] for row in rows):
            raise Refusal("panel_replies_pending", "Wait for the guest to reply before sending this conversation")
        return [dict(row) for row in rows if not row["unavailable"]]

    def require_track_host(self, request):
        # Drafts belong to the installation. A DJ cannot replace a conversation
        # just because its turns are private to the previous host.
        if self.db.execute("""SELECT 1 FROM radio_turns
                              WHERE request_id = ? AND track_index IS NOT NULL AND keeper <> ? LIMIT 1""",
                           (request, self.keeper)).fetchone():
            raise Refusal("dialogue_changed", "Resume with the original DJ or use a new request_id")

    def planned_tracks(self, request):
        return {row[0] for row in self.db.execute("""
            SELECT DISTINCT track_index FROM radio_turns
            WHERE keeper = ? AND request_id = ? AND track_index IS NOT NULL AND unavailable = 0
        """, (self.keeper, request))}
