"""Readers of what an action's arguments name: who sits at the table."""
from __future__ import annotations

from rules import Abilities, Member
from strict import abilities_of, array, boolean, keys, obj, text


def party_of_json(value: object) -> tuple[Member, ...]:
    """The `party` of an open action: who sits at the table and with what scores."""
    party: list[Member] = []
    for member in array(value, "party"):
        fields = obj(member, "party member")
        keys(fields, ("seat", "name", "operator", "abilities"), "party member")
        party.append(Member(text(fields["seat"], "seat"), text(fields["name"], "name"),
                            boolean(fields["operator"], "operator"), abilities_of(fields["abilities"], "abilities")))
    return tuple(party)


def sit_of_json(value: object) -> tuple[str, str, Abilities]:
    """The `sit` action: the seat the operator takes, its name and its scores."""
    fields = obj(value, "sit")
    keys(fields, ("kind", "seat", "name", "abilities"), "sit")
    return text(fields["seat"], "seat"), text(fields["name"], "name"), abilities_of(fields["abilities"], "abilities")
