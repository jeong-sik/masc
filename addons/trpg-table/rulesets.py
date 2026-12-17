"""The rulesets a campaign can be played by: one file each under rulesets/.

`rulesets/<name>.json` holds one ruleset, and `rulesets/index.json` names the
one a campaign is played by. The worker reads them all here as it starts, and
a file that is not a ruleset ends the worker: the rules would deal, roll and
wound by numbers nothing checked. The checks are the ones the ruleset laws
rest on (RFC: a TRPG campaign picks a ruleset, §2.3).

A check rolls one die until the log holds a list of dice (RFC §7, layer 2b)."""
from __future__ import annotations

import json
from pathlib import Path
import re
from types import MappingProxyType
from typing import Mapping

from records import LogError
from rules import Ability, Deal, Dice, HitPoints, Range, Ruleset, Said
from strict import array, integer, keys, obj, text

FOLDER = Path(__file__).resolve().parent / "rulesets"
INDEX = "index.json"
# What a ruleset file holds, field by field.
FIELDS = ("labels", "abilities", "score", "deal", "modifiers", "dice", "hp", "dc", "scene_hp", "rules")
# How many dice a check rolls while the log holds one die a check.
DICE_A_CHECK = 1
# A modifier table names each score as JSON names an object's keys: in decimal.
WHOLE = re.compile(r"-?(0|[1-9][0-9]*)")


def _said(value: object, label: str) -> Said:
    fields = obj(value, label)
    keys(fields, ("en", "ko"), label)
    return Said(en=text(fields["en"], f"{label}.en"), ko=text(fields["ko"], f"{label}.ko"))


def _range(value: object, label: str) -> Range:
    fields = obj(value, label)
    keys(fields, ("low", "high"), label)
    low, high = integer(fields["low"], f"{label}.low"), integer(fields["high"], f"{label}.high")
    if low > high:
        raise LogError(f"{label}.low must not be above {label}.high")
    return Range(low, high)


def _abilities(value: object, label: str) -> tuple[Ability, ...]:
    abilities: list[Ability] = []
    for index, item in enumerate(array(value, label)):
        at = f"{label}[{index}]"
        fields = obj(item, at)
        keys(fields, ("id", "name", "short"), at)
        abilities.append(Ability(text(fields["id"], f"{at}.id"), _said(fields["name"], f"{at}.name"),
                                 _said(fields["short"], f"{at}.short")))
    if not abilities:
        raise LogError(f"{label} must name one ability at least")
    ids = [ability.id for ability in abilities]
    if len(set(ids)) != len(ids):
        raise LogError(f"{label} names an ability twice")
    return tuple(abilities)


def _modifiers(value: object, score: Range, label: str) -> tuple[int, ...]:
    """One modifier for each score of [score], lowest first. A modifier never
    falls as the score rises."""
    fields = obj(value, label)
    by_score: dict[int, int] = {}
    for key, modifier in fields.items():
        if WHOLE.fullmatch(key) is None:
            raise LogError(f"{label} keys must be whole numbers, not {key!r}")
        by_score[int(key)] = integer(modifier, f"{label}.{key}")
    expected = set(range(score.low, score.high + 1))
    if set(by_score) != expected:
        raise LogError(f"{label} must hold exactly the scores {score}")
    ordered = tuple(by_score[at] for at in sorted(expected))
    for lower, higher in zip(ordered, ordered[1:]):
        if higher < lower:
            raise LogError(f"{label} must not fall as the score rises")
    return ordered


def _dice(value: object, label: str) -> Dice:
    fields = obj(value, label)
    keys(fields, ("count", "sides"), label)
    count, sides = integer(fields["count"], f"{label}.count"), integer(fields["sides"], f"{label}.sides")
    if count != DICE_A_CHECK:
        raise LogError(f"{label}.count must be {DICE_A_CHECK}: a check rolls one die")
    if sides < 2:
        raise LogError(f"{label}.sides must be 2 at least")
    return Dice(count, sides)


