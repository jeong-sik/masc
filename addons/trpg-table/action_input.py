"""Readers of what an action's arguments name: who sits at the table."""
from __future__ import annotations

from rules import Abilities, Member
from records import LogError
from schemas import PARTY_MEMBER, SCORE, problem_of
from strict import array, boolean, integer, obj, text


def scores_of(value: object, label: str) -> Abilities:
    """The scores an action gives, each `{ability, score}`. An ability named
    twice is an error; whether these are the ruleset's abilities, in its
    range, is the table's to say (rules.abilities_problem)."""
    scores: dict[str, int] = {}
    for item in array(value, label):
        fields = obj(item, f"{label}[]")
        problem = problem_of(SCORE, fields)
        if problem is not None:
            raise LogError(f"{label}[]: {problem}")
        ability = text(fields["ability"], f"{label}[].ability")
        if ability in scores:
            raise LogError(f"{label} names {ability} twice")
        scores[ability] = integer(fields["score"], f"{label}[].score")
    return Abilities.of(scores)


def party_of_json(value: object) -> tuple[Member, ...]:
    """The `party` of an open action: who sits at the table and with what scores."""
    party: list[Member] = []
    for member in array(value, "party"):
        fields = obj(member, "party member")
        problem = problem_of(PARTY_MEMBER, fields)
        if problem is not None:
            raise LogError(f"party member: {problem}")
        seat = text(fields["seat"], "seat")
        party.append(Member(seat, text(fields["name"], "name"), boolean(fields["operator"], "operator"),
                            scores_of(fields["abilities"], f"{seat}.abilities")))
    return tuple(party)


def sit_of_json(fields: dict[str, object]) -> tuple[str, str, Abilities]:
    """The fields of a `sit` action: the seat the operator takes, its name and its scores."""
    return text(fields["seat"], "seat"), text(fields["name"], "name"), scores_of(fields["abilities"], "abilities")
