"""Private editorial decisions. Writes share the rehearsal and outbox transaction."""

from __future__ import annotations

from dataclasses import dataclass
from enum import StrEnum
import json

from inputs import Refusal, fields, require_enum, require_int
from models import plain, slug


class Verdict(StrEnum):
    APPROVE = "approve"
    REVISE = "revise"
    REDIRECT = "redirect"
    HOLD = "hold"


@dataclass(frozen=True)
class Review:
    verdict: Verdict
    feedback: str | None
    redirect_role: str | None

    @classmethod
    def read(cls, proposal_id, args):
        verdict = Verdict(require_enum(args.get("verdict"), "verdict", set(Verdict)))
        required = ("webhook_event_id", "proposal_id", "verdict")
        if verdict == Verdict.REDIRECT:
            required += ("redirect_role",)
        fields(args, required, ("feedback",))
        if require_int(args["proposal_id"], "proposal_id", minimum=1) != proposal_id:
            raise Refusal("studio_review_changed", "Read the current proposal before reviewing it")
        feedback = plain(args["feedback"], 600) if "feedback" in args else None
        if verdict != Verdict.APPROVE and not feedback:
            raise Refusal("studio_feedback", "Explain the editorial decision or give the new role its question")
        target = slug(args["redirect_role"], "redirect_role") if verdict == Verdict.REDIRECT else None
        return cls(verdict, feedback, target)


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
        fields(plan, ("mode",), ("role",))
        mode = ReviewMode(require_enum(plan["mode"], "mode", set(ReviewMode)))
        if mode == ReviewMode.INDEPENDENT:
            fields(plan, ("mode", "role"))
            role = slug(plan["role"], "review role")
        else:
            fields(plan, ("mode",))
            role = None
        self.db.execute("INSERT INTO radio_studio_plan(desk,mode,review_role) VALUES(1,?,?)", (mode, role))

    def plan(self):
        row = self.db.execute("SELECT mode,review_role FROM radio_studio_plan WHERE desk=1").fetchone()
        if not row:
            return None
        if ReviewMode(row["mode"]) == ReviewMode.INDEPENDENT:
            return {"mode": ReviewMode.INDEPENDENT, "role": row["review_role"]}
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

    def previous_feedback(self, proposal):
        if proposal["previous_id"] is None:
            return None
        return self.db.execute(
            "SELECT feedback FROM radio_studio_proposals WHERE id=?", (proposal["previous_id"],)
        ).fetchone()["feedback"]

    @staticmethod
    def independent(actor, proposal):
        if not actor or actor == proposal["actor"]:
            raise Refusal("studio_self_review", "A different Keeper must review this contribution")

    def record(self, actor, proposal_id, review: Review, turn_id):
        self.db.execute(
            """UPDATE radio_studio_proposals SET reviewer=?,verdict=?,feedback=?,redirect_role=?,turn_id=?
               WHERE id=?""",
            (actor, review.verdict, review.feedback, review.redirect_role, turn_id, proposal_id),
        )
        if review.verdict in (Verdict.APPROVE, Verdict.HOLD):
            self.db.execute("UPDATE radio_studio_plan SET active_id=NULL WHERE desk=1")
