"""The table as it stands, folded from its log, and the log itself.

Nothing here reads a row or asks a model. The table is a function of the
log: the same lines give the same table after a restart."""
from __future__ import annotations

from dataclasses import dataclass, replace
from pathlib import Path
from typing import Protocol, Sequence, assert_never, cast

from records import Log as AppendOnlyLog
from records import LogError

from endings import Ending, RoundEnding, Then, ending_problem, said
from designs import ProposalId
from events import (CampaignOpened, Chose, DecisionAnswered, DecisionAsked, DecisionWritten, Declared, DesignApplied,
                    Ended, Epilogue, Event, HeldBack, NarrationRefused, NarrationRequested, OperatorAnswered, OperatorAsked, Option,
                    PictureDrawn, PictureRefused, PictureRequested, PicturesChosen, RoundClosed, SceneNarrated,
                    SeatJoined, Step, Taken, ThenSet, step_of_json, step_to_json)
from rounds import Offer, Rolled, danger_rise, decided, fair, finder, goal_rise, hp_after, wounds
from rounds import HeldBack as Held
from rounds import Taken as Counted
from rules import Abilities, Character, Check, Ruleset, abilities_problem, character, dice_problem, max_hp
from scenes import BOUNDS

FOLDER = "trpg-table"


@dataclass(frozen=True, slots=True)
class Scene:
    round_no: int
    narration: str
    situation: str
    options: tuple[Option, ...]
    at: float


@dataclass(frozen=True, slots=True)
class Declaration:
    round_no: int
    seat: str
    intent: str
    taken: Taken
    at: float

    @property
    def roll(self) -> Check | None:
        """The dice the seat rolled, or None when it held back."""
        match self.taken:
            case Chose(_, roll):
                return roll
            case HeldBack():
                return None
            case _:
                assert_never(self.taken)


@dataclass(frozen=True, slots=True)
class Result:
    """What round `round_no` came to: how far each track rose, the hit points
    each seat lost, and who found which item, in the order of the scene's
    choices."""

    round_no: int
    goal: int
    danger: int
    lost: tuple[tuple[str, int], ...]
    found: tuple[tuple[str, str], ...]


@dataclass(frozen=True, slots=True)
class Told:
    """How the campaign ended, as the narrator told it."""

    round_no: int
    narration: str
    epilogue: str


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
class PictureAsk:
    """A picture asked of the host and not yet drawn or refused."""

    request_id: str
    round_no: int
    asked_at: float


