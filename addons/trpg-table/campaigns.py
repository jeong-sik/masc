"""The state of a TRPG Add-on's campaigns, as proofs/trpg_campaigns models it.

`transition` is the model's `step`, pair for pair. The worker decides with it
whether a request is taken. `opens_next` decides whether the game master
opens the next campaign, `designs_next` whether it waits for a scenario
designer's proposal, `next_number` which number it opens with, and `score`
what an ended campaign scores. scripts/ci/tests/test_rocq_trpg_campaigns.py
compares them with the extracted model. The folders the state is read from are campaign_folders.py's."""
from __future__ import annotations

from dataclasses import dataclass
from typing import assert_never

from endings import Broken, Ending, GoalMet, GoalMissed, PartyDown, StoppedByOperator, Then
from rules import Points


@dataclass(frozen=True, slots=True)
class Empty:
    """No campaign was opened yet."""


@dataclass(frozen=True, slots=True)
class Playing:
    """Campaign [number] has not ended."""

    number: int


@dataclass(frozen=True, slots=True)
class Over:
    """Campaign [number] ended as [ending]."""

    number: int
    ending: Ending


State = Empty | Playing | Over


@dataclass(frozen=True, slots=True)
class Open:
    """A new campaign."""


@dataclass(frozen=True, slots=True)
class Finish:
    """The campaign ends as [ending]."""

    ending: Ending


@dataclass(frozen=True, slots=True)
class Play:
    """Any other write: a declaration, a round closed, a narration, an operator's answer."""


@dataclass(frozen=True, slots=True)
class Picture:
    """The picture of a scene the campaign asked one for, drawn or refused.
    It comes after its scene, so it may come after the end too."""


Request = Open | Finish | Play | Picture


def transition(state: State, request: Request) -> State | None:
    """The state [request] leads to, or None when the Add-on refuses it."""
    match state, request:
        case Empty(), Open():
            return Playing(1)
        case Empty(), Finish():
            return None  # no campaign to end
        case Empty(), Play():
            return None  # no campaign to play
        case Empty(), Picture():
            return None  # no scene was asked a picture
        case Playing(), Open():
            return None  # one campaign at a time
        case Playing(number), Finish(ending):
            return Over(number, ending)
        case Playing(), Play():
            return state
        case Playing(), Picture():
            return state  # a picture plays nothing
        case Over(number, _), Open():
            return Playing(number + 1)
        case Over(), Finish():
            return None  # an ended campaign stays ended
        case Over(), Play():
            return None  # an ended campaign takes no event
        case Over(), Picture():
            return state  # the pictures of its scenes, and it stays ended
        case _:
            assert_never((state, request))


def number(state: State) -> int:
    """The number of the last campaign opened, 0 before the first."""
    match state:
        case Empty():
            return 0
        case Playing(n) | Over(n, _):
            return n
        case _:
            assert_never(state)


def next_number(state: State) -> int:
    """The number the next campaign opens with, the one a scenario designer's
    proposal is for (designer RFC §3.3)."""
    return number(state) + 1


def opens_next(then: Then, ending: Ending) -> bool:
    """Whether the next campaign opens after one that asked for [then] ended
    as [ending]: by the game master, or from a design. A broken campaign may
    break the same way again, so it waits for the operator (C8)."""
    match then:
        case Then.NEXT | Then.DESIGN:
            return not isinstance(ending, Broken)
        case Then.STOP:
            return False
        case _:
            assert_never(then)


def designs_next(then: Then, ending: Ending) -> bool:
    """Whether the next campaign waits for a scenario designer's proposal: it
    opens, and from a design (C8)."""
    match then:
        case Then.DESIGN:
            return not isinstance(ending, Broken)
        case Then.NEXT | Then.STOP:
            return False
        case _:
            assert_never(then)


def state_opens_next(then: Then, state: State) -> bool:
    """The same decision read from the state: a campaign that has not ended,
    or none at all, opens nothing."""
    match state:
        case Empty() | Playing():
            return False
        case Over(_, ending):
            return opens_next(then, ending)
        case _:
            assert_never(state)


def met(ending: Ending) -> bool:
    match ending:
        case GoalMet():
            return True
        case GoalMissed() | PartyDown() | StoppedByOperator() | Broken():
            return False
        case _:
            assert_never(ending)


def score(points: Points, rolls: tuple[bool, ...], standing: tuple[bool, ...], ending: Ending) -> int:
    """What a campaign that ended as [ending] scores: [points.goal] once if
    it met its goal, [points.success] for each check in [rolls] that
    succeeded, and [points.survivor] for each character in [standing] still
    up (campaign RFC §4.2)."""
    return ((points.goal if met(ending) else 0) + points.success * sum(rolls)
            + points.survivor * sum(standing))
