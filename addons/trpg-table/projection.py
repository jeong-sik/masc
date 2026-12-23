"""Rows the table publishes on every observation.

Every row is computed from the log. The scene rows hold only what a scene
said, so they change once per round: a Patchbay cable from the `scene`
output wakes the party when a scene is narrated, not each time a seat
declares. What moves between scenes, such as whose turn it is and whether
the campaign ended, is the table's one status row."""
from __future__ import annotations

from functools import cached_property
import hashlib
import json
import sys
from typing import TYPE_CHECKING, NamedTuple

from designs import Designs
from endings import decision_name, ending_to_json
from events import Chose, HeldBack
from exports import design_of, option_of, proposal_of, view
from table import Declaration, Table
from tally import Tally, tally_to_json

if TYPE_CHECKING:
    from flow import CampaignSnapshot

# The time whose text is the longest: a sign, 17 digits, the point and an exponent of three digits.
# A write is measured with the times that may follow it at this length.
WIDEST_TIME = -sys.float_info.min
SCENES = "trpg/scene"
CHARACTERS = "trpg/characters"
DECLARATIONS = "trpg/declarations"
TABLE = "trpg/table"
CAMPAIGNS = "trpg/campaigns"
DESIGN = "trpg/design"
DESIGN_NOTES = "trpg/design-notes"


def row(lane: str, subject: str, title: str, observed_at: float, fields: dict[str, object],
         kind: str = "value") -> dict[str, object]:
    encoded = json.dumps([lane, subject], separators=(",", ":"), allow_nan=False).encode("utf-8")
    return {"id": hashlib.sha256(encoded).hexdigest(), "lane_id": lane, "kind": kind, "title": title,
            "observed_at": observed_at, "subject_id": subject, "clock": None, "actor": None,
            "fields": fields, "evidence": [], "related_ids": []}