@dataclass(frozen=True, slots=True)
class PictureRefusal:
    """The latest picture refused for this campaign, and why."""

    round_no: int
    reason: str
    at: float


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
    # The two tracks, the last round whose result is counted, what each counted round came to, the end
    # the tracks or the party decided, and the story of that end.
    goal_track: int
    danger_track: int
    settled: int
    results: tuple[Result, ...]
    decided: RoundEnding | None
    told: Told | None
    # The proposal the campaign opened from, if it opened from one.
    design: ProposalId | None
    # Whether the campaign draws its scenes, the pictures asked and still open, oldest first,
    # the last round a picture was asked for, and the latest refused picture if any.
    pictures: bool
    drawing: tuple[PictureAsk, ...]
    pictured: int
    last_refused: PictureRefusal | None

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
        """The seats the round waits for. Before the first scene, once the end
        is decided and after the campaign ended no round is played, and it
        waits for none."""
        return () if self.ended is not None or self.decided is not None or self.scene is None else self.undeclared()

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
    if table.ended is not None and not isinstance(event, PictureDrawn | PictureRefused):
        # An ended campaign keeps its one ending: only the pictures of its scenes follow it.
        raise LogError(f"campaign {table.campaign_id} ended as {said(table.ended)}: no line follows its end")
    match event:
        case CampaignOpened():
            raise LogError("a campaign is opened once, as the first line of the log")
        case DesignApplied():
            raise LogError("a design is applied once, as the second event of the log's first line")
        case PicturesChosen():
            raise LogError("pictures are chosen once, with the open, after the campaign and its design")
        case PictureRequested():
            return asked_picture(table, event)
        case PictureDrawn():
            # Any open picture may be answered: one refused on the spot is answered in the write that
            # asks it, while older ones are still being drawn.
            left = tuple(ask for ask in table.drawing
                         if (ask.request_id, ask.round_no) != (event.request_id, event.round_no))
            if len(left) == len(table.drawing):
                raise LogError(f"{event.request_id} of round {event.round_no} answers no open picture")
            # A picture plays nothing, so it leaves the time of the last play: an ended campaign keeps the
            # time it ended at (tally.py), however late its last picture comes.
            return replace(table, drawing=left)
        case PictureRefused():
            left = tuple(ask for ask in table.drawing
                         if (ask.request_id, ask.round_no) != (event.request_id, event.round_no))
            if len(left) == len(table.drawing):
                raise LogError(f"{event.request_id} of round {event.round_no} answers no open picture")
            return replace(table, drawing=left, last_refused=PictureRefusal(event.round_no, event.reason, event.at))
        case NarrationRequested():
            # The first ask for the scene after a round counts what the round came to. The refusal
            # stands until a scene is narrated: the model is told what was wrong with its last answer.
            counted = settled(table) if due(table, event.round_no) else table
            return replace(counted, pending=Pending(event.request_id, event.round_no, counted.characters),
                           at=event.at)
        case SceneNarrated():
            if table.decided is not None:
                raise LogError(f"the end of campaign {table.campaign_id} is decided: no scene follows it")
            if event.round_no != table.round_no + 1:
                raise LogError(f"scene {event.round_no} follows round {table.round_no}")
            problem = scene_problem(table.ruleset, event.options)
            if problem is not None:
                raise LogError(f"scene {event.round_no}: {problem}")
            return replace(table, scenes=(*table.scenes, Scene(event.round_no, event.narration, event.situation,
                                                               event.options, event.at)),
                           pending=None, refusals=0, stall=None, resolving=False, at=event.at)
        case Epilogue():
            if table.decided is None:
                raise LogError("an epilogue tells an end the tracks or the party decided, and none is")
            if table.told is not None:
                raise LogError(f"the end of campaign {table.campaign_id} is told once")
            if event.round_no != table.round_no + 1:
                raise LogError(f"the epilogue of round {event.round_no} follows round {table.round_no}")
            return replace(table, told=Told(event.round_no, event.narration, event.epilogue), pending=None,
                           stall=None, at=event.at)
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
            problem = declared_problem(table, event)
            if problem is not None:
                raise LogError(f"{event.seat} declared in round {event.round_no}: {problem}")
            return replace(table, declarations=(*table.declarations, Declaration(
                event.round_no, event.seat, event.intent, event.taken, event.at)), at=event.at)
        case OperatorAsked():
            return replace(table, operator_ask=OperatorAsk(event.ask_id, event.round_no), at=event.at)
        case OperatorAnswered():
            return replace(table, operator_ask=None, at=event.answered_at)
        case RoundClosed():
            if table.decided is not None:
                raise LogError(f"the end of campaign {table.campaign_id} is decided: no round closes after it")
            return replace(table, resolving=True, rounds_closed=table.rounds_closed + 1, at=event.at)
        case SeatJoined():
            if table.decided is not None:
                raise LogError(f"the end of campaign {table.campaign_id} is decided: nobody sits after it")
            scored(table.ruleset, event.seat, event.abilities)
            return replace(table, characters=(*table.characters, character(
                table.ruleset, event.seat, event.name, event.operator, event.abilities)), at=event.at)
        case ThenSet():
            return replace(table, then=event.then, at=event.at)
        case Ended():
            problem = ending_problem(table.decided, event.ending)
            if problem is not None:
                raise LogError(f"campaign {table.campaign_id} {problem}")
            return replace(table, ended=event.ending, pending=None, stall=None, decision=None, operator_ask=None,
                           resolving=False, at=event.at)
        case _:
            assert_never(event)


def scene_problem(ruleset: Ruleset, options: tuple[Option, ...]) -> str | None:
    """Why [options] are not choices a scene of [ruleset] offers, or None:
    the one check of a scene, as the model writes it and as the log holds it.
    A scene offers BOUNDS.options choices that roll two abilities at least,
    no two of them the same stake, each within the ruleset's ranges."""
    if not BOUNDS.options.holds(len(options)):
        return f"options is an array of {BOUNDS.options} choices"
    if len({option.ability for option in options}) < 2:
        return "the choices roll two abilities at least"
    stakes = [(option.ability, option.dc, option.gain, option.hp_delta, option.danger, option.item)
              for option in options]
    if len(set(stakes)) < len(stakes):
        return "no two choices hold the same ability, numbers and item"
    offers = tuple(Offer(option.gain, option.danger, option.hp_delta) for option in options)
    if not fair(ruleset, offers, ()):
        return f"a choice's gain, danger or hit point change lies outside {ruleset.name}'s ranges"
    for option in options:
        if ruleset.ability(option.ability) is None:
            return f"a choice rolls {option.ability}, which {ruleset.name} does not score"
        if not ruleset.dc.holds(option.dc):
            return f"a choice's difficulty {option.dc} lies outside {ruleset.dc}"
    return None


def declared_problem(table: Table, event: Declared) -> str | None:
    """Why [event] is not a declaration this table takes, or None: one for
    each seat at the table that can act, in the round its scene asks, on one
    of that scene's choices and rolled at the choice's difficulty. Only the
    operator's seat holds back."""
    if table.decided is not None:
        return "the end of the campaign is decided"
    if table.scene is None or event.round_no != table.round_no:
        return f"the table is at round {table.round_no}"
    member = table.member(event.seat)
    if member is None:
        return "the seat is not at the table"
    if member.down:
        return "the seat is down"
    if event.seat in table.declared_seats():
        return "the seat already declared"
    match event.taken:
        case Chose(option, roll):
            if not 1 <= option <= len(table.scene.options):
                return f"scene {table.round_no} offers no choice {option}"
            if roll.dc != table.scene.options[option - 1].dc:
                return f"the roll's difficulty {roll.dc} is not choice {option}'s"
            problem = dice_problem(table.ruleset, roll)
            return None if problem is None else f"the roll does not fit: {problem}"
        case HeldBack():
            return None if member.operator else "only the operator's seat holds back"
        case _:
            assert_never(event.taken)


