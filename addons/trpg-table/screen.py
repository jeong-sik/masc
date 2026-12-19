"""The table as a screen: lines of text and the dice on them.

The table lays out its own screen. A line is text and an ink. The page the
worker serves (watch.py, screen/) draws the lines and rolls the dice under
the campaign's theme; nothing outside the package draws for it."""
from __future__ import annotations

from dataclasses import dataclass
from functools import cache
import sys
import unicodedata
from typing import Mapping

from endings import Broken, Cause, Ending, Name, name_of
from events import Chose, HeldBack, Option
from designs import Designs
from exports import OPEN, waits_for_a_design
from pictures import GRID_HEIGHT, GRID_WIDTH
from rules import Check
from table import Result, Table
from tally import SHOWN, Finished, Tally, finished_of
from themes import Ink

# The columns a line has. The page leaves a margin of its own beside them.
WIDTH = 78
# The letters of a rule, and of the full and the empty cells of a bar of hit points. The page draws them
# its own way, so layout() names them to it.
RULE, FULL, EMPTY = "─", "█", "░"
HISTORY = 6
# How far a declaration's intent and its dice stand in, under the seat that declared.
DETAIL = 8
# The guide for the person who sets the table up and plays at it, as a path in the masc repository.
GUIDE = "docs/guides/trpg-table.md"
Line = dict[str, object]


@dataclass(frozen=True, slots=True)
class Words:
    """The screen's own words, in the campaign's language."""
    title: str
    round: str
    situation: str
    choices: str
    difficulty: str
    goal: str
    danger: str
    party: str
    down: str
    operator: str
    items: str
    declarations: str
    history: str
    waiting: str
    narrating: str
    opening: str
    closing: str
    ended: str
    success: str
    failure: str
    waiting_for: str
    result: str
    # What an ended campaign came to.
    score: str
    rounds: str
    checks: str
    standing: str
    opens: str
    stops: str
    playing: str
    # A scenario designer's proposal, as the title and the list name the one a campaign opened from.
    design: str
    # The campaign that opens next, that it waits for a proposal, and the game master's note on one.
    next: str
    waiting_design: str
    note: str
    # Each ending by its name in the log, and why a broken one could not go on.
    endings: Mapping[Name, str]
    causes: Mapping[Cause, str]

    def ending(self, ending: Ending) -> str:
        """[ending] in these words. A broken campaign says why."""
        named = self.endings[name_of(ending)]
        return f"{named}: {self.causes[ending.cause]}" if isinstance(ending, Broken) else named


KO = Words(
    title="TRPG", round="라운드", situation="상황", choices="고를 길", difficulty="난이도", goal="목표", danger="위험",
    party="파티",
    down="쓰러짐", operator="운영자",
    items="도구", declarations="선언과 주사위", history="지나간 장면", waiting="운영자의 답을 기다리는 중",
    narrating="다음 장면을 낭독하는 중", opening="첫 장면을 낭독하는 중", closing="마지막 이야기를 낭독하는 중",
    ended="끝",
    success="성공", failure="실패", waiting_for="선언을 기다리는 자리", result="결과",
    score="점수", rounds="닫은 라운드", checks="성공한 판정", standing="버틴 캐릭터",
    opens="다음 캠페인을 열 차례", stops="다음 캠페인은 열지 않음", playing="진행 중", design="제안",
    next="다음 캠페인", waiting_design="설계를 기다리는 중", note="메모",
    endings={Name.GOAL_MET: "목표를 이룸", Name.GOAL_MISSED: "목표를 놓침", Name.PARTY_DOWN: "모두 쓰러짐",
             Name.STOPPED_BY_OPERATOR: "운영자가 끝냄", Name.BROKEN: "더 갈 수 없어 멈춤"},
    causes={Cause.OPERATOR_ANSWER_UNKEEPABLE: "운영자의 답을 담을 수 없음",
            Cause.DECISION_UNANSWERED: "어떻게 갈지 답이 오지 않음",
            Cause.NARRATION_REQUEST_UNFIT: "낭독 요청이 너무 김",
            Cause.NARRATION_ANSWER_UNKEEPABLE: "낭독을 담을 수 없음"})
