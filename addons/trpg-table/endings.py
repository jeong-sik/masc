"""How a campaign ends, and what follows it, as proofs/trpg_campaigns has them.

`Ending` is the closed sum the campaign RFC §3.3 names: the goal met, the
goal missed, the party down, stopped by the operator, or broken because the
Add-on could not go on. An ending holds no words: every reply that shows it
is measured before it is written, so the ends the table may still take are a
set the worker knows (`ESCAPES`)."""
from __future__ import annotations

from dataclasses import dataclass
from enum import StrEnum
from typing import assert_never

from records import LogError
from strict import keys, named


class Cause(StrEnum):
    """Why an Add-on that could not go on stopped."""

    OPERATOR_ANSWER_UNKEEPABLE = "operator_answer_unkeepable"
    DECISION_UNANSWERED = "decision_unanswered"
    NARRATION_REQUEST_UNFIT = "narration_request_unfit"
    NARRATION_ANSWER_UNKEEPABLE = "narration_answer_unkeepable"


@dataclass(frozen=True, slots=True)
class GoalMet:
    """The goal track filled."""


@dataclass(frozen=True, slots=True)
class GoalMissed:
    """The danger track filled."""


@dataclass(frozen=True, slots=True)
class PartyDown:
    """There are characters and every one is down."""


@dataclass(frozen=True, slots=True)
class StoppedByOperator:
    """The operator ended the campaign."""


@dataclass(frozen=True, slots=True)
class Broken:
    """The Add-on could not go on, for [cause]."""

    cause: Cause


# A round can choose exactly these endings. The table carries the chosen
# value unchanged through narration, log validation and scoring.
RoundEnding = GoalMet | GoalMissed | PartyDown
Ending = RoundEnding | StoppedByOperator | Broken
# The ends a campaign being played may take on a write of no other line: the operator's end, and
# each broken one. Once the end is decided, each of them ends the campaign that way.
ESCAPES: tuple[Ending, ...] = (StoppedByOperator(), *(Broken(cause) for cause in Cause))


class Then(StrEnum):
    """What follows a campaign once it ends: the next one, opened by the game
    master; the next one, opened from a scenario designer's proposal; or
    nothing."""

    NEXT = "next"
    DESIGN = "design"
    STOP = "stop"


class Name(StrEnum):
    """The endings by the names the log gives them."""

    GOAL_MET = "goal_met"
    GOAL_MISSED = "goal_missed"
    PARTY_DOWN = "party_down"
    STOPPED_BY_OPERATOR = "stopped_by_operator"
    BROKEN = "broken"


def name_of(ending: Ending) -> Name:
    match ending:
        case GoalMet():
            return Name.GOAL_MET
        case GoalMissed():
            return Name.GOAL_MISSED
        case PartyDown():
            return Name.PARTY_DOWN
        case StoppedByOperator():
            return Name.STOPPED_BY_OPERATOR
        case Broken():
            return Name.BROKEN
        case _:
            assert_never(ending)


def decision_name(decision: RoundEnding | None) -> str | None:
    return None if decision is None else name_of(decision).value


def ending_to_json(ending: Ending) -> dict[str, object]:
    """The fields an `ended` line holds for [ending]: its name, and for a
    broken one its cause."""
    if isinstance(ending, Broken):
        return {"ending": Name.BROKEN.value, "cause": ending.cause.value}
    return {"ending": name_of(ending).value}


def ending_of_json(fields: dict[str, object], others: tuple[str, ...], label: str) -> Ending:
    """The ending an object holding [others] beside it names. A name the log
    does not know, or fields that do not belong to the name, are an error."""
    name = named(Name, fields.get("ending"))
    match name:
        case Name.GOAL_MET:
            keys(fields, (*others, "ending"), label)
            return GoalMet()
        case Name.GOAL_MISSED:
            keys(fields, (*others, "ending"), label)
            return GoalMissed()
        case Name.PARTY_DOWN:
            keys(fields, (*others, "ending"), label)
            return PartyDown()
        case Name.STOPPED_BY_OPERATOR:
            keys(fields, (*others, "ending"), label)
            return StoppedByOperator()
        case Name.BROKEN:
            keys(fields, (*others, "ending", "cause"), label)
            cause = named(Cause, fields["cause"])
            if cause is None:
                raise LogError(f"{label}.cause must be one of {', '.join(Cause)}")
            return Broken(cause)
        case None:
            raise LogError(f"{label}.ending must be one of {', '.join(Name)}")
        case _:
            assert_never(name)


def then_of(value: object, label: str) -> Then:
    then = named(Then, value)
    if then is None:
        raise LogError(f"{label} must be one of {', '.join(Then)}")
    return then


def said(ending: Ending) -> str:
    """A short English line for a person: the name, and a broken ending's
    cause."""
    return f"broken ({ending.cause.value})" if isinstance(ending, Broken) \
        else name_of(ending).value.replace("_", " ")


def ending_problem(decision: RoundEnding | None, ending: Ending) -> str | None:
    """Only the selected ending may close a decided campaign.
    Stops and broken sessions can close one before the tracks decide."""
    if decision is not None:
        return None if ending == decision else f"was decided as {said(decision)}, not {said(ending)}"
    if isinstance(ending, RoundEnding):
        return f"ends as {said(ending)} only once the tracks or the party decide it"
    return None
