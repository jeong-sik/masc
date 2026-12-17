"""What the table asks the operator: the seat's declaration each round, and
the decision when a narration could not be used.

The host keeps an ask by its id and takes the same id again only with the same
body. An ask that is open while its wording changes here is answered
`request_id_reused`: the seat holds back for the round, and a decision ends the
campaign."""
from __future__ import annotations

from types import MappingProxyType
from typing import Mapping

from answers import CHOICES_ONLY, WRITTEN
from records import InvalidResult
from rules import Ability
from table import OperatorAsk, Table

INTENT, ABILITY = "intent", "ability"
CHOICE = "-choice"


class Choice:
    """The operator's answers to a refused narration. A pattern matches these
    only through this class: a bare uppercase name in a pattern is a capture."""

    RETRY = "retry"
    END = "end"


Words = Mapping[str, str]
WORDS: Mapping[str, Words] = MappingProxyType({
    "ko": MappingProxyType({"refused": "낭독이 거절됐습니다", "retry": "다시 낭독을 청합니다",
                            "end": "캠페인을 끝냅니다", "ability": "어떤 능력으로 합니까"}),
    "en": MappingProxyType({"refused": "The narration was refused", "retry": "Ask for the narration again",
                            "end": "End the campaign", "ability": "Which ability do you act with?"}),
})
ABILITY_NAMES: Mapping[str, Words] = MappingProxyType({
    "ko": MappingProxyType({"str": "힘", "dex": "민첩", "con": "체력", "int": "지능", "wis": "지혜", "cha": "매력"}),
    "en": MappingProxyType({"str": "Strength", "dex": "Dexterity", "con": "Constitution", "int": "Intelligence",
                            "wis": "Wisdom", "cha": "Charisma"}),
})


def words(table: Table, key: str) -> str:
    return WORDS.get(table.language, WORDS["en"])[key]


def label(table: Table, ability: Ability) -> str:
    translation = ABILITY_NAMES.get(table.language, ABILITY_NAMES["en"])[ability.value]
    return f"{translation} ({ability.value})"


def decision_questions(ask_id: str) -> tuple[str]:
    """The question of a decision ask: ask again, or end the table."""
    return (ask_id + CHOICE,)


def operator_questions(ask_id: str) -> tuple[str, str]:
    """The questions of an operator ask: what to do, then the ability."""
    return (ask_id + INTENT, ask_id + ABILITY)


def decision_ask(table: Table) -> dict[str, object]:
    """The choice between asking for the narration again and ending the table."""
    decision, stall = table.decision, table.stall
    if decision is None or stall is None:
        raise InvalidResult("no decision is asked")
    question, = decision_questions(decision.ask_id)
    return {"kind": "ask", "request_id": decision.ask_id, "questions": [
        {"question_id": question, "header": words(table, "refused"),
         "prompt": stall.reason, "mode": "single", "free_text": CHOICES_ONLY,
         "choices": [{"choice_id": Choice.RETRY, "label": words(table, "retry"), "description": None},
                     {"choice_id": Choice.END, "label": words(table, "end"), "description": None}]}]}


def operator_ask(table: Table, ask: OperatorAsk) -> dict[str, object]:
    """Two questions to the operator's seat: what the character sets out to
    do, in words, and the ability it does it with."""
    member, scene = table.operator(), table.scene
    if member is None or scene is None:
        raise InvalidResult("the operator's seat is asked nothing")
    intent_question, ability_question = operator_questions(ask.ask_id)
    return {"kind": "ask", "request_id": ask.ask_id, "questions": [
        {"question_id": intent_question, "header": member.name,
         "prompt": f"{scene.prompt}\n\n{scene.situation}", "mode": "single", "free_text": WRITTEN, "choices": []},
        {"question_id": ability_question, "header": member.name, "prompt": words(table, "ability"),
         "mode": "single", "free_text": CHOICES_ONLY,
         "choices": [{"choice_id": ability.value, "label": label(table, ability), "description": None}
                     for ability in Ability]}]}
