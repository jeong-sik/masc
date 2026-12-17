"""The host's answers to what the table asks of it, in the shapes the host
delivers them:

- a narration (lane_addon_exact.ml, final_to_json);
- the operator's answers to an ask (lane_addon_runtime.ml, with
  Keeper_ask.answer_to_json);
- a refusal of either;
- the reference the host sends in place of an answer too large for the
  frame (lane_addon_host_delivery.ml, marker).

A delivery is read once, where it enters. An unknown status, or a missing or
extra field, is an InvalidResult: the host keeps the delivery and shows that
it failed."""
from __future__ import annotations

from dataclasses import dataclass
from enum import StrEnum
from types import MappingProxyType
from typing import Mapping, assert_never, cast

from records import InvalidResult


class Status(StrEnum):
    """The statuses the host delivers for a narration or an ask."""

    ANSWERED = "answered"
    INVALID_OUTPUT = "invalid_output"
    INPUT_REFUSED = "input_refused"
    OUTPUT_LIMIT_REACHED = "output_limit_reached"
    OUTCOME_UNKNOWN = "outcome_unknown"
    NOT_ALLOWED = "not_allowed"
    REQUEST_ID_REUSED = "request_id_reused"
    WITHDRAWN = "withdrawn"
    RESULT_EXCEEDS_FRAME = "result_exceeds_frame"


class InputRefusal(StrEnum):
    """Why the input of a narration was refused before a model read it."""

    INPUT_CAPACITY = "input_capacity"
    CONTEXT_OVERFLOW = "context_overflow"
    INVALID_REQUEST = "invalid_request"
    REQUEST_BODY_REFUSED = "request_body_refused"


# The cause of a narration that is not allowed because the declaration that asked for it was replaced.
DECLARATION_REPLACED = "declaration_replaced"
# The encoding of an answer the host keeps because it does not fit the frame.
RETAINED_ENCODING = "json-utf8"

_STATUSES: Mapping[str, Status] = MappingProxyType({status.value: status for status in Status})
_INPUT_REFUSALS: Mapping[str, InputRefusal] = MappingProxyType({kind.value: kind for kind in InputRefusal})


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


# -- answers --------------------------------------------------------------------

@dataclass(frozen=True, slots=True)
class Narrated:
    """A narration the host answered after checking it against
    schemas/narrate.json. The table reads the output. The slot and the usage
    are checked for shape and not kept."""

    output: object


@dataclass(frozen=True, slots=True)
class Answered:
    """An ask the operator answered: the response to each question by its id,
    who answered and when. The responder is kept as the host wrote it."""

    responses: Mapping[str, Response]
    responder: dict[str, object]
    answered_at: float


# -- refusals -------------------------------------------------------------------

@dataclass(frozen=True, slots=True)
class InvalidOutput:
    detail: str


@dataclass(frozen=True, slots=True)
class InputRefused:
    kind: InputRefusal


@dataclass(frozen=True, slots=True)
class OutputLimitReached:
    detail: str


@dataclass(frozen=True, slots=True)
class OutcomeUnknown:
    pass


@dataclass(frozen=True, slots=True)
class NotAllowed:
    reason: str


@dataclass(frozen=True, slots=True)
class DeclarationReplaced:
    pass


@dataclass(frozen=True, slots=True)
class RequestIdReused:
    pass


@dataclass(frozen=True, slots=True)
class Withdrawn:
    reason: str


@dataclass(frozen=True, slots=True)
class Exceeded:
    """The answer did not fit the frame. The host keeps it and sends a
    reference in its place. The table does not read the kept answer."""


Refusal = (InvalidOutput | InputRefused | OutputLimitReached | OutcomeUnknown | NotAllowed | DeclarationReplaced
           | RequestIdReused | Withdrawn | Exceeded)
NarrationResult = (Narrated | InvalidOutput | InputRefused | OutputLimitReached | OutcomeUnknown | NotAllowed
                   | DeclarationReplaced | RequestIdReused | Exceeded)
AskResult = Answered | Withdrawn | NotAllowed | RequestIdReused | Exceeded


