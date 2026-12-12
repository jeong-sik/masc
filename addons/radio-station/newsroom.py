"""Transactional handoff, recall, and airtime decisions for one installation."""

from dataclasses import asdict
from enum import StrEnum
import json
import sqlite3

from editorial import FORM, REQUEST, Step, current, owner, validate, voices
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
    RECALL = "recall"


def encode(value):
    return json.dumps(value, ensure_ascii=False, allow_nan=False, separators=(",", ":"))


def connect(path):
    # Waiting for another writer would hold the on-air clock in the same event loop.
    db = sqlite3.connect(path, timeout=0)
    db.row_factory = sqlite3.Row
    db.execute("PRAGMA journal_mode=WAL")
    db.execute("PRAGMA foreign_keys=ON")
    db.executescript("""
      CREATE TABLE IF NOT EXISTS editions(
        start INTEGER PRIMARY KEY, configuration TEXT NOT NULL, brief TEXT NOT NULL, draft TEXT NOT NULL,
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
        first = db.execute("SELECT start FROM editions ORDER BY start LIMIT 1").fetchone()
        if first and lineup.start(first["start"]) != first["start"]:
            raise Refusal("clock_alignment", "Keep this station's two-hour boundaries or use a new state directory")
        self.db, self.lineup, self.library = db, lineup, library
        self.configuration = stable_id({**asdict(lineup), "zone": lineup.zone.key},
                                       sorted(library, key=lambda track: track["track_id"]))

    def lookup(self, start):
        # A historical slot is identified by its saved start, independent of today's programme.
        if type(start) is not int:
            raise InvalidInput("Use the exact slot start returned by station_grid")
        self.lineup.local(start)
        return self.db.execute("SELECT * FROM editions WHERE start=?", (start,)).fetchone()

    def get(self, start):
        row = self.lookup(start)
        if row is None:
            raise Refusal("unknown_edition", "Use an edition in station_desk or station_grid")
        return row

    def pending(self, now):
        horizon = self.lineup.start(now + self.lineup.prepare_minutes * 60)
        return self.db.execute("""SELECT * FROM editions WHERE start>? AND start<=?
                                   AND feed IS NULL AND configuration=? ORDER BY start""",
                               (now, horizon, self.configuration)).fetchall()

    def record(self, start, now, actor, action, body, ticket=None):
        self.db.execute("INSERT INTO history(start,at,actor,action,ticket,body) VALUES(?,?,?,?,?,?)",
                        (start, now, actor, action, ticket, encode(body)))

    def page(self, row, now, keeper, purpose, checkpoint, *, request=()):
        key = stable_id("radio-station", row["start"], row["revision"], keeper, purpose, checkpoint, *request)
        self.db.execute("""INSERT INTO pages(delivery,start,revision,keeper,purpose,checkpoint,created)
                           VALUES(?,?,?,?,?,?,?) ON CONFLICT(delivery) DO NOTHING""",
                        (key, row["start"], row["revision"], keeper, purpose, checkpoint, now))
        return key

    def remind(self, actor, args, now, *, preflight=None):
        """A retained signal can precede the receiving Keeper or its patch."""
        fields(args, ("start", "revision", "reason", "request_id"))
        if actor not in (self.lineup.desks["director"], self.lineup.desks["scheduler"]):
            raise Refusal("forbidden", "Only the schedule desk or director may request a reminder")
        text(args["reason"], "reason")
        request_id = text(args["request_id"], "request_id")
        receipt = stable_id("reminder", actor, request_id)
        with self.db:
            row = self.get(args["start"])
            old = self.db.execute("SELECT body FROM history WHERE ticket=?", (receipt,)).fetchone()
            if old:
                prior = json.loads(old["body"])
                if prior["request"] != args:
                    raise Refusal("request_conflict", "That request_id has already been used")
                return prior
            if (row["configuration"] != self.configuration or row["feed"] is not None or now >= row["start"]
                    or type(args["revision"]) is not int or row["revision"] != args["revision"]
                    or Phase(row["phase"]) != Phase.WRITING):
                raise Refusal("no_pending_assignment", "Check the current revision in station_grid")
            target = self.summary(row)["waiting_for"]
            if target == actor:
                raise Refusal("self_reminder", "Submit the assignment in your own station_desk")
            delivery = self.page(row, now, target, Page.RECALL,
                                 self.lineup.checkpoint(row["start"], now), request=(receipt,))
            result = {"request": args, "keeper": target, "delivery": delivery}
            self.record(row["start"], now, actor, "remind", result, receipt)
            if preflight is not None:
                preflight(result)
            return result

    def alert(self, row, now, purpose, checkpoint, *, assigned=None):
        for role in ("scheduler", "director"):
            keeper = self.lineup.desks[role]
            if keeper != assigned:
                self.page(row, now, keeper, purpose, checkpoint)

    def dispatch(self, row, now, *, new=False):
        start = row["start"]
        minute = self.lineup.checkpoint(start, now)
        phase = Phase(row["phase"])
        if phase == Phase.READY:
            return
        # One reminder per checkpoint while the same assignment remains pending.
        # A newly assigned step already has a page and is not overdue.
        if not new and self.db.execute(
                "SELECT 1 FROM pages WHERE start=? AND revision=? AND checkpoint=? AND purpose<>?",
                (start, row["revision"], minute, Page.RECALL)).fetchone():
            return
        keeper = None
        if phase == Phase.WRITING:
            draft = json.loads(row["draft"])
            keeper = owner(self.lineup, current(draft), draft)
            self.page(row, now, keeper, Page.ASSIGN if new else Page.REMINDER, minute)
        if phase == Phase.FAILED:
            self.alert(row, now, Page.FAILURE, minute)
        elif ((not new and minute != self.lineup.prepare_minutes)
              or (phase == Phase.WRITING and minute == self.lineup.reminders[-1])):
            # A handoff in the final window supersedes the previous alert and
            # leaves no later reminder before air time.
            self.alert(row, now, Page.ESCALATE, minute, assigned=keeper)

    def ensure_edition(self, start, now):
        """A retained worker volume may contain drafts from a different installation revision."""
        brief = encode(self.lineup.brief(start))
        added = self.db.execute("""INSERT INTO editions(start,configuration,brief,draft,revision,phase)
                                   VALUES(?,?,?,'{}',0,?) ON CONFLICT(start) DO NOTHING""",
                                (start, self.configuration, brief, Phase.WRITING)).rowcount
        row = self.get(start)
        if row["feed"] is None and row["configuration"] != self.configuration:
            previous = {key: row[key] for key in ("configuration", "revision", "note", "phase", "reel", "error")}
            previous.update(brief=json.loads(row["brief"]), draft=json.loads(row["draft"]))
            self.record(start, now, "clock", "replan", {"previous": previous, "configuration": self.configuration})
            self.db.execute("""UPDATE editions SET configuration=?,brief=?,draft='{}',revision=revision+1,
                               phase=?,note=NULL,error=NULL,reel=NULL WHERE start=?""",
                            (self.configuration, brief, Phase.WRITING, start))
            return self.get(start), True
        return row, bool(added)

    def tick(self, now):
        """Persist the work first. A delayed tick opens only the actual lookahead window."""
        with self.db:
            for start in self.lineup.preparation(now):
                row, opened = self.ensure_edition(start, now)
                if row["feed"] is None:
                    self.dispatch(row, now, new=opened)

    def outbound(self, now):
        # Superseded and overtaken requests stay in the journal but are no longer actionable.
        # The frozen take keeps its original configuration. An active substitution
        # belongs to the people operating the transmitter now.
        rows = self.db.execute("""
            SELECT p.* FROM pages p JOIN editions e ON e.start=p.start AND e.revision=p.revision
            WHERE p.event IS NULL AND (
              (e.feed IS NULL AND e.configuration=? AND e.start>? AND e.phase<>?) OR
              (e.feed IS NOT NULL AND e.start=? AND p.purpose=? AND p.keeper IN (?,?)))
            ORDER BY p.start,p.created""",
            (self.configuration, now, Phase.READY, self.lineup.start(now), Page.SUBSTITUTE,
             self.lineup.desks["scheduler"], self.lineup.desks["director"])).fetchall()
        return [p for p in rows if p["checkpoint"] == 0
                or p["checkpoint"] == self.lineup.checkpoint(p["start"], now)]

    def receipt(self, delivery, now, event):
        with self.db:
            self.db.execute("UPDATE pages SET attempted=?,event=? WHERE delivery=? AND event IS NULL",
                            (now, event, delivery))

    def summary(self, row, *, now=None):
        draft = json.loads(row["draft"])
        brief = json.loads(row["brief"])
        step = current(draft)
        # The take receipt records who was pending just before the cut. Live
        # reads also close a missed assignment even if no take was recorded.
        active = (row["feed"] is None and row["configuration"] == self.configuration
                  and (now is None or now < row["start"]))
        return {**brief, "dj": draft.get(Step.GRID, brief)["dj"],
                "panel": draft[Step.BOOK]["guests"] if Step.BOOK in draft else brief["panel"],
                "topic": draft.get(Step.TOPIC, {}).get("topic"), "phase": row["phase"], "step": step,
                "waiting_for": owner(self.lineup, step, draft) if step and active else None,
                "revision": row["revision"], "feed": row["feed"], "taken_at": row["taken_at"],
                "error": row["error"]}

    def unobserved(self, start):
        # Today's rotation cannot tell us who was booked during a gap.
        slot = self.lineup.brief(start)
        return {"start": start, "local": slot["local"], "end": slot["end"],
                "phase": "unobserved", "feed": None, "taken_at": None, "waiting_for": None}

    def grid(self, timestamp, *, now=None):
        start = self.lineup.start(timestamp)
        end = start + SLOTS_PER_DAY * SLOT_SECONDS
        self.lineup.local(start)
        self.lineup.local(end)
        rows = {r["start"]: self.summary(r, now=now) for r in self.db.execute(
            """SELECT * FROM editions WHERE start>=? AND start<?
               AND (feed IS NOT NULL OR configuration=? OR start<=?) ORDER BY start""",
            (start, end, self.configuration, now))}

        def slot(t):
            if t in rows:
                return rows[t]
            if now is not None and t + SLOT_SECONDS <= now:
                return self.unobserved(t)
            return {**self.lineup.brief(t), "phase": "scheduled"}

        return [slot(t) for t in range(start, end, SLOT_SECONDS)]

    @staticmethod
    def ticket(row):
        # The host authenticates the author. This is a revision key, not a credential.
        return f'{row["start"]}/{row["revision"]}'

    def notices(self, keeper, now):
        events = self.db.execute("""
            SELECT p.start, p.revision, p.purpose, p.created, e.error, e.phase
            FROM pages p JOIN editions e ON e.start=p.start AND e.revision=p.revision
            WHERE p.keeper=? AND (
                (p.start>? AND e.configuration=? AND e.feed IS NULL AND e.phase<>?
                 AND p.purpose IN (?,?)) OR (p.start=? AND p.purpose=?))
            ORDER BY p.start, p.created""",
            (keeper, now, self.configuration, Phase.READY, Page.ESCALATE, Page.FAILURE,
             self.lineup.start(now), Page.SUBSTITUTE))
        latest = {}
        for event in events:
            notice = dict(event)
            phase = Phase(notice.pop("phase"))
            purpose = Page(event["purpose"])
            actions = ["station_log"]
            if purpose == Page.ESCALATE and phase == Phase.WRITING:
                actions.append("station_remind")
            if purpose != Page.SUBSTITUTE and keeper == self.lineup.desks["director"]:
                actions.append("station_return")
            latest[event["start"]] = {**notice, "tools": actions}
        return list(latest.values())

    def desk(self, keeper, now):
        tasks = []
        for row in self.pending(now):
            draft = json.loads(row["draft"])
            step = current(draft)
            if not step or owner(self.lineup, step, draft) != keeper:
                continue
            brief = json.loads(row["brief"])
            task = {"start": row["start"], "ticket": self.ticket(row), "step": step, "tool": FORM[step],
                    "content_fields": list(REQUEST[step]), "brief": brief, "draft": draft,
                    "return_note": row["note"],
                    "speakers": voices(self.lineup, brief, draft)}
            if step == Step.GRID:
                task["rotation"] = [asdict(person) for person in self.lineup.hosts]
            if step == Step.BOOK:
                task["roster"] = [asdict(person) for person in self.lineup.guests]
                previous = self.db.execute("""SELECT start,draft FROM editions WHERE start<?
                                             AND (configuration=? OR feed=?) AND json_type(draft,'$.book')='object'
                                             ORDER BY start DESC LIMIT 1""",
                                           (row["start"], self.configuration, Feed.SHOW)).fetchone()
                if previous:
                    task["previous_booking"] = {"start": previous["start"],
                                                "guests": json.loads(previous["draft"])[Step.BOOK]["guests"]}
            if step == Step.OPEN:
                task["music"] = [{k: t[k] for k in ("track_id", "title", "artist", "genre") if k in t}
                                 for t in self.library if t["genre"] in task["speakers"][0]["genres"]]
            tasks.append(task)
        result = {"assignments": tasks}
        if keeper in (self.lineup.desks["scheduler"], self.lineup.desks["director"]):
            result["notices"] = self.notices(keeper, now)
            rows = self.db.execute(
                """SELECT * FROM editions WHERE start>=? AND (feed IS NOT NULL OR configuration=?) ORDER BY start""",
                (self.lineup.start(now), self.configuration))
            keys = ("start", "phase", "step", "waiting_for", "revision", "feed", "error")
            result["control_room"] = [{k: item[k] for k in keys}
                                      for item in (self.summary(row, now=now) for row in rows)]
        return result

    def transition(self, row, draft, phase, note, now):
        self.db.execute("""UPDATE editions SET draft=?,revision=revision+1,phase=?,note=?,error=NULL,reel=NULL
                           WHERE start=?""", (encode(draft), phase, note, row["start"]))
        updated = self.get(row["start"])
        self.dispatch(updated, now, new=True)
        return self.summary(updated)

    def submit(self, keeper, args, now, *, form=None, preflight=None):
        fields(args, ("start", "ticket", "content"))
        ticket = text(args["ticket"], "ticket")
        with self.db:
            row = self.get(args["start"])
            old = self.db.execute("SELECT * FROM history WHERE ticket=?", (ticket,)).fetchone()
            if old:
                # Reminder receipts share this journal but cannot acknowledge a submission.
                recorded_form = FORM.get(old["action"])
                if (recorded_form is None or old["actor"] != keeper or old["start"] != row["start"]
                        or (form is not None and form != recorded_form)
                        or json.loads(old["body"]) != args["content"]):
                    raise Refusal("ticket_conflict", "This ticket already has a different receipt")
                return {"recorded": old["action"], "duplicate": True, "edition": self.summary(row, now=now)}
            draft = json.loads(row["draft"])
            step = current(draft)
            if now >= row["start"] or row["feed"] is not None:
                raise Refusal("on_air", "The transmission decision is frozen")
            if (row["configuration"] != self.configuration or not step
                    or (form is not None and form != FORM[step])
                    or keeper != owner(self.lineup, step, draft) or ticket != self.ticket(row)):
                raise Refusal("not_assigned", "Read station_desk for a current assignment")
            validate(self.lineup, json.loads(row["brief"]), step, draft, args["content"], self.library)
            draft[step] = args["content"]
            self.record(row["start"], now, keeper, step, args["content"], ticket)
            phase = Phase.APPROVED if current(draft) is None else Phase.WRITING
            updated = self.transition(row, draft, phase, row["note"], now)
            result = {"recorded": step, "duplicate": False, "edition": updated}
            if preflight is not None:
                preflight(result)
            return result

    def send_back(self, keeper, args, now, *, preflight=None):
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
            if (row["configuration"] != self.configuration
                    or type(args["revision"]) is not int or args["revision"] != row["revision"]
                    or now >= row["start"] or row["feed"] is not None or step not in draft):
                raise Refusal("cannot_recall", "Select an existing step and current pre-air revision")
            # A new casting invalidates every answer and the earlier sign-off, for example.
            kept = {}
            for prior in Step:
                if prior == step:
                    break
                kept[prior] = draft[prior]
            self.record(row["start"], now, keeper, "return", args)
            result = self.transition(row, kept, Phase.WRITING, reason, now)
            if preflight is not None:
                preflight(result)
            return result

    def rendered(self, start, revision, now, *, reel=None, error=None):
        if (reel is None) == (error is None):
            raise ValueError("A render has one outcome")
        with self.db:
            row = self.get(start)
            if (row["configuration"] != self.configuration
                    or row["revision"] != revision or Phase(row["phase"]) != Phase.APPROVED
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
            row, _ = self.ensure_edition(start, now)
            if row["feed"] is not None:
                # Reopen a pending incident for a replacement scheduler or director.
                # The original pages and each recipient's delivery ID stay intact.
                if self.db.execute("SELECT 1 FROM pages WHERE start=? AND purpose=? LIMIT 1",
                                   (start, Page.SUBSTITUTE)).fetchone():
                    self.alert(row, now, Page.SUBSTITUTE, 0)
                return row
            feed = Feed.SHOW if Phase(row["phase"]) == Phase.READY else Feed.RESERVE
            self.db.execute("UPDATE editions SET feed=?,taken_at=? WHERE start=?", (feed, now, start))
            self.record(start, now, "clock", "take", {"feed": feed, "phase": row["phase"],
                                                     "waiting": self.summary(row)["waiting_for"]})
            if feed == Feed.RESERVE:
                self.alert(row, now, Page.SUBSTITUTE, 0)
            return self.get(start)

    def last_contribution(self, start):
        item = self.db.execute(
            "SELECT seq,at,actor,action,body FROM history WHERE start=? ORDER BY seq DESC LIMIT 1",
            (start,)).fetchone()
        return {**dict(item), "body": json.loads(item["body"])}

    def log_entries(self, start, *, history, pages):
        # Both tables are append-only for an edition. Use independent keys so a
        # new contribution cannot shift the page offset between successive reads.
        for item in self.db.execute(
                "SELECT seq,at,actor,action,body FROM history WHERE start=? AND seq>? ORDER BY seq",
                (start, history)):
            yield "history", item["seq"], {**dict(item), "body": json.loads(item["body"])}
        for item in self.db.execute(
                "SELECT rowid,* FROM pages WHERE start=? AND rowid>? ORDER BY rowid", (start, pages)):
            page = dict(item)
            key = page.pop("rowid")
            yield "pages", key, page

    def log_header(self, start, *, now=None):
        if now is not None and type(start) is int and start + SLOT_SECONDS <= now:
            row = self.lookup(start)
            if row is None:
                return {"edition": self.unobserved(start), "draft": {}, "return_note": None}
        else:
            row = self.get(start)
        return {"edition": self.summary(row, now=now), "draft": json.loads(row["draft"]), "return_note": row["note"]}

    def log(self, start, *, now=None):
        result = {**self.log_header(start, now=now), "history": [], "pages": []}
        for key, _, entry in self.log_entries(start, history=0, pages=0):
            result[key].append(entry)
        return result
