"""What the table does between observations.

An action returns the lines to append, or says why nothing may be written.
The events that belong together are one line of the log, so a round never
waits for a request that was never made, and a write a crash cuts short
leaves nothing of itself behind."""
from __future__ import annotations

from dataclasses import dataclass
import hashlib
import json
from pathlib import Path
import random
from typing import Callable, assert_never

import draws
import narrate as n
from asks import Choice, decision_ask, decision_questions, operator_ask, operator_questions
from answers import (Answered, AskResult, Chose, Output, OutputResult, Response, Skipped, Unanswered, Wrote,
                     ask_result_of, output_result_of, responses_to)
from campaign_folders import Campaigns, OpenPicture, request_of
from campaigns import (Empty, Open, Over, Picture, Play, Playing, State, designs_next, number, opens_next, state_opens_next,
                       transition)
from designs import Design, Designs, Noted, ProposalId, Proposed, narrowed, note_problem
from designs import proposal_problem, step as design_step
from endings import Broken, Cause, Ending, StoppedByOperator, Then, said
from pictures import picture_of
from records import InvalidResult, LogError
from rules import Abilities, Character, Check, Member, Ruleset, abilities_problem, character, check, kept
from rulesets import DEFAULT_NAME as DEFAULT_RULESET, RULESETS, Difficulty
from table import Log, Pending, PictureAsk, Table, advance, step
from tally import SHOWN, Tally, tally_of
from themes import DEFAULT_THEME, THEMES
import events as e

SKIPPED = "holds back and does nothing this round"
# The status the log gives an answer it could not keep.
UNKEEPABLE = "unkeepable"


def dealt(ruleset: Ruleset, seed: int, seat: str) -> Abilities:
    """The scores a seat is dealt when it sits down after the open: for each
    ability of [ruleset], its deal of dice with the lowest `dropped` of them
    left out. The same campaign and seat are always dealt the same scores."""
    deal = ruleset.deal

    def score(ability: str) -> int:
        rng = random.Random(f"{seed}:scores:{seat}:{ability}")
        return kept(deal, tuple(rng.randrange(1, deal.sides + 1) for _ in range(deal.count)))

    return Abilities.of({ability.id: score(ability.id) for ability in ruleset.abilities})


@dataclass(frozen=True, slots=True)
class Refused:
    reason: str


class Unfit(Exception):
    """Lines that are not written: the log cannot keep their text, or the
    worker's replies could not hold the table they leave. The message says
    which; nothing of the lines is on disk."""


@dataclass(frozen=True, slots=True)
class Prompts:
    narrate: str
    draw: str


Lines = tuple[e.Event, ...]
Outcome = Lines | Refused
# Why the worker's replies cannot hold the table some lines leave, or None when they can.
Holds = Callable[[Lines], str | None]


def _digest(*parts: str) -> str:
    return hashlib.sha256("\n".join(parts).encode("utf-8")).hexdigest()


def _unkeepable(lines: Lines) -> str | None:
    """Why the log cannot keep these lines, or None. The log writes a line as
    UTF-8 and refuses one it cannot encode, so that is read before the lines
    are measured or written."""
    for event in lines:
        try:
            json.dumps(e.event_to_json(event), ensure_ascii=False, allow_nan=False).encode("utf-8")
        except (UnicodeEncodeError, ValueError):
            return f"text the log cannot keep: {type(event).__name__} holds text UTF-8 cannot encode"
    return None


def declaration(table: Table, words: Response, choice: Response) -> tuple[str, int] | str:
    """What the operator's seat declares from its two answers: the intent and
    the number of the choice it takes, or why it holds back. A seat declares
    only with what to do in words and one choice of the scene."""
    said = words.text.strip() if isinstance(words, Wrote) else ""
    offered = 0 if table.scene is None else len(table.scene.options)
    picked = choice.choice_ids[0] if isinstance(choice, Chose) and len(choice.choice_ids) == 1 else ""
    if picked not in {str(number) for number in range(1, offered + 1)}:
        return f"{SKIPPED}: the answer named no choice of the scene" if said else SKIPPED
    return (said, int(picked)) if said else f"{SKIPPED}: the answer named a choice but not what to do"