def told(refusal: Refusal) -> tuple[Status, str]:
    """The status a refusal came with, and what the host said with it."""
    match refusal:
        case InvalidOutput(detail=detail):
            return Status.INVALID_OUTPUT, detail
        case InputRefused(kind=kind):
            return Status.INPUT_REFUSED, kind.value
        case OutputLimitReached(detail=detail):
            return Status.OUTPUT_LIMIT_REACHED, detail
        case OutcomeUnknown():
            return Status.OUTCOME_UNKNOWN, ""
        case NotAllowed(reason=reason):
            return Status.NOT_ALLOWED, reason
        case DeclarationReplaced():
            return Status.NOT_ALLOWED, DECLARATION_REPLACED
        case RequestIdReused():
            return Status.REQUEST_ID_REUSED, ""
        case Withdrawn(reason=reason):
            return Status.WITHDRAWN, reason
        case Exceeded():
            return Status.RESULT_EXCEEDS_FRAME, ""
        case _:
            assert_never(refusal)


def said(refusal: Refusal) -> str:
    """A refusal as the log writes it: the status, then what the host said."""
    status, words = told(refusal)
    return f"{status.value}: {words}" if words else status.value


# -- readers --------------------------------------------------------------------

def _object(value: object, label: str) -> dict[str, object]:
    if not isinstance(value, dict):
        raise InvalidResult(f"{label} must be an object")
    return cast(dict[str, object], value)


def _fields(value: dict[str, object], label: str, required: tuple[str, ...], optional: tuple[str, ...] = ()) -> None:
    missing = sorted(set(required) - set(value))
    extra = sorted(set(value) - set(required) - set(optional))
    if missing:
        raise InvalidResult(f"{label} is missing {missing[0]}")
    if extra:
        raise InvalidResult(f"{label} has unknown field {extra[0]}")


def _string(value: object, label: str) -> str:
    if not isinstance(value, str):
        raise InvalidResult(f"{label} must be a string")
    return value


def _number(value: object, label: str) -> float:
    if isinstance(value, bool) or not isinstance(value, (int, float)):
        raise InvalidResult(f"{label} must be a number")
    return float(value)


def _count(value: object, label: str) -> int:
    if isinstance(value, bool) or not isinstance(value, int) or value < 0:
        raise InvalidResult(f"{label} must be a non-negative integer")
    return value


def _status(fields: dict[str, object]) -> Status:
    named = fields.get("status")
    status = _STATUSES.get(named) if isinstance(named, str) else None
    if status is None:
        raise InvalidResult(f"a result must name a status the host sends, not {named!r}")
    return status


def response_of(value: object) -> Response:
    response = _object(value, "response")
    match response.get("kind"):
        case "skipped":
            _fields(response, "response", ("kind",))
            return Skipped()
        case "wrote":
            _fields(response, "response", ("kind", "text"))
            return Wrote(_string(response["text"], "response.text"))
        case "chose":
            _fields(response, "response", ("kind", "choice_ids"))
            ids = response["choice_ids"]
            if not isinstance(ids, list):
                raise InvalidResult("response.choice_ids must be an array of strings")
            return Chose(tuple(_string(i, "response.choice_ids") for i in cast(list[object], ids)))
        case other:
            raise InvalidResult(f"response.kind {other!r} is not chose, wrote or skipped")


def _exceeded(fields: dict[str, object], request_id: str) -> Exceeded:
    """The reference to an answer the host keeps. An answer to a narration or
    an ask names no source and carries no cursor."""
    _fields(fields, "a retained result", ("status", "original_request_id", "source_id", "retained_sha256",
                                          "bytes", "encoding", "complete"))
    if fields["original_request_id"] != request_id:
        raise InvalidResult(f"the retained result for {request_id} names {fields['original_request_id']!r}")
    if fields["source_id"] is not None:
        raise InvalidResult("a retained answer to a narration or an ask names no source")
    _string(fields["retained_sha256"], "retained_sha256")
    _count(fields["bytes"], "bytes")
    if fields["encoding"] != RETAINED_ENCODING or fields["complete"] is not False:
        raise InvalidResult(f"a retained result is {RETAINED_ENCODING} and not complete")
    return Exceeded()


