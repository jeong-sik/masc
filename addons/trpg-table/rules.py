"""The table's rules: abilities, a check, and what a scene does to a character.

Every function here is pure. The die value comes in as an argument, so the
caller owns the random source and the same campaign, round and seat always
roll the same number."""
from __future__ import annotations

from dataclasses import dataclass, replace
from enum import StrEnum
from typing import Iterable, assert_never

DIE = 20
ABILITY_MIN = 3
ABILITY_MAX = 18
BASE_HP = 10
DC_MIN = 5
DC_MAX = 30
HP_DELTA_MIN = -10
HP_DELTA_MAX = 0


class Ability(StrEnum):
    STR = "str"
    DEX = "dex"
    CON = "con"
    INT = "int"
    WIS = "wis"
    CHA = "cha"


ABILITY_VALUES = frozenset(ability.value for ability in Ability)


@dataclass(frozen=True, slots=True)
class Abilities:
    str: int
    dex: int
    con: int
    int: int
    wis: int
    cha: int

    def score(self, ability: Ability) -> int:
        match ability:
            case Ability.STR:
                return self.str
            case Ability.DEX:
                return self.dex
            case Ability.CON:
                return self.con
            case Ability.INT:
                return self.int
            case Ability.WIS:
                return self.wis
            case Ability.CHA:
                return self.cha
            case _:
                assert_never(ability)

    def to_json(self) -> dict[str, int]:
        return {ability.value: self.score(ability) for ability in Ability}


def modifier(score: int) -> int:
    return (score - 10) // 2


def max_hp(abilities: Abilities) -> int:
    return max(1, BASE_HP + modifier(abilities.con))


@dataclass(frozen=True, slots=True)
class Check:
    die: int
    modifier: int
    dc: int

    @property
    def total(self) -> int:
        return self.die + self.modifier

    @property
    def success(self) -> bool:
        return self.total >= self.dc


def check(die: int, score: int, dc: int) -> Check:
    return Check(die=die, modifier=modifier(score), dc=dc)


@dataclass(frozen=True, slots=True)
class Effect:
    """What one scene does to one seat: lost hit points, an item gained."""

    seat: str
    hp_delta: int
    item: str | None


@dataclass(frozen=True, slots=True)
class Character:
    seat: str
    name: str
    operator: bool
    abilities: Abilities
    hp: int
    items: tuple[str, ...]

    @property
    def max_hp(self) -> int:
        return max_hp(self.abilities)

    @property
    def down(self) -> bool:
        return self.hp <= 0

    def affected(self, effect: Effect) -> Character:
        hp = max(0, min(self.max_hp, self.hp + effect.hp_delta))
        items = self.items if effect.item is None else (*self.items, effect.item)
        return replace(self, hp=hp, items=items)


@dataclass(frozen=True, slots=True)
class Member:
    """A party member as the open action names it, before it sits down."""

    seat: str
    name: str
    operator: bool
    abilities: Abilities


def character(seat: str, name: str, operator: bool, abilities: Abilities) -> Character:
    """A character as it sits down at the table, at full hit points."""
    return Character(seat=seat, name=name, operator=operator, abilities=abilities,
                     hp=max_hp(abilities), items=())


def within(value: int, low: int, high: int) -> bool:
    return low <= value <= high


def abilities_problem(abilities: Abilities) -> str | None:
    """Why these scores cannot sit at the table, or None when they can."""
    for ability in Ability:
        if not within(abilities.score(ability), ABILITY_MIN, ABILITY_MAX):
            return f"{ability.value} is outside {ABILITY_MIN}..{ABILITY_MAX}"
    return None


def effects_problem(effects: Iterable[Effect], characters: tuple[Character, ...],
                    *, opening: bool) -> str | None:
    """Why a narration's effects cannot be applied, or None when they can."""
    seats = {character.seat for character in characters}
    seen: set[str] = set()
    for effect in effects:
        if effect.seat not in seats:
            return f"effect names {effect.seat}, which is not at the table"
        if effect.seat in seen:
            return f"two effects name {effect.seat}"
        if not within(effect.hp_delta, HP_DELTA_MIN, HP_DELTA_MAX):
            return f"{effect.seat} loses {effect.hp_delta}, outside {HP_DELTA_MIN}..{HP_DELTA_MAX}"
        if effect.item is not None and not effect.item.strip():
            return f"{effect.seat} gains a blank item"
        if opening:
            return "an opening scene has no effects: nobody has acted yet"
        seen.add(effect.seat)
    return None
