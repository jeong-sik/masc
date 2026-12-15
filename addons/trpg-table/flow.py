"""What the table does between observations.

An action returns the lines to append, or says why nothing may be written.
The events that belong together are one line of the log, so a round never
waits for a request that was never made, and a write a crash cuts short
leaves nothing of itself behind."""
from __future__ import annotations

from dataclasses import dataclass, replace
import hashlib
import json
from pathlib import Path
import random
from typing import cast

import narrate as n
from asks import ABILITY, INTENT, Choice, decision_ask, operator, operator_ask
from answers import Chose, Response, Skipped, Wrote, answer_of, answered_at
from records import InvalidResult
from rules import DIE, ABILITY_VALUES, Ability, Character, Check, Member, abilities_problem, character, check
from table import OPERATOR_ENDED, PARTY_DOWN, STORY_CONCLUDED, Log, Pending, Table, fold, step
import events as e

SKIPPED = "holds back and does nothing this round"


@dataclass(frozen=True, slots=True)
class Refused:
    reason: str


@dataclass(frozen=True, slots=True)
class Prompts:
    narrate: str


Lines = tuple[e.Event, ...]
Outcome = Lines | Refused


def _digest(*parts: str) -> str:
    return hashlib.sha256("\n".join(parts).encode("utf-8")).hexdigest()


def _detail(result: dict[str, object]) -> str:
    return next((str(result[k]) for k in ("detail", "reason", "cause", "kind") if isinstance(result.get(k), str)), "")


def _unkeepable(lines: Lines) -> str | None:
    """Why the log cannot keep these lines, or None. The log writes a line as
    UTF-8 and refuses one it cannot encode, so that is read here first and the
    answer goes the way a refusal goes instead of failing on every delivery."""
    for event in lines:
        try:
            json.dumps(e.event_to_json(event), ensure_ascii=False, allow_nan=False).encode("utf-8")
        except (UnicodeEncodeError, ValueError):
            return f"{type(event).__name__} holds text UTF-8 cannot encode"
    return None


def declaration(words: Response, choice: Response) -> tuple[str, Ability] | str:
    """What the operator's seat declares from its two answers: the intent and
    the ability, or why it holds back. A seat declares only with what to do in
    words and one ability of the table."""
    said = words.text.strip() if isinstance(words, Wrote) else ""
    if not isinstance(choice, Chose) or len(choice.choice_ids) != 1 \
            or choice.choice_ids[0] not in ABILITY_VALUES:
        return f"{SKIPPED}: the answer named no ability of the table" if said else SKIPPED
    return (said, Ability(choice.choice_ids[0])) if said \
        else f"{SKIPPED}: the answer named an ability but not what to do"


