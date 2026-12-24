"""Private editorial decisions. Writes share the rehearsal and outbox transaction."""

from __future__ import annotations

from dataclasses import dataclass
from enum import StrEnum
import json

from inputs import Refusal, fields, require_bool, require_enum, require_int
from models import PRIVATE_NOTE_MAX, plain, slug


# Keeper schema validation and browser JSON both require exact wire integers.
MAX_WIRE_INT = 2**53 - 1


class Verdict(StrEnum):
    APPROVE = "approve"
    REVISE = "revise"
    REDIRECT = "redirect"
    HOLD = "hold"


@dataclass(frozen=True)
class Review:
    verdict: Verdict
    feedback: str
    redirect_role: str | None
    redirect_turn_id: int | None

    @classmethod
    def read(cls, proposal_id, args):
        verdict = Verdict(require_enum(args.get("verdict"), "verdict", set(Verdict)))
        required = ("webhook_event_id", "proposal_id", "verdict", "feedback")
        if verdict == Verdict.REDIRECT:
            fields(args, (*required, "redirect_role"), ("redirect_turn_id",))
        else:
            fields(args, required)
        if require_int(args["proposal_id"], "proposal_id", minimum=1) != proposal_id:
            raise Refusal("studio_review_changed", "Read the current proposal before reviewing it")
        feedback = plain(args["feedback"], PRIVATE_NOTE_MAX)
        target = slug(args["redirect_role"], "redirect_role") if verdict == Verdict.REDIRECT else None
        turn = None
        if "redirect_turn_id" in args:
            turn = require_int(args["redirect_turn_id"], "redirect_turn_id", minimum=1, maximum=MAX_WIRE_INT)
        return cls(verdict, feedback, target, turn)


class ReviewMode(StrEnum):
    INDEPENDENT = "independent"
    DIRECT = "direct"


class Assignment(StrEnum):
    CONTRIBUTE = "contribute"
    REDIRECT = "redirect"
    REVIEW = "review"
    REVISE = "revise"


class StudioEditor:
    def __init__(self, db):
        self.db = db

    def begin(self, plan):
        fields(plan, ("mode",), ("role", "auto_followup"))
        mode = ReviewMode(require_enum(plan["mode"], "mode", set(ReviewMode)))
        if mode == ReviewMode.INDEPENDENT:
            fields(plan, ("mode", "role", "auto_followup"))
            role = slug(plan["role"], "review role")
            auto = require_bool(plan["auto_followup"], "auto_followup")
        else:
            fields(plan, ("mode",))
            role = None
            auto = False
        self.db.execute("INSERT INTO radio_studio_plan(desk,mode,review_role,auto_followup) VALUES(1,?,?,?)",
                        (mode, role, auto))

    def plan(self):
        row = self.db.execute("SELECT mode,review_role,auto_followup FROM radio_studio_plan WHERE desk=1").fetchone()
        if not row:
            return None
        if ReviewMode(row["mode"]) == ReviewMode.INDEPENDENT:
            return {"mode": ReviewMode.INDEPENDENT, "role": row["review_role"],
                    "auto_followup": bool(row["auto_followup"])}
        return {"mode": ReviewMode.DIRECT}

    def role(self):
        plan = self.plan()
        if plan is None:
            raise Refusal("studio_plan_missing", "Clear this rehearsal and choose how to review the next one")
        return plan.get("role")

    def clear(self):
        self.db.execute("DELETE FROM radio_studio_plan")
        self.db.execute("DELETE FROM radio_studio_proposals")

    def stop(self):
        # There is one desk per installation. Also retire an orphaned draft
        # when its review plan can no longer be read.
        self.db.execute("UPDATE radio_studio_proposals SET verdict='withdrawn' WHERE verdict IS NULL")
        self.db.execute("UPDATE radio_studio_plan SET active_id=NULL WHERE desk=1")

    @staticmethod
    def _entry(row):
        return {
            "id": row["id"], "previous_id": row["previous_id"], **json.loads(row["submission"]),
            "reviewer": row["reviewer"], "verdict": row["verdict"], "feedback": row["feedback"],
            "turn_id": row["turn_id"], "redirect_role": row["redirect_role"],
            "redirect_turn_id": row["redirect_turn_id"],
        }

    def log(self, before, page_size):
        entries = self.db.execute(
            """SELECT * FROM radio_studio_proposals WHERE (? IS NULL OR id<?)
               ORDER BY id DESC LIMIT ?""", (before, before, page_size + 1),
        ).fetchall()
        page = [self._entry(entry) for entry in entries[:page_size]]
        return {"reviews": page, "before_review": page[-1]["id"] if len(entries) > page_size else None}

    def current(self):
        row = self.db.execute(
            """SELECT p.* FROM radio_studio_proposals p
               JOIN radio_studio_plan s ON s.active_id=p.id WHERE s.desk=1"""
        ).fetchone()
        if not row:
            return Assignment.CONTRIBUTE, None
        if row["verdict"] is None:
            return Assignment.REVIEW, self._entry(row)
        verdict = Verdict(row["verdict"])
        if verdict == Verdict.REVISE:
            return Assignment.REVISE, self._entry(row)
        if verdict == Verdict.REDIRECT:
            return Assignment.REDIRECT, self._entry(row)
        raise Refusal("studio_review_closed", "This proposal is already settled")

    def submit(self, submission, previous):
        candidate = self.db.execute(
            "INSERT INTO radio_studio_proposals(previous_id,submission) VALUES(?,?)",
            (previous["id"] if previous else None, json.dumps(submission, ensure_ascii=False)),
        ).lastrowid
        self.db.execute("UPDATE radio_studio_plan SET active_id=? WHERE desk=1", (candidate,))
        return candidate

    def request(self, topic, turn_id):
        # Only already shared material may travel from an editor to another panelist.
        if turn_id is None:
            return {"source": "topic", "text": topic}
        turn = self.db.execute(
            "SELECT id,role,actor,text FROM radio_studio_turns WHERE id=? AND decision='speak'", (turn_id,)
        ).fetchone()
        if turn is None:
            raise Refusal("studio_redirect", "Select an accepted spoken turn or use the topic")
        return {"source": "turn", **dict(turn)}

    def review_context(self, topic, proposal):
        if proposal["previous_id"] is None:
            return None, None
        row = self.db.execute(
            "SELECT verdict,feedback,redirect_turn_id FROM radio_studio_proposals WHERE id=?",
            (proposal["previous_id"],),
        ).fetchone()
        if row["verdict"] == Verdict.REDIRECT:
            return None, self.request(topic, row["redirect_turn_id"])
        return row["feedback"], None

    @staticmethod
    def independent(actor, proposal):
        if not actor or actor == proposal["actor"]:
            raise Refusal("studio_self_review", "A different Keeper must review this contribution")

    def record(self, actor, proposal_id, review: Review, turn_id):
        self.db.execute(
            """UPDATE radio_studio_proposals SET reviewer=?,verdict=?,feedback=?,redirect_role=?,
               redirect_turn_id=?,turn_id=? WHERE id=?""",
            (actor, review.verdict, review.feedback, review.redirect_role, review.redirect_turn_id, turn_id, proposal_id),
        )
        if review.verdict in (Verdict.APPROVE, Verdict.HOLD):
            self.db.execute("UPDATE radio_studio_plan SET active_id=NULL WHERE desk=1")