def ending(table: Table, otherwise: Ending) -> Ending:
    """How a campaign ends when it ends now: as its tracks or its party
    decided, or else [otherwise]. Once the end is decided, every road that
    ends the campaign ends it that way."""
    return otherwise if table.decided is None else table.decided


def narration_refused(pending: Pending, reason: str, now: float) -> Lines:
    """A narration that gave no scene, and the question to the operator: ask
    for it again, or end the table."""
    return (e.NarrationRefused(pending.request_id, pending.round_no, reason, now),
            e.DecisionAsked(f"decision-{pending.request_id}", pending.request_id, now))


def decided_refusal(table: Table) -> str:
    """Why nothing is played once the end is decided: the epilogue is all
    that is left."""
    decided = "" if table.decided is None else f" as {said(table.decided)}"
    return f"the campaign is decided{decided}: only its epilogue is left"


def operator_asked(table: Table, round_no: int, now: float) -> e.OperatorAsked:
    """The question to the operator's seat: what it does in round [round_no]."""
    return e.OperatorAsked(f"ask-{table.campaign_id}-{round_no}", round_no, now)


def refusal(state: State) -> str:
    """Why the campaigns in [state] refuse a write. Each state refuses one
    kind of request or another, never both: no campaign takes nothing but an
    open, a campaign being played takes everything but an open, and an ended
    one takes nothing but the next open."""
    match state:
        case Empty():
            return "no campaign is open at this table"
        case Playing(number):
            return f"campaign {number} is being played: one campaign at a time"
        case Over(number, ending):
            return f"campaign {number} ended as {said(ending)}"
        case _:
            assert_never(state)


