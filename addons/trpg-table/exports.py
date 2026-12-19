"""The tools the table exports to Keepers, and the table as one Keeper sees it.

A Keeper never names its seat and never reads a lane. The host tells the
worker who is calling, and that name is the seat. One call shows a Keeper the
scene, its character and the round; one call declares."""
from __future__ import annotations

from designs import Designs, Noted, Proposed
from endings import Then, decision_name, ending_to_json
from events import Chose, HeldBack, Option
from rules import Character, Check
from rulesets import DEFAULT_NAME, RULESETS, Difficulty, difficulty_to_json
from themes import DEFAULT_THEME, THEMES
from table import Declaration, Result, Scene, Table
from tally import SHOWN, Tally, tally_to_json, tracks_of, tracks_to_json

OPEN, TABLE, TURN, RESOLVE = "trpg_open", "trpg_table", "trpg_turn", "trpg_resolve"
DESIGN, NOTE = "trpg_design", "trpg_design_note"

TEXT: dict[str, object] = {"type": "string", "minLength": 1}
# A ruleset names its abilities, and a campaign is played by the one its log names, so no schema here
# lists them: the host keeps these schemas from the worker's start, and the table checks what it is sent.
ABILITY: dict[str, object] = {**TEXT, "description": f"The id of one ability of the table's ruleset, as {TABLE} "
                                                     "names them"}
# The choice a declaration takes. How many a scene offers is the scene's, so the table checks the number.
OPTION: dict[str, object] = {"type": "integer", "minimum": 1,
                             "description": f"The number of one of the scene's options, from 1, as {TABLE} lists them"}
INTENT: dict[str, object] = {**TEXT, "description": "How the character goes about that option, in your own words"}
# What a campaign opens with, as the OPEN tool and the worker's open action both take it.
PREMISE: dict[str, object] = {**TEXT, "description": "The campaign in a paragraph"}
GOAL: dict[str, object] = {**TEXT, "description": "What the party sets out to achieve, in one line"}
THEN: dict[str, object] = {"type": "string", "enum": list(Then),
                           "description": f"What follows the campaign once it ends: {Then.NEXT} opens the next one, "
                                          f"{Then.DESIGN} opens the next one from a scenario designer's proposal, "
                                          f"{Then.STOP} stops. {Then.STOP} when left out"}
LANGUAGE: dict[str, object] = {**TEXT, "description": "The language every scene is written in, such as ko"}
THEME: dict[str, object] = {"type": "string", "enum": list(THEMES),
                            "description": f"The look the screen takes. {DEFAULT_THEME} when left out"}
PICTURES: dict[str, object] = {"type": "boolean",
                               "description": "true draws a picture of each scene and of the epilogue beside its "
                                              "text, with the model the operator set for pictures. false when left out"}
# A campaign keeps the ruleset it opened with, so naming the package's rulesets here only
# says which a new campaign may open with.
RULESET: dict[str, object] = {"type": "string", "enum": list(RULESETS),
                              "description": f"The rules the campaign is played by. {DEFAULT_NAME} when left out"}
# A proposal always names the ruleset it narrows: left out, the next campaign would change rules nobody chose.
NARROWED: dict[str, object] = {**RULESET, "description": "The ruleset the difficulty narrows. The ended campaign's, "
                                                         "unless the proposal changes the rules"}


def _closed(properties: dict[str, object], required: tuple[str, ...] = ()) -> dict[str, object]:
    return {"type": "object", "properties": properties, "required": list(required), "additionalProperties": False}


# A proposal's id: the number of the campaign it is for, and its place among the proposals for it.
# The schema names no pattern: the host reads an action schema only in the keywords it can check
# (lib/lane_addon/lane_addon_action.ml schema_keys), and refuses the worker otherwise. The table
# reads the id itself (designs.proposal_id_of) and says what is wrong with one.
PROPOSAL: dict[str, object] = {"type": "string",
                               "description": f"A proposal's id as {TABLE} lists it under design, such as 4-2"}
