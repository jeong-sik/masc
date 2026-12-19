"""What a round of scene choices comes to (choices RFC §3.2, §4.2): how far
the goal and danger tracks rise, the hit point changes each seat takes, who
takes each choice's item, and the ending the tracks decide.

proofs/trpg_rules proves these laws of the same functions, and
scripts/ci/tests/test_rocq_trpg_rules.py compares them with the extracted
ones. A choice is read here by what the laws read; its text, ability,
difficulty and item stay with the scene."""

from __future__ import annotations

from dataclasses import dataclass
from enum import Enum
from typing import TypeAlias, assert_never

from rules import Range, Ruleset, Tracks


@dataclass(frozen=True, slots=True)
class Offer:
    """One choice a scene offers: what a success adds to the goal track,
    what a failure adds to the danger track, and the hit point change a
    failure gives the seat that failed."""

    gain: int
    danger: int
    hp_delta: int


@dataclass(frozen=True, slots=True)
class Rolled:
    """A seat rolled on the choice at [pick], counted from 0, and [ok] says
    whether the check succeeded."""

    seat: str
    pick: int
    ok: bool


@dataclass(frozen=True, slots=True)
class HeldBack:
    """The operator's seat did nothing this round."""

    seat: str


# TypeAlias, not a type statement: the Rocq comparison tests import this module under the verifier
# image's Python 3.11 (proofs/verify.sh), which reads no type statement.
Taken: TypeAlias = Rolled | HeldBack


class Decision(Enum):
    """The ending the tracks decide."""

    GOAL_MET = "goal_met"
    GOAL_MISSED = "goal_missed"
    PARTY_DOWN = "party_down"


def _succeeded(pick: int, taken: Taken) -> bool:
    match taken:
        case Rolled(_, chosen, ok):
            return chosen == pick and ok
        case HeldBack():
            return False
        case _:
            assert_never(taken)


def _failed(pick: int, taken: Taken) -> bool:
    match taken:
        case Rolled(_, chosen, ok):
            return chosen == pick and not ok
        case HeldBack():
            return False
        case _:
            assert_never(taken)


def goal_rise(offers: tuple[Offer, ...], taken: tuple[Taken, ...]) -> int:
    """How far the goal track rises: each choice some seat succeeded on adds
    its gain once."""
    return sum(offer.gain for pick, offer in enumerate(offers) if any(_succeeded(pick, one) for one in taken))


def danger_rise(tracks: Tracks, offers: tuple[Offer, ...], taken: tuple[Taken, ...]) -> int:
    """How far the danger track rises: each choice some seat failed on adds
    its danger once, and a round nobody rolled in adds the idle step."""
    failed = sum(offer.danger for pick, offer in enumerate(offers) if any(_failed(pick, one) for one in taken))
    rolled = any(isinstance(one, Rolled) for one in taken)
    return failed + (0 if rolled else tracks.idle)


def wounds(offers: tuple[Offer, ...], seat: str, taken: tuple[Taken, ...]) -> tuple[int, ...]:
    """The hit point changes [seat] takes: one for each choice it failed on,
    in the order of the declarations."""
    out: list[int] = []
    for one in taken:
        match one:
            case Rolled(rolled_by, pick, ok):
                if rolled_by == seat and not ok and 0 <= pick < len(offers):
                    out.append(offers[pick].hp_delta)
            case HeldBack():
                pass
            case _:
                assert_never(one)
    return tuple(out)


def hp_after(hp: int, most: int, deltas: tuple[int, ...]) -> int:
    """Hit points after [deltas] in turn, each kept between 0 and [most]."""
    for delta in deltas:
        hp = max(0, min(most, hp + delta))
    return hp


@dataclass(frozen=True, slots=True)
class Standing:
    """A character as a round's result reads it: its seat, its hit points
    when the round began, and the most it can have."""

    seat: str
    hp: int
    most: int


def standing_after(offers: tuple[Offer, ...], taken: tuple[Taken, ...],
                   party: tuple[Standing, ...]) -> tuple[bool, ...]:
    """Whether each character stands after the round."""
    return tuple(hp_after(one.hp, one.most, wounds(offers, one.seat, taken)) > 0 for one in party)


def finder(pick: int, taken: tuple[Taken, ...]) -> str | None:
    """The seat that takes the item of the choice at [pick]: the first, in
    the order of the declarations, that succeeded on it."""
    return next((one.seat for one in taken if _succeeded(pick, one)), None)


def fair(ruleset: Ruleset, offers: tuple[Offer, ...], taken: tuple[Taken, ...]) -> bool:
    """Whether a round keeps the ruleset's ranges: each choice's gain, danger
    and hit point change lie in the ruleset's, and each roll picks one of
    the choices."""
    stakes: tuple[tuple[Range, int], ...] = tuple(
        pair for offer in offers for pair in ((ruleset.option.gain, offer.gain),
                                              (ruleset.option.danger, offer.danger),
                                              (ruleset.scene_hp, offer.hp_delta)))
    picks = all(not isinstance(one, Rolled) or 0 <= one.pick < len(offers) for one in taken)
    return all(allowed.holds(value) for allowed, value in stakes) and picks


def decided(tracks: Tracks, standing: tuple[bool, ...], goal: int, danger: int) -> Decision | None:
    """The ending once a round's result is counted, from whether each
    character stands and the two tracks: the party being down comes first,
    then the goal, then the danger. A campaign without characters is never
    down."""
    if standing and not any(standing):
        return Decision.PARTY_DOWN
    if goal >= tracks.goal:
        return Decision.GOAL_MET
    if danger >= tracks.danger:
        return Decision.GOAL_MISSED
    return None