def _declaration(declaration: Declaration) -> dict[str, object]:
    roll = declaration.roll
    match declaration.taken:
        case Chose(option, _):
            taken: int | None = option
        case HeldBack():
            taken = None
    return {"round": declaration.round_no, "seat": declaration.seat, "intent": declaration.intent,
            "option": taken,
            "dice": None if roll is None else list(roll.dice), "modifier": None if roll is None else roll.modifier,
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
    out: list[dict[str, object]] = [row(TABLE, campaign, f"Table {campaign}", table.at,
                                         {"campaign": campaign, "goal": table.goal, "then": table.then.value,
                                          "round": table.round_no,
                                          "ended": None if table.ended is None else ending_to_json(table.ended),
                                          "narration_pending": table.pending is not None,
                                          "stalled": table.decision is not None,
                                          "operator_question_open": table.operator_ask is not None,
                                          "round_closed": table.resolving, "seats_open": not table.closed,
                                          "goal_track": table.goal_track, "goal_length": table.ruleset.tracks.goal,
                                          "danger_track": table.danger_track,
                                          "danger_length": table.ruleset.tracks.danger,
                                          "decided": decision_name(table.decided),
                                          "waiting_for": list(table.waiting_for()),
                                          "scenes": len(table.scenes), "declarations": len(table.declarations),
                                          # The oldest picture the host is drawing, and when it was asked.
                                          "picture_open": None if not table.drawing else {
                                              "round": table.drawing[0].round_no,
                                              "asked_at": table.drawing[0].asked_at},
                                          # The latest picture refused for this campaign, and why.
                                          "picture_last_refused": None if table.last_refused is None else {
                                              "round": table.last_refused.round_no,
                                              "reason": table.last_refused.reason,
                                              "at": table.last_refused.at}})]
    for scene in table.scenes:
        out.append(row(SCENES, f"{campaign}/{scene.round_no}", f"Scene {scene.round_no}", scene.at,
                        {"campaign": campaign, "round": scene.round_no, "narration": scene.narration,
                         "situation": scene.situation,
                         "options": [option_of(number, option) for number, option in enumerate(scene.options, start=1)]}))
    for member in table.characters:
        out.append(row(CHARACTERS, f"{campaign}/{member.seat}", member.name, table.at,
                        {"campaign": campaign, "seat": member.seat, "operator": member.operator, "hp": member.hp,
                         "max_hp": table.max_hp_of(member), "down": member.down, "items": list(member.items),
                         "abilities": member.abilities.to_json()}))
    for declaration in table.declarations:
        out.append(row(DECLARATIONS, f"{campaign}/{declaration.round_no}/{declaration.seat}",
                        f"{declaration.seat} · round {declaration.round_no}", declaration.at,
                        {**_declaration(declaration), "campaign": campaign}, kind="event"))
    return out


class CampaignView(NamedTuple):
    rows: list[dict[str, object]]
    summaries: list[dict[str, object]]


def campaign_view(tallies: tuple[Tally, ...], *, latest_seconds: float | None = None) -> CampaignView:
    """One row for each campaign shown. A campaign being played holds only
    what it opened with and what follows it, so its row changes when a
    campaign opens or ends or its then changes, not each round: the rounds,
    the checks and the tracks move on the table's status row. Its result
    and rounds are null until it ends."""
    out: list[dict[str, object]] = []
    summaries: list[dict[str, object]] = []
    for i, tally in enumerate(tallies):
        summary = tally_to_json(tally, seconds=latest_seconds if i == 0 else None)
        summaries.append(summary)
        if tally.finished is None:
            fields: dict[str, object] = {"number": tally.number, "campaign": tally.campaign_id,
                                         "premise": tally.premise, "goal": tally.goal, "ruleset": tally.ruleset,
                                         "design": None if tally.design is None else str(tally.design),
                                         "then": tally.then.value, "rounds": None, "result": None}
            at = tally.opened_at
        else:
            fields, at = summary, tally.finished.at
        out.append(row(CAMPAIGNS, f"campaign/{tally.number}", f"Campaign {tally.number}", at, fields))
    return CampaignView(out, summaries)


def design_rows(designs: Designs | str, number: int) -> list[dict[str, object]]:
    """The latest proposal and the latest note for campaign [number], the next
    to open, a row each (designer RFC §4.2). The proposal row changes when a
    proposal is made, and wakes the game master; the note row changes when a
    note is made, and wakes the designer, and only it counts the notes, so the
    game master's own note never wakes it. Neither row is there before the
    first of its kind, and both go once the campaign opens. A design log that
    cannot be read shows its reason in trpg_table, not here."""
    if isinstance(designs, str):
        return []
    out: list[dict[str, object]] = []
    proposals, notes = designs.proposed_for(number), designs.noted_for(number)
    if proposals:
        last = proposals[-1]
        shown = {key: value for key, value in proposal_of(last).items() if key != "premise"}
        out.append(row(DESIGN, f"design/{number}", f"Design for campaign {number}", last.at,
                        {"number": number, **shown}))
    if notes:
        note = notes[-1]
        out.append(row(DESIGN_NOTES, f"design-notes/{number}", f"Notes for campaign {number}", note.at,
                        {"number": number, "proposal": str(note.proposal), "by": note.by, "note": note.note,
                         "notes": len(notes)}))
    return out


class TableView:
    """Render a single campaign snapshot for either side of the host.
    A Keeper read needs no screen or event rows. Admission checks use both
    views, sharing the summaries of the same campaigns."""

    def __init__(self, snapshot: CampaignSnapshot, designs: Designs | str, *, latest_seconds: float | None = None):
        self.snapshot = snapshot
        self.designs = designs
        self.campaigns = campaign_view(snapshot.tallies, latest_seconds=latest_seconds)

    def rows(self, screen: dict[str, object]) -> list[dict[str, object]]:
        return [*rows(self.snapshot.table), *self.campaigns.rows,
                *design_rows(self.designs, self.snapshot.next), screen]

    @cached_property
    def _design(self) -> dict[str, object]:
        # Shared by the seats of this projection only. Row-only reads skip it.
        return design_of(self.designs, self.snapshot.next, self.snapshot.designs_next)

    def keeper(self, caller: str) -> dict[str, object]:
        return {**view(self.snapshot.table, caller), "campaigns": self.campaigns.summaries,
                "opens_next": self.snapshot.opens_next, "design": self._design}
