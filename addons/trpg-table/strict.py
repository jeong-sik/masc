"""Strict readers of JSON values: each names the one shape it takes. What a
reader cannot read is an error, never a default."""
from __future__ import annotations

from typing import cast

from records import LogError
from rules import Ability, Abilities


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


def real(value: object, label: str) -> float:
    if isinstance(value, bool) or not isinstance(value, (int, float)):
        raise LogError(f"{label} must be a number")
    return float(value)


def boolean(value: object, label: str) -> bool:
    if not isinstance(value, bool):
        raise LogError(f"{label} must be true or false")
    return value


def array(value: object, label: str) -> list[object]:
    if not isinstance(value, list):
        raise LogError(f"{label} must be an array")
    return cast(list[object], value)


def abilities_of(value: object, label: str) -> Abilities:
    """Six ability scores, each named and each an integer."""
    fields = obj(value, label)
    scores: dict[str, int] = {}
    for ability in Ability:
        if ability.value not in fields:
            raise LogError(f"{label} must name all six abilities")
        scores[ability.value] = integer(fields[ability.value], f"{label}.{ability.value}")
    return Abilities(**scores)


def ability_of(value: object) -> Ability:
    try:
        return Ability(text(value, "ability"))
    except ValueError as error:
        raise LogError("ability must be one of str, dex, con, int, wis, cha") from error