def due(table: Table, round_no: int) -> bool:
    """Whether asking for scene [round_no] counts the round before it: the
    first ask after the round's scene, and never twice."""
    return table.scene is not None and round_no == table.round_no + 1 and table.settled < table.round_no


def counted(declaration: Declaration) -> Counted:
    match declaration.taken:
        case Chose(option, roll):
            return Rolled(declaration.seat, option - 1, roll.success)
        case HeldBack():
            return Held(declaration.seat)
        case _:
            assert_never(declaration.taken)


def settled(table: Table) -> Table:
    """The table once what its last round came to is counted (rounds.py):
    the hit points and items of each seat, the two tracks, and the end they
    decide, if any."""
    scene = table.scene
    if scene is None:
        raise ValueError("no round is played before the first scene")
    offers = tuple(Offer(option.gain, option.danger, option.hp_delta) for option in scene.options)
    taken = tuple(counted(d) for d in table.declarations if d.round_no == scene.round_no)
    found = tuple((seat, option.item) for pick, option in enumerate(scene.options)
                  if option.item is not None and (seat := finder(pick, taken)) is not None)
    lost: list[tuple[str, int]] = []
    characters: list[Character] = []
    for member in table.characters:
        hp = hp_after(member.hp, table.max_hp_of(member), wounds(offers, member.seat, taken))
        if hp != member.hp:
            lost.append((member.seat, member.hp - hp))
        items = tuple(item for seat, item in found if seat == member.seat)
        characters.append(replace(member, hp=hp, items=(*member.items, *items)))
    goal = table.goal_track + goal_rise(offers, taken)
    danger = table.danger_track + danger_rise(table.ruleset.tracks, offers, taken)
    standing = tuple(not member.down for member in characters)
    result = Result(scene.round_no, goal - table.goal_track, danger - table.danger_track, tuple(lost), found)
    return replace(table, characters=tuple(characters), goal_track=goal, danger_track=danger,
                   settled=scene.round_no, results=(*table.results, result),
                   decided=decided(table.ruleset.tracks, standing, goal, danger))


def scored(ruleset: Ruleset, seat: str, abilities: Abilities) -> None:
    """A seat in the log sat down with a score for each ability of the
    ruleset, in its range. Any other seat is an error: the table could neither
    roll for it nor say its hit points."""
    problem = abilities_problem(ruleset, abilities)
    if problem is not None:
        raise LogError(f"{seat}: {problem}")


def asked_picture(table: Table, event: PictureRequested) -> Table:
    """The table once the picture of round [event.round_no] is asked: of the
    scene just told, or of the epilogue, once a round, in a campaign that
    draws."""
    if not table.pictures:
        raise LogError(f"campaign {table.campaign_id} draws no pictures")
    told = table.told is not None and table.told.round_no == event.round_no
    if not told and (table.scene is None or table.scene.round_no != event.round_no):
        raise LogError(f"a picture of round {event.round_no} is asked with that round's scene, which was not just told")
    if event.round_no <= table.pictured:
        raise LogError(f"the picture of round {event.round_no} was asked already")
    return replace(table, drawing=(*table.drawing, PictureAsk(event.request_id, event.round_no, event.at)),
                   pictured=event.round_no, at=event.at)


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
                  operator_ask=None, ended=None, opened_at=first.at, at=first.at, closed=closed, resolving=False,
                  goal_track=0, danger_track=0, settled=0, results=(), decided=None, told=None, design=None,
                  pictures=False, drawing=(), pictured=0, last_refused=None)
    for member in first.characters:
        scored(table.ruleset, member.seat, member.abilities)
    return table


def opening(events: Sequence[Event]) -> tuple[Table, Sequence[Event]]:
    """The table the first events of a log open, and the events after them:
    the campaign opened, the design it opened from if the next event names
    one, and its pictures if the event after that chooses them. step refuses
    a design or pictures anywhere else."""
    table, rest = opened(events[0]), events[1:]
    if rest and isinstance(rest[0], DesignApplied):
        table, rest = replace(table, design=rest[0].proposal), rest[1:]
    if rest and isinstance(rest[0], PicturesChosen):
        table, rest = replace(table, pictures=True), rest[1:]
    return table, rest


def fold(lines: Sequence[Step]) -> Table | None:
    """The table a log's lines name, read line by line as the worker reads
    them. No lines is no campaign yet."""
    table: Table | None = None
    for line in lines:
        table = advance(table, line)
    return table


def advance(table: Table | None, line: Step) -> Table:
    """The table after one more line of its log. Before the first line there is
    no table, and that line opens it. A line holds one event at least."""
    current, rest = opening(line) if table is None else (table, line)
    for event in rest:
        current = step(current, event)
    # The write that tells the end ends the campaign: no line waits after an epilogue.
    if current.told is not None and current.ended is None:
        raise LogError(f"the end of campaign {current.campaign_id} is told and not written")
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
