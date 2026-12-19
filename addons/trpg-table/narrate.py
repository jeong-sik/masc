"""The narration the table asks the host for, and the reading of its answer.

A request is a function of the table, so the worker lists the same body after
a restart. The answer is read strictly: a scene the rules cannot apply is
refused with a reason, never repaired.

What a scene holds, and how far its numbers go, is in scenes.py. The
table's ruleset fills the prompt and judges the answer."""
from __future__ import annotations

from dataclasses import dataclass
import json
import re
from typing import Callable, cast

from records import InvalidResult, LogError

from events import Chose, HeldBack, Option
from rules import Character, Ruleset
from scenes import BOUNDS, schema_of
from table import Declaration, Result, Scene, Table

OUTPUT = "narrate"
Fits = Callable[[dict[str, object]], bool]


# What prompts/narrate.md leaves to the ruleset, each by the token that stands for it. One pass finds
# them all, so neither what fills a token nor what is left around one is read as another token.
TOKENS = ("{{dc_min}}", "{{dc_max}}", "{{hp_delta_min}}", "{{hp_delta_max}}", "{{gain_min}}", "{{gain_max}}",
          "{{danger_min}}", "{{danger_max}}", "{{options_min}}", "{{options_max}}", "{{rules}}")
TOKEN = re.compile("|".join(re.escape(token) for token in TOKENS))


