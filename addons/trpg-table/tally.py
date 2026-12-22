"""What one campaign comes to, read from the table its log folds to
(campaign RFC §4.1).

A tally is never stored: the same log always folds to the same tally. A
campaign still being played has no result, score or end; the time it opened
stands in for how long it took, and nothing is counted from the clock now.
The score and the next-campaign decision are campaigns.py's, which the
comparison test holds to the proved model."""
from __future__ import annotations

from dataclasses import dataclass
from campaigns import opens_next, score
from designs import ProposalId
from endings import Ending, Then, ending_to_json
from rules import Said
from table import Table

# How many campaigns trpg_table and the campaigns rows show, the last first.
# The rows of one observation stay the same size however many campaigns were played.
SHOWN = 5


@dataclass(frozen=True, slots=True)
class Seat:
    """One character at the end, or as it stands: what it declared, rolled
    and succeeded at."""

    seat: str
    name: str
    operator: bool
    hp: int
    down: bool
    declared: int
    rolled: int
    succeeded: int


@dataclass(frozen=True, slots=True)
class Track:
    """How far a track has risen, and its length."""

    value: int
    length: int


def tracks_of(table: Table) -> tuple[Track, Track]:
    """The goal track and the danger track of [table]."""
    return (Track(table.goal_track, table.ruleset.tracks.goal), Track(table.danger_track, table.ruleset.tracks.danger))


def tracks_to_json(goal: Track, danger: Track) -> dict[str, object]:
    return {"goal": {"value": goal.value, "length": goal.length},
            "danger": {"value": danger.value, "length": danger.length}}


@dataclass(frozen=True, slots=True)
class Finished:
    """How an ended campaign ended, when, what it scored, whether the game
    master opens the next one after it, and where its tracks stood at the
    end. A campaign being played has no Finished, so its row does not change
    as the tracks rise (RFC: a TRPG scene offers choices, §5.2)."""

    ending: Ending
    at: float
    score: int
    opens_next: bool
    goal: Track
    danger: Track


@dataclass(frozen=True, slots=True)
class Tally:
    number: int
    campaign_id: str
    premise: str
    goal: str
    then: Then
    language: str
    theme: str
    ruleset: str
    ruleset_title: Said
    # The proposal the campaign opened from, if it opened from one: its ruleset is narrowed by it.
    design: ProposalId | None
    seats: tuple[Seat, ...]
    rounds: int
    refused: int
    opened_at: float
    finished: Finished | None


def finished_of(table: Table) -> Finished | None:
    """How [table]'s campaign ended and what it came to, None while it is
    played. The screen's last lines and the tally both read it here."""
    if table.ended is None:
        return None
    rolls = tuple(d.roll.success for d in table.declarations if d.roll is not None)
    standing = tuple(not c.down for c in table.characters)
    # Nothing follows an end, so the table's last time is the end's.
    return Finished(table.ended, table.at, score(table.ruleset.points, rolls, standing, table.ended),
                    opens_next(table.then, table.ended), *tracks_of(table))


def tally_of(number: int, table: Table) -> Tally:
    """The tally of campaign [number], whose log folds to [table]."""
    seats: list[Seat] = []
    for member in table.characters:
        declared = [d for d in table.declarations if d.seat == member.seat]
        rolled = [d.roll for d in declared if d.roll is not None]
        seats.append(Seat(member.seat, member.name, member.operator, member.hp, member.down, len(declared),
                          len(rolled), sum(roll.success for roll in rolled)))
    return Tally(number, table.campaign_id, table.premise, table.goal, table.then, table.language, table.theme,
                 table.ruleset.name, table.ruleset.title, table.design, tuple(seats),
                 table.rounds_closed, table.narrations_refused, table.opened_at, finished_of(table))


def tally_to_json(tally: Tally, *, seconds: float | None = None) -> dict[str, object]:
    """A tally as trpg_table answers it and the campaigns rows hold it. A
    campaign still being played has a null `result`. An end measured before
    its timestamp is known reserves a width for `seconds` independently."""
    finished = tally.finished
    return {
        "number": tally.number, "campaign": tally.campaign_id, "premise": tally.premise, "goal": tally.goal,
        "then": tally.then.value, "language": tally.language, "theme": tally.theme, "ruleset": tally.ruleset,
        "ruleset_title": {"en": tally.ruleset_title.en, "ko": tally.ruleset_title.ko},
        "design": None if tally.design is None else str(tally.design),
        "seats": [{"seat": s.seat, "name": s.name, "operator": s.operator, "hp": s.hp, "down": s.down,
                   "declared": s.declared, "rolled": s.rolled, "succeeded": s.succeeded} for s in tally.seats],
        "rounds": tally.rounds, "refused_narrations": tally.refused, "opened_at": tally.opened_at,
        "result": None if finished is None else {
            **ending_to_json(finished.ending), "ended_at": finished.at,
            "seconds": finished.at - tally.opened_at if seconds is None else seconds, "score": finished.score,
            "opens_next": finished.opens_next, "tracks": tracks_to_json(finished.goal, finished.danger)}}
