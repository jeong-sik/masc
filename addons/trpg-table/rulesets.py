"""The rulesets a campaign can be played by: one file each under rulesets/.

`rulesets/<name>.json` holds one ruleset, and `rulesets/index.json` names the
one a campaign is played by. The worker reads them all here as it starts, and
a file that is not a ruleset ends the worker: the rules would deal, roll and
wound by numbers nothing checked. The checks are the ones the ruleset laws
rest on (RFC: a TRPG campaign picks a ruleset, §2.3).

A campaign keeps the ruleset it opened with in its log (ruleset_to_json), and
reads it back with ruleset_of, so a package that changes or drops the file
does not change a campaign under way."""
from __future__ import annotations

from dataclasses import dataclass, replace
import json
from pathlib import Path
import re
from types import MappingProxyType
from typing import Mapping, NoReturn

from records import LogError
from rules import Ability, Deal, Dice, HitPoints, Points, Range, Ruleset, Said, Stakes, Tracks
from strict import array, integer, keys, obj, text

FOLDER = Path(__file__).resolve().parent / "rulesets"
INDEX = "index.json"
# What a ruleset file holds, field by field.
FIELDS = ("labels", "abilities", "score", "deal", "modifiers", "dice", "hp", "dc", "scene_hp", "tracks", "option",
          "points", "rules")
# A modifier table names each score as JSON names an object's keys: in decimal, one way each.
WHOLE = re.compile(r"0|-?[1-9][0-9]*")


def _words(value: object, label: str) -> str:
    """Text that says something: a name, an id or a sentence is never blank."""
    words = text(value, label)
    if not words.strip():
        raise LogError(f"{label} must not be blank")
    return words