_SPAN = _closed({"low": {"type": "integer"}, "high": {"type": "integer"}}, ("low", "high"))
_STEPS: dict[str, object] = {"type": "integer", "minimum": 1}
# What a designer narrows, as rulesets.difficulty_of reads it. Whether it lies within the ruleset is the table's to say.
DIFFICULTY: dict[str, object] = {
    **_closed({"tracks": _closed({"goal": _STEPS, "danger": _STEPS, "idle": _STEPS}, ("goal", "danger", "idle")),
               "dc": _SPAN, "option": _closed({"gain": _SPAN, "danger": _SPAN}, ("gain", "danger")),
               "scene_hp": _SPAN},
              ("tracks", "dc", "option", "scene_hp")),
    "description": f"How long each track is, and the ranges of a check's difficulty, of an option's gain and "
                   f"danger, and of a failure's hit point change: each within the ruleset's, as {TABLE} lists "
                   "them under design.rulesets"}


def _tool(name: str, description: str, schema: dict[str, object], readonly: bool) -> dict[str, object]:
    return {"name": name, "description": description, "inputSchema": schema,
            "annotations": {"readOnlyHint": readonly}}


ROUND = {"type": "integer", "minimum": 1, "description": f"The round you just read from {TABLE}"}


TOOLS = [
    _tool(TABLE, "Read the TRPG table as your character sees it: the scene being played, your character, the party "
                 f"and what each declared this round. `your_turn` says whether the table waits for your {TURN}.",
          _closed({}), True),
    _tool(TURN, "Take one of the scene's options for your character this round, and say how. The table rolls "
                "the option's ability against its difficulty and the reply carries the dice: do not describe an "
                "outcome the reply does not show. What a success gains and a failure costs is the option's, and "
                "the table counts it once the round closes. Once a round. At a table that takes seats as they "
                "declare, your first call seats you.",
          _closed({"round": ROUND, "option": OPTION, "intent": INTENT}, ("round", "option", "intent")),
          False),
    _tool(RESOLVE, "Close the round and ask for the next scene. The game master calls it once every character that "
                   "will act has declared. If the operator has a seat, the scene waits for their turn.",
          _closed({"round": ROUND}, ("round",)), False),
    _tool(OPEN, "Open the next campaign and ask for its first scene. One campaign is played at a time: a call "
                "while one is being played is refused. Seats are taken by declaring; the operator takes a seat from "
                "the Add-ons screen. Open it one of two ways. Directly: give `premise` and `goal`, what the party "
                "sets out to achieve, and `ruleset`, the rules, if not the default. From a scenario designer's "
                "proposal: give `design`, its id, and none of those three, which come from the proposal. Either "
                "way `then` is what follows once the campaign ends and `theme` the look of the screen.",
          _closed({"premise": PREMISE, "goal": GOAL, "design": PROPOSAL, "then": THEN, "language": LANGUAGE,
                   "theme": THEME, "ruleset": RULESET, "pictures": PICTURES},
                  ("language",)),
          False),
    _tool(DESIGN, "Propose the premise, goal and difficulty of the campaign that opens next. The difficulty "
                  "narrows a ruleset of the package: each track no longer and each range no wider than the "
                  f"ruleset's, as {TABLE} lists them under design.rulesets. Read the campaigns {TABLE} lists and "
                  "the notes on your last proposal first. The reply is the proposal's id; the game master opens "
                  "the campaign from it or notes what is at odds with it.",
          _closed({"premise": PREMISE, "goal": GOAL, "ruleset": NARROWED, "difficulty": DIFFICULTY,
                   "reason": {**TEXT, "description": "Why this difficulty, in one line"}},
                  ("premise", "goal", "ruleset", "difficulty", "reason")),
          False),
    _tool(NOTE, "Note what a proposal for the campaign that opens next is at odds with: the ended campaign's tally, "
                "or its own premise and goal. Note only what you can point at; a proposal with nothing to point at "
                f"is one to open with {OPEN}.",
          _closed({"proposal": PROPOSAL, "note": {**TEXT, "description": "What the proposal is at odds with"}},
                  ("proposal", "note")),
          False),
]
# What a call leaves in the worker's last observation, in the worker's own words.
EFFECTS: dict[str, str] = {TABLE: "reads_only", TURN: "may_change", RESOLVE: "may_change", OPEN: "may_change",
                           DESIGN: "may_change", NOTE: "may_change"}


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
    match declaration.taken:
        case Chose(option, roll):
            return {"seat": declaration.seat, "intent": declaration.intent, "option": option, "check": check_of(roll)}
        case HeldBack():
            return {"seat": declaration.seat, "intent": declaration.intent, "option": None, "check": None}


