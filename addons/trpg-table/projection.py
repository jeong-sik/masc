"""Rows the table publishes on every observation.

Every row is computed from the log. The scene rows hold only what a scene
said, so they change once per round: a Patchbay cable from the `scene`
output wakes the party when a scene is narrated, not each time a seat
declares. What moves between scenes, such as whose turn it is and whether
the campaign ended, is the table's one status row."""
from __future__ import annotations

import hashlib
import json

from rules import Ability
from screen import lines
from table import Declaration, Table

SCENES = "trpg/scene"
CHARACTERS = "trpg/characters"
DECLARATIONS = "trpg/declarations"
TABLE = "trpg/table"
SCREEN = "trpg/screen"


def _row(lane: str, subject: str, title: str, observed_at: float, fields: dict[str, object],
         kind: str = "value") -> dict[str, object]:
    encoded = json.dumps([lane, subject], separators=(",", ":")).encode("utf-8")
    return {"id": hashlib.sha256(encoded).hexdigest(), "lane_id": lane, "kind": kind, "title": title,
            "observed_at": observed_at, "subject_id": subject, "clock": None, "actor": None,
            "fields": fields, "evidence": [], "related_ids": []}


def _declaration(declaration: Declaration) -> dict[str, object]:
    roll = declaration.roll
    return {"round": declaration.round_no, "seat": declaration.seat, "intent": declaration.intent,
            "ability": None if declaration.ability is None else declaration.ability.value,
            "die": None if roll is None else roll.die, "modifier": None if roll is None else roll.modifier,
            "total": None if roll is None else roll.total, "dc": None if roll is None else roll.dc,
            "success": None if roll is None else roll.success}


def rows(table: Table | None) -> list[dict[str, object]]:
    if table is None:
        return []
    campaign = table.campaign_id
    # The table as it stands: whether the campaign ended, whose turn it is,
    # and whether the round still takes declarations. It is a row of the
    # `table` output, not of `scene`, so a declaration or an end does not wake
    # the party through the scene cable.
    out: list[dict[str, object]] = [_row(TABLE, campaign, f"Table {campaign}", table.at,
                                         {"campaign": campaign, "round": table.round_no, "ended": table.ended,
                                          "narration_pending": table.pending is not None,
                                          "stalled": table.decision is not None,
                                          "operator_question_open": table.operator_ask is not None,
                                          "round_closed": table.resolving, "seats_open": not table.closed,
                                          "waiting_for": [] if table.ended is not None or table.scene is None
                                          else sorted(set(table.expected_seats()) - table.declared_seats()),
                                          "scenes": len(table.scenes), "declarations": len(table.declarations)})]
    for scene in table.scenes:
        out.append(_row(SCENES, f"{campaign}/{scene.round_no}", f"Scene {scene.round_no}", scene.at,
                        {"campaign": campaign, "round": scene.round_no, "narration": scene.narration,
                         "situation": scene.situation, "dc": scene.dc, "prompt": scene.prompt}))
    for member in table.characters:
        out.append(_row(CHARACTERS, f"{campaign}/{member.seat}", member.name, table.at,
                        {"campaign": campaign, "seat": member.seat, "operator": member.operator, "hp": member.hp,
                         "max_hp": member.max_hp, "down": member.down, "items": list(member.items),
                         "abilities": {ability.value: member.abilities.score(ability) for ability in Ability}}))
    for declaration in table.declarations:
        out.append(_row(DECLARATIONS, f"{campaign}/{declaration.round_no}/{declaration.seat}",
                        f"{declaration.seat} · round {declaration.round_no}", declaration.at,
                        {**_declaration(declaration), "campaign": campaign}, kind="event"))
    # The table as a screen, one row to a line. No output selects this lane: it
    # changes with every declaration, and a cable from it would wake the party
    # each time a seat declares.
    for number, line in enumerate(lines(table), start=1):
        out.append(_row(SCREEN, f"{campaign}/screen/{number}", f"Screen line {number}", table.at,
                        {"campaign": campaign, "line": number, "text": line["text"], "ink": line["ink"]}))
    return out
