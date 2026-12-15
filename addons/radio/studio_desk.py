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

if TYPE_CHECKING:
    from air import AirEngine


# This limit travels through the Keeper schema validator and JSON in the browser.
MAX_WIRE_INT = 2**53 - 1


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
    PENDING = "pending"
    RETAINED = "retained"
    FAILED = "failed"
    CHANGED = "changed"


class Operation(StrEnum):
    STATUS = "status"
    START = "start"
    INVITE = "invite"
    STOP = "stop"
    CLEAR = "clear"


class StudioDesk:
    """The current event chooses who may work. The responding Keeper chooses what happens next."""

    def __init__(self, air: AirEngine, installation: str, page_size: int):
        self.air = air
        self.store = air.store
        self.db = self.store.db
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
        return identity(self._wiring(), {
            name: profile.direction for name, profile in self.air.config.station.speech.items() if profile.direction
        })

    def _revision(self, row):
        return identity(row["nonce"], self._wiring(), {name: asdict(port) for name, port in self._ports().items()})

    def _roles(self, args):
        after = slug(args["after_role"], "role cursor") if "after_role" in args else None
        return [(key, port) for key, port in sorted(self._ports().items()) if after is None or key > after]

    def _port(self, name):
        port = self._ports().get(slug(name, "studio role"))
        if self.air.config.last_error or not port or port.binding not in self.air.wired_outputs:
            raise Refusal("studio_output_missing", "Install the configured studio output before inviting this role")
        return port

    def current(self, delivery: str) -> bool:
        row = self._row()
        return bool(row["delivery_id"] == delivery and row["wiring"] == self._invitation_wiring()
                    and not self.air.config.last_error)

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
        if not delivery:
            return None
        signal = self.db.execute("SELECT delivered_at,terminal_error FROM signals WHERE id=?", (delivery,)).fetchone()
        if not self.current(delivery):
            state = Dispatch.CHANGED
        elif not signal or signal["terminal_error"]:
            state = Dispatch.FAILED
        elif signal["delivered_at"] is not None:
            state = Dispatch.RETAINED
        else:
            state = Dispatch.PENDING
        return {"role": row["role"], "delivery_id": delivery, "state": state}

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
        return {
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

    def operate(self, args, mark_effect):
        op = Operation(require_enum(args["action"], "action", set(Operation)))
        if op == Operation.STATUS:
            fields(args, ("action",), ("before", "after_role"))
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
                self.db.execute("UPDATE radio_studio SET handoff=0 WHERE desk=1")
            else:
                if token(args.get("revision")) != self._revision(row):
                    raise Refusal("studio_changed", "Read the current rehearsal before changing it")
                if row["delivery_id"]:
                    raise Refusal("studio_busy", "Stop the current invitation before making changes")
                if op == Operation.CLEAR:
                    fields(args, ("action", "revision"))
                    self.db.execute("DELETE FROM radio_studio_turns")
                    self.db.execute(
                        "UPDATE radio_studio SET nonce=?,studio_id=NULL,topic=NULL,handoff=0 WHERE desk=1",
                        (secrets.token_hex(),),
                    )
                else:
                    required = ("action", "revision", "role")
                    handoff = require_bool(args.get("handoff", False), "handoff")
                    if op == Operation.START:
                        fields(args, (*required, "topic"), ("handoff",))
                        if row["studio_id"]:
                            raise Refusal("studio_busy", "Clear the existing rehearsal before starting another")
                        self.db.execute(
                            "UPDATE radio_studio SET topic=? WHERE desk=1", (spoken(args["topic"], 600),)
                        )
                    else:
                        fields(args, required, ("handoff",))
                        if not row["studio_id"]:
                            raise Refusal("studio_empty", "Start a rehearsal first")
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
        if not row["studio_id"] or row["delivery_id"] or token(ref["revision"]) != self._revision(row):
            raise Refusal("studio_changed", "Read the settled rehearsal before auditioning it")
        turn = self.db.execute(
            "SELECT text,backchannel FROM radio_studio_turns WHERE id=? AND decision=?",
            (require_int(ref["turn_id"], "turn_id", minimum=1, maximum=MAX_WIRE_INT), Decision.SPEAK),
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

    def cue(self, actor, grant, args):
        row = self._authorize(grant)
        port = self._port(row["role"])
        speech = self.air.config.station.speech.get(actor)
        return {
            "topic": row["topic"], "role": row["role"], "label": port.label,
            "actor": actor, "can_backchannel": self._can_backchannel(actor),
            "direction": port.direction, "my_speech": speech.directions() if speech else {},
            "handoff": bool(row["handoff"]),
            "next_after_role": None,
            "next_roles": [{"role": name, "label": target.label}
                           for name, target in self._roles(args)
                           if row["handoff"] and target.binding in self.air.wired_outputs],
            **self._history(args),
        }

    def turn(self, actor, grant, args, mark_effect):
        decision = Decision(require_enum(args["decision"], "decision", set(Decision)))
        continuation = Continuation(require_enum(args.get("continuation"), "continuation", set(Continuation)))
        required = ("webhook_event_id", "decision", "continuation")
        with self.store.transaction():
            row = self._authorize(grant)
            following = None
            if continuation == Continuation.INVITE:
                if not row["handoff"]:
                    raise Refusal("studio_manual", "Only the operator can offer the next turn. Use finish.")
                if "next_role" not in args:
                    raise Refusal("invalid_fields", "Invite requires next_role from the cue. To stop, use finish.")
                following = args["next_role"]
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
                speech = self.air.config.station.speech.get(actor)
                directions = (self._port(row["role"]).direction, speech.direction if speech else None)
                if _copies_direction(text, directions) or (cue and _copies_direction(cue["text"], directions)):
                    raise Refusal(
                        "studio_direction",
                        "Private direction copied verbatim. This invitation is still open. "
                        "Respond to the topic in your own words or pass using the same webhook_event_id.",
                    )

            self._retire(row)
            self.db.execute(
                """INSERT INTO radio_studio_turns(role,actor,decision,text,backchannel,next_role)
                   VALUES(?,?,?,?,?,?)""",
                (row["role"], actor, decision, text, json.dumps(cue, ensure_ascii=False) if cue else None, following),
            )
            if following is not None:
                self._invite(following)
            mark_effect()
        return {"invitation_closed": True, "decision": decision, "continuation": continuation, "next_role": following}