EN = Words(
    title="TRPG table", round="round", situation="Situation", choices="Choices", difficulty="DC", goal="goal",
    danger="danger", party="Party",
    down="down", operator="operator",
    items="Items", declarations="Declarations and dice", history="Earlier scenes",
    waiting="Waiting for the operator's answer", narrating="The next scene is being narrated",
    opening="The first scene is being narrated", closing="The ending is being narrated", ended="ended",
    success="success",
    failure="failure", waiting_for="Still to declare", result="Result",
    score="Score", rounds="rounds closed", checks="checks succeeded", standing="characters standing",
    opens="The next campaign is to be opened", stops="No campaign is to be opened next", playing="being played",
    design="proposal", next="Next campaign", waiting_design="waiting for a design", note="note",
    endings={Name.GOAL_MET: "goal met", Name.GOAL_MISSED: "goal missed", Name.PARTY_DOWN: "party down",
             Name.STOPPED_BY_OPERATOR: "stopped by the operator", Name.BROKEN: "could not go on"},
    causes={Cause.OPERATOR_ANSWER_UNKEEPABLE: "the operator's answer could not be kept",
            Cause.DECISION_UNANSWERED: "no answer came on how to go on",
            Cause.NARRATION_REQUEST_UNFIT: "the narration request is too long",
            Cause.NARRATION_ANSWER_UNKEEPABLE: "the narration could not be kept"})
WORDS: Mapping[str, Words] = {"ko": KO, "en": EN}


def words_of(table: Table) -> Words:
    """The words in the table's language. A campaign may be told in a language
    the screen has no words in; its screen is worded in English."""
    return WORDS.get(table.language, EN)


def came_of(words: Words, roll: Check) -> tuple[str, Ink]:
    """The word for how a roll went, and its ink."""
    return (words.success, Ink.GREEN) if roll.success else (words.failure, Ink.RED)


def wide(char: str) -> bool:
    """A letter that takes two columns."""
    return unicodedata.east_asian_width(char) in "WF"


def width(text: str) -> int:
    """Columns a line takes, where a wide letter takes two."""
    return sum(2 if wide(char) else 1 for char in text)


@cache
def wide_letters() -> tuple[tuple[int, int], ...]:
    """Every wide letter, as runs of code points from first to last. The page
    places each letter by these runs, so it counts columns the way width()
    does, with the letter tables of this Python."""
    runs: list[tuple[int, int]] = []
    for code in range(sys.maxunicode + 1):
        if not wide(chr(code)):
            continue
        if runs and runs[-1][1] == code - 1:
            runs[-1] = (runs[-1][0], code)
        else:
            runs.append((code, code))
    return tuple(runs)


def layout() -> dict[str, object]:
    """What the page must know of these lines to draw them: how many columns a
    line has, which letters take two, and which letters it draws its own way.
    Then the grid a scene's picture is drawn on (pictures.py)."""
    return {"columns": WIDTH, "wide": wide_letters(), "rule": RULE, "full": FULL, "empty": EMPTY,
            "picture": {"width": GRID_WIDTH, "height": GRID_HEIGHT}}


def wrap(text: str, limit: int = WIDTH) -> list[str]:
    """[text] as lines of at most [limit] columns. A line breaks after a space
    when there is one to break at, and anywhere when there is not: Korean
    has few spaces to keep."""
    out: list[str] = []
    for paragraph in text.split("\n"):
        line, used = "", 0
        for char in paragraph:
            # The letter does not fit: the last word of the line moves on with
            # it, or the line is cut where it is when it holds no space.
            while line and used + width(char) > limit:
                cut = line.rfind(" ")
                out.append(line if cut < 0 else line[:cut])
                line = "" if cut < 0 else line[cut + 1:]
                used = width(line)
            line += char
            used += width(char)
        out.append(line.rstrip())
    return out


def rule(label: str) -> Line:
    head = f"{RULE * 2} {label} "
    return said(head + RULE * (WIDTH - width(head)), Ink.GREY)


def fitting(prefix: str, text: str, limit: int = WIDTH) -> list[str]:
    """[text] as lines that, behind [prefix], take at most [limit] columns.
    The prefix spends columns too: a line that forgets it runs off the screen.
    A label that fills a line by itself stands on its own lines, and the text
    follows under it."""
    room = limit - width(prefix)
    if room >= 1:
        return [prefix + line for line in wrap(text, room)]
    return [*wrap(prefix.strip(), limit), *wrap(text, limit)]


def hanging(prefix: str, text: str, limit: int = WIDTH) -> list[str]:
    """[text] behind [prefix] on its first line and under it on the rest, so
    a numbered line is numbered once. The prefix is a short label."""
    pad = " " * width(prefix)
    return [(prefix if index == 0 else pad) + line for index, line in enumerate(wrap(text, limit - width(prefix)))]


