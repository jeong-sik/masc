"""Invitation, acceptance and revocation of recurring shows by actual presenters."""

import json
import sqlite3

from exchange import assignment, directory, handle, publish, slots, token
from radio_plan import COUNT, Plan, identity, plain, slot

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
        CREATE TABLE IF NOT EXISTS invitations(
          ticket TEXT PRIMARY KEY, request TEXT UNIQUE NOT NULL, format TEXT NOT NULL,
          host TEXT NOT NULL, since INTEGER NOT NULL, offered TEXT NOT NULL,
          actor TEXT NOT NULL, issued INTEGER NOT NULL, decision TEXT, answered INTEGER,
          reason TEXT, revoked INTEGER, revoked_by TEXT);
        CREATE TABLE IF NOT EXISTS shifts(
          n INTEGER PRIMARY KEY, ticket TEXT NOT NULL REFERENCES invitations(ticket));
        CREATE TABLE IF NOT EXISTS notifications(
          id TEXT PRIMARY KEY, kind TEXT NOT NULL, host TEXT NOT NULL, ticket TEXT NOT NULL,
          issued INTEGER NOT NULL, tried INTEGER, receipt TEXT);
        CREATE TABLE IF NOT EXISTS answers(
          ticket TEXT PRIMARY KEY, host TEXT NOT NULL, start INTEGER NOT NULL, mode TEXT NOT NULL,
          issued INTEGER NOT NULL, deadline INTEGER NOT NULL, submitted INTEGER NOT NULL,
          content TEXT NOT NULL);
        CREATE TABLE IF NOT EXISTS notes(
          seq INTEGER PRIMARY KEY, start INTEGER NOT NULL, actor TEXT NOT NULL,
          posted INTEGER NOT NULL, subject TEXT NOT NULL);
    """)
    return db


def bookable(actor):
    if actor is not None and actor not in (CALENDAR, DIRECTOR):
        raise ValueError("Only the station director, calendar desk or operator can book a host")


class Office:
    def __init__(self, db, folder, guests, plan=None):
        self.db = db
        self.folder = directory(folder)
        self.plan = plan or Plan.load()
        self.guests = {handle(name): plain(credit, 40) for name, credit in guests.items()}
        self.revision = identity(self.plan.revision, self.guests)
        if not self.guests or set(self.guests).intersection(MANAGERS):
            raise ValueError("The station needs a separately invited presenter")
        # A change to a role or programme requires new consent.
        with db:
            db.execute("DELETE FROM shifts WHERE ticket IN (SELECT ticket FROM invitations WHERE format<>?)",
                       (self.revision,))
        self.cached = None
        self.export()

    def bookings(self):
        rows = self.db.execute("""SELECT n,host,since,i.ticket FROM shifts s JOIN invitations i USING(ticket)
                                  WHERE decision='accept' AND revoked IS NULL AND format=? ORDER BY n""",
                               (self.revision,))
        return {row["n"]: {"host": row["host"], "credit": self.guests[row["host"]],
                            "since": row["since"], "invitation": row["ticket"]} for row in rows}

    def export(self):
        data = {"format": self.plan.revision,
                "assignments": [{"index": n, **entry} for n, entry in self.bookings().items()]}
        path = self.folder / "bookings.json"
        if self.cached != data or not path.is_file():
            publish(path, data)
            self.cached = data

    def invite(self, actor, host, indexes, since, request, now):
        bookable(actor)
        handle(host)
        if host not in self.guests:
            raise ValueError("Choose an installed guest")
        if type(since) is not int or since != slot(since):
            raise ValueError("Select a two-hour start from the grid")
        indexes = slots(indexes)
        request = plain(request, 96)
        ticket = identity("invite", actor, self.revision, host, indexes, since, request)
        prior = self.db.execute("SELECT ticket FROM invitations WHERE request=?", (request,)).fetchone()
        if prior:
            if prior["ticket"] != ticket:
                raise ValueError("This request already refers to another invitation")
            return self.receipt(ticket)
        if since < slot(now):
            raise ValueError("Choose this or a future show")
        if set(self.bookings()).intersection(indexes):
            raise ValueError("Revoke a conflicting booking before replacing it")
        with self.db:
            self.db.execute("""INSERT INTO invitations(ticket,request,format,host,since,offered,actor,issued)
                               VALUES(?,?,?,?,?,?,?,?)""",
                            (ticket, request, self.revision, host, since, json.dumps(indexes), actor or "operator", now))
            self.notify(host, ticket, "invitation", now)
        return self.receipt(ticket)

    def lookup(self, ticket):
        invitation = self.db.execute("SELECT * FROM invitations WHERE ticket=?", (token(ticket),)).fetchone()
        if not invitation or invitation["format"] != self.revision:
            raise ValueError("Unknown or superseded invitation")
        return invitation

    def receipt(self, ticket):
        r = self.lookup(ticket)
        return {"ticket": ticket, "host": r["host"], "since": r["since"], "indexes": json.loads(r["offered"]),
                "status": "revoked" if r["revoked"] is not None else r["decision"] or "invited",
                "answered": r["answered"], "reason": r["reason"]}

    def respond(self, actor, ticket, decision, reason, now):
        row = self.lookup(ticket)
        if actor != row["host"] or decision not in ("accept", "decline"):
            raise ValueError("The invited Keeper must choose accept or decline")
        reason = plain(reason, 360)
        if row["revoked"] is not None:
            raise ValueError("This invitation is cancelled")
        if row["decision"] is not None:
            if (decision, reason) != (row["decision"], row["reason"]):
                raise ValueError("The invitation already has an answer")
            self.export()
            return self.receipt(ticket)
        with self.db:
            if decision == "accept":
                indexes = json.loads(row["offered"])
                if set(indexes).intersection(self.bookings()):
                    raise ValueError("Part of this shift is already booked")
                self.db.executemany("INSERT INTO shifts VALUES(?,?)", [(n, ticket) for n in indexes])
            self.db.execute("UPDATE invitations SET decision=?,reason=?,answered=? WHERE ticket=?",
                            (decision, reason, now, ticket))
        self.export()
        return self.receipt(ticket)

    def revoke(self, actor, ticket, now):
        row = self.lookup(ticket)
        if actor != row["host"]:
            bookable(actor)
        with self.db:
            self.db.execute("UPDATE invitations SET revoked=?,revoked_by=? WHERE ticket=? AND revoked IS NULL",
                            (now, actor or "operator", ticket))
            self.db.execute("DELETE FROM shifts WHERE ticket=?", (ticket,))
        self.export()
        return self.receipt(ticket)

    def pending(self, actor):
        rows = self.db.execute("""SELECT ticket FROM invitations WHERE host=? AND format=?
                                  AND decision IS NULL AND revoked IS NULL ORDER BY issued LIMIT ?""",
                               (actor, self.revision, COUNT))
        return [self.receipt(r["ticket"]) for r in rows]

    def note(self, actor, start, subject, now):
        if actor not in (None, EDITOR, DIRECTOR):
            raise ValueError("Only the editor, director or operator can suggest a topic")
        if type(start) is not int or start != slot(start) or start < slot(now):
            raise ValueError("The programme is over")
        subject = plain(subject)
        with self.db:
            self.db.execute("INSERT INTO notes(start,actor,posted,subject) VALUES(?,?,?,?)",
                            (start, actor or "operator", now, subject))
        return {"start": start, "subject": subject}

    def focus(self, start):
        row = self.db.execute("SELECT subject FROM notes WHERE start=? ORDER BY seq DESC LIMIT 1",
                              (start,)).fetchone()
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
