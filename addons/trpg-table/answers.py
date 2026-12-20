"""The host's answers to what the table asks of it.

The host delivers one object for a narration (lane_addon_exact.ml,
final_to_json) or for an ask (lane_addon_runtime.ml, with
Keeper_ask.answer_to_json), and a reference in place of one too large for the
frame (lane_addon_host_delivery.ml, marker). The status `answered` brings what
was asked for. Under any other status nothing was brought, and the table goes
on without it.

A delivery is read once, where it enters, for what the table uses. The host is
upgraded apart from this package, so a field or a status the package has no
name for does not stop a table. An answer without one of its parts is an
InvalidResult: the host keeps the delivery and shows that it failed."""
from __future__ import annotations

from dataclasses import dataclass
from types import MappingProxyType
from typing import Mapping, cast

from records import InvalidResult

ANSWERED = "answered"
# The fields in which the host says more of a status. It sends one of them at most.
SAYS: Mapping[str, tuple[str, ...]] = MappingProxyType({
    "invalid_output": ("detail",), "output_limit_reached": ("detail",), "input_refused": ("kind",),
    "not_allowed": ("reason", "cause"), "withdrawn": ("reason",)})


# -- the operator's responses -------------------------------------------------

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


# -- results --------------------------------------------------------------------

@dataclass(frozen=True, slots=True)
class Output:
    """A model's answer the host checked against the schema of its output:
    schemas/narrate.json for a scene, schemas/draw.json for a picture."""

    output: object


@dataclass(frozen=True, slots=True)
class Answered:
    """An ask the operator answered: the response to each question by its id,
    who answered and when. The responder is kept as the host wrote it."""

    responses: Mapping[str, Response]
    responder: dict[str, object]
    answered_at: float


@dataclass(frozen=True, slots=True)
class Unanswered:
    """Nothing the table can use came: the status, and what was said with it.
    The log writes both as the text of this value."""

    status: str
    words: str

    def __str__(self) -> str:
        return f"{self.status}: {self.words}" if self.words else self.status


OutputResult = Output | Unanswered
AskResult = Answered | Unanswered


# -- readers --------------------------------------------------------------------

def _object(value: object, label: str) -> dict[str, object]:
    if not isinstance(value, dict):
        raise InvalidResult(f"{label} must be an object")
    return cast(dict[str, object], value)


def _array(value: object, label: str) -> list[object]:
    if not isinstance(value, list):
        raise InvalidResult(f"{label} must be an array")
    return cast(list[object], value)


def _string(value: object, label: str) -> str:
    if not isinstance(value, str) or not value:
        raise InvalidResult(f"{label} must be a nonempty string")
    return value


def _number(value: object, label: str) -> float:
    if isinstance(value, bool) or not isinstance(value, (int, float)):
        raise InvalidResult(f"{label} must be a number")
    return float(value)


def _unanswered(fields: dict[str, object], status: str) -> Unanswered:
    words = (fields.get(name) for name in SAYS.get(status, ()))
    return Unanswered(status, next((said for said in words if isinstance(said, str)), ""))


def response_of(value: object) -> Response:
    response = _object(value, "response")
    match response.get("kind"):
        case "skipped":
            return Skipped()
        case "wrote":
            return Wrote(_string(response.get("text"), "response.text"))
        case "chose":
            return Chose(tuple(_string(choice, "response.choice_ids[]")
                               for choice in _array(response.get("choice_ids"), "response.choice_ids")))
        case other:
            raise InvalidResult(f"response.kind {other!r} is not chose, wrote or skipped")


def output_result_of(value: object) -> OutputResult:
    """The host's answer to a request for a model's output: a scene or a picture."""
    fields = _object(value, "a result")
    status = _string(fields.get("status"), "status")
    if status != ANSWERED:
        return _unanswered(fields, status)
    if "output" not in fields:
        raise InvalidResult("an answered request has an output")
    return Output(fields["output"])


def ask_result_of(value: object) -> AskResult:
    """The host's answer to an ask. Every answer names its question once."""
    fields = _object(value, "a result")
    status = _string(fields.get("status"), "status")
    if status != ANSWERED:
        return _unanswered(fields, status)
    responses: dict[str, Response] = {}
    for item in _array(fields.get("answers"), "answers"):
        answer = _object(item, "an answer")
        question_id = _string(answer.get("question_id"), "answer.question_id")
        if question_id in responses:
            raise InvalidResult(f"{question_id} is answered twice")
        responses[question_id] = response_of(answer.get("response"))
    return Answered(MappingProxyType(responses), _object(fields.get("responder"), "responder"),
                    _number(fields.get("answered_at"), "answered_at"))


def responses_to(answered: Answered, question_ids: tuple[str, ...]) -> tuple[Response, ...]:
    """The responses to an ask's questions, in the order named. The host takes
    an answer only when it answers each question of the ask and no other, so
    any other set of answers is not an answer to this ask."""
    if set(answered.responses) != set(question_ids):
        raise InvalidResult(f"the answers name {sorted(answered.responses)}, not {sorted(question_ids)}")
    return tuple(answered.responses[question_id] for question_id in question_ids)
