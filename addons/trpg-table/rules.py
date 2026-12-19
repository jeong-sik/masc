"""The table's rules: a ruleset, and what it makes of scores, dice and scenes.

Every function here is pure. The ruleset comes in as data (rulesets.py reads
it from its file), and so do the dice rolled: the caller owns the random
source, so the same campaign, round and seat always roll the same numbers."""
from __future__ import annotations

from dataclasses import dataclass, replace
from types import MappingProxyType
from typing import Iterable, Mapping


@dataclass(frozen=True, slots=True)
class Range:
    """The whole numbers from `low` to `high`, both among them."""

    low: int
    high: int

    def holds(self, value: int) -> bool:
        return self.low <= value <= self.high

    def within(self, other: Range) -> bool:
        return other.low <= self.low and self.high <= other.high

    def __str__(self) -> str:
        return f"{self.low}..{self.high}"


@dataclass(frozen=True, slots=True)
class Said:
    """One text in each language the table words its screen and its questions in. A
    campaign told in another language reads the English one."""

    en: str
    ko: str

    def in_language(self, language: str) -> str:
        return self.ko if language == "ko" else self.en


@dataclass(frozen=True, slots=True)
class Ability:
    """An ability a ruleset scores: its id, its name, and the short name the screen writes."""

    id: str
    name: Said
    short: Said


@dataclass(frozen=True, slots=True)
class Dice:
    """What a check rolls: `count` dice of `sides`, summed."""

    count: int
    sides: int


@dataclass(frozen=True, slots=True)
class Deal:
    """What a seat that sits down by declaring is dealt for each ability:
    `count` dice of `sides`, with the `dropped` lowest left out."""

    count: int
    sides: int
    dropped: int

    @property
    def reach(self) -> Range:
        kept = self.count - self.dropped
        return Range(kept, kept * self.sides)


@dataclass(frozen=True, slots=True)
class HitPoints:
    """A character's most hit points: `base` and the modifier of `ability`,
    never below `floor`."""

    base: int
    ability: str
    floor: int


@dataclass(frozen=True, slots=True)
class Tracks:
    """How many steps the goal track and the danger track hold, and how far
    the danger track rises in a round nobody rolled in."""

    goal: int
    danger: int
    idle: int


@dataclass(frozen=True, slots=True)
class Stakes:
    """What a choice a scene offers may put at stake: how far a success moves
    the goal track, and how far a failure moves the danger track."""

    gain: Range
    danger: Range


@dataclass(frozen=True, slots=True)
class Points:
    """What an ended campaign scores: [goal] once when it met its goal,
    [success] for each successful check and [survivor] for each character
    still standing (campaign RFC §4.2)."""

    goal: int
    success: int
    survivor: int


@dataclass(frozen=True, slots=True)
class Ruleset:
    """A ruleset as rulesets.py read it from its file. `modifiers` holds one
    modifier for each score of `score`, lowest score first. `rules` are the
    sentences the game master is told, in the language of its prompt."""

    name: str
    title: Said
    about: Said
    abilities: tuple[Ability, ...]
    score: Range
    deal: Deal
    modifiers: tuple[int, ...]
    dice: Dice
    hp: HitPoints
    dc: Range
    scene_hp: Range
    tracks: Tracks
    option: Stakes
    points: Points
    rules: tuple[str, ...]

    def ability(self, ability_id: str) -> Ability | None:
        return next((ability for ability in self.abilities if ability.id == ability_id), None)


@dataclass(frozen=True, slots=True)
class Abilities:
    """A score for each ability, by its id, in the order they were given."""

    scores: Mapping[str, int]

    @staticmethod
    def of(scores: Mapping[str, int]) -> Abilities:
        return Abilities(MappingProxyType(dict(scores)))

    def score(self, ability: str) -> int:
        """The score of [ability]: one the scores hold, as abilities_problem saw."""
        return self.scores[ability]

    def to_json(self) -> dict[str, int]:
        return dict(self.scores)