def narration_result_of(value: object, request_id: str) -> NarrationResult:
    """The host's answer to the narration request [request_id]."""
    fields = _object(value, "a result")
    status = _status(fields)
    label = f"the {status.value} result of a narration"
    match status:
        case Status.ANSWERED:
            _fields(fields, label, ("status", "output", "slot"), ("usage",))
            _string(fields["slot"], "slot")
            if "usage" in fields:
                usage = _object(fields["usage"], "usage")
                _fields(usage, "usage", ("input_tokens", "output_tokens"))
                _count(usage["input_tokens"], "usage.input_tokens")
                _count(usage["output_tokens"], "usage.output_tokens")
            return Narrated(fields["output"])
        case Status.INVALID_OUTPUT:
            _fields(fields, label, ("status", "detail"))
            return InvalidOutput(_string(fields["detail"], "detail"))
        case Status.INPUT_REFUSED:
            _fields(fields, label, ("status", "kind"))
            named = fields["kind"]
            kind = _INPUT_REFUSALS.get(named) if isinstance(named, str) else None
            if kind is None:
                raise InvalidResult(f"input_refused names no refusal the host sends: {named!r}")
            return InputRefused(kind)
        case Status.OUTPUT_LIMIT_REACHED:
            _fields(fields, label, ("status", "detail"))
            return OutputLimitReached(_string(fields["detail"], "detail"))
        case Status.OUTCOME_UNKNOWN:
            _fields(fields, label, ("status",))
            return OutcomeUnknown()
        case Status.NOT_ALLOWED:
            if "cause" not in fields:
                _fields(fields, label, ("status", "reason"))
                return NotAllowed(_string(fields["reason"], "reason"))
            _fields(fields, label, ("status", "cause"))
            if fields["cause"] != DECLARATION_REPLACED:
                raise InvalidResult(f"not_allowed names no cause the host sends: {fields['cause']!r}")
            return DeclarationReplaced()
        case Status.REQUEST_ID_REUSED:
            _fields(fields, label, ("status",))
            return RequestIdReused()
        case Status.RESULT_EXCEEDS_FRAME:
            return _exceeded(fields, request_id)
        case Status.WITHDRAWN:
            raise InvalidResult("the host never withdraws a narration")
        case _:
            assert_never(status)


def _answered(fields: dict[str, object]) -> Answered:
    """An answered ask: every answer names its question once."""
    _fields(fields, "an answered ask", ("status", "answers", "responder", "answered_at"))
    answers = fields["answers"]
    if not isinstance(answers, list):
        raise InvalidResult("an answered ask carries an array of answers")
    responses: dict[str, Response] = {}
    for item in cast(list[object], answers):
        answer = _object(item, "an answer")
        _fields(answer, "an answer", ("question_id", "response"))
        question_id = _string(answer["question_id"], "answer.question_id")
        if question_id in responses:
            raise InvalidResult(f"{question_id} is answered twice")
        responses[question_id] = response_of(answer["response"])
    return Answered(MappingProxyType(responses), _object(fields["responder"], "responder"),
                    _number(fields["answered_at"], "answered_at"))


def ask_result_of(value: object, request_id: str) -> AskResult:
    """The host's answer to the ask [request_id]."""
    fields = _object(value, "a result")
    status = _status(fields)
    label = f"the {status.value} result of an ask"
    match status:
        case Status.ANSWERED:
            return _answered(fields)
        case Status.WITHDRAWN:
            _fields(fields, label, ("status", "reason", "withdrawn_at"))
            _number(fields["withdrawn_at"], "withdrawn_at")
            return Withdrawn(_string(fields["reason"], "reason"))
        case Status.NOT_ALLOWED:
            _fields(fields, label, ("status", "reason"))
            return NotAllowed(_string(fields["reason"], "reason"))
        case Status.REQUEST_ID_REUSED:
            _fields(fields, label, ("status",))
            return RequestIdReused()
        case Status.RESULT_EXCEEDS_FRAME:
            return _exceeded(fields, request_id)
        case Status.INVALID_OUTPUT | Status.INPUT_REFUSED | Status.OUTPUT_LIMIT_REACHED | Status.OUTCOME_UNKNOWN:
            raise InvalidResult(f"the host never answers an ask with {status.value}")
        case _:
            assert_never(status)


def responses_to(answered: Answered, question_ids: tuple[str, ...]) -> tuple[Response, ...]:
    """The responses to an ask's questions, in the order named. The host takes
    an answer only when it answers each question of the ask and no other, so
    any other set of answers is not an answer to this ask."""
    if set(answered.responses) != set(question_ids):
        raise InvalidResult(f"the answers name {sorted(answered.responses)}, not {sorted(question_ids)}")
    return tuple(answered.responses[question_id] for question_id in question_ids)
