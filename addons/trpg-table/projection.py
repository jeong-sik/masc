"""Rows the table publishes on every observation.

Every row is computed from the log. The scene rows hold only what a scene
said, so they change once per round: a Patchbay cable from the `scene`
output wakes the party when a scene is narrated, not each time a seat
declares."""
from __future__ import annotations

import hashlib
import json

from rules import Ability
from table import Declaration, Table

SCENES = "trpg/scene"
CHARACTERS = "trpg/characters"
DECLARATIONS = "trpg/declarations"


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
    out: list[dict[str, object]] = []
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
    return out
