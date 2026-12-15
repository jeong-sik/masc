"""One private rehearsal desk per Radio installation, independent of playout."""

from __future__ import annotations

from dataclasses import asdict
from enum import StrEnum
import json
import secrets
from typing import TYPE_CHECKING

from inputs import Refusal, fields, require_bool, require_enum, require_int
from models import SignalKind, identity, plain, slug, spoken, token
from patchbay_signal import event_id
from studio_editor import MAX_WIRE_INT, Assignment, Review, StudioEditor, Verdict

if TYPE_CHECKING:
    from air import AirEngine


def _copies_direction(text: str, directions: tuple[str | None, ...]) -> bool:
    # The complete private value is reserved in every output, regardless of language or spacing.
    line = " ".join(text.split())
    return any(" ".join(direction.split()) in line for direction in directions if direction)


class Decision(StrEnum):
    SPEAK = "speak"
    NOTE = "note"
    PASS = "pass"


class Continuation(StrEnum):
    INVITE = "invite"
    FINISH = "finish"


class Dispatch(StrEnum):
    OPERATOR = "operator"
    PENDING = "pending"
    RETAINED = "retained"
    FAILED = "failed"
    CHANGED = "changed"


class Operation(StrEnum):
    STATUS = "status"
    START = "start"
    INVITE = "invite"
    FOLLOW_UP = "follow_up"
    STOP = "stop"
    CLEAR = "clear"


