"""The state of a TRPG Add-on's campaigns, as proofs/trpg_campaigns models it.

`transition` is the model's `step`, pair for pair. The worker decides with it
whether a request is taken, and scripts/ci/tests/test_rocq_trpg_campaigns.py
compares it with the extracted model. The folders the state is read from are
campaign_folders.py's."""
from __future__ import annotations

from dataclasses import dataclass
from typing import assert_never

from endings import Ending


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


Request = Open | Finish | Play


def transition(state: State, request: Request) -> State | None:
    """The state [request] leads to, or None when the Add-on refuses it."""
    match state, request:
        case Empty(), Open():
            return Playing(1)
        case Empty(), Finish():
            return None  # no campaign to end
        case Empty(), Play():
            return None  # no campaign to play
        case Playing(), Open():
            return None  # one campaign at a time
        case Playing(number), Finish(ending):
            return Over(number, ending)
        case Playing(), Play():
            return state
        case Over(number, _), Open():
            return Playing(number + 1)
        case Over(), Finish():
            return None  # an ended campaign stays ended
        case Over(), Play():
            return None  # an ended campaign takes no event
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
