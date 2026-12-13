"""Personal listener mail. The player, not the browser, owns air time."""

from contextlib import contextmanager
from enum import StrEnum
import sqlite3

from inputs import Refusal, fields, text
from protocol import InvalidInput


class Kind(StrEnum):
    QUESTION = "question"
    OPINION = "opinion"


class Delivery(StrEnum):
    SCREEN = "screen"
    ON_AIR = "on_air"


class MailUnavailable(Exception):
    pass


class Mailbox:
    def __init__(self, db: sqlite3.Connection, keeper: str, signal=None):
        self.db = db
        self.keeper = keeper
        self.signal = signal
        db.execute("""
            CREATE TABLE IF NOT EXISTS listener_mail (
                seq INTEGER PRIMARY KEY, keeper TEXT NOT NULL, request_id TEXT NOT NULL, message_id TEXT NOT NULL,
                kind TEXT NOT NULL, body TEXT NOT NULL, answer TEXT, delivery TEXT,
                spoken INTEGER NOT NULL DEFAULT 0, UNIQUE(request_id, message_id)
            )
        """)
        db.execute("CREATE INDEX IF NOT EXISTS mail_queue ON listener_mail(keeper, seq) WHERE answer IS NULL")
        db.execute("""CREATE TABLE IF NOT EXISTS listener_signals (
            seq INTEGER PRIMARY KEY, state TEXT NOT NULL, event_id TEXT
        )""")
        db.execute("""CREATE TABLE IF NOT EXISTS listener_dialogues (
            seq INTEGER PRIMARY KEY, last_operation_id TEXT UNIQUE NOT NULL
        )""")

    def recover(self):
        if self.signal is not None:
            self.db.execute("""UPDATE listener_signals SET state = 'unconfirmed' WHERE state = 'sending'
                               AND seq IN (SELECT seq FROM listener_mail WHERE keeper = ?)""", (self.keeper,))
            self.db.execute("""UPDATE listener_signals SET state = 'pending' WHERE state = 'unconfirmed'
                               AND seq IN (SELECT seq FROM listener_mail WHERE keeper = ? AND answer IS NULL)""",
                            (self.keeper,))
            self.signal.start()

    @contextmanager
    def writing(self):
        # Keep playback controls available after a failed, rolled back mail write.
        # BEGIN and COMMIT failures still require the normal receipt recovery.
        with self.db:
            self.db.execute("BEGIN IMMEDIATE")
            try:
                yield
            except sqlite3.Error as error:
                raise MailUnavailable from error

    def find(self, request_id, message_id):
        return self.db.execute("""
            SELECT * FROM listener_mail WHERE keeper = ? AND request_id = ? AND message_id = ?
        """, (self.keeper, request_id, message_id)).fetchone()

    def submit(self, request_id, args, *, live):
        fields(args, ("message_id", "kind", "text"))
        message_id = text(args["message_id"], "message_id", 128)
        try:
            kind = Kind(args["kind"])
        except ValueError:
            raise InvalidInput("Choose a question or opinion") from None
        # Leave room for the envelope within the listener's 2048-byte HTTP frame.
        body = text(args["text"], "text", 1500)
        prior = self.find(request_id, message_id)
        if prior is not None:
            if prior["body"] != body or prior["kind"] != kind:
                raise Refusal("message_conflict", "The message ID already names different listener mail")
            if self.signal is not None and prior["answer"] is None:
                self.db.execute("UPDATE listener_signals SET state = 'pending' WHERE seq = ? AND state = 'unconfirmed'",
                                (prior["seq"],))
                self.signal.start()
            return prior
        if not live:
            raise Refusal("show_not_live", "Send new messages only during this episode")
        with self.writing():
            created = self.db.execute("""
                INSERT INTO listener_mail(keeper, request_id, message_id, kind, body) VALUES (?, ?, ?, ?, ?)
            """, (self.keeper, request_id, message_id, kind, body))
            if self.signal is not None:
                self.db.execute("INSERT INTO listener_signals(seq, state) VALUES (?, 'pending')", (created.lastrowid,))
        if self.signal is not None:
            self.signal.start()
        return self.find(request_id, message_id)

    def read(self, args):
        fields(args, (), ("request_id", "message_id"))
        if "message_id" in args:
            fields(args, ("request_id", "message_id"))
            return self.find(text(args["request_id"], "request_id", 128),
                             text(args["message_id"], "message_id", 128))
        if "request_id" in args:
            return self.db.execute("""
                SELECT * FROM listener_mail WHERE keeper = ? AND answer IS NULL AND request_id = ? ORDER BY seq LIMIT 1
            """, (self.keeper, text(args["request_id"], "request_id", 128))).fetchone()
        return self.db.execute("SELECT * FROM listener_mail WHERE keeper = ? AND answer IS NULL ORDER BY seq LIMIT 1",
                               (self.keeper,)).fetchone()

    def page(self, request_id, message_id, *, live):
        # One question and answer fit in the operator reply frame even after
        # JSON escaping. Navigate by message identity as new mail arrives.
        scope = self.keeper, request_id
        if message_id is None:
            item = self.db.execute("""
                SELECT * FROM listener_mail WHERE keeper = ? AND request_id = ? ORDER BY seq DESC LIMIT 1
            """, scope).fetchone()
            if item is None:
                return None
        else:
            item = self.find(request_id, message_id)
            if item is None:
                raise Refusal("message_not_found", "Select a message in this episode")
        older, newer = self.db.execute("""
            SELECT
              (SELECT message_id FROM listener_mail WHERE keeper = ? AND request_id = ? AND seq < ?
               ORDER BY seq DESC LIMIT 1),
              (SELECT message_id FROM listener_mail WHERE keeper = ? AND request_id = ? AND seq > ?
               ORDER BY seq LIMIT 1)
        """, (*scope, item["seq"], *scope, item["seq"])).fetchone()
        return {"item": self.describe(item, live=live), "older": older, "newer": newer}

    def answer(self, args, *, schedule):
        fields(args, ("request_id", "message_id", "answer", "delivery"), ("last_operation_id",))
        request = text(args["request_id"], "request_id", 128)
        message = text(args["message_id"], "message_id", 128)
        answer = text(args["answer"], "answer", 1500)
        try:
            delivery = Delivery(args["delivery"])
        except ValueError:
            raise InvalidInput("Choose screen or on_air") from None
        operation = None
        if "last_operation_id" in args:
            if delivery is not Delivery.ON_AIR:
                raise InvalidInput("Only on_air replies can include a conversation")
            operation = text(args["last_operation_id"], "last_operation_id", 128)
        prior = self.find(request, message)
        if prior is None:
            raise Refusal("message_not_found", "Read the original entry with radio_inbox")
        if prior["answer"] is not None:
            link = self.db.execute("SELECT last_operation_id FROM listener_dialogues WHERE seq = ?",
                                   (prior["seq"],)).fetchone()
            if (prior["answer"] != answer or prior["delivery"] != delivery
                    or (link[0] if link else None) != operation):
                raise Refusal("answer_conflict", "This entry already has a different answer")
            return prior
        # Reserve air time and save the response together. The caller runs on
        # the playback loop and publishes the new segment only after commit.
        count, insert = schedule(request, message, operation) if delivery is Delivery.ON_AIR else (0, None)
        with self.writing():
            self.db.execute("UPDATE listener_mail SET answer = ?, delivery = ? WHERE seq = ?",
                            (answer, delivery, prior["seq"]))
            self.db.execute("DELETE FROM listener_signals WHERE seq = ? AND state = 'pending'", (prior["seq"],))
            if operation is not None:
                self.db.execute("INSERT INTO listener_dialogues VALUES (?, ?)", (prior["seq"], operation))
            if insert is not None:
                self.db.execute("UPDATE shows SET segments_total = segments_total + ? WHERE request_id = ?",
                                (count, request))
        if insert is not None:
            insert(answer, prior["seq"])
        return self.find(request, message)

    def describe(self, row, *, live):
        if row["answer"] is None:
            state = "pending"
        elif row["delivery"] == Delivery.SCREEN:
            state = "answered"
        elif row["spoken"]:
            state = "spoken"
        else:
            state = "queued" if live else "unconfirmed"
        signal = self.db.execute("SELECT state FROM listener_signals WHERE seq = ?", (row["seq"],)).fetchone()
        return {"request_id": row["request_id"], "message_id": row["message_id"],
                "notification": signal["state"] if signal is not None else "manual",
                "kind": row["kind"], "text": row["body"], "answer": row["answer"],
                "delivery": row["delivery"], "state": state}