def option_of(number: int, option: Option) -> dict[str, object]:
    """One choice of a scene as a Keeper and the screen read it: its number
    from 1, what it is, what it rolls and what it puts at stake."""
    return {"option": number, "text": option.text, "ability": option.ability, "dc": option.dc, "gain": option.gain,
            "hp_delta": option.hp_delta, "danger": option.danger, "item": option.item}


def _scene(scene: Scene) -> dict[str, object]:
    return {"round": scene.round_no, "narration": scene.narration, "situation": scene.situation,
            "options": [option_of(number, option) for number, option in enumerate(scene.options, start=1)]}


def result_of(result: Result) -> dict[str, object]:
    """What a round came to, as the table counted it."""
    return {"round": result.round_no, "goal": result.goal, "danger": result.danger,
            "lost": [{"seat": seat, "hp": hp} for seat, hp in result.lost],
            "found": [{"seat": seat, "item": item} for seat, item in result.found]}


def campaigns_of(tallies: tuple[Tally, ...], opens: bool) -> dict[str, object]:
    """The campaigns trpg_table shows, the last first, and whether the game
    master opens the next one: only once the last campaign ended, asked for
    the next and did not break."""
    return {"campaigns": [tally_to_json(tally) for tally in tallies], "opens_next": opens}


def proposal_of(proposal: Proposed) -> dict[str, object]:
    return {"proposal": str(proposal.proposal), "by": proposal.by, "premise": proposal.premise, "goal": proposal.goal,
            "ruleset": proposal.ruleset, "difficulty": difficulty_to_json(proposal.difficulty),
            "reason": proposal.reason}


def note_of(note: Noted) -> dict[str, object]:
    return {"proposal": str(note.proposal), "by": note.by, "note": note.note}


def waits_for_a_design(designs: Designs, number: int, designs_next: bool) -> bool:
    """Whether the open waits for a proposal: the next campaign opens from a
    design, and it has none, or the last note names the last proposal. A
    note names the latest proposal as it is written, so a last note on the
    last proposal came after it: the game master spoke last."""
    proposals, notes = designs.proposed_for(number), designs.noted_for(number)
    return designs_next and (not proposals or (bool(notes) and notes[-1].proposal == proposals[-1].proposal))


def design_of(designs: Designs | str, number: int, designs_next: bool) -> dict[str, object]:
    """What trpg_table shows of the designs (designer RFC §5.3): the number the
    next campaign opens with, whether it opens from a design and waits for
    one, the widest difficulty each ruleset takes, and the proposals and
    notes for that number, the last first. A design log that cannot be read
    shows why, and the campaigns go on."""
    rulesets = [{"name": ruleset.name, "difficulty": difficulty_to_json(Difficulty(ruleset.tracks, ruleset.dc,
                                                                                    ruleset.option, ruleset.scene_hp))}
                for ruleset in RULESETS.values()]
    shown: dict[str, object] = {"next": number, "designs_next": designs_next, "rulesets": rulesets}
    if isinstance(designs, str):
        return {**shown, "waiting": designs_next, "unreadable": designs, "proposals": [], "notes": []}
    return {**shown, "waiting": waits_for_a_design(designs, number, designs_next), "unreadable": None,
            "proposals": [proposal_of(p) for p in reversed(designs.proposed_for(number)[-SHOWN:])],
            "notes": [note_of(n) for n in reversed(designs.noted_for(number)[-SHOWN:])]}


def view(table: Table | None, caller: str) -> dict[str, object]:
    """The table as the Keeper named [caller] sees it."""
    if table is None:
        return {"campaign": None, "seat": caller, "at_the_table": False, "seats_open": False, "your_turn": False}
    mine = table.member(caller)
    open_round = table.scene is not None and table.ended is None and table.decided is None and not table.resolving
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
        "tracks": tracks_to_json(*tracks_of(table)), "last_result": None if not table.results else result_of(table.results[-1]),
        "decided": decision_name(table.decided),
        "party": [_member(table, member, declared) for member in table.characters],
        "declarations": [_declaration(d) for d in table.declarations if d.round_no == table.round_no],
        "waiting_for": list(table.waiting_for()),
        "round_closed": table.resolving, "narration_pending": table.pending is not None,
        "stalled": table.decision is not None, "operator_question_open": table.operator_ask is not None,
    }