def said(text: str, ink: Ink | None = None) -> Line:
    """A line in [ink]. One that names none is plain text."""
    return {"text": text, "ink": None if ink is None else ink.value}


def blank() -> Line:
    return said("")


def bar(value: int, most: int) -> str:
    """[value] of [most] as ten blocks: hit points, or how far a track rose.
    The round that decides the end may carry a track past its length; the
    bar is full then, and the numbers beside it say by how much."""
    blocks = 10
    filled = round(blocks * min(value, most) / most) if most else 0
    return FULL * filled + EMPTY * (blocks - filled)


def stakes(table: Table, option: Option) -> str:
    """What a choice rolls and puts at stake, in the table's language:
    `힘 · 난이도 11 · 성공 목표+1 열쇠 · 실패 HP-3 위험+2`. The screen and
    the operator's question say it in these words."""
    words = words_of(table)
    ability = table.ruleset.ability(option.ability)
    named = option.ability if ability is None else ability.name.in_language(table.language)
    found = "" if option.item is None else f" {option.item}"
    return (f"{named} · {words.difficulty} {option.dc} · {words.success} {words.goal}+{option.gain}{found} · "
            f"{words.failure} HP{option.hp_delta} {words.danger}+{option.danger}")


def tracks(table: Table, words: Words) -> str:
    """The two tracks, each as a bar and its value of its length."""
    length = table.ruleset.tracks
    return (f"  {words.goal} {bar(table.goal_track, length.goal)} {table.goal_track}/{length.goal}   "
            f"{words.danger} {bar(table.danger_track, length.danger)} {table.danger_track}/{length.danger}")


def shown_rounds(table: Table) -> list[int]:
    """The round being played and the one before it. That round explains the
    scene on the screen, so its dice stay under the ones of the round being
    played. A round is shown once something was declared in it or it was
    counted: one nobody declared in still came to something."""
    played = {d.round_no for d in table.declarations} | {result.round_no for result in table.results}
    return sorted(round_no for round_no in played if round_no >= table.round_no - 1)


def chosen(table: Table, round_no: int, option: int) -> str:
    """The choice a declaration took, by its number and its words. The
    scene of an earlier round is no longer on the screen, so its number
    alone would name nothing; a scene the log does not hold leaves the number."""
    scene = table.scene_of(round_no)
    if scene is None or not 1 <= option <= len(scene.options):
        return f"#{option}"
    return f"#{option} {scene.options[option - 1].text}"


def came_to(words: Words, result: Result) -> str:
    """What a closed round came to, as the table counted it: how far each
    track rose, the hit points each seat lost, and who found which item."""
    return "  ·  ".join((f"{words.goal} +{result.goal}", f"{words.danger} +{result.danger}",
                         *(f"{seat} HP-{hp}" for seat, hp in result.lost),
                         *(f"{seat} {item}" for seat, item in result.found)))


def rolled(table: Table, roll: Check) -> tuple[str, str]:
    """What a check rolled, as dice are written: the dice (d20, 2d6) and the face of each."""
    dice = table.ruleset.dice
    return (f"d{dice.sides}" if dice.count == 1 else f"{dice.count}d{dice.sides}",
            "+".join(str(value) for value in roll.dice))


def dice(table: Table | None) -> list[dict[str, object]]:
    """Every die the screen shows, for the page to draw under the lines: the
    value it landed on, whose roll of which round it is and which of its dice,
    and the lines that tell what came of it, under the last die of the roll.
    A seat that held back rolled nothing."""
    if table is None:
        return []
    words, sides = words_of(table), table.ruleset.dice.sides
    out: list[dict[str, object]] = []
    for round_no in shown_rounds(table):
        for declaration in (d for d in table.declarations if d.round_no == round_no):
            roll = declaration.roll
            if roll is None:
                continue
            word, ink = came_of(words, roll)
            notation, faces = rolled(table, roll)
            told = [said(f"{notation} {faces} {roll.modifier:+d} = {roll.total}"),
                    said(f"{words.difficulty} {roll.dc} {word}", ink)]
            out.extend({"sides": sides, "value": value, "round": round_no, "seat": declaration.seat, "index": index,
                        "told": told if index == len(roll.dice) - 1 else []}
                       for index, value in enumerate(roll.dice))
    return out


