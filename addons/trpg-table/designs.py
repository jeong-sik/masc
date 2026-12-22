"""What a scenario designer proposes for the next campaign, and what the game
master notes on a proposal (designer RFC §3, §4.1, §5.1).

`<state>/trpg-table/designs/log.jsonl` holds both, outside the campaign
folders: a folder past the last campaign reads as one opened in part, and an
ended campaign takes no write but the next open. A proposal is for the number
the next campaign opens with. Its id is that number and its place among the
proposals for it, so `4-2` is the second proposal for campaign 4: the log
counts it, and no id is drawn at random."""
from __future__ import annotations

from dataclasses import dataclass
from enum import StrEnum
from pathlib import Path
import re
from typing import Mapping, TypeAlias, assert_never

from records import Log as AppendOnlyLog, LogError
from rules import Ruleset
from rulesets import Difficulty, apply_design, design_problem, difficulty_of, difficulty_to_json
from strict import integer, keys, named, obj, real, text

FOLDER = "designs"
# How many digits each number of an id has at most. Python refuses to read an
# integer of more than 4300 digits, so an id with no bound could stop the worker.
DIGITS = 9
_NUMBER = f"[1-9][0-9]{{0,{DIGITS - 1}}}"
# How an id is written: the campaign's number, then the proposal's place, each from 1.
_ID = re.compile(f"({_NUMBER})-({_NUMBER})")


@dataclass(frozen=True, slots=True)
class ProposalId:
    campaign: int
    order: int

    def __str__(self) -> str:
        return f"{self.campaign}-{self.order}"


def proposal_id_of(value: object, label: str) -> ProposalId:
    """An id as a tool, an action or the log names it."""
    found = _ID.fullmatch(text(value, label))
    if found is None:
        raise LogError(f"{label} is a campaign's number and a proposal's place, such as 4-2, "
                       f"each of {DIGITS} digits at most")
    return ProposalId(int(found[1]), int(found[2]))


def _numbered(campaign: int, order: int) -> ProposalId:
    """An id the log names by its two numbers, which count from 1 as a
    written id does."""
    if campaign < 1 or order < 1:
        raise LogError(f"a proposal's campaign and place count from 1, not {campaign} and {order}")
    return ProposalId(campaign, order)


@dataclass(frozen=True, slots=True)
class Proposed:
    """A designer's proposal for campaign [proposal.campaign]: its premise and
    goal, the package ruleset it narrows and how, and why."""

    proposal: ProposalId
    by: str
    at: float
    premise: str
    goal: str
    ruleset: str
    difficulty: Difficulty
    reason: str


@dataclass(frozen=True, slots=True)
class Noted:
    """What the game master says a proposal is at odds with."""

    proposal: ProposalId
    by: str
    at: float
    note: str


Design: TypeAlias = Proposed | Noted


class Kind(StrEnum):
    PROPOSED = "design_proposed"
    NOTED = "design_noted"


_PROPOSED = ("kind", "campaign", "order", "by", "at", "premise", "goal", "ruleset", "difficulty", "reason")
_NOTED = ("kind", "proposal", "by", "at", "note")


def design_to_json(design: Design) -> dict[str, object]:
    match design:
        case Proposed(proposal, by, at, premise, goal, ruleset, difficulty, reason):
            return {"kind": Kind.PROPOSED.value, "campaign": proposal.campaign, "order": proposal.order, "by": by,
                    "at": at, "premise": premise, "goal": goal, "ruleset": ruleset,
                    "difficulty": difficulty_to_json(difficulty), "reason": reason}
        case Noted(proposal, by, at, note):
            return {"kind": Kind.NOTED.value, "proposal": str(proposal), "by": by, "at": at, "note": note}
        case _:
            assert_never(design)


def design_of_json(value: object) -> Design:
    fields = obj(value, "design")
    kind = named(Kind, fields.get("kind"))
    match kind:
        case Kind.PROPOSED:
            keys(fields, _PROPOSED, kind.value)
            return Proposed(_numbered(integer(fields["campaign"], "campaign"), integer(fields["order"], "order")),
                            text(fields["by"], "by"), real(fields["at"], "at"), text(fields["premise"], "premise"),
                            text(fields["goal"], "goal"), text(fields["ruleset"], "ruleset"),
                            difficulty_of(fields["difficulty"], "difficulty"), text(fields["reason"], "reason"))
        case Kind.NOTED:
            keys(fields, _NOTED, kind.value)
            return Noted(proposal_id_of(fields["proposal"], "proposal"), text(fields["by"], "by"),
                         real(fields["at"], "at"), text(fields["note"], "note"))
        case None:
            raise LogError(f"a design line has no kind {fields.get('kind')!r}")
        case _:
            assert_never(kind)


@dataclass(frozen=True, slots=True)
class Designs:
    """Every proposal and note so far, in the order they were written."""

    proposals: tuple[Proposed, ...]
    notes: tuple[Noted, ...]

    def proposal(self, proposal: ProposalId) -> Proposed | None:
        return next((p for p in self.proposals if p.proposal == proposal), None)

    def proposed_for(self, campaign: int) -> tuple[Proposed, ...]:
        return tuple(p for p in self.proposals if p.proposal.campaign == campaign)

    def noted_for(self, campaign: int) -> tuple[Noted, ...]:
        return tuple(n for n in self.notes if n.proposal.campaign == campaign)