def modifier(ruleset: Ruleset, score: int) -> int:
    """The modifier of [score]. Every caller checks its scores first
    (abilities_problem), so a score outside the range is a fault here, and
    an error rather than a modifier read from the other end of the table."""
    if not ruleset.score.holds(score):
        raise ValueError(f"{score} is outside {ruleset.name}'s scores {ruleset.score}")
    return ruleset.modifiers[score - ruleset.score.low]


def kept(deal: Deal, dice: tuple[int, ...]) -> int:
    """The score that [dice] deal: their sum, the lowest `dropped` of them left out."""
    return sum(sorted(dice)[deal.dropped:])


def max_hp(ruleset: Ruleset, abilities: Abilities) -> int:
    return max(ruleset.hp.floor, ruleset.hp.base + modifier(ruleset, abilities.score(ruleset.hp.ability)))


@dataclass(frozen=True, slots=True)
class Check:
    """One check as the log holds it: each die rolled, the modifier and the
    difficulty. The total and the outcome are read from these, never kept."""

    dice: tuple[int, ...]
    modifier: int
    dc: int

    @property
    def total(self) -> int:
        return sum(self.dice) + self.modifier

    @property
    def success(self) -> bool:
        return self.total >= self.dc


def check(ruleset: Ruleset, dice: tuple[int, ...], score: int, dc: int) -> Check:
    return Check(dice=dice, modifier=modifier(ruleset, score), dc=dc)


def dice_problem(ruleset: Ruleset, roll: Check) -> str | None:
    """Why [roll] is not one [ruleset] rolls, or None when it is: as many dice
    as a check rolls, each on one of their faces."""
    dice = ruleset.dice
    if len(roll.dice) != dice.count:
        return f"a check of {ruleset.name} rolls {dice.count} dice, not {len(roll.dice)}"
    if not all(1 <= value <= dice.sides for value in roll.dice):
        return f"a die of {ruleset.name} shows 1 to {dice.sides}, not {list(roll.dice)}"
    return None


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
    def down(self) -> bool:
        return self.hp <= 0

    def affected(self, effect: Effect, most: int) -> Character:
        """The character after [effect], its hit points kept between 0 and [most]."""
        hp = max(0, min(most, self.hp + effect.hp_delta))
        items = self.items if effect.item is None else (*self.items, effect.item)
        return replace(self, hp=hp, items=items)


@dataclass(frozen=True, slots=True)
class Member:
    """A party member as the open action names it, before it sits down."""

    seat: str
    name: str
    operator: bool
    abilities: Abilities


def character(ruleset: Ruleset, seat: str, name: str, operator: bool, abilities: Abilities) -> Character:
    """A character as it sits down at the table, at full hit points."""
    return Character(seat=seat, name=name, operator=operator, abilities=abilities,
                     hp=max_hp(ruleset, abilities), items=())


def abilities_problem(ruleset: Ruleset, abilities: Abilities) -> str | None:
    """Why these scores cannot sit at a table played by [ruleset], or None
    when they can: a score for each of its abilities, in its range."""
    ids = [ability.id for ability in ruleset.abilities]
    if sorted(abilities.scores) != sorted(ids):
        return f"the scores name {', '.join(sorted(abilities.scores))}; {ruleset.name} scores {', '.join(ids)}"
    for ability in ids:
        if not ruleset.score.holds(abilities.score(ability)):
            return f"{ability} is outside {ruleset.name}'s scores {ruleset.score}"
    return None


def effects_problem(effects: Iterable[Effect], characters: tuple[Character, ...], loss: Range,
                    *, opening: bool) -> str | None:
    """Why a narration's effects cannot be applied, or None when they can. A
    scene changes the hit points of a seat by a number in [loss]."""
    seats = {character.seat for character in characters}
    seen: set[str] = set()
    for effect in effects:
        if effect.seat not in seats:
            return f"effect names {effect.seat}, which is not at the table"
        if effect.seat in seen:
            return f"two effects name {effect.seat}"
        if not loss.holds(effect.hp_delta):
            return f"{effect.seat} loses {effect.hp_delta}, outside {loss}"
        if effect.item is not None and not effect.item.strip():
            return f"{effect.seat} gains a blank item"
        if opening:
            return "an opening scene has no effects: nobody has acted yet"
        seen.add(effect.seat)
    return None
