"""Invitation, acceptance and revocation of recurring shows by actual presenters."""

from contextlib import contextmanager
from dataclasses import asdict
import json
import sqlite3
import time

from exchange import APPROVAL, BOOKINGS, assignment, directory, handle, packet, publish, slots, suspend, token
from radio_plan import Plan, identity, plain, slot

CALENDAR = "fm-calendar"
EDITOR = "fm-editor"
DIRECTOR = "fm-chief"
MANAGERS = (CALENDAR, EDITOR, DIRECTOR)


def connect(path):
    db = sqlite3.connect(path, isolation_level="IMMEDIATE", timeout=1)
    db.row_factory = sqlite3.Row
    db.execute("PRAGMA journal_mode=WAL")
    db.execute("PRAGMA foreign_keys=ON")
    db.executescript("""
        CREATE TABLE IF NOT EXISTS office(id INTEGER PRIMARY KEY CHECK(id=1), revision TEXT NOT NULL);
        CREATE TABLE IF NOT EXISTS invitations(
          ticket TEXT PRIMARY KEY, request TEXT UNIQUE NOT NULL, format TEXT NOT NULL,
          host TEXT NOT NULL, since INTEGER NOT NULL, offered TEXT NOT NULL,
          actor TEXT NOT NULL, issued INTEGER NOT NULL, decision TEXT, answered INTEGER,
          reason TEXT, withdrawing INTEGER, revoked INTEGER, revoked_by TEXT);
        CREATE TABLE IF NOT EXISTS shifts(
          n INTEGER PRIMARY KEY, ticket TEXT NOT NULL REFERENCES invitations(ticket));
        CREATE TABLE IF NOT EXISTS notifications(
          id TEXT PRIMARY KEY, kind TEXT NOT NULL, host TEXT NOT NULL, ticket TEXT NOT NULL,
          issued INTEGER NOT NULL, tried INTEGER, receipt TEXT);
        CREATE TABLE IF NOT EXISTS microphone_calls(
          ticket TEXT PRIMARY KEY, deadline INTEGER NOT NULL,
          closed INTEGER, presented INTEGER, focus TEXT);
        CREATE INDEX IF NOT EXISTS open_microphone ON microphone_calls(ticket) WHERE closed IS NULL;
        CREATE TABLE IF NOT EXISTS answers(
          ticket TEXT PRIMARY KEY, host TEXT NOT NULL, start INTEGER NOT NULL, mode TEXT NOT NULL,
          issued INTEGER NOT NULL, deadline INTEGER NOT NULL, submitted INTEGER NOT NULL,
          content TEXT NOT NULL);
        CREATE TABLE IF NOT EXISTS notes(
          seq INTEGER PRIMARY KEY, start INTEGER NOT NULL, actor TEXT NOT NULL,
          posted INTEGER NOT NULL, subject TEXT NOT NULL, format TEXT NOT NULL);
    """)
    return db


def bookable(actor):
    if actor is not None and actor not in (CALENDAR, DIRECTOR):
        raise ValueError("Only the station director, calendar desk or operator can book a host")


@contextmanager
def publishing_committed_change():
    """A rejected exchange file does not undo the committed desk record."""
    try:
        yield
    except ValueError as exc:
        # The adapter reserves ValueError for requests refused before a write.
        raise OSError("Recorded at the desk, publication unconfirmed") from exc


