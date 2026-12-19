"""The table as it stands, folded from its log, and the log itself.

Nothing here reads a row or asks a model. The table is a function of the
log: the same lines give the same table after a restart."""
from __future__ import annotations

from dataclasses import dataclass, replace
from pathlib import Path
from typing import Protocol, Sequence, assert_never, cast

from records import Log as AppendOnlyLog
from records import LogError

from endings import Ending, Then, said
from events import (CampaignOpened, DecisionAnswered, DecisionAsked, DecisionWritten, Declared, Ended, Event,
                    NarrationRefused, NarrationRequested, OperatorAnswered, OperatorAsked, RoundClosed, SceneNarrated,
                    SeatJoined, Step, ThenSet, step_of_json, step_to_json)
from rules import Abilities, Character, Check, Ruleset, abilities_problem, character, dice_problem, max_hp

FOLDER = "trpg-table"


@dataclass(frozen=True, slots=True)
class Scene:
    round_no: int
    narration: str
    situation: str
    dc: int
    prompt: str
    at: float


@dataclass(frozen=True, slots=True)
class Declaration:
    round_no: int
    seat: str
    intent: str
    ability: str | None
    roll: Check | None
    at: float


@dataclass(frozen=True, slots=True)
class Pending:
    """The narration the worker asked the host for and has no answer to."""

    request_id: str
    round_no: int
    # An operator can sit while the host is still narrating this party.
    party: tuple[Character, ...]


@dataclass(frozen=True, slots=True)
class Stall:
    """A scene that was asked for and has not come: why the last answer was
    none, and what the operator last wrote about it."""

    request_id: str
    round_no: int
    reason: str
    words: str | None


@dataclass(frozen=True, slots=True)
class OperatorAsk:
    ask_id: str
    round_no: int


@dataclass(frozen=True, slots=True)
class Decision:
    """The operator's choice between asking again and ending a stalled table."""

    ask_id: str
    request_id: str


@dataclass(frozen=True, slots=True)
class Table:
    campaign_id: str
    premise: str
    goal: str
    then: Then
    language: str
    seed: int
    ruleset: Ruleset
    theme: str
    characters: tuple[Character, ...]
    scenes: tuple[Scene, ...]
    declarations: tuple[Declaration, ...]
    pending: Pending | None
    # Refusals of the scene asked for now: the next scene starts again from 0.
    refusals: int
    # Over the whole campaign, for its tally.
    rounds_closed: int
    narrations_refused: int
    stall: Stall | None
    decision: Decision | None
    operator_ask: OperatorAsk | None
    ended: Ending | None
    opened_at: float
    at: float
    closed: bool
    resolving: bool

    @property
    def scene(self) -> Scene | None:
        return self.scenes[-1] if self.scenes else None

    @property
    def round_no(self) -> int:
        """The round whose declarations are waited for; 0 before the first scene."""
        return 0 if self.scene is None else self.scene.round_no

    def member(self, seat: str) -> Character | None:
        return next((c for c in self.characters if c.seat == seat), None)

    def max_hp_of(self, member: Character) -> int:
        return max_hp(self.ruleset, member.abilities)

    def scene_of(self, round_no: int) -> Scene | None:
        return next((s for s in self.scenes if s.round_no == round_no), None)

    def declared_seats(self) -> frozenset[str]:
        return frozenset(d.seat for d in self.declarations if d.round_no == self.round_no)

    def expected_seats(self) -> tuple[str, ...]:
        """Every seat that can still act: a character at zero hit points cannot."""
        return tuple(c.seat for c in self.characters if not c.down)

    def operator(self) -> Character | None:
        """The operator's seat while it can still act. A table has one at most."""
        return next((c for c in self.characters if c.operator and not c.down), None)

    def undeclared(self) -> tuple[str, ...]:
        """The seats that can still act and have not declared this round, by name."""
        return tuple(sorted(set(self.expected_seats()) - self.declared_seats()))

    def waiting_for(self) -> tuple[str, ...]:
        """The seats the round waits for. Before the first scene and after the
        campaign ended no round is played, and it waits for none."""
        return () if self.ended is not None or self.scene is None else self.undeclared()

    def complete(self) -> bool:
        """True when the table was opened with its party and every seat that
        can act has declared this round. A table opened with nobody never
        completes a round on its own: it cannot know who is still on the way."""
        return self.closed and self.scene is not None and not self.undeclared()

    def closing(self) -> bool:
        """True when the round was closed and nothing is owed before the next
        scene: the operator's seat has declared, holds no seat, or is down."""
        operator = self.operator()
        return self.resolving and self.scene is not None and (
            operator is None or operator.seat in self.declared_seats())