def tallied(table: Table, words: Words, finished: Finished) -> list[Line]:
    """What an ended campaign came to, under its ending: the score, the rounds
    and checks it counts, and whether the next campaign opens."""
    rolls = [d.roll for d in table.declarations if d.roll is not None]
    standing = sum(not member.down for member in table.characters)
    counted = (f"{words.score} {finished.score}  ·  {words.rounds} {table.rounds_closed}  ·  "
               f"{words.checks} {sum(roll.success for roll in rolls)}/{len(rolls)}  ·  "
               f"{words.standing} {standing}/{len(table.characters)}")
    return [*(said(text, Ink.YELLOW) for text in fitting("  ", counted)),
            said(f"  {words.opens if finished.opens_next else words.stops}", Ink.GREY)]


def picked(tally: Tally) -> str:
    """The campaign as the screen's list names it, in its language: its
    number and the proposal it opened from, if any, and how it ended and
    its score once it ended."""
    words = WORDS.get(tally.language, EN)
    finished = tally.finished
    number = f"{tally.number}" if tally.design is None else f"{tally.number} ({words.design} {tally.design})"
    if finished is None:
        return f"{number} · {words.playing}"
    return f"{number} · {words.endings[name_of(finished.ending)]} · {words.score} {finished.score}"


def opened_from(tally: Tally, reason: str | None) -> str | None:
    """What the page says under the deck of a campaign opened from a
    proposal, in its language: the proposal and why it chose its difficulty,
    which is not known while the design log cannot be read. None for a
    campaign opened directly."""
    if tally.design is None:
        return None
    words = WORDS.get(tally.language, EN)
    return " · ".join([f"{words.design} {tally.design}", *([] if reason is None else [reason])])


def next_designs(designs: Designs | str, number: int, designs_next: bool, language: str | None) -> list[str]:
    """What the live page says of campaign [number], the next to open, in
    [language], the last campaign's: whether it waits for a design, why the
    design log cannot be read, then the proposals and notes for it, the last
    first (designer RFC §5.3). Nothing when it opens from no design and none
    is proposed for it."""
    words = EN if language is None else WORDS.get(language, EN)
    if isinstance(designs, str):
        waiting, unreadable, proposals, notes = designs_next, [designs], (), ()
    else:
        waiting, unreadable = waits_for_a_design(designs, number, designs_next), []
        proposals, notes = designs.proposed_for(number)[-SHOWN:], designs.noted_for(number)[-SHOWN:]
    if not designs_next and not (unreadable or proposals or notes):
        return []
    head = f"{words.next} {number}"
    return [f"{head} · {words.waiting_design}" if waiting else head, *unreadable,
            *(f"{words.design} {p.proposal} · {words.goal} {p.difficulty.tracks.goal} {words.danger} "
              f"{p.difficulty.tracks.danger} · {words.difficulty} {p.difficulty.dc.low}~{p.difficulty.dc.high} · "
              f"{p.reason}" for p in reversed(proposals)),
            *(f"{words.note} {n.proposal} · {n.note}" for n in reversed(notes))]


