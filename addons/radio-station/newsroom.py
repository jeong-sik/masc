"""Transactional handoff, recall, and airtime decisions for one installation."""

from dataclasses import asdict
from enum import StrEnum
import json
import sqlite3

from editorial import REQUEST, Step, current, owner, validate, voices
from inputs import Refusal, fields, text
from lineup import SLOT_SECONDS, SLOTS_PER_DAY
from protocol import InvalidInput, stable_id


class Phase(StrEnum):
    WRITING = "writing"
    APPROVED = "approved"
    FAILED = "render_failed"
    READY = "ready"


class Feed(StrEnum):
    SHOW = "show"
    RESERVE = "reserve"


class Page(StrEnum):
    ASSIGN = "assign"
    REMINDER = "reminder"
    ESCALATE = "escalate"
    FAILURE = "failure"
    SUBSTITUTE = "substitute"


def encode(value):
    return json.dumps(value, ensure_ascii=False, allow_nan=False, separators=(",", ":"))


def connect(path):
    db = sqlite3.connect(path)
    db.row_factory = sqlite3.Row
    db.execute("PRAGMA journal_mode=WAL")
    db.execute("PRAGMA foreign_keys=ON")
    db.executescript("""
      CREATE TABLE IF NOT EXISTS editions(
        start INTEGER PRIMARY KEY, brief TEXT NOT NULL, draft TEXT NOT NULL,
        revision INTEGER NOT NULL, phase TEXT NOT NULL, note TEXT, error TEXT,
        reel TEXT, feed TEXT, taken_at REAL);
      CREATE TABLE IF NOT EXISTS history(
        seq INTEGER PRIMARY KEY, start INTEGER NOT NULL REFERENCES editions,
        at REAL NOT NULL, actor TEXT NOT NULL, action TEXT NOT NULL,
        ticket TEXT UNIQUE, body TEXT NOT NULL);
      CREATE TABLE IF NOT EXISTS pages(
        delivery TEXT PRIMARY KEY, start INTEGER NOT NULL REFERENCES editions,
        revision INTEGER NOT NULL, keeper TEXT NOT NULL, purpose TEXT NOT NULL,
        checkpoint INTEGER NOT NULL, created REAL NOT NULL, event TEXT, attempted REAL);
      CREATE INDEX IF NOT EXISTS history_by_start ON history(start,seq);
      CREATE INDEX IF NOT EXISTS pending_pages ON pages(event,start);
    """)
    return db