class StudioDesk:
    """The current event chooses who may work. The responding Keeper chooses what happens next."""

    def __init__(self, air: AirEngine, installation: str, page_size: int):
        self.air = air
        self.store = air.store
        self.db = self.store.db
        self.editor = StudioEditor(self.db)
        self.installation = installation
        self.page_size = page_size

    def _row(self):
        return self.db.execute("SELECT * FROM radio_studio WHERE desk=1").fetchone()

    def _ports(self):
        return self.air.config.station.studio

    def _wiring(self):
        return identity(self.installation, {
            name: asdict(port) for name, port in self._ports().items() if port.binding in self.air.wired_outputs
        })

    def _invitation_wiring(self):
        # Patchbay chooses the recipient after dispatch. Bind the invitation
        # to all speaker directions without persisting private text or tying
        # completed takes to later voice settings.
        station = self.air.config.station
        return identity(self._wiring(), self.editor.plan(), station.language, {
            name: directions for name, profile in station.speech.items() if (directions := profile.directions())
        })

    def _revision(self, row):
        return identity(row["nonce"], self._wiring(), self.editor.plan(),
                        {name: asdict(port) for name, port in self._ports().items()})

    def _roles(self, args):
        after = slug(args["after_role"], "role cursor") if "after_role" in args else None
        return [(key, port) for key, port in sorted(self._ports().items()) if after is None or key > after]

    def _port(self, name):
        port = self._ports().get(slug(name, "studio role"))
        if self.air.config.last_error or not port or port.binding not in self.air.wired_outputs:
            raise Refusal("studio_output_missing", "Install the configured studio output before inviting this role")
        return port

    def _same_wiring(self, row) -> bool:
        return (self.editor.plan() is not None and row["wiring"] == self._invitation_wiring()
                and not self.air.config.last_error)

    def current(self, delivery: str) -> bool:
        row = self._row()
        return bool(delivery and row["delivery_id"] == delivery and self._same_wiring(row))

    def prepare_dispatch(self, delivery: str, binding: str) -> bool:
        # A pending invitation can outlive the receiver's event ID format.
        # Predict this delivery before its recipient can wake, without
        # opening another invitation or changing a recorded receipt.
        with self.store.transaction():
            if not self.current(delivery) or not self.store.signal_pending(delivery):
                return False
            row = self._row()
            port = self._ports().get(row["role"])
            if not port or port.binding != binding or binding not in self.air.wired_outputs:
                return False
            expected = event_id(self.installation, binding, delivery)
            if expected != row["event_id"]:
                self.db.execute("UPDATE radio_studio SET event_id=? WHERE desk=1 AND delivery_id=?",
                                (expected, delivery))
            return True

    def _pending(self, row):
        delivery = row["delivery_id"]
        if not row["role"]:
            return None
        signal = self.db.execute("SELECT delivered_at,terminal_error FROM signals WHERE id=?", (delivery,)).fetchone()
        if not self._same_wiring(row):
            state = Dispatch.CHANGED
        elif not delivery:
            state = Dispatch.OPERATOR
        elif not signal or signal["terminal_error"]:
            state = Dispatch.FAILED
        elif signal["delivered_at"] is not None:
            state = Dispatch.RETAINED
        else:
            state = Dispatch.PENDING
        assignment, _ = self.editor.current()
        return {"role": row["role"], "delivery_id": delivery, "state": state, "task": assignment}

    def _history(self, args):
        before = require_int(args["before"], "before", minimum=1, maximum=MAX_WIRE_INT) if "before" in args else None
        rows = self.db.execute(
            """SELECT id,role,actor,decision,text,backchannel,next_role FROM radio_studio_turns
               WHERE (? IS NULL OR id<?) ORDER BY id DESC LIMIT ?""",
            (before, before, self.page_size + 1),
        ).fetchall()
        lines = [
            {**dict(row), "backchannel": json.loads(row["backchannel"]) if row["backchannel"] else None}
            for row in reversed(rows[:self.page_size])
        ]
        return {"turns": lines, "before": lines[0]["id"] if len(rows) > self.page_size else None}

    def _status(self, args):
        row = self._row()
        before = (require_int(args["before_review"], "before_review", minimum=1, maximum=MAX_WIRE_INT)
                  if "before_review" in args else None)
        return {
            "review": self.editor.plan(), **self.editor.log(before, self.page_size),
            "revision": self._revision(row), "studio_id": row["studio_id"], "topic": row["topic"],
            "handoff": bool(row["handoff"]), "pending": self._pending(row), **self._history(args),
            "next_after_role": None,
            "ports": [{"role": name, "label": port.label, "installed": port.binding in self.air.wired_outputs,
                       "output": f"addon:{self.installation}/{self.installation}.out.{port.binding}"}
                      for name, port in self._roles(args)],
        }

    def _retire(self, row):
        if row["delivery_id"]:
            self.db.execute(
                """UPDATE signals SET terminal_error='superseded'
                   WHERE id=? AND delivered_at IS NULL AND terminal_error IS NULL""",
                (row["delivery_id"],),
            )
        self.db.execute(
            """UPDATE radio_studio SET nonce=?,role=NULL,delivery_id=NULL,event_id=NULL,wiring=NULL WHERE desk=1""",
            (secrets.token_hex(),),
        )

    def _invite(self, name):
        port = self._port(name)
        nonce = secrets.token_hex()
        delivery = self.store.enqueue_signal(binding=port.binding, kind=SignalKind.STUDIO_CUE, payload={},
                                             dedup_key=nonce, now=self.air.clock())
        self.db.execute(
            """UPDATE radio_studio SET nonce=?,role=?,delivery_id=?,event_id=?,wiring=? WHERE desk=1""",
            (nonce, name, delivery, event_id(self.installation, port.binding, delivery), self._invitation_wiring()),
        )

    def _follow_up(self, role):
        if self.editor.plan()["auto_followup"]:
            self._invite(role)
        else:
            # The reviewer's event is already retired. Store the exact assignment
            # without queuing a signal or opening another recipient grant.
            self.db.execute("UPDATE radio_studio SET role=?,wiring=? WHERE desk=1",
                            (role, self._invitation_wiring()))

    def _release(self, row, args):
        fields(args, ("action", "revision"))
        pending = self._pending(row)
        if not pending or pending["state"] != Dispatch.OPERATOR or pending["task"] not in (
            Assignment.REVISE, Assignment.REDIRECT
        ):
            raise Refusal("studio_no_followup", "Read the current request before sending it")
        self.db.execute("UPDATE radio_studio SET studio_id=? WHERE desk=1", (secrets.token_hex(),))
        self._invite(row["role"])

    def operate(self, args, mark_effect):
        op = Operation(require_enum(args["action"], "action", set(Operation)))
        if op == Operation.STATUS:
            fields(args, ("action",), ("before", "after_role", "before_review"))
            return self._status(args)

        with self.store.transaction():
            row = self._row()
            if op == Operation.STOP:
                # A handoff can race the stop button. Stop this take at whichever
                # microphone it reached, never a replacement take.
                fields(args, ("action", "studio_id"))
                if token(args["studio_id"]) != row["studio_id"]:
                    raise Refusal("studio_changed", "This rehearsal has been cleared")
                self._retire(row)
                self.editor.stop()
                self.db.execute("UPDATE radio_studio SET handoff=0 WHERE desk=1")
            else:
                if token(args.get("revision")) != self._revision(row):
                    raise Refusal("studio_changed", "Read the current rehearsal before changing it")
                if op == Operation.FOLLOW_UP:
                    self._release(row, args)
                elif row["role"]:
                    raise Refusal("studio_busy", "Stop the current invitation before making changes")
                elif op == Operation.CLEAR:
                    fields(args, ("action", "revision"))
                    self.editor.clear()
                    self.db.execute("DELETE FROM radio_studio_turns")
                    self.db.execute(
                        "UPDATE radio_studio SET nonce=?,studio_id=NULL,topic=NULL,handoff=0 WHERE desk=1",
                        (secrets.token_hex(),),
                    )
                else:
                    required = ("action", "revision", "role")
                    handoff = require_bool(args.get("handoff", False), "handoff")
                    if op == Operation.START:
                        fields(args, (*required, "topic", "review"), ("handoff",))
                        if row["studio_id"]:
                            raise Refusal("studio_busy", "Clear the existing rehearsal before starting another")
                        self.editor.begin(args["review"])
                        self.db.execute(
                            "UPDATE radio_studio SET topic=? WHERE desk=1", (spoken(args["topic"], 600),)
                        )
                    else:
                        fields(args, required, ("handoff",))
                        if not row["studio_id"]:
                            raise Refusal("studio_empty", "Start a rehearsal first")
                    review_role = self.editor.role()
                    if review_role is not None:
                        self._port(review_role)
                        if args["role"] == review_role:
                            raise Refusal("studio_editor_reserved", "Select a contributor other than the review role")
                    # The stop handle follows automatic handoffs only. A delayed
                    # stop from before this manual invitation cannot cancel it.
                    self.db.execute("UPDATE radio_studio SET studio_id=?,handoff=? WHERE desk=1",
                                    (secrets.token_hex(), handoff))
                    self._invite(args["role"])
            mark_effect()
        return self._status({})

    def preview_text(self, ref, *, backchannel: bool):
        """Resolve consented words for a single preview, on the worker loop before accepting it."""
        fields(ref, ("revision", "turn_id"))
        row = self._row()
        if not row["studio_id"] or row["role"] or token(ref["revision"]) != self._revision(row):
            raise Refusal("studio_changed", "Read the settled rehearsal before auditioning it")
        review_role = self.editor.role()
        turn = self.db.execute(
            """SELECT t.text,t.backchannel FROM radio_studio_turns t
               LEFT JOIN radio_studio_proposals p ON p.turn_id=t.id
               WHERE t.id=? AND t.decision=? AND (? IS NULL OR
                   (p.verdict=? AND p.reviewer IS NOT NULL AND p.reviewer<>t.actor))""",
            (require_int(ref["turn_id"], "turn_id", minimum=1, maximum=MAX_WIRE_INT),
             Decision.SPEAK, review_role, Verdict.APPROVE),
        ).fetchone()
        if not turn or (backchannel and not turn["backchannel"]):
            raise Refusal("studio_no_audio", "This turn has no such recording to preview")
        return json.loads(turn["backchannel"])["text"] if backchannel else turn["text"]

    def _authorize(self, grant):
        row = self._row()
        if not grant or grant != row["event_id"] or not self.current(row["delivery_id"]):
            raise Refusal("studio_invitation_closed", "Only the current Patchbay invitation opens this rehearsal")
        return row

    def _can_backchannel(self, actor):
        previous = self.db.execute(
            "SELECT actor,decision FROM radio_studio_turns ORDER BY id DESC LIMIT 1"
        ).fetchone()
        return bool(previous and previous["decision"] == Decision.SPEAK and previous["actor"] != actor)

    def _listen(self, proposal):
        """Show the editor what listeners would hear in sequence, including across silent notes."""
        previous = self.db.execute(
            "SELECT role,actor,text FROM radio_studio_turns WHERE decision=? ORDER BY id DESC LIMIT 1",
            (Decision.SPEAK,),
        ).fetchone()

        def line(item):
            port = self._ports().get(item["role"])
            return {"actor": item["actor"], "role": item["role"], "label": port.label if port else None,
                    "text": item["text"]}

        return {"last_accepted_speech": line(previous) if previous else None,
                "proposed_speech": line(proposal) if Decision(proposal["decision"]) == Decision.SPEAK else None}

    def cue(self, actor, grant, args):
        row = self._authorize(grant)
        port = self._port(row["role"])
        assignment, proposal = self.editor.current()
        review_role = self.editor.role()
        previous_feedback = editor_request = None
        if assignment == Assignment.REVIEW:
            self.editor.independent(actor, proposal)
            previous_feedback, editor_request = self.editor.review_context(row["topic"], proposal)
        elif assignment == Assignment.REDIRECT:
            editor_request = self.editor.request(row["topic"], proposal["redirect_turn_id"])
            proposal = None
        if proposal is not None:
            target = proposal["next_role"]
            proposal["continuation"] = Continuation.INVITE if target is not None else Continuation.FINISH
            proposal["next_role_label"] = self._port(target).label if target is not None else None
        speech = self.air.config.station.speech.get(actor) if assignment != Assignment.REVIEW else None
        return {
            "task": assignment, "proposal": proposal, "editor_request": editor_request,
            "previous_feedback": previous_feedback, "language": self.air.config.station.language,
            "topic": row["topic"], "role": row["role"], "label": port.label,
            "actor": actor, "can_backchannel": assignment != Assignment.REVIEW and self._can_backchannel(actor),
            "direction": port.direction, "my_speech": speech.directions() if speech else {},
            "handoff": bool(row["handoff"]),
            "next_after_role": None,
            "next_roles": [{"role": name, "label": target.label}
                           for name, target in self._roles(args)
                           if row["handoff"] and name != review_role and target.binding in self.air.wired_outputs
                           and (assignment != Assignment.REVIEW or name != proposal["role"])],
            **self._history(args),
            "listening_order": self._listen(proposal) if assignment == Assignment.REVIEW else None,
        }

    def _check_private(self, row, actor, text, cue=None):
        speech = self.air.config.station.speech.get(actor)
        directions = (self._port(row["role"]).direction, speech.direction if speech else None)
        if _copies_direction(text, directions) or (cue and _copies_direction(cue["text"], directions)):
            raise Refusal(
                "studio_direction",
                "Private direction copied verbatim. This invitation is still open. "
                "Use your own words and the same webhook_event_id.",
            )

    def turn(self, actor, grant, args, mark_effect):
        decision = Decision(require_enum(args["decision"], "decision", set(Decision)))
        continuation = Continuation(require_enum(args.get("continuation"), "continuation", set(Continuation)))
        required = ("webhook_event_id", "decision", "continuation")
        with self.store.transaction():
            row = self._authorize(grant)
            assignment, previous = self.editor.current()
            if assignment == Assignment.REVIEW:
                raise Refusal("studio_review_required", "Review the pending contribution with radio_studio_review")
            review_role = self.editor.role()
            following = None
            if continuation == Continuation.INVITE:
                if not row["handoff"]:
                    raise Refusal("studio_manual", "Only the operator can offer the next turn. Use finish.")
                if "next_role" not in args:
                    raise Refusal("invalid_fields", "Invite requires next_role from the cue. To stop, use finish.")
                following = args["next_role"]
                if review_role is not None and following == review_role:
                    raise Refusal("studio_editor_reserved", "The review role cannot take a speaking turn")
                self._port(following)
                required += ("next_role",)

            text = cue = None
            if decision == Decision.PASS:
                fields(args, required)
            elif decision == Decision.NOTE:
                fields(args, (*required, "text"))
                text = plain(args["text"], 600)
            else:
                fields(args, (*required, "text", "consent"), ("backchannel",))
                if not require_bool(args["consent"], "consent"):
                    raise Refusal("studio_consent", "Speaking requires consent to private rehearsal")
                text = spoken(args["text"], 80)
                if "backchannel" in args:
                    if not self._can_backchannel(actor):
                        raise Refusal("studio_no_overlap", "A reaction needs another speaker's preceding line")
                    raw = fields(args["backchannel"], ("text", "at_ms"))
                    cue = {"text": spoken(raw["text"], 80), "at_ms": require_int(
                        raw["at_ms"], "at_ms", minimum=0, maximum=MAX_WIRE_INT)}

            # Keep the invitation open for the recipient. Production directions
            # may describe a voice, but they are not dialogue or a shared note.
            if text is not None:
                self._check_private(row, actor, text, cue)

            submission = {"role": row["role"], "actor": actor, "decision": decision,
                          "text": text, "backchannel": cue, "next_role": following}
            self._retire(row)
            if review_role is not None:
                candidate = self.editor.submit(submission, previous)
                self._invite(review_role)
                mark_effect()
                return {"invitation_closed": True, "awaiting_review": candidate}
            self._accept(submission)
            mark_effect()
        return {"invitation_closed": True, "decision": decision, "continuation": continuation, "next_role": following}

    def _accept(self, contribution):
        cue = contribution["backchannel"]
        turn = self.db.execute(
            """INSERT INTO radio_studio_turns(role,actor,decision,text,backchannel,next_role)
               VALUES(?,?,?,?,?,?)""",
            (contribution["role"], contribution["actor"], contribution["decision"], contribution["text"],
             json.dumps(cue, ensure_ascii=False) if cue else None, contribution["next_role"]),
        ).lastrowid
        if contribution["next_role"] is not None:
            self._invite(contribution["next_role"])
        return turn

    def review(self, actor, grant, args, mark_effect):
        with self.store.transaction():
            row = self._authorize(grant)
            assignment, proposal = self.editor.current()
            if assignment != Assignment.REVIEW or self.editor.role() != row["role"]:
                raise Refusal("studio_not_review", "Only an active editorial invitation can review a proposal")
            self.editor.independent(actor, proposal)
            review = Review.read(proposal["id"], args)
            self._check_private(row, actor, review.feedback)
            if review.verdict == Verdict.REVISE and Decision(proposal["decision"]) == Decision.PASS:
                raise Refusal("studio_declined", "A pass is final for its author. Approve, redirect or hold.")
            if review.verdict == Verdict.REDIRECT:
                if not row["handoff"] or review.redirect_role in (row["role"], proposal["role"]):
                    raise Refusal("studio_redirect", "Choose an available different role or hold for the operator")
                self._port(review.redirect_role)
                self.editor.request(row["topic"], review.redirect_turn_id)
            self._retire(row)
            turn_id = self._accept(proposal) if review.verdict == Verdict.APPROVE else None
            self.editor.record(actor, proposal["id"], review, turn_id)
            if review.verdict == Verdict.REVISE:
                self._follow_up(proposal["role"])
            elif review.verdict == Verdict.REDIRECT:
                self._follow_up(review.redirect_role)
            mark_effect()
        return {"invitation_closed": True, "proposal_id": proposal["id"], "verdict": review.verdict}
