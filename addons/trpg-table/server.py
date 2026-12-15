"""The TRPG table worker.

The host runs this as a host process over stdio: MCP tools in, structured
content out, and the state directory the host names for this installation. The
worker asks the host for each narration (`lane_host_requests`) and consumes
each answer (`lane_host_result`). Every decision is in flow, every row in
projection, and every fact in the log under the persistent state directory,
so a restarted worker on the same state directory carries on where the last
stopped."""
from __future__ import annotations

import argparse
import base64
import hashlib
import json
from pathlib import Path
import sys
import time
import tomllib
from typing import cast

HERE = Path(__file__).resolve().parent
sys.path.insert(0, str(HERE))
sys.path.insert(0, str(HERE.parent))

from action_input import party_of_json  # noqa: E402
import events as e  # noqa: E402
from flow import Flow, Prompts, Refused  # noqa: E402
from protocol import InvalidInput, decode_json, encode_output, reply_id  # noqa: E402
from projection import rows  # noqa: E402
from records import InvalidResult, LogError  # noqa: E402
from strict import ability_of  # noqa: E402
from table import Log, fold  # noqa: E402
from schemas import TOOLS  # noqa: E402

# The largest JSON-RPC id the host can send, so a measured reply is an upper bound.
WIDEST_ID = 2 ** 53


def object_arg(value: object, label: str) -> dict[str, object]:
    if not isinstance(value, dict):
        raise InvalidInput(f"{label} must be an object")
    return cast(dict[str, object], value)


def exact(value: object, keys: set[str], label: str) -> dict[str, object]:
    typed = object_arg(value, label)
    if set(typed) != keys:
        raise InvalidInput(f"{label} fields must be exactly {sorted(keys)}")
    return typed


def string(value: object, label: str) -> str:
    """A field that must be text. Whether the text can be used is the table's
    to say, so its refusal names the rule and not the type."""
    if not isinstance(value, str):
        raise InvalidInput(f"{label} must be text")
    return value


def text_of(value: object, label: str) -> str:
    if not isinstance(value, str) or not value.strip():
        raise InvalidInput(f"{label} must be a non-blank string")
    return value


def tool_result(output: dict[str, object], summary: str) -> dict[str, object]:
    return {"content": [{"type": "text", "text": summary}], "structuredContent": output, "isError": False}


def reply(request_id: object, result: dict[str, object]) -> str:
    return encode_output({"jsonrpc": "2.0", "id": request_id, "result": result})