def _said(value: object, label: str) -> Said:
    fields = obj(value, label)
    keys(fields, ("en", "ko"), label)
    return Said(en=_words(fields["en"], f"{label}.en"), ko=_words(fields["ko"], f"{label}.ko"))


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
        abilities.append(Ability(_words(fields["id"], f"{at}.id"), _said(fields["name"], f"{at}.name"),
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
    for key in fields:
        if WHOLE.fullmatch(key) is None:
            raise LogError(f"{label} keys must be whole numbers, not {key!r}")
    # Decimal keys are canonical. Check the span against the number supplied
    # before walking it, and never convert a key of unbounded length to int.
    if len(fields) != score.high - score.low + 1:
        raise LogError(f"{label} must hold exactly the scores {score}")
    try:
        ordered = tuple(integer(fields[str(at)], f"{label}.{at}") for at in range(score.low, score.high + 1))
    except KeyError as error:
        raise LogError(f"{label} must hold exactly the scores {score}") from error
    for lower, higher in zip(ordered, ordered[1:]):
        if higher < lower:
            raise LogError(f"{label} must not fall as the score rises")
    return ordered


def _dice(value: object, label: str) -> Dice:
    fields = obj(value, label)
    keys(fields, ("count", "sides"), label)
    dice = Dice(integer(fields["count"], f"{label}.count"), integer(fields["sides"], f"{label}.sides"))
    if dice.count < 1 or dice.sides < 2:
        raise LogError(f"{label} rolls one die of 2 sides at least")
    return dice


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


def _tracks(value: object, label: str) -> Tracks:
    """Each track holds one step at least, so a campaign opens undecided, and
    a round nobody rolled in moves the danger track, so every round moves a
    track (A9)."""
    fields = obj(value, label)
    keys(fields, ("goal", "danger", "idle"), label)
    tracks = Tracks(integer(fields["goal"], f"{label}.goal"), integer(fields["danger"], f"{label}.danger"),
                    integer(fields["idle"], f"{label}.idle"))
    for key, steps in (("goal", tracks.goal), ("danger", tracks.danger)):
        if steps < 1:
            raise LogError(f"{label}.{key} must be 1 at least: a campaign opens undecided")
    if tracks.idle < 1:
        raise LogError(f"{label}.idle must be 1 at least: every round moves a track")
    return tracks


def _stakes(value: object, label: str) -> Stakes:
    """A success moves the goal track and a failure the danger track, one
    step at least each (A7, A8)."""
    fields = obj(value, label)
    keys(fields, ("gain", "danger"), label)
    stakes = Stakes(_range(fields["gain"], f"{label}.gain"), _range(fields["danger"], f"{label}.danger"))
    for key, span in (("gain", stakes.gain), ("danger", stakes.danger)):
        if span.low < 1:
            raise LogError(f"{label}.{key}.low must be 1 at least: every round moves a track")
    return stakes


def _points(value: object, label: str) -> Points:
    """Three whole numbers, none below 0: a campaign never scores less for
    meeting its goal, a success or a survivor."""
    fields = obj(value, label)
    keys(fields, ("goal", "success", "survivor"), label)
    points = Points(integer(fields["goal"], f"{label}.goal"), integer(fields["success"], f"{label}.success"),
                    integer(fields["survivor"], f"{label}.survivor"))
    for key, worth in (("goal", points.goal), ("success", points.success), ("survivor", points.survivor)):
        if worth < 0:
            raise LogError(f"{label}.{key} must be 0 at least")
    return points


def _rules(value: object, label: str) -> tuple[str, ...]:
    rules = tuple(_words(rule, f"{label}[{index}]") for index, rule in enumerate(array(value, label)))
    if not rules:
        raise LogError(f"{label} must be one sentence at least")
    return rules


def ruleset_of(name: str, value: object) -> Ruleset:
    """The ruleset [name] that [value] holds. Any other value is an error that
    names the field."""
    _words(name, "a ruleset's name")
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
                   tracks=_tracks(fields["tracks"], f"{name}.tracks"),
                   option=_stakes(fields["option"], f"{name}.option"),
                   points=_points(fields["points"], f"{name}.points"),
                   rules=_rules(fields["rules"], f"{name}.rules"))


def _said_to_json(said: Said) -> dict[str, object]:
    return {"en": said.en, "ko": said.ko}


def _range_to_json(span: Range) -> dict[str, object]:
    return {"low": span.low, "high": span.high}


def ruleset_to_json(ruleset: Ruleset) -> dict[str, object]:
    """The file that ruleset_of reads as [ruleset]: ruleset_of(name, ruleset_to_json(r)) is r."""
    return {
        "labels": {"title": _said_to_json(ruleset.title), "about": _said_to_json(ruleset.about)},
        "abilities": [{"id": ability.id, "name": _said_to_json(ability.name), "short": _said_to_json(ability.short)}
                      for ability in ruleset.abilities],
        "score": _range_to_json(ruleset.score),
        "deal": {"count": ruleset.deal.count, "sides": ruleset.deal.sides, "dropped": ruleset.deal.dropped},
        "modifiers": {str(ruleset.score.low + index): modifier for index, modifier in enumerate(ruleset.modifiers)},
        "dice": {"count": ruleset.dice.count, "sides": ruleset.dice.sides},
        "hp": {"base": ruleset.hp.base, "ability": ruleset.hp.ability, "floor": ruleset.hp.floor},
        "dc": _range_to_json(ruleset.dc), "scene_hp": _range_to_json(ruleset.scene_hp),
        "tracks": {"goal": ruleset.tracks.goal, "danger": ruleset.tracks.danger, "idle": ruleset.tracks.idle},
        "option": {"gain": _range_to_json(ruleset.option.gain), "danger": _range_to_json(ruleset.option.danger)},
        "points": {"goal": ruleset.points.goal, "success": ruleset.points.success,
                   "survivor": ruleset.points.survivor},
        "rules": list(ruleset.rules)}


@dataclass(frozen=True, slots=True)
class Difficulty:
    """How a scenario designer narrows a ruleset for one campaign (RFC: the
    TRPG game master agrees each campaign with a scenario designer, §3.2):
    the length of each track, and the ranges of a check's difficulty, of a
    choice's gain and danger, and of a failure's hit point change."""

    tracks: Tracks
    dc: Range
    option: Stakes
    scene_hp: Range


# What a difficulty holds, field by field.
DIFFICULTY = ("tracks", "dc", "option", "scene_hp")


def difficulty_of(value: object, label: str) -> Difficulty:
    """The difficulty [value] holds, every field present and no other, read
    by the readers of a ruleset file's same fields. Any other value is an
    error that names the field. How it sits in a ruleset is design_problem's."""
    fields = obj(value, label)
    keys(fields, DIFFICULTY, label)
    return Difficulty(_tracks(fields["tracks"], f"{label}.tracks"), _range(fields["dc"], f"{label}.dc"),
                      _stakes(fields["option"], f"{label}.option"), _range(fields["scene_hp"], f"{label}.scene_hp"))


def difficulty_to_json(difficulty: Difficulty) -> dict[str, object]:
    """The value difficulty_of reads as [difficulty]."""
    tracks, option = difficulty.tracks, difficulty.option
    return {"tracks": {"goal": tracks.goal, "danger": tracks.danger, "idle": tracks.idle},
            "dc": _range_to_json(difficulty.dc),
            "option": {"gain": _range_to_json(option.gain), "danger": _range_to_json(option.danger)},
            "scene_hp": _range_to_json(difficulty.scene_hp)}


def design_problem(difficulty: Difficulty, ruleset: Ruleset, label: str) -> str | None:
    """Why [difficulty] is not within [ruleset], naming the field, or None:
    proofs/trpg_rules' design_within, and the difficulty class beside it.
    Each track is one step at least and no longer than the ruleset's, and
    each range stands upright within the ruleset's. difficulty_of refuses a
    track under one step and a range upside down as it reads a file; this
    checks a difficulty however it was made. A ruleset narrowed by one this
    takes keeps every assumption (D1). Whether it makes the campaign easy or
    hard is the designer's to judge. The difficulty class has no law, so its
    check lives here only."""
    for key, steps, most in (("goal", difficulty.tracks.goal, ruleset.tracks.goal),
                             ("danger", difficulty.tracks.danger, ruleset.tracks.danger),
                             ("idle", difficulty.tracks.idle, ruleset.tracks.idle)):
        if steps < 1:
            return f"{label}.tracks.{key} must be 1 at least"
        if steps > most:
            return f"{label}.tracks.{key} {steps} is longer than {ruleset.name}'s {most}"
    for key, span, bounds in (("dc", difficulty.dc, ruleset.dc),
                              ("option.gain", difficulty.option.gain, ruleset.option.gain),
                              ("option.danger", difficulty.option.danger, ruleset.option.danger),
                              ("scene_hp", difficulty.scene_hp, ruleset.scene_hp)):
        if span.low > span.high:
            return f"{label}.{key}.low must not be above {label}.{key}.high"
        if not span.within(bounds):
            return f"{label}.{key} {span} reaches past {ruleset.name}'s {bounds}"
    return None


def apply_design(difficulty: Difficulty, ruleset: Ruleset) -> Ruleset:
    """[ruleset] narrowed by [difficulty]: everything else stays."""
    return replace(ruleset, tracks=difficulty.tracks, dc=difficulty.dc, option=difficulty.option,
                   scene_hp=difficulty.scene_hp)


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


def _unique(pairs: list[tuple[str, object]]) -> dict[str, object]:
    """A JSON object whose every key is named once. JSON would keep the last
    of two, and a ruleset would say one thing and be read as another."""
    fields = dict(pairs)
    if len(fields) != len(pairs):
        raise LogError(f"a key is named twice among {', '.join(key for key, _ in pairs)}")
    return fields


def _reject_non_finite(constant: str) -> NoReturn:
    raise LogError(f"non-finite JSON constant: {constant}")


def _file(path: Path) -> object:
    """The JSON value of one file, or an error that names the file."""
    try:
        return json.loads(
            path.read_text(encoding="utf-8"),
            object_pairs_hook=_unique,
            parse_constant=_reject_non_finite,
        )
    except (UnicodeDecodeError, json.JSONDecodeError, LogError) as error:
        raise LogError(f"{path.name} is not JSON in UTF-8 with each key once: {error}") from error


def read(folder: Path) -> tuple[Mapping[str, Ruleset], str]:
    """The rulesets of [folder], as rulesets_of reads them."""
    files = {path.stem: _file(path) for path in folder.glob("*.json") if path.name != INDEX}
    return rulesets_of(files, _file(folder / INDEX))


RULESETS, DEFAULT_NAME = read(FOLDER)
DEFAULT = RULESETS[DEFAULT_NAME]
