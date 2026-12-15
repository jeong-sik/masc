"""Answers in the form the host delivers an operator's reply in: one
response per question, each either chosen ids, written text, or a skip."""
from __future__ import annotations

from dataclasses import dataclass
from typing import cast

from records import InvalidResult


@dataclass(frozen=True, slots=True)
class Chose:
    choice_ids: tuple[str, ...]


@dataclass(frozen=True, slots=True)
class Wrote:
    text: str


@dataclass(frozen=True, slots=True)
class Skipped:
    pass


Response = Chose | Wrote | Skipped
CHOICES_ONLY: dict[str, object] = {"kind": "choices_only"}
WRITTEN: dict[str, object] = {"kind": "allowed", "hint": None}


def _exact(value: dict[str, object], keys: tuple[str, ...], label: str) -> None:
    if set(value) != set(keys):
        raise InvalidResult(f"{label} fields must be exactly {sorted(keys)}")


def response_of(value: object) -> Response:
    if not isinstance(value, dict):
        raise InvalidResult("response must be an object")
    response = cast(dict[str, object], value)
    match response.get("kind"):
        case "skipped":
            _exact(response, ("kind",), "response")
            return Skipped()
        case "wrote":
            _exact(response, ("kind", "text"), "response")
            text = response["text"]
            if not isinstance(text, str):
                raise InvalidResult("response.text must be a string")
            return Wrote(text)
        case "chose":
            _exact(response, ("kind", "choice_ids"), "response")
            ids = response["choice_ids"]
            if not isinstance(ids, list):
                raise InvalidResult("response.choice_ids must be an array of strings")
            if not all(isinstance(i, str) for i in cast(list[object], ids)):
                raise InvalidResult("response.choice_ids must be an array of strings")
            return Chose(tuple(cast(list[str], ids)))
        case other:
            raise InvalidResult(f"response.kind {other!r} is not chose, wrote or skipped")


def answer_of(result: dict[str, object], question_id: str) -> Response:
    """The operator's response to one question of an answered ask."""
    answers = result.get("answers")
    if not isinstance(answers, list):
        raise InvalidResult("an answered ask carries an array of answers")
    for answer in cast(list[object], answers):
        if not isinstance(answer, dict):
            continue
        typed = cast(dict[str, object], answer)
        if typed.get("question_id") == question_id:
            return response_of(typed.get("response"))
    raise InvalidResult(f"no answer names {question_id}")


def answered_at(result: dict[str, object]) -> tuple[dict[str, object], float]:
    """Who answered and when."""
    responder, at = result.get("responder"), result.get("answered_at")
    if not isinstance(responder, dict):
        raise InvalidResult("an answered ask names its responder")
    if isinstance(at, bool) or not isinstance(at, (int, float)):
        raise InvalidResult("an answered ask names when it was answered")
    return cast(dict[str, object], responder), float(at)