class Worker:
    def __init__(self, state: Path, prompts: Prompts, max_reply_bytes: int):
        self.max_reply_bytes = max_reply_bytes
        self.flow = Flow(Log(state), prompts, self.fits)
        self.context: dict[str, object] | None = None

    def fits(self, request: dict[str, object]) -> bool:
        return self.listing_bytes([request]) <= self.max_reply_bytes

    def listing_bytes(self, requests: list[dict[str, object]]) -> int:
        line = reply(WIDEST_ID, tool_result({"requests": requests}, f"{len(requests)} host requests"))
        return len((line + "\n").encode("utf-8"))

    def bind(self, raw: object) -> None:
        context = exact(raw, {"instance_id", "incarnation"}, "context")
        if self.context is not None and self.context != context:
            raise InvalidInput("request targets a different worker incarnation")
        self.context = context

    def observation(self) -> dict[str, object]:
        """The table's rows. A log that cannot be read is an error, so the host
        shows it instead of an empty table."""
        try:
            return {"rows": rows(self.flow.table()), "coverage": []}
        except LogError as error:
            raise InvalidInput(f"the table's log cannot be read: {error}") from error

    def listing(self) -> tuple[dict[str, object], ...]:
        try:
            return self.flow.listing()
        except LogError as error:
            raise InvalidInput(f"the table's log cannot be read: {error}") from error

    def observe(self, args: object) -> dict[str, object]:
        typed = exact(args, {"context", "binding", "sources"}, "observe arguments")
        self.bind(typed["context"])
        if exact(typed["binding"], {"sources"}, "binding")["sources"] != [] or typed["sources"] != []:
            raise InvalidInput("this table binds no sources")
        return self.observation()

    def refuse(self, request_id: str | None, reason: str) -> dict[str, object]:
        try:
            output: dict[str, object] = self.observation()
        except InvalidInput:
            output = {"rows": [], "coverage": []}
        return {"status": "failed_before_effect", "result": {"reason": reason, "request_id": request_id},
                "output": output}

    def act(self, args: object) -> dict[str, object]:
        request_id: str | None = None
        try:
            typed = exact(args, {"context", "request_id", "action"}, "action arguments")
            self.bind(typed["context"])
            request_id = text_of(typed["request_id"], "request_id")
            action = object_arg(typed["action"], "action")
        except InvalidInput as error:
            return self.refuse(None, str(error))
        try:
            match action.get("kind"):
                case "open":
                    if set(action) != {"kind", "premise", "language", "party"}:
                        return self.refuse(request_id, "open names exactly premise, language and party")
                    outcome = self.flow.open(request_id, string(action["premise"], "premise"),
                                             string(action["language"], "language"),
                                             party_of_json(action["party"]), time.time())
                case "declare":
                    if set(action) != {"kind", "seat", "intent", "ability"}:
                        return self.refuse(request_id, "declare names exactly seat, intent and ability")
                    outcome = self.flow.declare(string(action["seat"], "seat"), string(action["intent"], "intent"),
                                                ability_of(action["ability"]), time.time())
                case "export":
                    return self.exported(request_id) if set(action) == {"kind"} \
                        else self.refuse(request_id, "export takes no other field")
                case other:
                    return self.refuse(request_id, f"{other!r} is not an action of this table")
            if isinstance(outcome, Refused):
                return self.refuse(request_id, outcome.reason)
            return self.written(request_id, outcome)
        except (InvalidInput, LogError, OSError) as error:
            return self.refuse(request_id, str(error))

    def written(self, request_id: str, lines: tuple[e.Event, ...]) -> dict[str, object]:
        """Write an action's lines and answer with the table as they leave it.

        The reply is measured before anything is written. The log checks every
        event for text it can keep before it writes any, so a failed write
        leaves nothing behind, and the action is refused before effect."""
        after = fold((*self.flow.read_events(), *lines))
        if after is None:
            raise InvalidResult("the log cannot be read")
        answer: dict[str, object] = {"status": "confirmed", "result": result_of(lines),
                                     "output": {"rows": rows(after), "coverage": []}}
        if len((reply(WIDEST_ID, tool_result(answer, "confirmed")) + "\n").encode("utf-8")) > self.max_reply_bytes:
            return self.refuse(request_id, "the reply would exceed max_reply_bytes; nothing was written")
        self.flow.log.append(list(lines))
        return answer

    def exported(self, request_id: str) -> dict[str, object]:
        path = self.flow.log_path()
        data = path.read_bytes() if path.exists() else b""
        # Only newline-terminated writes belong to the recovered table.
        # Leave an interrupted write on disk for the log's next append.
        data = data[:data.rfind(b"\n") + 1]
        output = self.observation()  # an unreadable log is not exported as if it were the record
        artifact = {"id": "log", "mime_type": "application/x-ndjson",
                    "data_base64": base64.b64encode(data).decode("ascii")}
        return {"status": "confirmed",
                "result": {"sha256": hashlib.sha256(data).hexdigest(), "bytes": len(data), "request_id": request_id},
                "output": {**output, "artifacts": [artifact]}}

    def host_requests(self, args: object) -> dict[str, object]:
        exact(args, set(), "lane_host_requests arguments")
        listed: list[dict[str, object]] = []
        for request in self.listing():
            # A request that does not fit with those before it is listed in the
            # next reply. One that does not fit alone is an error: dropped, the
            # table would wait for it for ever and show nothing.
            if self.listing_bytes([request]) > self.max_reply_bytes:
                raise InvalidInput(f"a host request does not fit the frame of {self.max_reply_bytes} bytes")
            if self.listing_bytes(listed + [request]) <= self.max_reply_bytes:
                listed.append(request)
        return {"requests": listed}

    def host_result(self, args: object) -> dict[str, object]:
        typed = exact(args, {"request_id", "result"}, "lane_host_result arguments")
        if not isinstance(typed["request_id"], str):
            raise InvalidInput("request_id must be a string")
        try:
            return {"accepted": self.flow.deliver(typed["request_id"], typed["result"], time.time())}
        except (LogError, InvalidResult) as error:
            raise InvalidInput(str(error)) from error