def lines(table: Table | None) -> list[Line]:
    """The screen of the table as it stands, top line first."""
    if table is None:
        # No campaign names a language yet. The person looking at this screen is the one who opens the
        # campaign, so it says the two ways to, and where the guide is.
        return [said(EN.title, Ink.CYAN), blank(),
                said("No campaign is open. To open one:", Ink.GREY),
                said(f"  - Tell the game master Keeper the premise. It opens it with {OPEN}."),
                said("  - Or choose this table in the Dashboard, Lanes > Add-ons, and run Open."),
                blank(),
                said(f"How to play: {GUIDE} in the masc repository.", Ink.GREY)]
    words = words_of(table)
    # The title names the rules the campaign is played by, and the round once one is played: before
    # the first scene there is none. A ruleset's title has no length of its own, so the title wraps.
    title = f"{words.title}  ·  {table.ruleset.title.in_language(table.language)}"
    # A campaign opened from a proposal plays the ruleset as the proposal narrowed it.
    title = title if table.design is None else f"{title}  ·  {words.design} {table.design}"
    title = title if table.scene is None else f"{title}  ·  {words.round} {table.round_no}"
    out: list[Line] = [*(said(text, Ink.CYAN) for text in fitting("", title)), said(tracks(table, words), Ink.GREY),
                       rule(words.party)]
    for member in table.characters:
        scores = " ".join(f"{a.short.in_language(table.language)}{member.abilities.score(a.id)}"
                          for a in table.ruleset.abilities)
        state = words.down if member.down else words.operator if member.operator else ""
        most = table.max_hp_of(member)
        out.extend(said(text, Ink.RED if member.down else None) for text in fitting(
            f"  {member.name}  ", f"HP {bar(member.hp, most)} {member.hp}/{most}  {scores}  {state}"))
        if member.items:
            out.extend(said(text, Ink.GREY) for text in fitting(f"      {words.items}: ", ", ".join(member.items)))
    out.append(rule(words.history))
    # The scene being played stands in full under this list. The list holds the rounds before it, or it
    # would open with the same words twice.
    for scene in table.scenes[:-1][-HISTORY:]:
        # One line to a scene that is over: what it opened with.
        out.append(said(fitting(f"  {words.round} {scene.round_no}  ", scene.narration)[0], Ink.GREY))
    if table.scene is not None:
        out.append(blank())
        out.extend(said("  " + text) for text in wrap(table.scene.narration, WIDTH - 2))
        out.append(blank())
        out.extend(said("  " + text, Ink.YELLOW)
                   for text in wrap(f"{words.situation}: {table.scene.situation}", WIDTH - 2))
        # Once the end is decided or the campaign ended, no round is left to take a choice in.
        if table.decided is None and table.ended is None:
            out.append(said(f"  {words.choices}", Ink.YELLOW))
            for number, option in enumerate(table.scene.options, start=1):
                numbered = f"    {number}. "
                out.extend(said(text, Ink.YELLOW) for text in hanging(numbered, option.text))
                out.extend(said(text, Ink.GREY) for text in fitting(" " * width(numbered), stakes(table, option)))
    # The round before explains the scene being played, so its dice stay on
    # the screen under the ones of the round being played.
    out.append(rule(words.declarations))
    for round_no in shown_rounds(table):
        out.append(said(f"  {words.round} {round_no}", Ink.GREY))
        for declaration in (d for d in table.declarations if d.round_no == round_no):
            seat = f"    {declaration.seat}  "
            match declaration.taken:
                case Chose(option, roll):
                    # The choice it took, how the seat said it goes about it, and what the dice said.
                    word, ink = came_of(words, roll)
                    notation, faces = rolled(table, roll)
                    out.extend(said(text) for text in fitting(seat, chosen(table, round_no, option)))
                    out.extend(said(text, Ink.GREY) for text in fitting(" " * DETAIL, declaration.intent))
                    out.append(said(" " * DETAIL + f"{notation} {faces:>2} {roll.modifier:>+3d} = {roll.total:>3}"
                                    f"   {words.difficulty} {roll.dc}   {word}", ink))
                case HeldBack():
                    # The operator's seat holds back with the reason in its declaration.
                    out.extend(said(text, Ink.GREY) for text in fitting(seat, declaration.intent))
        # Under a round once it is counted, what it came to.
        counted = next((result for result in table.results if result.round_no == round_no), None)
        if counted is not None:
            out.extend(said(text, Ink.CYAN) for text in fitting(f"    {words.result}: ", came_to(words, counted)))
    if table.told is not None:
        out.append(blank())
        out.extend(said("  " + text) for text in wrap(table.told.narration, WIDTH - 2))
        out.append(blank())
        out.extend(said("  " + text, Ink.YELLOW) for text in wrap(table.told.epilogue, WIDTH - 2))
    owing = table.waiting_for()
    if owing:
        out.extend(said(text, Ink.GREY) for text in fitting(f"  {words.waiting_for}: ", ", ".join(owing)))
    finished = finished_of(table)
    if finished is not None:
        tail = [*(said(text, Ink.RED) for text in fitting(f"◆ {words.ended}: ", words.ending(finished.ending))),
                *tallied(table, words, finished)]
    elif table.pending is not None:
        telling = words.opening if table.scene is None else words.closing if table.decided else words.narrating
        tail = [said(f"◆ {telling}", Ink.CYAN)]
    elif table.stall is not None:
        tail = [said(text, Ink.RED) for text in fitting("◆ ", table.stall.reason)]
    elif table.operator_ask is not None:
        # Also a round a Keeper closed: the scene waits for this answer.
        tail = [said(f"◆ {words.waiting}", Ink.CYAN)]
    else:
        tail = []
    return [*out, rule(words.title), *tail]