NONE = Designs((), ())


def step(designs: Designs, design: Design) -> Designs:
    """The proposals and notes after one more line. A proposal takes the next
    place for its campaign, and a note names the latest proposal for its
    campaign, so a note on the latest proposal was written after it."""
    match design:
        case Proposed(proposal):
            place = len(designs.proposed_for(proposal.campaign)) + 1
            if proposal.order != place:
                raise LogError(f"proposal {proposal} follows {place - 1} proposals for campaign {proposal.campaign}")
            return Designs((*designs.proposals, design), designs.notes)
        case Noted(proposal):
            if designs.proposal(proposal) is None:
                raise LogError(f"a note names proposal {proposal}, which no line proposes")
            latest = designs.proposed_for(proposal.campaign)[-1].proposal
            if latest != proposal:
                raise LogError(f"a note names proposal {proposal}, and {latest} was proposed after it")
            return Designs(designs.proposals, (*designs.notes, design))
        case _:
            assert_never(design)


def fold(lines: list[Design]) -> Designs:
    designs = NONE
    for design in lines:
        designs = step(designs, design)
    return designs


class DesignLogError(LogError):
    """The design log cannot be read. The design tools and an open from a
    design stop, and the campaigns go on (§5.1)."""


class DesignLog:
    """The log at `<state>/trpg-table/designs/log.jsonl`. One write is one line."""

    def __init__(self, folder: Path, *, state_dir: Path | None = None):
        self.path = folder / "log.jsonl"
        self._log = AppendOnlyLog[Design](folder, design_to_json, design_of_json, state_dir=state_dir)
        # How many lines are folded, the last of them, and what they fold to. The
        # shared log hands back the lines it decoded before as the same objects,
        # and decodes every line again when the file changed under it.
        self._folded: tuple[int, Design | None, Designs] = (0, None, NONE)

    def read(self) -> Designs:
        """The proposals and notes. Only the lines after the ones folded before
        are folded, unless the lines before are no longer the same."""
        try:
            lines = self._log.read()
            count, last, designs = self._folded
            if count > len(lines) or (count > 0 and lines[count - 1] is not last):
                count, designs = 0, NONE
            for design in lines[count:]:
                designs = step(designs, design)
        # A line that is not a design and a file the system cannot read stop the designs alike: the
        # campaigns go on (§5.1). Said here once, so an action and a Keeper tool say the same.
        except (LogError, OSError) as error:
            raise DesignLogError(f"the design log cannot be read: {error}") from error
        self._folded = (len(lines), lines[-1] if lines else None, designs)
        return designs

    def require_synced(self) -> None:
        self._log.require_synced()

    def append(self, design: Design) -> None:
        self._log.append([design])


def _one_line(value: str, label: str) -> str | None:
    if not value.strip():
        return f"{label} must not be blank"
    if len(value.strip().splitlines()) != 1:
        return f"{label} is one line of text"
    return None


def proposal_problem(premise: str, goal: str, reason: str, ruleset: str, difficulty: Difficulty,
                     rulesets: Mapping[str, Ruleset]) -> str | None:
    """Why a proposal is refused, naming the field, or None (§3.3): a blank
    premise, goal or reason, a ruleset the package does not hold, or a
    difficulty outside it."""
    if not premise.strip():
        return "premise must not be blank"
    for value, label in ((goal, "goal"), (reason, "reason")):
        problem = _one_line(value, label)
        if problem is not None:
            return problem
    base = rulesets.get(ruleset)
    if base is None:
        return f"ruleset is one of {', '.join(rulesets)}, not {ruleset}"
    return design_problem(difficulty, base, "difficulty")


def note_problem(designs: Designs, campaign: int, proposal: ProposalId, note: str) -> str | None:
    """Why a note is refused, or None (§4.1): it names a proposal the log does
    not hold, one for a campaign other than [campaign], the next to open, or
    one a later proposal followed."""
    if designs.proposal(proposal) is None:
        return f"proposal {proposal} is not in the design log"
    if proposal.campaign != campaign:
        return (f"proposal {proposal} is for campaign {proposal.campaign}; notes go to proposals for "
                f"campaign {campaign}, the next to open")
    latest = designs.proposed_for(campaign)[-1].proposal
    if latest != proposal:
        return f"proposal {latest} followed {proposal}; a note goes to the latest proposal"
    if not note.strip():
        return "note must not be blank"
    return None


def narrowed(designs: Designs, campaign: int, proposal: ProposalId,
             rulesets: Mapping[str, Ruleset]) -> tuple[Proposed, Ruleset] | str:
    """The proposal campaign [campaign] opens from and the ruleset it narrows
    to, or why it cannot open from it. It is checked again as it opens: the
    package's ruleset may have changed since it was proposed (§4.4)."""
    found = designs.proposal(proposal)
    if found is None:
        return f"design {proposal} is not in the design log"
    if proposal.campaign != campaign:
        return f"design {proposal} is for campaign {proposal.campaign}, and campaign {campaign} opens next"
    base = rulesets.get(found.ruleset)
    if base is None:
        return f"design {proposal} narrows ruleset {found.ruleset}, which the package no longer holds"
    problem = design_problem(found.difficulty, base, "difficulty")
    if problem is not None:
        return f"design {proposal}: {problem}"
    return found, apply_design(found.difficulty, base)
