"""What a scene holds, as schemas/narrate.json writes it once.

The host checks the model's answer against that file (lane.toml), and the
worker reads it here as it starts: the fields of a scene, and how far its
numbers may go. A ruleset's ranges must lie within the file's, whether the
package carries the ruleset or a campaign's log does (covered): the host
refuses a scene past the file's ranges whatever the ruleset allows. Each
narration request carries the file with the ranges of the table's ruleset
(schema_of), and the host checks the answer against that too."""
from __future__ import annotations

import json
from pathlib import Path
from typing import Iterable

from records import LogError
from rules import Range, Ruleset
from rulesets import RULESETS
from strict import array, integer, obj, text

SCHEMA = Path(__file__).resolve().parent / "schemas" / "narrate.json"


def _range_of(schema: object, label: str) -> Range:
    number = obj(schema, label)
    low = integer(number.get("minimum"), f"{label}.minimum")
    high = integer(number.get("maximum"), f"{label}.maximum")
    if low > high:
        raise LogError(f"{label} has a minimum above its maximum")
    return Range(low, high)


def bounds_of(schema: object) -> tuple[tuple[str, ...], Range, Range]:
    """The fields of a scene, how hard its check may be, and by how much it may
    change a seat's hit points. The table reads every field of a scene, so one
    the schema does not require is an error, and so is a number without a
    minimum and a maximum."""
    scene = obj(schema, "narrate.json")
    properties = obj(scene.get("properties"), "properties")
    fields = tuple(text(name, "required[]") for name in array(scene.get("required"), "required"))
    if sorted(fields) != sorted(properties):
        raise LogError(f"narrate.json requires {sorted(fields)} of a scene that holds {sorted(properties)}")
    effect = obj(obj(properties.get("effects"), "effects").get("items"), "effects.items")
    return (fields, _range_of(properties.get("dc"), "dc"),
            _range_of(obj(effect.get("properties"), "effects.items.properties").get("hp_delta"), "hp_delta"))


def covered(rulesets: Iterable[Ruleset], dc: Range, hp_delta: Range) -> None:
    """The schema's ranges hold every ruleset's. The host checks an answer
    against the schema too, so a ruleset reaching past it would have scenes
    the rules accept refused by the host. Any other ruleset is an error."""
    for ruleset in rulesets:
        if not ruleset.dc.within(dc):
            raise LogError(f"{ruleset.name}.dc {ruleset.dc} reaches past narrate.json's dc {dc}")
        if not ruleset.scene_hp.within(hp_delta):
            raise LogError(f"{ruleset.name}.scene_hp {ruleset.scene_hp} reaches past narrate.json's "
                           f"hp_delta {hp_delta}")


BASE = json.loads(SCHEMA.read_text(encoding="utf-8"))
SCENE_FIELDS, DC, HP_DELTA = bounds_of(BASE)
covered(RULESETS.values(), DC, HP_DELTA)


def _bounded(number: object, span: Range, label: str) -> None:
    fields = obj(number, label)
    fields["minimum"], fields["maximum"] = span.low, span.high


def schema_of(ruleset: Ruleset) -> dict[str, object]:
    """schemas/narrate.json with the ranges of [ruleset]: what a scene at a
    table played by it holds, as the request tells the host."""
    schema = obj(json.loads(json.dumps(BASE)), "narrate.json")
    properties = obj(schema["properties"], "properties")
    effect = obj(obj(properties["effects"], "effects")["items"], "effects.items")
    _bounded(properties["dc"], ruleset.dc, "dc")
    _bounded(obj(effect["properties"], "effects.items.properties")["hp_delta"], ruleset.scene_hp, "hp_delta")
    return schema