class Flow:
    def __init__(self, campaigns: Campaigns, prompts: Prompts, fits: n.Fits, holds: Holds):
        self.campaigns = campaigns
        self.prompts = prompts
        self.fits = fits
        self.holds = holds

    def table(self) -> Table | None:
        """The table of the last campaign opened. A log that cannot be read is
        an error, not an empty table."""
        return self.campaigns.current().table

    def read_events(self) -> list[e.Event]:
        """The events of the last campaign opened, as they were written, in order."""
        log = self.campaigns.current().log
        return [] if log is None else log.read()

    def log_path(self, campaign: int | None) -> Path | None | Refused:
        """The log of campaign [campaign], or of the last campaign opened when
        it is None; None before the first campaign."""
        current = self.campaigns.current()
        if campaign is None:
            return None if current.log is None else current.log.path
        if not 1 <= campaign < current.opens:
            return Refused(f"no campaign {campaign} was opened at this table")
        # Read once and let go: an ended campaign's lines are not held for an export.
        return Log(self.campaigns.root / str(campaign)).path

    def table_after(self, lines: Lines) -> Table:
        """The table once [lines] are written: the next step of the last
        campaign's table, or the table they open."""
        start = None if lines and isinstance(lines[0], e.CampaignOpened) else self.table()
        if lines:
            return advance(start, lines)
        if start is None:
            raise InvalidResult("no campaign is open at this table")
        return start

    def write(self, lines: Lines, *, check_reply: Callable[[], None] | None = None) -> None:
        """Append [lines] to the campaign they belong to: a new folder for an
        open, the last campaign's otherwise. Lines the campaigns do not take
        now are an error, and lines the log cannot keep or the replies could
        not hold are Unfit; either way nothing is written. Every write of the
        table comes here, so none of them goes unmeasured."""
        current = self.campaigns.current()
        request = request_of(lines)
        if transition(current.state, request) is None:
            raise LogError(refusal(current.state))
        log = self.campaigns.log(current.opens) if isinstance(request, Open) else current.log
        if log is None:
            raise LogError(refusal(current.state))
        # A line the fold refuses would leave the whole log unreadable.
        self.table_after(lines)
        reason = _unkeepable(lines)
        if reason is None:
            reason = self.holds(lines)
        if reason is not None:
            raise Unfit(reason)
        # Check the calling request's own reply after the event codec
        # and the table's future-reply checks, before any storage mutation.
        if check_reply is not None:
            check_reply()
        if current.log is not None and current.log is not log:
            # A new campaign depends on the preceding one's ending.
            current.log.require_synced()
        log.append(list(lines))

    def write_picture(self, campaign: int, lines: Lines) -> None:
        """Append a picture's answer to campaign [campaign]'s log: the last
        campaign's as any write, an earlier one's to its own log. An earlier
        campaign ended, and its answer leaves it ended as it was: the
        Add-on's state does not move (campaigns.py, Picture). Its replies do
        not show the answer, so only its line is measured."""
        current = self.campaigns.current()
        if campaign == current.opens - 1:
            self.write(lines)
            return
        if not isinstance(request_of(lines), Picture) or transition(current.state, Picture()) is None:
            raise LogError(f"only a picture's answer is written to campaign {campaign}, an earlier one")
        table = self.campaigns.table(campaign)
        if table is None:
            raise LogError(f"campaign {campaign} holds no complete line")
        # A line the fold refuses would leave that log unreadable.
        advance(table, lines)
        reason = _unkeepable(lines)
        if reason is not None:
            raise Unfit(reason)
        self.campaigns.log(campaign).append(list(lines))
        self.campaigns.answered_picture(campaign)

    def end(self, now: float) -> Outcome:
        """End the campaign being played, by the operator's action. A question
        the table asked is answered first: a campaign that ends empties the
        host's requests, and would leave the question open there."""
        table = self.playing()
        if isinstance(table, Refused):
            return table
        if table.decision is not None:
            return Refused("the table asks how to go on: answer that question, or end through it")
        if table.operator_ask is not None:
            return Refused("the table asks the operator's seat what it does: answer that question first")
        return (e.Ended(ending(table, StoppedByOperator()), now),)

    def tallies(self) -> tuple[Tally, ...]:
        """The tallies of the campaigns opened last, the last first."""
        return self.campaigns.tallies(SHOWN)

    def opens_next(self) -> bool:
        """Whether the game master opens the next campaign now, as the proved
        decision reads it from the state and the then of the campaign opened
        last."""
        current = self.campaigns.current()
        return current.table is not None and state_opens_next(current.table.then, current.state)

    def opens_next_after(self, lines: Lines) -> bool:
        """The same once [lines] are written: only lines that end the campaign
        can open the next."""
        after = self.table_after(lines)
        return after.ended is not None and opens_next(after.then, after.ended)

    def designs_next(self) -> bool:
        """Whether the next campaign opens from a design now: the campaign
        opened last ended, asked for a design and did not break."""
        current = self.campaigns.current()
        match current.state:
            case Over(_, ended) if current.table is not None:
                return designs_next(current.table.then, ended)
            case Empty() | Playing() | Over():
                return False
            case _:
                assert_never(current.state)

    def designs_next_after(self, lines: Lines) -> bool:
        """The same once [lines] are written: only lines that end the campaign
        can make the next one wait for a design."""
        after = self.table_after(lines)
        return after.ended is not None and designs_next(after.then, after.ended)

    def next_after(self, lines: Lines) -> int:
        """The number the next campaign opens with once [lines] are written:
        one more after an open."""
        current = self.campaigns.current()
        return current.opens + 1 if lines and isinstance(request_of(lines), Open) else current.opens

    def designs_now(self) -> Designs | str:
        """The proposals and notes, or why the design log cannot be read. The
        campaigns go on either way (designer RFC §5.1)."""
        try:
            return self.read_designs()
        except LogError as error:
            return str(error)

    def tallies_after(self, lines: Lines) -> tuple[Tally, ...]:
        """The same once [lines] are written: an open puts the new campaign
        first, any other write changes the last campaign's tally."""
        current = self.campaigns.current()
        kept = self.campaigns.tallies(SHOWN)
        if isinstance(request_of(lines), Open):
            return (tally_of(current.opens, self.table_after(lines)), *kept)[:SHOWN]
        return (tally_of(number(current.state), self.table_after(lines)), *kept[1:])

    def set_then(self, then: Then, now: float) -> Outcome:
        """Change what follows the campaign being played once it ends. An
        ended campaign keeps the then it ended with."""
        table = self.playing()
        if isinstance(table, Refused):
            return table
        if table.then == then:
            return Refused(f"the campaign already asks for {then.value} once it ends")
        return (e.ThenSet(then, now),)

    def playing(self) -> Table | Refused:
        """The campaign being played, or why none takes a write."""
        current = self.campaigns.current()
        if transition(current.state, Play()) is None or current.table is None:
            return Refused(refusal(current.state))
        return current.table

    # -- actions ------------------------------------------------------------

    def open(self, request_id: str, premise: str, goal: str, then: Then, language: str, party: tuple[Member, ...],
             now: float, theme: str = DEFAULT_THEME, ruleset: str = DEFAULT_RULESET, pictures: bool = False) -> Outcome:
        """Open the next campaign, once none is being played. A party that
        names a character, the operator's included, is the whole party, and
        the table closes a round once every seat has acted. An empty party
        leaves the seats to whoever declares first, and a round closes when a
        Keeper or the operator closes it. The theme is the look the screen
        takes from then on, and the ruleset, one of the package's by name, the
        rules the campaign is played by: the log keeps it whole. [then] says
        what follows the campaign once it ends. A campaign opened with
        [pictures] asks the host for a picture of each scene it tells."""
        current = self.campaigns.current()
        if transition(current.state, Open()) is None:
            return Refused(refusal(current.state))
        rules = RULESETS.get(ruleset)
        if rules is None:
            return Refused(f"the ruleset is one of {', '.join(RULESETS)}, not {ruleset}")
        return self._opened(current.opens, request_id, premise, goal, rules, None, then, language, party, now, theme,
                            pictures)

    def open_designed(self, request_id: str, proposal: ProposalId, then: Then, language: str,
                      party: tuple[Member, ...], now: float, theme: str = DEFAULT_THEME,
                      pictures: bool = False) -> Outcome:
        """Open the next campaign from a scenario designer's proposal: its
        premise, its goal and the package ruleset it narrows, checked again
        as it opens. The log keeps the narrowed ruleset whole, and the
        proposal's id right after the open (designer RFC §4.4)."""
        current = self.campaigns.current()
        if transition(current.state, Open()) is None:
            return Refused(refusal(current.state))
        found = narrowed(self.campaigns.designs.read(), current.opens, proposal, RULESETS)
        if isinstance(found, str):
            return Refused(found)
        self.campaigns.designs.require_synced()
        proposed, rules = found
        return self._opened(current.opens, request_id, proposed.premise, proposed.goal, rules, proposal, then, language,
                            party, now, theme, pictures)

    def _opened(self, number: int, request_id: str, premise: str, goal: str, rules: Ruleset,
                design: ProposalId | None, then: Then, language: str, party: tuple[Member, ...], now: float,
                theme: str, pictures: bool) -> Outcome:
        """Campaign [number] as it opens, by either way of opening it."""
        seats = [member.seat for member in party]
        if len(set(seats)) != len(seats):
            return Refused("two party members share a seat")
        if sum(1 for member in party if member.operator) > 1:
            return Refused("the operator takes one seat at most")
        for member in party:
            if not member.seat.strip() or not member.name.strip():
                return Refused("each party member has a seat and a name")
            problem = abilities_problem(rules, member.abilities)
            if problem is not None:
                return Refused(f"{member.seat}: {problem}")
        if not premise.strip():
            return Refused("a campaign opens with a premise")
        if not goal.strip():
            return Refused("a campaign opens with a goal")
        if len(goal.strip().splitlines()) != 1:
            return Refused("the goal is one line of text")
        if not language.strip():
            return Refused("a campaign opens in a language")
        if theme not in THEMES:
            return Refused(f"the theme is one of {', '.join(THEMES)}")
        # The campaign's number goes into its id and seed: the same premise
        # opened again is another campaign, and a narration answer meant for
        # the one before never lands in it.
        opens = str(number)
        campaign_id = "c-" + _digest(opens, request_id)[:16]
        characters = tuple(character(rules, m.seat, m.name.strip(), m.operator, m.abilities) for m in party)
        opened = e.CampaignOpened(campaign_id, premise.strip(), goal.strip(), then, language,
                                  int(_digest("seed", opens, request_id)[:12], 16), rules, theme, characters, now)
        first: Lines = (opened, *(() if design is None else (e.DesignApplied(design),)),
                        *((e.PicturesChosen(),) if pictures else ()))
        return (*first, *self.advance(first, 1, now))

    # -- designs ------------------------------------------------------------

    def read_designs(self) -> Designs:
        """Every proposal and note so far. A design log that cannot be read is
        an error: the design tools and an open from a design stop, and the
        campaigns go on."""
        return self.campaigns.designs.read()

    def propose(self, by: str, now: float, premise: str, goal: str, ruleset: str, difficulty: Difficulty,
                reason: str) -> Proposed | Refused:
        """A proposal for the campaign that opens next, or why it is refused,
        naming the field (designer RFC §3.3). A campaign being played does not
        stop it: the proposal is for the one after."""
        problem = proposal_problem(premise, goal, reason, ruleset, difficulty, RULESETS)
        if problem is not None:
            return Refused(problem)
        campaign = self.campaigns.current().opens
        place = len(self.read_designs().proposed_for(campaign)) + 1
        return Proposed(ProposalId(campaign, place), by, now, premise.strip(), goal.strip(), ruleset, difficulty,
                        reason.strip())

    def note(self, by: str, now: float, proposal: ProposalId, note: str) -> Noted | Refused:
        """A note on a proposal for the campaign that opens next, or why it is
        refused (designer RFC §4.1)."""
        problem = note_problem(self.read_designs(), self.campaigns.current().opens, proposal, note)
        if problem is not None:
            return Refused(problem)
        return Noted(proposal, by, now, note.strip())

    def write_design(self, design: Design) -> None:
        """Append [design] to the design log. The log refuses a line it would
        not read back, and the fold one out of place."""
        current = self.campaigns.current()
        if design.proposal.campaign != current.opens:
            raise LogError("the design no longer targets the next campaign")
        design_step(self.read_designs(), design)
        # The proposal number depends on the last campaign. Do not publish
        # it if recovery could still change which campaign is next.
        if current.log is not None:
            current.log.require_synced()
        self.campaigns.designs.append(design)

    def declare(self, seat: str, option: int, intent: str, now: float, round_no: int | None = None) -> Outcome:
        """What one seat sets out to do this round: one of the scene's
        choices, by its number from 1, and how in its own words. At a table
        opened with no party, a seat that is not at the table sits down as it
        declares."""
        table = self.playing()
        if isinstance(table, Refused):
            return table
        if table.decided is not None:
            return Refused(decided_refusal(table))
        if table.scene is None:
            return Refused("no scene has been narrated yet")
        if round_no is not None and round_no != table.round_no:
            return Refused(f"the table is at round {table.round_no}, not {round_no}")
        if table.resolving:
            return Refused(f"round {table.round_no} is closed: declare in the next scene")
        if not 1 <= option <= len(table.scene.options):
            return Refused(f"scene {table.round_no} offers choices 1 to {len(table.scene.options)}, not {option}")
        member = table.member(seat)
        joined: Lines = ()
        if member is None:
            if table.closed:
                return Refused(f"{seat} is not at the table")
            abilities = dealt(table.ruleset, table.seed, seat)
            joined = (e.SeatJoined(table.round_no, seat, seat, False, abilities, now),)
            member = character(table.ruleset, seat, seat, False, abilities)
        if member.operator:
            return Refused("the operator's seat declares by answering its question")
        if member.down:
            return Refused(f"{seat} is down and cannot act")
        if seat in table.declared_seats():
            return Refused(f"{seat} already declared this round")
        if not intent.strip():
            return Refused("a declaration says what the character sets out to do")
        taken = e.Chose(option, self.roll(table, member, option))
        declared = e.Declared(table.round_no, seat, intent.strip(), taken, now)
        return self.after((*joined, declared), declared, now)

    def resolve(self, now: float, round_no: int | None = None) -> Outcome:
        """Close the round. The next scene is asked for at once, or once the
        operator's seat has declared. A caller that names the round it means
        is refused when the table has moved on."""
        table = self.playing()
        if isinstance(table, Refused):
            return table
        if table.decided is not None:
            return Refused(decided_refusal(table))
        if table.scene is None:
            return Refused("no scene has been narrated yet")
        if round_no is not None and round_no != table.round_no:
            return Refused(f"the table is at round {table.round_no}, not {round_no}")
        if table.pending is not None or table.stall is not None:
            return Refused("the next scene is already being asked for")
        if table.resolving:
            return Refused(f"round {table.round_no} is closed: the operator's seat has not declared")
        closed = e.RoundClosed(table.round_no, now)
        if not step(table, closed).closing():
            return (closed,)
        return (closed, *self.advance((closed,), table.round_no + 1, now))

    def sit(self, seat: str, name: str, abilities: Abilities, now: float) -> Outcome:
        """The operator takes a seat at a table opened without one, and is
        asked for this round while the round is open."""
        table = self.playing()
        if isinstance(table, Refused):
            return table
        if table.decided is not None:
            return Refused(decided_refusal(table))
        if any(member.operator for member in table.characters):
            return Refused("the operator takes one seat at most")
        if not seat.strip() or not name.strip():
            return Refused("the operator's seat has a seat and a name")
        if table.member(seat) is not None:
            return Refused(f"{seat} is already at the table")
        problem = abilities_problem(table.ruleset, abilities)
        if problem is not None:
            return Refused(f"{seat}: {problem}")
        joined = e.SeatJoined(table.round_no, seat, name.strip(), True, abilities, now)
        if table.scene is None or table.pending is not None or table.stall is not None:
            # No scene is being played: the next one asks the operator.
            return (joined,)
        return (joined, operator_asked(table, table.round_no, now))

    def roll(self, table: Table, member: Character, option: int) -> Check:
        """The roll of [member] for choice [option] of the scene, by the
        choice's ability and difficulty. The same campaign, round and seat
        always rolls the same dice, one after another from one random source."""
        if table.scene is None:
            raise ValueError("no scene offers a choice")
        chosen = table.scene.options[option - 1]
        dice = table.ruleset.dice
        rng = random.Random(f"{table.seed}:{table.round_no}:{member.seat}")
        return check(table.ruleset, tuple(rng.randrange(1, dice.sides + 1) for _ in range(dice.count)),
                     member.abilities.score(chosen.ability), chosen.dc)

    # -- what the worker waits for ------------------------------------------

    def listing(self) -> tuple[dict[str, object], ...]:
        """The narration first, then the oldest open picture of the Add-on,
        then the open asks. An ask waits on the operator with no end, so
        nothing is listed behind one. The picture may be of an earlier
        campaign: one that ended keeps its open pictures."""
        picture = self.campaigns.open_picture()
        current = self.campaigns.current()
        # A visible request or answer must be durable before it can cause
        # another host effect or make a redelivered result look superseded.
        if current.log is not None:
            current.log.require_synced()
        return self.listed(current.table, None if picture is None else (picture.table, picture.ask))

    def listing_of(self, table: Table | None) -> tuple[dict[str, object], ...]:
        """The same for [table] alone, as a write that leaves it is measured:
        an earlier campaign's picture was measured when it was asked."""
        return self.listed(table, None if table is None or not table.drawing else (table, table.drawing[0]))

    def listed(self, table: Table | None, picture: tuple[Table, PictureAsk] | None) -> tuple[dict[str, object], ...]:
        """The requests of [table], with [picture] as the open picture: its
        campaign's table and the ask. It is listed ended or not: a picture of
        the last scene comes after the end."""
        drawing = () if picture is None else (draws.request(picture[0], picture[1], self.prompts.draw),)
        if table is None or table.ended is not None:
            return drawing
        out: list[dict[str, object]] = []
        if table.pending is not None:
            out.append(n.request(table, self.prompts.narrate, self.fits))
        out.extend(drawing)
        if table.stall is not None and table.decision is not None:
            out.append(decision_ask(table))
        if table.operator_ask is not None and table.scene is not None:
            out.append(operator_ask(table, table.operator_ask))
        return tuple(out)

    def deliver(self, request_id: str, result: object, now: float) -> bool:
        """Consumes one delivered result. False when no request of the current
        listing has that id, as for a superseded one. A result that is not an
        answer to that request is an InvalidResult, and nothing is written.

        The answer is written as it came when the log can keep it and the
        replies hold the table it leaves. Else the lines that stand for it
        are: a refused narration with the operator's question, or a seat
        that holds back. Else the campaign ends on that line alone, as the
        answer ended it or broken for the answer's kind. Every write before
        made sure that end fits, so a delivery is always consumed."""
        if all(listed["request_id"] != request_id for listed in self.listing()):
            return False
        picture = self.campaigns.open_picture()
        if picture is not None and request_id == picture.ask.request_id:
            self.drawn(picture, output_result_of(result), now)
            return True
        table = self.table()
        if table is None:
            return False
        otherwise: Ending
        if table.pending is not None and request_id == table.pending.request_id:
            lines = self.narrated(table, output_result_of(result), now)
            otherwise = Broken(Cause.NARRATION_ANSWER_UNKEEPABLE)
        elif table.decision is not None and request_id == table.decision.ask_id:
            lines, otherwise = self.decided(table, ask_result_of(result), now)
        else:
            lines = self.operator_declared(table, ask_result_of(result), now)
            otherwise = Broken(Cause.OPERATOR_ANSWER_UNKEEPABLE)
        try:
            self.write(lines)
            return True
        except Unfit as unfit:
            reason = str(unfit)
        instead = self.instead(table, request_id, reason, now)
        if instead is not None:
            try:
                self.write(instead)
                return True
            except Unfit:
                pass
        self.write((e.Ended(ending(table, otherwise), now),))
        return True

    def instead(self, table: Table, request_id: str, reason: str, now: float) -> Lines | None:
        """The lines that stand for an answer that cannot be written, and
        why: a refused narration with the operator's question, or a seat
        that holds back. None for a decision, which has no shorter lines."""
        if table.pending is not None and request_id == table.pending.request_id:
            return narration_refused(table.pending, reason, now)
        if table.decision is not None and request_id == table.decision.ask_id:
            return None
        return self.operator_declared(table, Unanswered(UNKEEPABLE, reason), now)

    # -- the writes behind deliver ------------------------------------------

    def narrated(self, table: Table, result: OutputResult, now: float) -> Lines:
        """A scene, with the operator's question; once the end is decided,
        its story and the end; or the refusal, with the operator's decision."""
        if table.pending is None:
            raise InvalidResult("the table waits for no narration")
        target = table.pending.round_no
        if not isinstance(result, Output):
            return narration_refused(table.pending, f"the host answered {result}", now)
        draft = n.draft_of(result.output, table)
        match draft:
            case n.Draft(narration, situation, options):
                scene = e.SceneNarrated(target, narration, situation, options, now)
                told = (scene, *self.picture_asked(table, (scene,), target, now))
                return told if table.operator() is None else (*told, operator_asked(table, target, now))
            case n.EpilogueDraft(narration, epilogue):
                if table.decided is None:
                    raise InvalidResult("an epilogue is read only once the end is decided")
                told = (e.Epilogue(target, narration, epilogue, now),)
                return (*told, *self.picture_asked(table, told, target, now), e.Ended(table.decided, now))
            case str(reason):
                return narration_refused(table.pending, reason, now)
            case _:
                assert_never(draft)

    def picture_asked(self, table: Table, told: Lines, round_no: int, now: float) -> Lines:
        """The picture of the scene [told] in round [round_no], asked in the
        same write, in a campaign that draws. A request that cannot fit the
        frame is refused on the spot: the scene is kept, and no picture is
        listed that the host would never be sent."""
        if not table.pictures:
            return ()
        asked = e.PictureRequested(f"draw-{table.campaign_id}-{round_no}", round_no, now)
        # Event by event: an epilogue's write ends with the end, which follows these.
        after = table
        for event in (*told, asked):
            after = step(after, event)
        if self.fits(draws.request(after, after.drawing[-1], self.prompts.draw)):
            return (asked,)
        return (asked, e.PictureRefused(asked.request_id, round_no, "the scene is too long for a picture request", now))

    def drawn(self, picture: OpenPicture, result: OutputResult, now: float) -> None:
        """Writes the picture [picture] came back as, or why it was not drawn,
        to its campaign's log. A picture that cannot be written is refused
        with the reason, and the campaign goes on either way: its scene was
        kept when it was told."""
        ask = picture.ask
        if not isinstance(result, Output):
            answer: Lines = (e.PictureRefused(ask.request_id, ask.round_no, f"the host answered {result}", now),)
        else:
            shapes = picture_of(result.output)
            answer = (e.PictureRefused(ask.request_id, ask.round_no, shapes, now) if isinstance(shapes, str)
                      else e.PictureDrawn(ask.request_id, ask.round_no, shapes, now),)
        try:
            self.write_picture(picture.campaign, answer)
        except Unfit as unfit:
            self.write_picture(picture.campaign, (e.PictureRefused(ask.request_id, ask.round_no, str(unfit), now),))

    def decided(self, table: Table, result: AskResult, now: float) -> tuple[Lines, Ending]:
        """The operator asks again, or ends the table where it stalled. The
        host takes words in place of a choice from any question: they ask
        again, and the model reads what they say. A decision the host could
        not bring ends the table, and the log says how. Beside the lines, the
        end that stands for them when they cannot be written: the one they
        end with, or broken for an answer that could not be kept."""
        decision, stall = table.decision, table.stall
        if decision is None or stall is None:
            raise InvalidResult("no decision is asked")
        if not isinstance(result, Answered):
            # The host's words stay on the answer's line as evidence: the end holds none.
            evidence: dict[str, object] = {"status": result.status, "words": result.words} if result.words \
                else {"status": result.status}
            unanswered = Broken(Cause.DECISION_UNANSWERED)
            return (e.DecisionAnswered(decision.ask_id, False, evidence, now),
                    e.Ended(ending(table, unanswered), now)), unanswered
        responder, at = result.responder, result.answered_at
        choice, = responses_to(result, decision_questions(decision.ask_id))
        unkept = Broken(Cause.OPERATOR_ANSWER_UNKEEPABLE)
        match choice:
            case Chose((Choice.RETRY,)):
                return (e.DecisionAnswered(decision.ask_id, True, responder, at),
                        *self.advance((), stall.round_no, now)), unkept
            case Wrote(words):
                written = e.DecisionWritten(decision.ask_id, words, responder, at)
                return (written, *self.advance((written,), stall.round_no, now)), unkept
            case Chose((Choice.END,)) | Skipped():
                return (e.DecisionAnswered(decision.ask_id, False, responder, at),
                        e.Ended(ending(table, StoppedByOperator()), now)), StoppedByOperator()
            case other:
                raise InvalidResult(f"the decision is answered with {Choice.RETRY} or {Choice.END}, not {other!r}")

    def operator_declared(self, table: Table, result: AskResult, now: float) -> Lines:
        """The operator's seat declares in words and one of the scene's
        choices, or holds back. A seat that holds back carries the reason in
        its declaration, so nothing the operator answered is dropped without a
        word in the log."""
        ask, member = table.operator_ask, table.operator()
        if ask is None or member is None or table.scene is None:
            raise InvalidResult("the operator's seat is asked nothing")
        intent, taken, at = SKIPPED, e.HeldBack(), now
        responder: dict[str, object]
        if isinstance(result, Answered):
            responder, at = result.responder, result.answered_at
            words, choice = responses_to(result, operator_questions(ask.ask_id))
            answered = declaration(table, words, choice)
            if isinstance(answered, tuple):
                intent, option = answered
                taken = e.Chose(option, self.roll(table, member, option))
            else:
                intent = answered
        else:
            responder = {"status": result.status}
            intent = f"{SKIPPED} ({result})"
        declared = e.Declared(table.round_no, member.seat, intent, taken, at)
        held = isinstance(taken, e.HeldBack)
        return self.after((e.OperatorAnswered(ask.ask_id, held, responder, at), declared), declared, now)

    # -- the line after a declaration ---------------------------------------

    def after(self, lines: Lines, declared: e.Declared, now: float) -> Lines:
        """Once nothing is owed for the round, the round closes and the next
        narration is asked for: every seat has declared at a table opened with
        its party, or the operator's seat has declared a round a Keeper closed."""
        kept = tuple(line for line in lines if line is not declared)
        table = self.table_after(kept)
        after = step(table, declared)
        if not (after.complete() or after.closing()):
            return lines
        # A round a Keeper closed is already on the log as closed.
        closed = () if after.resolving else (e.RoundClosed(table.round_no, now),)
        return (*lines, *closed, *self.advance((*lines, *closed), table.round_no + 1, now))

    def advance(self, lines: Lines, target: int, now: float) -> Lines:
        """Ask for the scene of round [target], or once the round before it
        decides the end, for the epilogue. When even the shortest request does
        not fit the frame the campaign ends: broken, or as decided. Either end
        keeps the request on its line, because asking is what counts the round
        that closed before it."""
        table = self.table_after(lines)
        request_id = f"narrate-{table.campaign_id}-{target}-{table.refusals + 1}"
        requested = e.NarrationRequested(request_id, target, now)
        asked = step(table, requested)
        if self.fits(n.request(asked, self.prompts.narrate, self.fits)):
            return (requested,)
        if asked.decided is not None:
            return (requested, e.Ended(asked.decided, now))
        return (requested, e.Ended(Broken(Cause.NARRATION_REQUEST_UNFIT), now))