class Office:
    def __init__(self, db, folder, guests, plan=None):
        self.db = db
        self.folder = directory(folder)
        self.plan = plan or Plan.load()
        self.guests = {handle(name): plain(credit, 40) for name, credit in guests.items()}
        self.revision = identity(self.plan.revision, self.guests)
        if not self.guests or set(self.guests).intersection(MANAGERS):
            raise ValueError("The station needs a separately invited presenter")
        with self.withdrawing(install=True):
            rows = db.execute("""SELECT * FROM invitations WHERE revoked IS NULL AND withdrawing IS NULL
                                 AND (decision IS NULL OR decision='accept')""").fetchall()
            for row in rows:
                offered = json.loads(row["offered"])
                if row["format"] != self.scope(row["host"], offered, row["since"]):
                    now = max(int(time.time()), row["issued"], row["answered"] or 0)
                    db.execute("UPDATE invitations SET withdrawing=?,revoked_by='station' WHERE ticket=?",
                               (now, row["ticket"]))

    def scope(self, host, indexes, since):
        if host not in self.guests:
            return None
        return identity("live-invitation-v1", self.plan.name, self.plan.motto, self.plan.timezone,
                        host, self.guests[host], since, [(n, asdict(self.plan.shows[n])) for n in indexes])

    @contextmanager
    def writing(self, *, install=False):
        with self.db:
            self.db.execute("BEGIN IMMEDIATE")
            # A candidate change retires old writers, not unrelated host approvals.
            if install:
                self.db.execute("INSERT OR REPLACE INTO office VALUES(1,?)", (self.revision,))
            elif self.db.execute("SELECT revision FROM office").fetchone()[0] != self.revision:
                raise ValueError("The station configuration changed")
            yield

    def block_pending(self):
        if self.db.execute("""SELECT 1 FROM invitations JOIN shifts USING(ticket)
                              WHERE withdrawing IS NOT NULL LIMIT 1""").fetchone():
            suspend(self.folder)

    @contextmanager
    def withdrawing(self, *, install=False):
        failure = None
        with self.writing(install=install):
            yield
            # Stop readers before committing any change in consent. If even
            # unlink fails, persist the withdrawal request for a later export.
            try:
                self.block_pending()
            except (OSError, ValueError) as error:
                failure = error
        with publishing_committed_change():
            if failure is not None:
                raise failure
            self.export()

    def bookings(self):
        rows = self.db.execute("""SELECT n,host,since,answered,i.ticket FROM shifts s JOIN invitations i USING(ticket)
                                  JOIN office o ON o.revision=?
                                  WHERE decision='accept' AND revoked IS NULL AND withdrawing IS NULL ORDER BY n""",
                               (self.revision,))
        return {row["n"]: {"host": row["host"], "credit": self.guests[row["host"]],
                            "since": row["since"], "accepted": row["answered"], "invitation": row["ticket"]}
                for row in rows}

    def export(self):
        # Serialize the filesystem snapshot with its database read. A failed
        # withdrawal remains pending in SQLite with the old approval removed.
        with self.writing():
            if self.db.execute("SELECT 1 FROM invitations WHERE withdrawing IS NOT NULL LIMIT 1").fetchone():
                self.block_pending()
                self.db.execute("DELETE FROM shifts WHERE ticket IN "
                                "(SELECT ticket FROM invitations WHERE withdrawing IS NOT NULL)")
                self.db.execute("UPDATE invitations SET revoked=withdrawing, withdrawing=NULL "
                                "WHERE withdrawing IS NOT NULL")
            data = {"format": self.plan.revision,
                    "assignments": [{"index": n, **entry} for n, entry in self.bookings().items()]}
            for name, value in ((BOOKINGS, data), (APPROVAL, identity("live-bookings-v1", data))):
                path = self.folder / name
                try:
                    matches = identity(packet(path)) == identity(value)
                except (ValueError, OSError, RecursionError):
                    matches = False
                if not matches:
                    publish(path, value)

    def invite(self, actor, host, indexes, since, request, now):
        bookable(actor)
        handle(host)
        if host not in self.guests:
            raise ValueError("Choose an installed guest")
        if type(since) is not int or since != slot(since):
            raise ValueError("Select a two-hour start from the grid")
        indexes = slots(indexes)
        request = plain(request, 96)
        scope = self.scope(host, indexes, since)
        ticket = identity("invite", actor, scope, request)
        with self.writing():
            prior = self.db.execute("SELECT ticket FROM invitations WHERE request=?", (request,)).fetchone()
            if prior:
                if prior["ticket"] != ticket:
                    raise ValueError("This request already refers to another invitation")
                return self.receipt(ticket)
            if since < slot(now):
                raise ValueError("Choose this or a future show")
            if set(self.bookings()).intersection(indexes):
                raise ValueError("Revoke a conflicting booking before replacing it")
            if any(set(offer["indexes"]).intersection(indexes) for offer in self.pending(host)):
                raise ValueError("This presenter already has an invitation for that shift")
            self.db.execute("""INSERT INTO invitations(ticket,request,format,host,since,offered,actor,issued)
                               VALUES(?,?,?,?,?,?,?,?)""",
                            (ticket, request, scope, host, since, json.dumps(indexes), actor or "operator", now))
            self.notify(host, ticket, "invitation", now)
        return self.receipt(ticket)

    def lookup(self, ticket):
        invitation = self.db.execute("SELECT * FROM invitations WHERE ticket=?", (token(ticket),)).fetchone()
        if not invitation:
            raise ValueError("Unknown invitation")
        return invitation

    def receipt(self, ticket):
        r = self.lookup(ticket)
        status = r["decision"] or "invited"
        if r["withdrawing"] is not None:
            status = "revoking"
        elif r["revoked"] is not None:
            status = "revoked"
        return {"ticket": ticket, "host": r["host"], "since": r["since"], "indexes": json.loads(r["offered"]),
                "status": status,
                "answered": r["answered"], "reason": r["reason"]}

    def respond(self, actor, ticket, decision, reason, now):
        slot(now)
        reason = plain(reason, 360)
        with self.writing():
            row = self.lookup(ticket)
            if actor != row["host"] or decision not in ("accept", "decline"):
                raise ValueError("The invited Keeper must choose accept or decline")
            if (row["revoked"] is not None or row["withdrawing"] is not None
                    or now < max(row["issued"], row["answered"] or 0)):
                raise ValueError("This invitation is not open")
            if row["decision"] is not None:
                if (decision, reason) != (row["decision"], row["reason"]):
                    raise ValueError("The invitation already has an answer")
            else:
                if decision == "accept":
                    indexes = json.loads(row["offered"])
                    if any(n in indexes for n, in self.db.execute("SELECT n FROM shifts")):
                        raise ValueError("Part of this shift is already booked")
                    self.db.executemany("INSERT INTO shifts VALUES(?,?)", [(n, ticket) for n in indexes])
                self.db.execute("UPDATE invitations SET decision=?,reason=?,answered=? WHERE ticket=?",
                                (decision, reason, now, ticket))
        with publishing_committed_change():
            self.export()
        return self.receipt(ticket)

    def revoke(self, actor, ticket, now):
        slot(now)
        with self.withdrawing():
            row = self.lookup(ticket)
            if actor != row["host"]:
                bookable(actor)
            if now < max(row["issued"], row["answered"] or 0):
                raise ValueError("A withdrawal cannot precede its invitation or answer")
            if row["revoked"] is None and row["withdrawing"] is None:
                self.db.execute("UPDATE invitations SET withdrawing=?,revoked_by=? WHERE ticket=?",
                                (now, actor or "operator", ticket))
        return self.receipt(ticket)

    def pending(self, actor):
        rows = self.db.execute("""SELECT ticket FROM invitations WHERE host=? AND decision IS NULL
                                  AND revoked IS NULL AND withdrawing IS NULL ORDER BY issued""", (actor,))
        return [self.receipt(r["ticket"]) for r in rows]

    def note(self, actor, start, subject, now):
        if actor not in (None, EDITOR, DIRECTOR):
            raise ValueError("Only the editor, director or operator can suggest a topic")
        if type(start) is not int or start != slot(start) or start < slot(now):
            raise ValueError("The programme is over")
        subject = plain(subject)
        with self.writing():
            self.db.execute("INSERT INTO notes(start,actor,posted,subject,format) VALUES(?,?,?,?,?)",
                            (start, actor or "operator", now, subject, self.plan.revision))
        return {"start": start, "subject": subject}

    def focus(self, start):
        row = self.db.execute("SELECT subject FROM notes WHERE start=? AND format=? ORDER BY seq DESC LIMIT 1",
                              (start, self.plan.revision)).fetchone()
        return row["subject"] if row else None

    def grid(self, now):
        booked = self.bookings()
        rows = self.plan.day(now)
        for row in rows:
            selected = assignment(booked, row["start"])
            row["host"] = selected["host"] if selected else None
            row["focus"] = self.focus(row["start"])
        return {"motto": self.plan.motto, "timezone": self.plan.timezone, "rows": rows}

    def notify(self, host, ticket, kind, now):
        key = identity("page", host, ticket, kind)
        self.db.execute("""INSERT OR IGNORE INTO notifications(id,kind,host,ticket,issued)
                           VALUES(?,?,?,?,?)""", (key, kind, host, ticket, now))
