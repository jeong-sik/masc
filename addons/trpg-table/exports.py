"""The tools the table exports to Keepers, and the table as one Keeper sees it.

A Keeper never names its seat and never reads a lane. The host tells the
worker who is calling, and that name is the seat. One call shows a Keeper the
scene, its character and the round; one call declares."""
from __future__ import annotations

from endings import Then, ending_to_json
from rules import Character, Check
from rulesets import DEFAULT_NAME, RULESETS
from themes import DEFAULT_THEME, THEMES
from table import Declaration, Scene, Table
from tally import Tally, tally_to_json

OPEN, TABLE, TURN, RESOLVE = "trpg_open", "trpg_table", "trpg_turn", "trpg_resolve"

TEXT: dict[str, object] = {"type": "string", "minLength": 1}
# A ruleset names its abilities, and a campaign is played by the one its log names, so no schema here
# lists them: the host keeps these schemas from the worker's start, and the table checks what it is sent.
ABILITY: dict[str, object] = {**TEXT, "description": f"The id of one ability of the table's ruleset, as {TABLE} "
                                                     "names them"}
# What a campaign opens with, as the OPEN tool and the worker's open action both take it.
PREMISE: dict[str, object] = {**TEXT, "description": "The campaign in a paragraph"}
GOAL: dict[str, object] = {**TEXT, "description": "What the party sets out to achieve, in one line"}
THEN: dict[str, object] = {"type": "string", "enum": list(Then),
                           "description": f"What follows the campaign once it ends: {Then.NEXT} opens the next one, "
                                          f"{Then.STOP} stops. {Then.STOP} when left out"}
LANGUAGE: dict[str, object] = {**TEXT, "description": "The language every scene is written in, such as ko"}
THEME: dict[str, object] = {"type": "string", "enum": list(THEMES),
                            "description": f"The look the screen takes. {DEFAULT_THEME} when left out"}
# A campaign keeps the ruleset it opened with, so naming the package's rulesets here only
# says which a new campaign may open with.
RULESET: dict[str, object] = {"type": "string", "enum": list(RULESETS),
                              "description": f"The rules the campaign is played by. {DEFAULT_NAME} when left out"}


def _closed(properties: dict[str, object], required: tuple[str, ...] = ()) -> dict[str, object]:
    return {"type": "object", "properties": properties, "required": list(required), "additionalProperties": False}


def _tool(name: str, description: str, schema: dict[str, object], readonly: bool) -> dict[str, object]:
    return {"name": name, "description": description, "inputSchema": schema,
            "annotations": {"readOnlyHint": readonly}}


ROUND = {"type": "integer", "minimum": 1, "description": f"The round you just read from {TABLE}"}


TOOLS = [
    _tool(TABLE, "Read the TRPG table as your character sees it: the scene being played, your character, the party "
                 f"and what each declared this round. `your_turn` says whether the table waits for your {TURN}.",
          _closed({}), True),
    _tool(TURN, "Declare what your character sets out to do this round, and the ability it does it with. The table "
                "rolls the dice and the reply carries them: do not describe an outcome the reply does not show. Once a "
                "round. At a table that takes seats as they declare, your first call seats you.",
          _closed({"round": ROUND,
                   "intent": {**TEXT, "description": "What the character sets out to do, in words"},
                   "ability": ABILITY},
                  ("round", "intent", "ability")),
          False),
    _tool(RESOLVE, "Close the round and ask for the next scene. The game master calls it once every character that "
                   "will act has declared. If the operator has a seat, the scene waits for their turn.",
          _closed({"round": ROUND}, ("round",)), False),
    _tool(OPEN, "Open the next campaign and ask for its first scene. One campaign is played at a time: a call "
                "while one is being played is refused. Seats are taken by declaring; the operator takes a seat from "
                "the Add-ons screen. `goal` is what the party sets out to achieve, `then` what follows once the "
                "campaign ends, `theme` the look of the screen, `ruleset` the rules.",
          _closed({"premise": PREMISE, "goal": GOAL, "then": THEN, "language": LANGUAGE, "theme": THEME,
                   "ruleset": RULESET},
                  ("premise", "goal", "language")),
          False),
]
# What a call leaves in the worker's last observation, in the worker's own words.
EFFECTS: dict[str, str] = {TABLE: "reads_only", TURN: "may_change", RESOLVE: "may_change", OPEN: "may_change"}


