"""What a narrator's answer holds, as schemas/narrate.json writes it once.

The file holds two answers: a scene with its choices, and the epilogue of a
campaign whose end is decided. The host checks the model's answer against
that file (lane.toml), and the worker reads it here as it starts: the fields
of each answer, how many choices a scene offers, and how far a choice's
numbers may go. A ruleset's ranges must lie within the file's, whether the
package carries the ruleset or a campaign's log does (covered): the host
refuses an answer past the file's ranges whatever the ruleset allows. Each
narration request carries the one answer it asks for, with the ranges and
abilities of the table's ruleset (schema_of), and the host checks the answer
against that too."""
from __future__ import annotations

from dataclasses import dataclass
import json
from pathlib import Path
from typing import Iterable, NoReturn

from records import LogError
from rules import Range, Ruleset
from rulesets import RULESETS
from strict import array, integer, obj, text

SCHEMA = Path(__file__).resolve().parent / "schemas" / "narrate.json"
SCENE, EPILOGUE = "Scene", "Epilogue"


def _range_of(schema: object, label: str, low_name: str = "minimum", high_name: str = "maximum") -> Range:
    number = obj(schema, label)
    low = integer(number.get(low_name), f"{label}.{low_name}")
    high = integer(number.get(high_name), f"{label}.{high_name}")
    if low > high:
        raise LogError(f"{label} has a {low_name} above its {high_name}")
    return Range(low, high)


def _fields_of(branch: dict[str, object], label: str) -> tuple[str, ...]:
    """The fields an answer holds. The table reads every field it holds, so
    one the schema does not require is an error."""
    properties = obj(branch.get("properties"), f"{label}.properties")
    fields = tuple(text(name, f"{label}.required[]") for name in array(branch.get("required"), f"{label}.required"))
    if sorted(fields) != sorted(properties):
        raise LogError(f"narrate.json requires {sorted(fields)} of {label}, which holds {sorted(properties)}")
    return fields


@dataclass(frozen=True, slots=True)
class Bounds:
    """The fields of each answer, how many choices a scene offers, and how
    far each number of a choice may go."""

    scene: tuple[str, ...]
    epilogue: tuple[str, ...]
    option: tuple[str, ...]
    options: Range
    dc: Range
    gain: Range
    hp_delta: Range
    danger: Range


def _branches(schema: object) -> dict[str, dict[str, object]]:
    """The two answers of the file, by title."""
    top = obj(schema, "narrate.json")
    found = {text(obj(branch, "oneOf[]").get("title"), "oneOf[].title"): obj(branch, "oneOf[]")
             for branch in array(top.get("oneOf"), "narrate.json.oneOf")}
    if sorted(found) != sorted((SCENE, EPILOGUE)):
        raise LogError(f"narrate.json answers {sorted(found)}, not {sorted((SCENE, EPILOGUE))}")
    return found


def bounds_of(schema: object) -> Bounds:
    """The bounds narrate.json sets. A number without a minimum and a maximum
    is an error. A choice's item is the one field it may leave out."""
    branches = _branches(schema)
    scene = branches[SCENE]
    options = obj(obj(scene.get("properties"), "Scene.properties").get("options"), "options")
    item = obj(options.get("items"), "options.items")
    numbers = obj(item.get("properties"), "options.items.properties")
    required = tuple(text(name, "options.items.required[]") for name in array(item.get("required"), "required"))
    if sorted((*required, "item")) != sorted(numbers):
        raise LogError(f"narrate.json requires {sorted(required)} of a choice that holds {sorted(numbers)}")
    return Bounds(_fields_of(scene, SCENE), _fields_of(branches[EPILOGUE], EPILOGUE), tuple(sorted(numbers)),
                  _range_of(options, "options", "minItems", "maxItems"),
                  _range_of(numbers.get("dc"), "dc"), _range_of(numbers.get("gain"), "gain"),
                  _range_of(numbers.get("hp_delta"), "hp_delta"), _range_of(numbers.get("danger"), "danger"))


def covered(rulesets: Iterable[Ruleset], bounds: Bounds) -> None:
    """The schema's ranges hold every ruleset's. The host checks an answer
    against the schema too, so a ruleset reaching past it would have scenes
    the rules accept refused by the host. Any other ruleset is an error."""
    for ruleset in rulesets:
        for name, theirs, ours in (("dc", ruleset.dc, bounds.dc), ("scene_hp", ruleset.scene_hp, bounds.hp_delta),
                                   ("option.gain", ruleset.option.gain, bounds.gain),
                                   ("option.danger", ruleset.option.danger, bounds.danger)):
            if not theirs.within(ours):
                raise LogError(f"{ruleset.name}.{name} {theirs} reaches past narrate.json's {ours}")


def _reject_non_finite(constant: str) -> NoReturn:
    raise LogError(f"non-finite JSON constant: {constant}")


def _loads(raw: str) -> object:
    return json.loads(raw, parse_constant=_reject_non_finite)


BASE = _loads(SCHEMA.read_text(encoding="utf-8"))
BOUNDS = bounds_of(BASE)
covered(RULESETS.values(), BOUNDS)


def _bounded(number: object, span: Range, label: str) -> None:
    fields = obj(number, label)
    fields["minimum"], fields["maximum"] = span.low, span.high


def schema_of(ruleset: Ruleset, epilogue: bool) -> dict[str, object]:
    """The one answer a request asks for: the epilogue of a campaign whose end
    is decided, or a scene whose choices roll [ruleset]'s abilities within
    its ranges."""
    branch = obj(_loads(json.dumps(_branches(BASE)[EPILOGUE if epilogue else SCENE], allow_nan=False)), "answer")
    if epilogue:
        return branch
    options = obj(obj(branch["properties"], "properties")["options"], "options")
    numbers = obj(obj(options["items"], "options.items")["properties"], "options.items.properties")
    _bounded(numbers["dc"], ruleset.dc, "dc")
    _bounded(numbers["gain"], ruleset.option.gain, "gain")
    _bounded(numbers["hp_delta"], ruleset.scene_hp, "hp_delta")
    _bounded(numbers["danger"], ruleset.option.danger, "danger")
    obj(numbers["ability"], "ability")["enum"] = [ability.id for ability in ruleset.abilities]
    return branch
