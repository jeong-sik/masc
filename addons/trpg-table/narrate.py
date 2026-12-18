"""The narration the table asks the host for, and the reading of its answer.

A request is a function of the table, so the worker lists the same body after
a restart. The answer is read strictly: a scene the rules cannot apply is
refused with a reason, never repaired.

The host checks the model's answer against schemas/narrate.json (lane.toml).
What a scene holds is written there once, and the worker reads it here as it
starts. How far a scene's numbers go is the ruleset's: each request carries
the schema with the ranges of the table's ruleset (schema_of), which the host
checks the answer against as well, so the schema file's ranges hold every
ruleset's (covered). The table's ruleset also fills the prompt and judges the
answer."""
from __future__ import annotations

from dataclasses import dataclass
import json
from pathlib import Path
import re
from typing import Callable, Iterable, cast

from records import InvalidResult, LogError

from events import Effect, effect_of_json
from rules import Character, Range, Ruleset, effects_problem
from rulesets import RULESETS
from strict import array, integer, obj, text
from table import Declaration, Scene, Table

OUTPUT = "narrate"
SCHEMA = Path(__file__).resolve().parent / "schemas" / "narrate.json"
Fits = Callable[[dict[str, object]], bool]


# -- what the schema says of a scene --------------------------------------------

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


# What prompts/narrate.md leaves to the ruleset, each by the token that stands for it. One pass finds
# them all, so neither what fills a token nor what is left around one is read as another token.
TOKENS = ("{{dc_min}}", "{{dc_max}}", "{{hp_delta_min}}", "{{hp_delta_max}}", "{{rules}}")
TOKEN = re.compile("|".join(re.escape(token) for token in TOKENS))


def _said(ruleset: Ruleset) -> tuple[str, ...]:
    """What [ruleset] puts where each of TOKENS stands, in their order."""
    return (str(ruleset.dc.low), str(ruleset.dc.high), str(ruleset.scene_hp.low), str(ruleset.scene_hp.high),
            "\n".join(f"- {rule}" for rule in ruleset.rules))


def template_of(source: str) -> str:
    """The prompt source, once it names every token and no other. Any other
    source is an error as the worker starts, not when a campaign first asks
    for a scene. Every ruleset fills the same tokens, so one that fills for
    one ruleset fills for all."""
    for token in TOKENS:
        if token not in source:
            raise LogError(f"the narrate prompt names no {token}")
    rest = TOKEN.sub("", source)
    if "{{" in rest or "}}" in rest:
        raise LogError("the narrate prompt has a token that stands for nothing")
    return source


def prompt_of(template: str, ruleset: Ruleset) -> str:
    """The prompt [template] gives at a table played by [ruleset]."""
    said: dict[str, str] = dict(zip(TOKENS, _said(ruleset), strict=True))
    return TOKEN.sub(lambda match: said[match.group(0)], template)


@dataclass(frozen=True, slots=True)
class Draft:
    """A scene as the model wrote it, once the rules have accepted it."""

    narration: str
    situation: str
    dc: int
    prompt: str
    ended: bool
    effects: tuple[Effect, ...]


def target_of(table: Table) -> int:
    """The round of the narration being asked for, or of the one the next
    completed round will ask for."""
    return table.round_no + 1 if table.pending is None else table.pending.round_no


def _scene(scene: Scene) -> dict[str, object]:
    return {"narration": scene.narration, "situation": scene.situation, "prompt": scene.prompt, "dc": scene.dc}


def _declaration(declaration: Declaration) -> dict[str, object]:
    roll = declaration.roll
    return {"seat": declaration.seat, "intent": declaration.intent,
            "ability": declaration.ability,
            "dice": None if roll is None else list(roll.dice), "modifier": None if roll is None else roll.modifier,
            "total": None if roll is None else roll.total, "dc": None if roll is None else roll.dc,
            "success": None if roll is None else roll.success}


def _round(table: Table, round_no: int) -> dict[str, object]:
    scene = table.scene_of(round_no)
    return {"round": round_no, **(_scene(scene) if scene is not None else {}),
            "declarations": [_declaration(d) for d in table.declarations if d.round_no == round_no]}


def _party(table: Table) -> tuple[Character, ...]:
    """Keep the same party for the request and its reply, even if someone sits mid-scene."""
    return table.pending.party if table.pending is not None else table.characters


def payload(table: Table, history: int) -> dict[str, object]:
    """What the model is told. [history] is how many rounds before the last
    scene are told in full."""
    target = target_of(table)
    last = table.scene_of(target - 1)
    stall = table.stall if table.stall is not None and table.stall.round_no == target else None
    return {"language": table.language, "premise": table.premise, "round": target,
            "party": [{"seat": c.seat, "name": c.name, "operator": c.operator, "hp": c.hp, "max_hp": table.max_hp_of(c),
                       "down": c.down, "items": list(c.items), "abilities": c.abilities.to_json()}
                      for c in _party(table)],
            "history": [_round(table, r) for r in range(max(1, target - 1 - history), target - 1)],
            "last_scene": None if last is None else _scene(last),
            "declarations": [_declaration(d) for d in table.declarations if d.round_no == target - 1],
            "refused": None if stall is None else stall.reason,
            "operator_words": None if stall is None else stall.words}


def request(table: Table, template: str, fits: Fits) -> dict[str, object]:
    """The host request for the table's pending narration, its prompt filled
    from [template] by the table's ruleset. Rounds are left out of the
    history, oldest first, until the request fits the frame."""
    if table.pending is None:
        raise ValueError("the table waits for no narration")
    system = prompt_of(template, table.ruleset)
    history = max(0, table.pending.round_no - 2)
    schema = schema_of(table.ruleset)
    while True:
        body: dict[str, object] = {
            "kind": "exact_output", "request_id": table.pending.request_id, "output": OUTPUT, "system": system,
            "schema": schema,
            "messages": [{"role": "user", "text": json.dumps(payload(table, history), ensure_ascii=False,
                                                             sort_keys=True, separators=(",", ":"))}]}
        if fits(body) or history == 0:
            return body
        history -= 1


# -- reading the answer --------------------------------------------------------

def draft_of(output: object, table: Table) -> Draft | str:
    """The scene the model wrote, or why it cannot be one."""
    if not isinstance(output, dict):
        raise InvalidResult("the narrate output must be an object")
    fields = cast(dict[str, object], output)
    if set(fields) != set(SCENE_FIELDS):
        return f"the scene has exactly the fields {sorted(SCENE_FIELDS)}"
    narration, situation, prompt, dc, ended, effects = (fields[k] for k in
                                                        ("narration", "situation", "prompt", "dc", "ended", "effects"))
    if not isinstance(narration, str) or not isinstance(situation, str) or not isinstance(prompt, str):
        return "narration, situation and prompt are text"
    if not all(t.strip() for t in (narration, situation, prompt)):
        return "narration, situation and prompt are non-blank text"
    if isinstance(dc, bool) or not isinstance(dc, int) or not table.ruleset.dc.holds(dc):
        return f"dc is an integer in {table.ruleset.dc}"
    if not isinstance(ended, bool):
        return "ended is true or false"
    if not isinstance(effects, list):
        return "effects is an array"
    try:
        applied = tuple(effect_of_json(effect) for effect in cast(list[object], effects))
    except (LogError, ValueError) as error:
        return str(error)
    problem = effects_problem(applied, _party(table), table.ruleset.scene_hp, opening=target_of(table) == 1)
    if problem is not None:
        return problem
    return Draft(narration.strip(), situation.strip(), dc, prompt.strip(), ended, applied)