def _member(table: Table, member: Character, declared: frozenset[str]) -> dict[str, object]:
    return {"seat": member.seat, "name": member.name, "operator": member.operator, "hp": member.hp,
            "max_hp": table.max_hp_of(member), "down": member.down, "items": list(member.items),
            "abilities": member.abilities.to_json(), "declared": member.seat in declared}


def _ruleset(table: Table) -> dict[str, object]:
    """The rules the table plays by, in the campaign's language: the abilities
    a declaration names by id, and the dice a check rolls."""
    ruleset, language = table.ruleset, table.language
    return {"name": ruleset.name, "title": ruleset.title.in_language(language),
            "about": ruleset.about.in_language(language),
            "abilities": [{"id": ability.id, "name": ability.name.in_language(language)}
                          for ability in ruleset.abilities],
            "dice": {"count": ruleset.dice.count, "sides": ruleset.dice.sides}}


def check_of(roll: Check) -> dict[str, object]:
    """A roll as a Keeper and the receipt read it: each die, the modifier, and what they came to."""
    return {"dice": list(roll.dice), "modifier": roll.modifier, "total": roll.total, "dc": roll.dc,
            "success": roll.success}


def _declaration(declaration: Declaration) -> dict[str, object]:
    return {"seat": declaration.seat, "intent": declaration.intent, "ability": declaration.ability,
            "check": None if declaration.roll is None else check_of(declaration.roll)}


def _scene(scene: Scene) -> dict[str, object]:
    return {"round": scene.round_no, "narration": scene.narration, "situation": scene.situation, "dc": scene.dc,
            "prompt": scene.prompt}


def campaigns_of(tallies: tuple[Tally, ...]) -> dict[str, object]:
    """The campaigns trpg_table shows, the last first, and whether the game
    master opens the next one: only once the last campaign ended, asked for
    the next and did not break."""
    last = tallies[0].finished if tallies else None
    return {"campaigns": [tally_to_json(tally) for tally in tallies],
            "opens_next": last is not None and last.opens_next}


def view(table: Table | None, caller: str) -> dict[str, object]:
    """The table as the Keeper named [caller] sees it."""
    if table is None:
        return {"campaign": None, "seat": caller, "at_the_table": False, "seats_open": False, "your_turn": False}
    mine = table.member(caller)
    open_round = table.scene is not None and table.ended is None and not table.resolving
    if mine is None:
        # A table opened with no party seats whoever declares first.
        owed = open_round and not table.closed
    else:
        owed = open_round and not mine.down and not mine.operator and caller not in table.declared_seats()
    declared = table.declared_seats()
    return {
        "campaign": table.campaign_id, "premise": table.premise, "goal": table.goal, "then": table.then.value,
        "language": table.language, "theme": table.theme, "ruleset": _ruleset(table),
        "round": table.round_no, "ended": None if table.ended is None else ending_to_json(table.ended),
        "seat": caller,
        "at_the_table": mine is not None, "seats_open": not table.closed, "your_turn": owed,
        "you": None if mine is None else _member(table, mine, declared),
        "scene": None if table.scene is None else _scene(table.scene),
        "party": [_member(table, member, declared) for member in table.characters],
        "declarations": [_declaration(d) for d in table.declarations if d.round_no == table.round_no],
        "waiting_for": list(table.waiting_for()),
        "round_closed": table.resolving, "narration_pending": table.pending is not None,
        "stalled": table.decision is not None, "operator_question_open": table.operator_ask is not None,
    }