def step(table: Table, event: Event) -> Table:
    if table.ended is not None:
        # An ended campaign keeps its one ending: nothing is written after it.
        raise LogError(f"campaign {table.campaign_id} ended as {said(table.ended)}: no line follows its end")
    match event:
        case CampaignOpened():
            raise LogError("a campaign is opened once, as the first line of the log")
        case NarrationRequested():
            # The refusal stands until a scene is narrated: the model is told
            # what was wrong with its last answer.
            return replace(table, pending=Pending(event.request_id, event.round_no, table.characters), at=event.at)
        case SceneNarrated():
            characters = table.characters
            for effect in event.effects:
                characters = tuple(c.affected(effect, table.max_hp_of(c)) if c.seat == effect.seat else c
                                   for c in characters)
            return replace(table, characters=characters,
                           scenes=(*table.scenes, Scene(event.round_no, event.narration, event.situation,
                                                        event.dc, event.prompt, event.at)),
                           pending=None, refusals=0, stall=None, resolving=False, at=event.at)
        case NarrationRefused():
            # The operator's words stand until the scene is narrated, as the refusal does.
            words = None if table.stall is None else table.stall.words
            return replace(table, pending=None, refusals=table.refusals + 1,
                           narrations_refused=table.narrations_refused + 1, stall=Stall(event.request_id, event.round_no, event.reason, words), at=event.at)
        case DecisionAsked():
            return replace(table, decision=Decision(event.ask_id, event.request_id), at=event.at)
        case DecisionAnswered():
            return replace(table, decision=None, at=event.answered_at)
        case DecisionWritten():
            if table.stall is None:
                raise LogError("the operator wrote about a narration that was not refused")
            return replace(table, decision=None, stall=replace(table.stall, words=event.words), at=event.answered_at)
        case Declared():
            if event.ability is not None and table.ruleset.ability(event.ability) is None:
                raise LogError(f"{event.seat} declared with {event.ability}, which {table.ruleset.name} does not score")
            problem = None if event.roll is None else dice_problem(table.ruleset, event.roll)
            if problem is not None:
                raise LogError(f"{event.seat} declared with a roll that does not fit: {problem}")
            return replace(table, declarations=(*table.declarations, Declaration(
                event.round_no, event.seat, event.intent, event.ability, event.roll, event.at)), at=event.at)
        case OperatorAsked():
            return replace(table, operator_ask=OperatorAsk(event.ask_id, event.round_no), at=event.at)
        case OperatorAnswered():
            return replace(table, operator_ask=None, at=event.answered_at)
        case RoundClosed():
            return replace(table, resolving=True, rounds_closed=table.rounds_closed + 1, at=event.at)
        case SeatJoined():
            scored(table.ruleset, event.seat, event.abilities)
            return replace(table, characters=(*table.characters, character(
                table.ruleset, event.seat, event.name, event.operator, event.abilities)), at=event.at)
        case ThenSet():
            return replace(table, then=event.then, at=event.at)
        case Ended():
            return replace(table, ended=event.ending, pending=None, stall=None, decision=None, operator_ask=None,
                           resolving=False, at=event.at)
        case _:
            assert_never(event)


def scored(ruleset: Ruleset, seat: str, abilities: Abilities) -> None:
    """A seat in the log sat down with a score for each ability of the
    ruleset, in its range. Any other seat is an error: the table could neither
    roll for it nor say its hit points."""
    problem = abilities_problem(ruleset, abilities)
    if problem is not None:
        raise LogError(f"{seat}: {problem}")


def opened(first: Event) -> Table:
    """The table the first event of a log opens. A log that does not open a
    campaign is not this package's log."""
    if not isinstance(first, CampaignOpened):
        raise LogError("the first line of the log does not open a campaign")
    # A campaign opened with a character, the operator's included, was opened
    # with its whole party; one opened with nobody waits for seats to declare.
    closed = bool(first.characters)
    table = Table(campaign_id=first.campaign_id, premise=first.premise, goal=first.goal, then=first.then,
                  language=first.language, seed=first.seed,
                  ruleset=first.ruleset, theme=first.theme, characters=first.characters, scenes=(), declarations=(),
                  pending=None, refusals=0, rounds_closed=0, narrations_refused=0, stall=None, decision=None,
                  operator_ask=None, ended=None, opened_at=first.at, at=first.at, closed=closed, resolving=False)
    for member in first.characters:
        scored(table.ruleset, member.seat, member.abilities)
    return table


def fold(events: Sequence[Event]) -> Table | None:
    """The table a log names. No lines is no campaign yet."""
    if not events:
        return None
    table = opened(events[0])
    for event in events[1:]:
        table = step(table, event)
    return table


def advance(table: Table | None, line: Step) -> Table:
    """The table after one more line of its log. Before the first line there is
    no table, and that line opens it. A line holds one event at least."""
    current, rest = (opened(line[0]), line[1:]) if table is None else (table, line)
    for event in rest:
        current = step(current, event)
    return current


class EventSource(Protocol):
    """What the table needs of its log: the lines so far, and more lines."""

    def read(self) -> list[Step]: ...

    def append(self, steps: list[Step]) -> None: ...


class Log:
    """The log of one campaign at `<folder>/log.jsonl`, as the shared log base
    writes it: synced lines, a line without its end cut off at the next write.
    campaigns.Campaigns names the folder.

    One line holds every event of one write. A write that a crash cuts short
    leaves a line without its end, which is not read, so the events that
    belong together are all there or none is."""

    def __init__(self, folder: Path):
        self.path = folder / "log.jsonl"
        self._log = cast(EventSource, AppendOnlyLog(folder, step_to_json, step_of_json))

    def read(self) -> list[Event]:
        return [event for step in self._log.read() for event in step]

    def lines(self) -> list[Step]:
        """The writes so far, each with its events."""
        return self._log.read()

    def append(self, events: Sequence[Event]) -> None:
        if events:
            self._log.append([tuple(events)])
