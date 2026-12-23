"""The TRPG worker's MCP responses, measured as sent on the stdio wire."""
from __future__ import annotations

from typing import NamedTuple, cast

from lane_worker_wire import ACT_RECEIPTS
from protocol import brief_failure, encode_output

FAILURE = "io.github.jeong-sik/masc.lane.failure"


class Outcomes(NamedTuple):
    with_result: str
    without_result: str


NOT_ATTEMPTED = Outcomes(**ACT_RECEIPTS["not_attempted"])
STARTED = Outcomes(**ACT_RECEIPTS["started"])
COMPLETED = Outcomes(**ACT_RECEIPTS["completed"])


def failure(message: str, *, code: str, kind: str, effect: str) -> dict[str, object]:
    return {"structuredContent": {"code": code, "message": message}, "isError": True,
            "content": [{"type": "text", "text": message}],
            "_meta": {FAILURE: {"class": kind, "effect": effect}}}


def rejected(message: str) -> dict[str, object]:
    """A Keeper request refused before any effect."""
    return failure(message, code="refused", kind="workflow_rejection", effect="proven_pre_effect")


def failed(message: str, *, write_started: bool) -> dict[str, object]:
    """Storage failure before a write or after the write began."""
    return failure(message, code="unavailable", kind="runtime_failure",
                   effect="effect_outcome_unknown" if write_started else "proven_pre_effect")


def tool_result(output: dict[str, object], summary: str) -> dict[str, object]:
    return {"content": [{"type": "text", "text": summary}], "structuredContent": output, "isError": False}


def keeper_reply(view: dict[str, object]) -> dict[str, object]:
    """A Keeper's answer. A Keeper reads the text of a tool result and nothing
    else of it, so the table is that text. The structured content is the same
    table, for a caller that reads it."""
    return tool_result(view, encode_output(view))


def no_observation(transfer: Outcomes) -> dict[str, object]:
    """The host keeps its last committed rows and records only the receipt."""
    return {"status": transfer.without_result, "result": {}, "output": None}


def act_result(answer: dict[str, object]) -> dict[str, object]:
    return tool_result(answer, cast(str, answer["status"]))


def listing_result(requests: list[dict[str, object]]) -> dict[str, object]:
    return tool_result({"requests": requests}, f"{len(requests)} host requests")


def delivery_result(accepted: bool) -> dict[str, object]:
    return tool_result({"accepted": accepted}, "consumed")


MIN_UNCONFIRMED_FAILURE = brief_failure(failed("", write_started=True))