def _said(ruleset: Ruleset) -> tuple[str, ...]:
    """What [ruleset] puts where each of TOKENS stands, in their order."""
    return (str(ruleset.dc.low), str(ruleset.dc.high), str(ruleset.scene_hp.low), str(ruleset.scene_hp.high),
            str(ruleset.option.gain.low), str(ruleset.option.gain.high), str(ruleset.option.danger.low),
            str(ruleset.option.danger.high), str(BOUNDS.options.low), str(BOUNDS.options.high),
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
    options: tuple[Option, ...]


@dataclass(frozen=True, slots=True)
class EpilogueDraft:
    """The story of a decided end, as the model wrote it."""

    narration: str
    epilogue: str


def target_of(table: Table) -> int:
    """The round of the narration being asked for, or of the one the next
    completed round will ask for."""
    return table.round_no + 1 if table.pending is None else table.pending.round_no


def _option(option: Option) -> dict[str, object]:
    return {"text": option.text, "ability": option.ability, "dc": option.dc, "gain": option.gain,
            "hp_delta": option.hp_delta, "danger": option.danger, "item": option.item}


def _scene(scene: Scene) -> dict[str, object]:
    return {"narration": scene.narration, "situation": scene.situation,
            "options": [_option(option) for option in scene.options]}


def _declaration(table: Table, declaration: Declaration) -> dict[str, object]:
    held: dict[str, object] = {"seat": declaration.seat, "intent": declaration.intent, "option": None,
                               "choice": None, "dice": None, "modifier": None, "total": None, "dc": None,
                               "success": None}
    match declaration.taken:
        case Chose(option, roll):
            scene = table.scene_of(declaration.round_no)
            choice = None if scene is None else scene.options[option - 1].text
            return {**held, "option": option, "choice": choice, "dice": list(roll.dice), "modifier": roll.modifier,
                    "total": roll.total, "dc": roll.dc, "success": roll.success}
        case HeldBack():
            return held


def _result(result: Result) -> dict[str, object]:
    return {"goal": result.goal, "danger": result.danger,
            "lost": [{"seat": seat, "hp": hp} for seat, hp in result.lost],
            "found": [{"seat": seat, "item": item} for seat, item in result.found]}


def _round(table: Table, round_no: int) -> dict[str, object]:
    scene = table.scene_of(round_no)
    counted = next((result for result in table.results if result.round_no == round_no), None)
    return {"round": round_no, **(_scene(scene) if scene is not None else {}),
            "declarations": [_declaration(table, d) for d in table.declarations if d.round_no == round_no],
            "result": None if counted is None else _result(counted)}


def _party(table: Table) -> tuple[Character, ...]:
    """Keep the same party for the request and its reply, even if someone sits mid-scene."""
    return table.pending.party if table.pending is not None else table.characters


def payload(table: Table, history: int) -> dict[str, object]:
    """What the model is told. [history] is how many rounds before the last
    scene are told in full."""
    target = target_of(table)
    last = table.scene_of(target - 1)
    stall = table.stall if table.stall is not None and table.stall.round_no == target else None
    counted = next((result for result in table.results if result.round_no == target - 1), None)
    tracks = table.ruleset.tracks
    return {"language": table.language, "premise": table.premise, "goal": table.goal, "round": target,
            "party": [{"seat": c.seat, "name": c.name, "operator": c.operator, "hp": c.hp, "max_hp": table.max_hp_of(c),
                       "down": c.down, "items": list(c.items), "abilities": c.abilities.to_json()}
                      for c in _party(table)],
            "tracks": {"goal": {"value": table.goal_track, "length": tracks.goal},
                       "danger": {"value": table.danger_track, "length": tracks.danger}},
            "history": [_round(table, r) for r in range(max(1, target - 1 - history), target - 1)],
            "last_scene": None if last is None else _scene(last),
            "declarations": [_declaration(table, d) for d in table.declarations if d.round_no == target - 1],
            "result": None if counted is None else _result(counted),
            "ending": None if table.decided is None else table.decided.value,
            "refused": None if stall is None else stall.reason,
            "operator_words": None if stall is None else stall.words}


def request(table: Table, template: str, fits: Fits) -> dict[str, object]:
    """The host request for the table's pending narration, its prompt filled
    from [template] by the table's ruleset: a scene with its choices, or the
    epilogue once the end is decided. Rounds are left out of the history,
    oldest first, until the request fits the frame."""
    if table.pending is None:
        raise ValueError("the table waits for no narration")
    system = prompt_of(template, table.ruleset)
    history = max(0, table.pending.round_no - 2)
    schema = schema_of(table.ruleset, table.decided is not None)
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

def _texts(fields: dict[str, object], names: tuple[str, str], label: str) -> tuple[str, ...] | str:
    """The two fields [names] as text with something besides spaces, or why not."""
    values = tuple(fields[name] for name in names)
    if not all(isinstance(value, str) and value.strip() for value in values):
        return f"{label} {names[0]} and {names[1]} are non-blank text"
    return tuple(cast(str, value).strip() for value in values)


def _option_of(value: object, ruleset: Ruleset, index: int) -> Option | str:
    label = f"choice {index}"
    if not isinstance(value, dict):
        return f"{label} is an object"
    fields = cast(dict[str, object], value)
    required = ("text", "ability", "dc", "gain", "hp_delta", "danger")
    if not set(required) <= set(fields) or not set(fields) <= set(BOUNDS.option):
        return f"{label} holds {', '.join(required)} and may hold item"
    words = _texts(fields, ("text", "ability"), f"{label}'s")
    if isinstance(words, str):
        return words
    # The schema leaves item out of a choice that finds nothing; it is never null.
    found: str | None = None
    if "item" in fields:
        item = fields["item"]
        if not (isinstance(item, str) and item.strip()):
            return f"{label}'s item is non-blank text"
        found = item.strip()
    numbers: list[int] = []
    for name, allowed in (("dc", ruleset.dc), ("gain", ruleset.option.gain), ("hp_delta", ruleset.scene_hp),
                          ("danger", ruleset.option.danger)):
        number = fields[name]
        if isinstance(number, bool) or not isinstance(number, int) or not allowed.holds(number):
            return f"{label}'s {name} is an integer in {allowed}"
        numbers.append(number)
    text, ability = words
    if ruleset.ability(ability) is None:
        return f"{label} rolls {ability}, which {ruleset.name} does not score"
    dc, gain, hp_delta, danger = numbers
    return Option(text, ability, dc, gain, hp_delta, danger, found)


def _options_of(value: object, ruleset: Ruleset) -> tuple[Option, ...] | str:
    if not isinstance(value, list) or not BOUNDS.options.holds(len(cast(list[object], value))):
        return f"options is an array of {BOUNDS.options} choices"
    options: list[Option] = []
    for index, raw in enumerate(cast(list[object], value), start=1):
        option = _option_of(raw, ruleset, index)
        if isinstance(option, str):
            return option
        options.append(option)
    if len({option.ability for option in options}) < 2:
        return "the choices roll two abilities at least"
    stakes = [(option.ability, option.dc, option.gain, option.hp_delta, option.danger, option.item)
              for option in options]
    if len(set(stakes)) < len(stakes):
        return "no two choices hold the same ability, numbers and item"
    return tuple(options)


def draft_of(output: object, table: Table) -> Draft | EpilogueDraft | str:
    """What the model wrote: a scene, or once the end is decided its story;
    or why it cannot be the one the table asked for."""
    if not isinstance(output, dict):
        raise InvalidResult("the narrate output must be an object")
    fields = cast(dict[str, object], output)
    if table.decided is not None:
        if set(fields) != set(BOUNDS.epilogue):
            return f"the end is decided: the answer has exactly the fields {sorted(BOUNDS.epilogue)}"
        told = _texts(fields, ("narration", "epilogue"), "the answer's")
        return told if isinstance(told, str) else EpilogueDraft(*told)
    if set(fields) != set(BOUNDS.scene):
        return f"the scene has exactly the fields {sorted(BOUNDS.scene)}"
    words = _texts(fields, ("narration", "situation"), "the scene's")
    if isinstance(words, str):
        return words
    options = _options_of(fields["options"], table.ruleset)
    if isinstance(options, str):
        return options
    return Draft(words[0], words[1], options)