def _deal(value: object, score: Range, label: str) -> Deal:
    fields = obj(value, label)
    keys(fields, ("count", "sides", "dropped"), label)
    deal = Deal(integer(fields["count"], f"{label}.count"), integer(fields["sides"], f"{label}.sides"),
                integer(fields["dropped"], f"{label}.dropped"))
    if deal.count < 1 or deal.sides < 2:
        raise LogError(f"{label} rolls one die of 2 sides at least")
    if not 0 <= deal.dropped < deal.count:
        raise LogError(f"{label}.dropped must leave one die at least")
    if not deal.reach.within(score):
        raise LogError(f"{label} deals {deal.reach}, outside the scores {score}")
    return deal


def _hit_points(value: object, abilities: tuple[Ability, ...], label: str) -> HitPoints:
    fields = obj(value, label)
    keys(fields, ("base", "ability", "floor"), label)
    hp = HitPoints(integer(fields["base"], f"{label}.base"), text(fields["ability"], f"{label}.ability"),
                   integer(fields["floor"], f"{label}.floor"))
    if hp.ability not in {ability.id for ability in abilities}:
        raise LogError(f"{label}.ability must be one of the abilities")
    if hp.floor < 1:
        raise LogError(f"{label}.floor must be 1 at least: a seat sits down standing")
    return hp


def _rules(value: object, label: str) -> tuple[str, ...]:
    rules = tuple(text(rule, f"{label}[{index}]") for index, rule in enumerate(array(value, label)))
    if not rules or not all(rule.strip() for rule in rules):
        raise LogError(f"{label} must be one non-blank sentence at least")
    return rules


def ruleset_of(name: str, value: object) -> Ruleset:
    """The ruleset [name] that [value] holds. Any other value is an error that
    names the field."""
    fields = obj(value, name)
    keys(fields, FIELDS, name)
    labels = obj(fields["labels"], f"{name}.labels")
    keys(labels, ("title", "about"), f"{name}.labels")
    abilities = _abilities(fields["abilities"], f"{name}.abilities")
    score = _range(fields["score"], f"{name}.score")
    scene_hp = _range(fields["scene_hp"], f"{name}.scene_hp")
    if scene_hp.high > 0:
        raise LogError(f"{name}.scene_hp must not reach above 0: a scene does not heal")
    return Ruleset(name=name, title=_said(labels["title"], f"{name}.labels.title"),
                   about=_said(labels["about"], f"{name}.labels.about"), abilities=abilities, score=score,
                   deal=_deal(fields["deal"], score, f"{name}.deal"),
                   modifiers=_modifiers(fields["modifiers"], score, f"{name}.modifiers"),
                   dice=_dice(fields["dice"], f"{name}.dice"),
                   hp=_hit_points(fields["hp"], abilities, f"{name}.hp"),
                   dc=_range(fields["dc"], f"{name}.dc"), scene_hp=scene_hp,
                   rules=_rules(fields["rules"], f"{name}.rules"))


def rulesets_of(files: Mapping[str, object], index: object) -> tuple[Mapping[str, Ruleset], str]:
    """Every ruleset in [files], by its name, and the name [index] gives the
    default. The default is one of them."""
    rulesets = {name: ruleset_of(name, value) for name, value in sorted(files.items())}
    if not rulesets:
        raise LogError("the package holds no ruleset")
    fields = obj(index, INDEX)
    keys(fields, ("default",), INDEX)
    default = text(fields["default"], "default")
    if default not in rulesets:
        raise LogError(f"the default ruleset must be one of {', '.join(rulesets)}, not {default}")
    return MappingProxyType(rulesets), default


def read(folder: Path) -> tuple[Mapping[str, Ruleset], str]:
    """The rulesets of [folder], as rulesets_of reads them."""
    files = {path.stem: json.loads(path.read_text(encoding="utf-8"))
             for path in folder.glob("*.json") if path.name != INDEX}
    return rulesets_of(files, json.loads((folder / INDEX).read_text(encoding="utf-8")))


RULESETS, DEFAULT_NAME = read(FOLDER)
DEFAULT = RULESETS[DEFAULT_NAME]