def result_of(lines: tuple[e.Event, ...]) -> dict[str, object]:
    """What the receipt says of the lines an action wrote."""
    first = lines[0] if lines else None
    if isinstance(first, e.CampaignOpened):
        return {"campaign": first.campaign_id, "round": 1}
    if isinstance(first, e.Declared):
        roll = first.roll
        return {"round": first.round_no, "seat": first.seat,
                "check": None if roll is None else
                {"die": roll.die, "modifier": roll.modifier, "total": roll.total, "dc": roll.dc,
                 "success": roll.success}}
    return {}


def main() -> None:
    parser = argparse.ArgumentParser()
    parser.add_argument("--state-dir", type=Path, required=True)
    options = parser.parse_args()
    manifest = tomllib.loads((HERE / "lane.toml").read_text(encoding="utf-8"))
    resources = cast(dict[str, object], manifest["resources"])
    worker = Worker(options.state_dir, Prompts((HERE / "prompts" / "narrate.md").read_text(encoding="utf-8")),
                    cast(int, resources["max_reply_bytes"]))
    for line in sys.stdin.buffer:
        request_id = None
        try:
            request = object_arg(decode_json(line.decode("utf-8")), "request")
            request_id = reply_id(request.get("id"))
            if "id" not in request or "method" not in request:
                continue
            method, params = request["method"], object_arg(request.get("params", {}), "params")
            result: dict[str, object]
            if method == "initialize":
                result = {"protocolVersion": "2025-06-18", "capabilities": {"tools": {}},
                          "serverInfo": {"name": "masc-trpg-table", "version": cast(str, manifest["revision"])}}
            elif method == "ping":
                result = {}
            elif method == "tools/list":
                result = {"tools": TOOLS}
            elif method == "tools/call":
                result = call(worker, params)
            else:
                print(encode_output({"jsonrpc": "2.0", "id": request_id,
                                     "error": {"code": -32601, "message": "Method not found"}}), flush=True)
                continue
            encoded = reply(request_id, result)
            if method == "tools/call" and len((encoded + "\n").encode("utf-8")) > worker.max_reply_bytes:
                encoded = reply(request_id, {"content": [{"type": "text", "text":
                                "the reply exceeds the declared max_reply_bytes; nothing was sent"}], "isError": True})
        except (json.JSONDecodeError, UnicodeDecodeError):
            encoded = encode_output({"jsonrpc": "2.0", "id": None, "error": {"code": -32700, "message": "Parse error"}})
        except InvalidInput as error:
            encoded = encode_output({"jsonrpc": "2.0", "id": request_id, "error": {"code": -32602, "message": str(error)}})
        print(encoded, flush=True)


def call(worker: Worker, params: dict[str, object]) -> dict[str, object]:
    """One tools/call. A request the worker cannot read or keep is an error
    reply, so the host shows it, keeps its result, and the worker lives on.
    The worker never ends on one request: the host would start it again with
    the same request and nothing to show why."""
    name, arguments = params.get("name"), params.get("arguments")
    try:
        match name:
            case "lane_observe":
                output = worker.observe(arguments)
                return tool_result(output, f"{len(cast(list[object], output['rows']))} rows")
            case "lane_act":
                output = worker.act(arguments)
                return tool_result(output, cast(str, output["status"]))
            case "lane_host_requests":
                output = worker.host_requests(arguments)
                return tool_result(output, f"{len(cast(list[object], output['requests']))} host requests")
            case "lane_host_result":
                return tool_result(worker.host_result(arguments), "consumed")
            case _:
                raise InvalidInput("unknown tool")
    except (InvalidInput, LogError, OSError) as error:
        return {"content": [{"type": "text", "text": str(error)}], "isError": True}


if __name__ == "__main__":
    main()
