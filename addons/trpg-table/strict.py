"""Strict readers of JSON values: each names the one shape it takes. What a
reader cannot read is an error, never a default."""
from __future__ import annotations

from enum import StrEnum
from typing import TypeVar, cast

from protocol import InvalidInput, number
from records import LogError
from rules import Abilities

_Name = TypeVar("_Name", bound=StrEnum)


def obj(value: object, label: str) -> dict[str, object]:
    if not isinstance(value, dict):
        raise LogError(f"{label} must be an object")
    return cast(dict[str, object], value)


def keys(value: dict[str, object], names: tuple[str, ...], label: str) -> None:
    if set(value) != set(names):
        raise LogError(f"{label} fields must be exactly {sorted(names)}")


def text(value: object, label: str) -> str:
    if not isinstance(value, str) or not value:
        raise LogError(f"{label} must be a nonempty string")
    return value


def integer(value: object, label: str) -> int:
    if isinstance(value, bool) or not isinstance(value, int):
        raise LogError(f"{label} must be an integer")
    return value


def real(value: object, label: str, *, refuse: type[Exception] = LogError) -> float:
    """Parse a finite protocol number, preserving the reader's error type."""
    try:
        return number(value, label)
    except InvalidInput as error:
        raise refuse(str(error)) from error


def boolean(value: object, label: str) -> bool:
    if not isinstance(value, bool):
        raise LogError(f"{label} must be true or false")
    return value


def array(value: object, label: str) -> list[object]:
    if not isinstance(value, list):
        raise LogError(f"{label} must be an array")
    return cast(list[object], value)


def named(names: type[_Name], value: object) -> _Name | None:
    """The member of the closed list [names] that [value] is the name of, or
    None when it is the name of none."""
    try:
        return names(value)
    except ValueError:
        return None


def abilities_of(value: object, label: str) -> Abilities:
    """Scores by ability, as the log writes them. Whether they are the
    abilities of the table's ruleset is the table's to say (table.scored)."""
    fields = obj(value, label)
    return Abilities.of({ability: integer(score, f"{label}.{ability}") for ability, score in fields.items()})
