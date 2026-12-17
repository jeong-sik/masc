"""The table as a screen: lines of text, for the Dashboard to draw the way it
draws a machine's screen.

The table draws itself and nothing draws for it. A line is text and an ink.
Where a line goes and how wide a letter is, is the screen's business."""
from __future__ import annotations

from dataclasses import dataclass
import unicodedata
from typing import Mapping

from rules import Ability
from table import Table

LANE = "trpg/screen"
WIDTH = 78
FULL, EMPTY = "█", "░"
HISTORY = 6
Line = dict[str, object]


@dataclass(frozen=True, slots=True)
class Words:
    """The screen's own words, in the campaign's language."""
    title: str
    round: str
    no_campaign: str
    situation: str
    question: str
    difficulty: str
    party: str
    down: str
    operator: str
    items: str
    declarations: str
    history: str
    waiting: str
    narrating: str
    opening: str
    ended: str
    success: str
    failure: str
    held: str
    waiting_for: str
    abilities: Mapping[str, str]


KO = Words(
    title="TRPG 탁자", round="라운드", no_campaign="캠페인이 열려 있지 않습니다. 겜마가 trpg_open 으로 연다.",
    situation="상황", question="질문", difficulty="난이도", party="파티", down="쓰러짐", operator="운영자",
    items="도구", declarations="선언과 주사위", history="지나간 장면", waiting="운영자의 답을 기다리는 중",
    narrating="다음 장면을 낭독하는 중", opening="첫 장면을 낭독하는 중", ended="끝",
    success="성공", failure="실패", held="참고 있다", waiting_for="선언을 기다리는 자리",
    abilities={"str": "힘", "dex": "민", "con": "체", "int": "지", "wis": "지혜", "cha": "매력"})
EN = Words(
    title="TRPG table", round="round", no_campaign="No campaign is open. The game master opens one with trpg_open.",
    situation="Situation", question="Question", difficulty="DC", party="Party", down="down", operator="operator",
    items="Items", declarations="Declarations and dice", history="Earlier scenes",
    waiting="Waiting for the operator's answer", narrating="The next scene is being narrated",
    opening="The first scene is being narrated", ended="ended", success="success",
    failure="failure", held="holds back", waiting_for="Still to declare",
    abilities={"str": "STR", "dex": "DEX", "con": "CON", "int": "INT", "wis": "WIS", "cha": "CHA"})
WORDS: Mapping[str, Words] = {"ko": KO, "en": EN}


def width(text: str) -> int:
    """Columns a line takes, where a wide letter takes two."""
    return sum(2 if unicodedata.east_asian_width(char) in "WF" else 1 for char in text)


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
                if " " in line:
                    head, _, tail = line.rpartition(" ")
                    out.append(head)
                    line, used = tail, width(tail)
                else:
                    out.append(line)
                    line, used = "", 0
            line += char
            used += width(char)
        out.append(line.rstrip())
    return out


def rule(label: str) -> Line:
    head = f"── {label} "
    return {"text": head + "─" * (WIDTH - width(head)), "ink": "grey"}


def fitting(prefix: str, text: str, limit: int = WIDTH) -> list[str]:
    """[text] as lines that, behind [prefix], take at most [limit] columns.
    The prefix spends columns too: a line that forgets it runs off the screen.
    A label that fills a line by itself stands on its own lines, and the text
    follows under it."""
    room = limit - width(prefix)
    if room >= 1:
        return [prefix + line for line in wrap(text, room)]
    return [*wrap(prefix.strip(), limit), *wrap(text, limit)]


def said(text: str, ink: str | None = None) -> Line:
    return {"text": text, "ink": ink}


def blank() -> Line:
    return said("")


def health(hp: int, max_hp: int) -> str:
    blocks = 10
    filled = round(blocks * hp / max_hp) if max_hp else 0
    return FULL * filled + EMPTY * (blocks - filled)


def lines(table: Table | None) -> list[Line]:
    """The screen of the table as it stands, top line first."""
    if table is None:
        return [said(EN.title, "cyan"), blank(), said(EN.no_campaign, "grey")]
    words = WORDS.get(table.language, EN)
    out: list[Line] = [said(f"{words.title}  ·  {words.round} {table.round_no}", "cyan"), rule(words.party)]
    for member in table.characters:
        scores = " ".join(f"{words.abilities[a.value]}{member.abilities.score(a)}" for a in Ability)
        state = words.down if member.down else words.operator if member.operator else ""
        out.extend(said(text, "red" if member.down else None) for text in fitting(
            f"  {member.name}  ", f"HP {health(member.hp, member.max_hp)} {member.hp}/{member.max_hp}"
            f"  {scores}  {state}"))
        if member.items:
            out.extend(said(text, "grey") for text in fitting(f"      {words.items}: ", ", ".join(member.items)))
    out.append(rule(words.history))
    for scene in table.scenes[-HISTORY:]:
        # One line to a scene that is over: what it opened with.
        out.append(said(fitting(f"  {words.round} {scene.round_no}  ", scene.narration)[0], "grey"))
    if table.scene is not None:
        out.append(blank())
        out.extend(said("  " + text) for text in wrap(table.scene.narration, WIDTH - 2))
        out.append(blank())
        out.extend(said("  " + text, "yellow")
                   for text in wrap(f"{words.situation}: {table.scene.situation}", WIDTH - 2))
        out.extend(said("  " + text, "yellow") for text in wrap(f"{words.question}: {table.scene.prompt}", WIDTH - 2))
    # The round before explains the scene being played, so its dice stay on
    # the screen under the ones of the round being played.
    out.append(rule(words.declarations))
    shown_rounds = sorted({d.round_no for d in table.declarations if d.round_no >= table.round_no - 1})
    for round_no in shown_rounds:
        out.append(said(f"  {words.round} {round_no}", "grey"))
        for declaration in (d for d in table.declarations if d.round_no == round_no):
            roll = declaration.roll
            out.extend(said(text, "grey" if roll is None else None)
                       for text in fitting(f"    {declaration.seat}  ", declaration.intent))
            if roll is None:
                # The operator's seat holds back with the reason in its declaration.
                continue
            signed = f"+{roll.modifier}" if roll.modifier >= 0 else str(roll.modifier)
            out.append(said(f"        d20 {roll.die:>2} {signed:>3} = {roll.total:>3}   {words.difficulty} {roll.dc}"
                            f"   {words.success if roll.success else words.failure}", "green" if roll.success else "red"))
    owing = sorted(set(table.expected_seats()) - table.declared_seats())
    if owing:
        out.extend(said(text, "grey") for text in fitting(f"  {words.waiting_for}: ", ", ".join(owing)))
    if table.ended is not None:
        tail = [said(text, "red") for text in fitting(f"◆ {words.ended}: ", table.ended)]
    elif table.stall is not None:
        tail = [said(text, "red") for text in fitting("◆ ", table.stall.reason)]
    elif table.pending is not None:
        tail = [said(f"◆ {words.opening if table.scene is None else words.narrating}", "cyan")]
    elif table.operator_ask is not None:
        # Also a round a Keeper closed: the scene waits for this answer.
        tail = [said(f"◆ {words.waiting}", "cyan")]
    else:
        tail = []
    return [*out, rule(words.title), *tail]