class Newsroom:
    """One worker serializes tools, clock ticks and render completions on its event loop."""

    def __init__(self, db, lineup, library):
        self.db, self.lineup, self.library = db, lineup, library

    def get(self, start):
        self.lineup.brief(start)
        row = self.db.execute("SELECT * FROM editions WHERE start=?", (start,)).fetchone()
        if row is None:
            raise Refusal("unknown_edition", "Use an edition in station_desk or station_grid")
        return row

    def pending(self, now):
        horizon = self.lineup.start(now + self.lineup.prepare_minutes * 60)
        return self.db.execute("""SELECT * FROM editions WHERE start>? AND start<=?
                                   AND feed IS NULL ORDER BY start""", (now, horizon)).fetchall()

    def record(self, start, now, actor, action, body, ticket=None):
        self.db.execute("INSERT INTO history(start,at,actor,action,ticket,body) VALUES(?,?,?,?,?,?)",
                        (start, now, actor, action, ticket, encode(body)))

    def page(self, row, now, keeper, purpose, checkpoint):
        key = stable_id("radio-station", row["start"], row["revision"], keeper, purpose, checkpoint)
        self.db.execute("""INSERT INTO pages(delivery,start,revision,keeper,purpose,checkpoint,created)
                           VALUES(?,?,?,?,?,?,?) ON CONFLICT(delivery) DO NOTHING""",
                        (key, row["start"], row["revision"], keeper, purpose, checkpoint, now))

    def alert(self, row, now, purpose, checkpoint):
        for role in ("scheduler", "director"):
            self.page(row, now, self.lineup.desks[role], purpose, checkpoint)

    def dispatch(self, row, now, *, new=False):
        start = row["start"]
        minute = self.lineup.checkpoint(start, now)
        phase = Phase(row["phase"])
        if phase == Phase.READY:
            return
        # One reminder per checkpoint while the same assignment remains pending.
        # A newly assigned step already has a page and is not overdue.
        if not new and self.db.execute(
                "SELECT 1 FROM pages WHERE start=? AND revision=? AND checkpoint=?",
                (start, row["revision"], minute)).fetchone():
            return
        if phase == Phase.WRITING:
            draft = json.loads(row["draft"])
            keeper = owner(self.lineup, current(draft), draft)
            self.page(row, now, keeper, Page.ASSIGN if new else Page.REMINDER, minute)
        if phase == Phase.FAILED:
            self.alert(row, now, Page.FAILURE, minute)
        elif not new and minute != self.lineup.prepare_minutes:
            self.alert(row, now, Page.ESCALATE, minute)

    def tick(self, now):
        """Persist the work first. A delayed tick opens only the actual lookahead window."""
        with self.db:
            for start in self.lineup.preparation(now):
                added = self.db.execute("""INSERT INTO editions(start,brief,draft,revision,phase)
                                           VALUES(?,?,'{}',0,?) ON CONFLICT(start) DO NOTHING""",
                                        (start, encode(self.lineup.brief(start)), Phase.WRITING)).rowcount
                row = self.get(start)
                if row["feed"] is None:
                    self.dispatch(row, now, new=bool(added))

    def outbound(self, now):
        # Superseded and overtaken requests stay in the journal but are no longer actionable.
        rows = self.db.execute("""
            SELECT p.* FROM pages p JOIN editions e ON e.start=p.start AND e.revision=p.revision
            WHERE p.event IS NULL AND (
              (e.feed IS NULL AND e.start>? AND e.phase<>?) OR (p.purpose=? AND e.start+?>?))
            ORDER BY p.start,p.created""", (now, Phase.READY, Page.SUBSTITUTE, SLOT_SECONDS, now)).fetchall()
        return [p for p in rows if p["checkpoint"] == 0
                or p["checkpoint"] == self.lineup.checkpoint(p["start"], now)]

    def receipt(self, delivery, now, event):
        with self.db:
            self.db.execute("UPDATE pages SET attempted=?,event=? WHERE delivery=? AND event IS NULL",
                            (now, event, delivery))

    def summary(self, row):
        draft = json.loads(row["draft"])
        brief = json.loads(row["brief"])
        step = current(draft)
        return {**brief, "dj": draft.get(Step.GRID, brief)["dj"],
                "panel": draft[Step.BOOK]["guests"] if Step.BOOK in draft else brief["panel"],
                "topic": draft.get(Step.TOPIC, {}).get("topic"), "phase": row["phase"], "step": step,
                "waiting_for": owner(self.lineup, step, draft) if step and row["feed"] is None else None,
                "revision": row["revision"], "feed": row["feed"], "taken_at": row["taken_at"],
                "error": row["error"]}

    def grid(self, timestamp):
        start = self.lineup.start(timestamp)
        end = start + SLOTS_PER_DAY * SLOT_SECONDS
        rows = {r["start"]: self.summary(r) for r in self.db.execute(
            "SELECT * FROM editions WHERE start>=? AND start<? ORDER BY start", (start, end))}
        return [rows[t] if t in rows else {**self.lineup.brief(t), "phase": "scheduled"}
                for t in range(start, end, SLOT_SECONDS)]

    def ticket(self, row, step, keeper):
        return stable_id("desk", row["start"], row["revision"], step, keeper)

    def desk(self, keeper, now):
        tasks = []
        for row in self.pending(now):
            draft = json.loads(row["draft"])
            step = current(draft)
            if not step or owner(self.lineup, step, draft) != keeper:
                continue
            brief = json.loads(row["brief"])
            task = {"start": row["start"], "ticket": self.ticket(row, step, keeper), "step": step,
                    "content_fields": REQUEST[step], "brief": brief, "draft": draft, "return_note": row["note"],
                    "speakers": voices(self.lineup, brief, draft)}
            if step == Step.GRID:
                task["rotation"] = [asdict(person) for person in self.lineup.hosts]
            if step == Step.BOOK:
                task["roster"] = [asdict(person) for person in self.lineup.guests]
            if step == Step.OPEN:
                task["music"] = [t for t in self.library if t["genre"] in task["speakers"][0]["genres"]]
            tasks.append(task)
        result = {"assignments": tasks}
        if keeper in (self.lineup.desks["scheduler"], self.lineup.desks["director"]):
            result["control_room"] = [self.summary(r) for r in self.db.execute(
                "SELECT * FROM editions WHERE start>=? ORDER BY start", (self.lineup.start(now),))]
        return result

    def transition(self, row, draft, phase, note, now):
        self.db.execute("""UPDATE editions SET draft=?,revision=revision+1,phase=?,note=?,error=NULL,reel=NULL
                           WHERE start=?""", (encode(draft), phase, note, row["start"]))
        updated = self.get(row["start"])
        self.dispatch(updated, now, new=True)
        return self.summary(updated)

    def submit(self, keeper, args, now):
        fields(args, ("start", "ticket", "content"))
        ticket = text(args["ticket"], "ticket")
        with self.db:
            row = self.get(args["start"])
            old = self.db.execute("SELECT * FROM history WHERE ticket=?", (ticket,)).fetchone()
            if old:
                if (old["actor"] != keeper or old["start"] != row["start"]
                        or json.loads(old["body"]) != args["content"]):
                    raise Refusal("ticket_conflict", "This ticket already has a different receipt")
                return {"recorded": old["action"], "duplicate": True, "edition": self.summary(row)}
            draft = json.loads(row["draft"])
            step = current(draft)
            if now >= row["start"] or row["feed"] is not None:
                raise Refusal("on_air", "The transmission decision is frozen")
            if not step or keeper != owner(self.lineup, step, draft) or ticket != self.ticket(row, step, keeper):
                raise Refusal("not_assigned", "Read station_desk for a current assignment")
            validate(self.lineup, step, draft, args["content"], self.library)
            draft[step] = args["content"]
            self.record(row["start"], now, keeper, step, args["content"], ticket)
            phase = Phase.APPROVED if current(draft) is None else Phase.WRITING
            updated = self.transition(row, draft, phase, row["note"], now)
            return {"recorded": step, "duplicate": False, "edition": updated}

    def send_back(self, keeper, args, now):
        fields(args, ("start", "revision", "step", "reason"))
        if keeper != self.lineup.desks["director"]:
            raise Refusal("forbidden", "Only the director may recall an edition")
        try:
            step = Step(args["step"])
        except ValueError:
            raise InvalidInput("Choose an editorial step") from None
        reason = text(args["reason"], "reason")
        with self.db:
            row = self.get(args["start"])
            draft = json.loads(row["draft"])
            if (type(args["revision"]) is not int or args["revision"] != row["revision"]
                    or now >= row["start"] or row["feed"] is not None or step not in draft):
                raise Refusal("cannot_recall", "Select an existing step and current pre-air revision")
            # A new casting invalidates every answer and the earlier sign-off, for example.
            kept = {}
            for prior in Step:
                if prior == step:
                    break
                kept[prior] = draft[prior]
            self.record(row["start"], now, keeper, "return", args)
            return self.transition(row, kept, Phase.WRITING, reason, now)

    def rendered(self, start, revision, now, *, reel=None, error=None):
        if (reel is None) == (error is None):
            raise ValueError("A render has one outcome")
        with self.db:
            row = self.get(start)
            if (row["revision"] != revision or Phase(row["phase"]) != Phase.APPROVED
                    or row["feed"] is not None or now >= start):
                self.record(start, now, "renderer", "late_render", {"revision": revision, "error": error})
                return False
            phase = Phase.FAILED if error is not None else Phase.READY
            self.db.execute("UPDATE editions SET phase=?,reel=?,error=? WHERE start=?", (phase, reel, error, start))
            self.record(start, now, "renderer", phase, {"revision": revision, "reel": reel, "error": error})
            self.dispatch(self.get(start), now, new=True)
            return True

    def take(self, now):
        """Freeze the choice before any listener receives audio, including after a restart."""
        start = self.lineup.start(now)
        with self.db:
            self.db.execute("""INSERT INTO editions(start,brief,draft,revision,phase)
                               VALUES(?,?,'{}',0,?) ON CONFLICT(start) DO NOTHING""",
                            (start, encode(self.lineup.brief(start)), Phase.WRITING))
            row = self.get(start)
            if row["feed"] is not None:
                return row
            feed = Feed.SHOW if Phase(row["phase"]) == Phase.READY else Feed.RESERVE
            self.db.execute("UPDATE editions SET feed=?,taken_at=? WHERE start=?", (feed, now, start))
            self.record(start, now, "clock", "take", {"feed": feed, "phase": row["phase"],
                                                     "waiting": self.summary(row)["waiting_for"]})
            if feed == Feed.RESERVE:
                self.alert(row, now, Page.SUBSTITUTE, 0)
            return self.get(start)

    def log(self, start):
        row = self.get(start)
        history = [{**dict(item), "body": json.loads(item["body"])} for item in self.db.execute(
            "SELECT seq,at,actor,action,body FROM history WHERE start=? ORDER BY seq", (start,))]
        notices = [dict(item) for item in self.db.execute("SELECT * FROM pages WHERE start=? ORDER BY created,rowid",
                                                         (start,))]
        return {"edition": self.summary(row), "draft": json.loads(row["draft"]),
                "history": history, "pages": notices}