class Flow:
    def __init__(self, log: Log, prompts: Prompts, fits: n.Fits):
        self.log = log
        self.prompts = prompts
        self.fits = fits

    def table(self) -> Table | None:
        """The table now. A log that cannot be read is an error, not an empty table."""
        return fold(self.log.read())

    def read_events(self) -> list[e.Event]:
        """The log's events as they were written, in order."""
        return self.log.read()

    def log_path(self) -> Path:
        return self.log.path

    # -- actions ------------------------------------------------------------

    def open(self, request_id: str, premise: str, language: str, party: tuple[Member, ...], now: float) -> Outcome:
        if self.log.read():
            return Refused("a campaign is already open at this table")
        seats = [member.seat for member in party]
        if not seats:
            return Refused("a party has at least one seat")
        if len(set(seats)) != len(seats):
            return Refused("two party members share a seat")
        if sum(1 for member in party if member.operator) > 1:
            return Refused("the operator takes one seat at most")
        for member in party:
            if not member.seat.strip() or not member.name.strip():
                return Refused("each party member has a seat and a name")
            problem = abilities_problem(member.abilities)
            if problem is not None:
                return Refused(f"{member.seat}: {problem}")
        if not premise.strip():
            return Refused("a campaign opens with a premise")
        if not language.strip():
            return Refused("a campaign opens in a language")
        campaign_id = "c-" + _digest(request_id)[:16]
        characters = tuple(character(m.seat, m.name.strip(), m.operator, m.abilities) for m in party)
        opened = e.CampaignOpened(campaign_id, premise.strip(), language, int(_digest("seed", request_id)[:12], 16),
                                  characters, now)
        return (opened, *self.advance((opened,), 1, now))

    def declare(self, seat: str, intent: str, ability: Ability, now: float) -> Outcome:
        table = self.table()
        if table is None:
            return Refused("no campaign is open at this table")
        if table.ended is not None:
            return Refused(f"the campaign ended: {table.ended}")
        if table.scene is None:
            return Refused("no scene has been narrated yet")
        member = table.member(seat)
        if member is None:
            return Refused(f"{seat} is not at the table")
        if member.operator:
            return Refused("the operator's seat declares by answering its question")
        if member.down:
            return Refused(f"{seat} is down and cannot act")
        if seat in table.declared_seats():
            return Refused(f"{seat} already declared this round")
        if not intent.strip():
            return Refused("a declaration says what the character sets out to do")
        declared = e.Declared(table.round_no, seat, intent.strip(), ability,
                              self.roll(table, member, ability, table.scene.dc), now)
        return self.after((declared,), declared, now)

    def roll(self, table: Table, member: Character, ability: Ability, dc: int) -> Check:
        """The same campaign, round and seat always rolls the same die."""
        die = random.Random(f"{table.seed}:{table.round_no}:{member.seat}").randrange(1, DIE + 1)
        return check(die, member.abilities.score(ability), dc)

    # -- what the worker waits for ------------------------------------------

    def listing(self) -> tuple[dict[str, object], ...]:
        """The narration first, then the open asks. An ask waits on the
        operator with no end, so nothing is listed behind one."""
        table = self.table()
        if table is None or table.ended is not None:
            return ()
        out: list[dict[str, object]] = []
        if table.pending is not None:
            out.append(n.request(table, self.prompts.narrate, self.fits))
        if table.stall is not None and table.decision is not None:
            out.append(decision_ask(table))
        if table.operator_ask is not None and table.scene is not None:
            out.append(operator_ask(table, table.operator_ask))
        return tuple(out)

    def deliver(self, request_id: str, result: object, now: float) -> bool:
        """Consumes one delivered result. False when no request of the current
        listing has that id, as for a superseded one."""
        if not isinstance(result, dict):
            raise InvalidResult("a result must be an object with a status")
        delivered = cast(dict[str, object], result)
        if not isinstance(delivered.get("status"), str):
            raise InvalidResult("a result must be an object with a status")
        table = self.table()
        if table is None:
            return False
        listed = next((r for r in self.listing() if r["request_id"] == request_id), None)
        if listed is None:
            return False
        if listed["kind"] == "exact_output":
            lines = self.narrated(table, delivered, now)
        elif table.decision is not None and request_id == table.decision.ask_id:
            lines = self.decided(table, delivered, now)
        else:
            lines = self.operator_declared(table, delivered, now)
        problem = _unkeepable(lines)
        if problem is not None:
            # Text the log cannot keep is never written. The table goes on by
            # the same roads a refusal or a held-back seat take.
            lines = self.without(table, listed["kind"], request_id, problem, now)
        self.log.append(list(lines))
        return True

    def without(self, table: Table, kind: object, request_id: str, problem: str, now: float) -> Lines:
        """The lines for an answer the log cannot keep."""
        if kind == "exact_output":
            if table.pending is None:
                raise InvalidResult("the table waits for no narration")
            return (e.NarrationRefused(request_id, table.pending.round_no,
                                       f"the answer holds text the log cannot keep: {problem}", now),
                    e.DecisionAsked(f"decision-{request_id}", request_id, now))
        if table.decision is not None and request_id == table.decision.ask_id:
            return (e.DecisionAnswered(request_id, False, {"status": "unkeepable"}, now),
                    e.Ended(f"the operator's answer could not be kept: {problem}", now))
        return self.operator_declared(table, {"status": "unkeepable", "detail": problem}, now)

    # -- the writes behind deliver ------------------------------------------

    def narrated(self, table: Table, result: dict[str, object], now: float) -> Lines:
        """A scene, with the operator's question or the campaign's end; or the
        refusal, with the operator's decision."""
        if table.pending is None:
            raise InvalidResult("the table waits for no narration")
        request_id, target = table.pending.request_id, table.pending.round_no
        if result["status"] == "answered":
            draft = n.draft_of(result.get("output"), table)
            if isinstance(draft, n.Draft):
                scene = e.SceneNarrated(target, draft.narration, draft.situation, draft.dc, draft.prompt,
                                        draft.effects, draft.ended, now)
                if draft.ended:
                    return (scene, e.Ended(STORY_CONCLUDED, now))
                after = step(table, scene)
                if all(c.down for c in after.characters):
                    return (scene, e.Ended(PARTY_DOWN, now))
                ask = f"ask-{table.campaign_id}-{target}"
                return (scene, e.OperatorAsked(ask, target, now)) if operator(after) is not None else (scene,)
            reason = draft
        else:
            detail = _detail(result)
            reason = f"the host answered {result['status']}" + (f": {detail}" if detail else "")
        return (e.NarrationRefused(request_id, target, reason, now),
                e.DecisionAsked(f"decision-{request_id}", request_id, now))

    def decided(self, table: Table, result: dict[str, object], now: float) -> Lines:
        """The operator asks again, or ends the table where it stalled. A
        decision the host could not bring ends the table, and the log says how."""
        decision, stall = table.decision, table.stall
        if decision is None or stall is None:
            raise InvalidResult("no decision is asked")
        if result["status"] != "answered":
            detail = _detail(result)
            reason = f"the decision ended as {result['status']}" + (f": {detail}" if detail else "")
            return (e.DecisionAnswered(decision.ask_id, False, {"status": result["status"]}, now),
                    e.Ended(reason, now))
        responder, at = answered_at(result)
        match answer_of(result, decision.ask_id + "-choice"):
            case Chose((Choice.RETRY,)):
                return (e.DecisionAnswered(decision.ask_id, True, responder, at),
                        *self.advance((), stall.round_no, now))
            case Chose((Choice.END,)) | Skipped():
                return (e.DecisionAnswered(decision.ask_id, False, responder, at), e.Ended(OPERATOR_ENDED, now))
            case other:
                raise InvalidResult(f"the decision is answered with {Choice.RETRY} or {Choice.END}, not {other!r}")

    def operator_declared(self, table: Table, result: dict[str, object], now: float) -> Lines:
        """The operator's seat declares in words and an ability, or holds back.
        A seat that holds back carries the reason in its declaration, so
        nothing the operator answered is dropped without a word in the log."""
        ask, member, scene = table.operator_ask, operator(table), table.scene
        if ask is None or member is None or scene is None:
            raise InvalidResult("the operator's seat is asked nothing")
        intent, ability, roll = SKIPPED, None, None
        if result["status"] != "answered":
            responder, at = {"status": result["status"]}, now
            detail = _detail(result)
            intent = f"{SKIPPED} ({result['status']}" + (f": {detail}" if detail else "") + ")"
        else:
            responder, at = answered_at(result)
            answered = declaration(answer_of(result, ask.ask_id + INTENT), answer_of(result, ask.ask_id + ABILITY))
            if isinstance(answered, tuple):
                intent, ability = answered
                roll = self.roll(table, member, ability, scene.dc)
            else:
                intent = answered
        declared = e.Declared(table.round_no, member.seat, intent, ability, roll, at)
        return self.after((e.OperatorAnswered(ask.ask_id, roll is None, responder, at), declared), declared, now)

    # -- the line after a declaration ---------------------------------------

    def after(self, lines: Lines, declared: e.Declared, now: float) -> Lines:
        """Once every seat that can act has declared, the next narration is asked for."""
        table = self.table()
        if table is None:
            raise InvalidResult("the log cannot be read")
        complete = step(table, declared).complete()
        return (*lines, *self.advance(lines, table.round_no + 1, now)) if complete else lines

    def advance(self, lines: Lines, target: int, now: float) -> Lines:
        """Ask for the scene of round [target], or end the campaign when even
        the shortest request does not fit the frame."""
        table = fold((*self.log.read(), *lines))
        if table is None:
            raise InvalidResult("the log cannot be read")
        request_id = f"narrate-{table.campaign_id}-{target}-{table.refusals + 1}"
        candidate = replace(table, pending=Pending(request_id, target))
        if self.fits(n.request(candidate, self.prompts.narrate, self.fits)):
            return (e.NarrationRequested(request_id, target, now),)
        return (e.Ended("the narration request does not fit the frame", now),)
