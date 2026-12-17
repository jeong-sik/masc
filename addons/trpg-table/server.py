"""The TRPG table worker.

The host runs this as a host process over stdio: MCP tools in, structured
content out, and the state directory the host names for this installation.
Keepers play through the tools the table exports (`lane_call`); the operator
and the cables through `lane_act`. The worker asks the host for each
narration (`lane_host_requests`) and consumes each answer
(`lane_host_result`). Every decision is in flow, every row in projection, and
every fact in the log under the persistent state directory, so a restarted
worker on the same state directory carries on where the last stopped.

The worker also serves the table's screen on a loopback port (watch.py), and
refreshes its frames after it answers each request."""
from __future__ import annotations

import argparse
import base64
import hashlib
import json
from pathlib import Path
import re
import secrets
import sys
import time
import tomllib
from typing import Callable, TypeVar, cast

HERE = Path(__file__).resolve().parent
sys.path.insert(0, str(HERE))
sys.path.insert(0, str(HERE.parent))

from action_input import party_of_json, sit_of_json  # noqa: E402
import events as e  # noqa: E402
from flow import Flow, Prompts, Refused  # noqa: E402
from frames import Frames  # noqa: E402
from narrate import prompt_of  # noqa: E402
from protocol import InvalidInput, decode_json, encode_output, reply_id  # noqa: E402
from projection import rows  # noqa: E402
from records import InvalidResult, LogError  # noqa: E402
from strict import ability_of, integer  # noqa: E402
from table import Log, Table, fold  # noqa: E402
from schemas import TOOLS  # noqa: E402
from themes import DEFAULT_THEME  # noqa: E402
import exports  # noqa: E402
from watch import Watch  # noqa: E402

# The largest JSON-RPC id the host can send, so a measured reply is an upper bound.
WIDEST_ID = 2 ** 53
# The fields of the action a cable into `in.act:<action_id>` sends. It names
# the action by its id and carries pointers, never words.
CABLED = {"action_id", "refs", "subject_key", "source_event_id", "patch_id", "cable_id"}
NONE_OR_ROUND = ({"kind"}, {"kind", "round"})
FAILURE = "io.github.jeong-sik/masc.lane.failure"
SEAT = re.compile(r"[a-z0-9._-]{1,128}")
_T = TypeVar("_T")


class Refusal(ValueError):
    """Why what a Keeper asked is refused. Nothing is written."""


class TooLarge(Refusal):
    """The reply would not fit the frame the package declares."""

    def __init__(self) -> None:
        super().__init__("the reply would exceed max_reply_bytes; nothing was written")


class Unkept(Exception):
    """A line could not be kept, and may or may not be on disk."""


def cabled(action: dict[str, object]) -> dict[str, object]:
    if set(action) != CABLED or action["action_id"] != "resolve":
        raise InvalidInput("a cable into this table can only close the round: in.act:resolve")
    return {"kind": "resolve"}


def said(message: str) -> str:
    """The message as it can be sent. One that holds text UTF-8 cannot carry
    names that and not the text."""
    try:
        encode_output(message)
    except InvalidInput:
        return "the refusal names text that cannot be sent"
    return message


def rejected(message: str) -> dict[str, object]:
    """A Keeper's call is refused. Nothing was written, and the same call is
    refused again."""
    return {"structuredContent": {"code": "refused", "message": message}, "isError": True,
            "content": [{"type": "text", "text": message}],
            "_meta": {FAILURE: {"class": "workflow_rejection", "effect": "proven_pre_effect"}}}


def failed(message: str, written: bool) -> dict[str, object]:
    """The table could not be read, or the line could not be kept. The second
    does not say whether the table changed."""
    return {"structuredContent": {"code": "unavailable", "message": message}, "isError": True,
            "content": [{"type": "text", "text": message}],
            "_meta": {FAILURE: {"class": "runtime_failure",
                                "effect": "effect_outcome_unknown" if written else "proven_pre_effect"}}}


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


def keeper_reply(view: dict[str, object]) -> dict[str, object]:
    """A Keeper's answer. A Keeper reads the text of a tool result and nothing
    else of it, so the table is that text. The structured content is the same
    table, for a caller that reads it."""
    return tool_result(view, encode_output(view))


def reply(request_id: object, result: dict[str, object]) -> str:
    return encode_output({"jsonrpc": "2.0", "id": request_id, "result": result})


class Worker:
    def __init__(self, state: Path, prompts: Prompts, max_reply_bytes: int,
                 screen: Callable[[], dict[str, object]]):
        self.max_reply_bytes = max_reply_bytes
        self.flow = Flow(Log(state), prompts, self.fits)
        self.context: dict[str, object] | None = None
        self.screen = screen

    def shown(self, table: Table | None) -> list[dict[str, object]]:
        """The table's rows, and the row that says where its screen is."""
        return [*rows(table), self.screen()]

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
            return {"rows": self.shown(self.flow.table()), "coverage": []}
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
            if "action_id" in action:
                action = cabled(action)
        except InvalidInput as error:
            return self.refuse(request_id, str(error))
        try:
            match action.get("kind"):
                case "open":
                    if set(action) not in ({"kind", "premise", "language", "party"},
                                           {"kind", "premise", "language", "party", "theme"}):
                        return self.refuse(request_id, "open names premise, language and party, and may name a theme")
                    outcome = self.flow.open(request_id, string(action["premise"], "premise"),
                                             string(action["language"], "language"),
                                             party_of_json(action["party"]), time.time(),
                                             string(action["theme"], "theme") if "theme" in action
                                             else DEFAULT_THEME)
                case "declare":
                    if set(action) != {"kind", "seat", "intent", "ability"}:
                        return self.refuse(request_id, "declare names exactly seat, intent and ability")
                    outcome = self.flow.declare(string(action["seat"], "seat"), string(action["intent"], "intent"),
                                                ability_of(action["ability"]), time.time())
                case "resolve":
                    if set(action) not in NONE_OR_ROUND:
                        return self.refuse(request_id, "resolve names the round it closes, or nothing else")
                    outcome = self.flow.resolve(time.time(), None if "round" not in action
                                                else integer(action["round"], "action.round"))
                case "sit":
                    if set(action) != {"kind", "seat", "name", "abilities"}:
                        return self.refuse(request_id, "sit names exactly seat, name and abilities")
                    outcome = self.flow.sit(*sit_of_json(action), time.time())
                case "export":
                    return self.exported(request_id) if set(action) == {"kind"} \
                        else self.refuse(request_id, "export takes no other field")
                case other:
                    return self.refuse(request_id, f"{other!r} is not an action of this table")
            if isinstance(outcome, Refused):
                return self.refuse(request_id, outcome.reason)
            return self.written(request_id, outcome)
        except TooLarge as error:
            return self.refuse(request_id, str(error))
        except (InvalidInput, LogError, OSError) as error:
            return self.refuse(request_id, str(error))

    def prepared(self, lines: tuple[e.Event, ...]) -> tuple[dict[str, object], tuple[e.Event, ...]]:
        """Measure a write's reply before anything is written. The log checks
        every event for text it can keep before it writes any, so a failed
        write leaves nothing behind, and the action is refused before effect.

        Answers with the reply and the lines it was measured for: the caller
        keeps them once the reply fits."""
        after = fold((*self.flow.read_events(), *lines))
        if after is None:
            raise InvalidResult("the log cannot be read")
        answer: dict[str, object] = {"status": "confirmed", "result": result_of(lines),
                                     "output": {"rows": self.shown(after), "coverage": []}}
        if len((reply(WIDEST_ID, tool_result(answer, "confirmed")) + "\n").encode("utf-8")) > self.max_reply_bytes:
            raise TooLarge()
        return answer, lines

    def written(self, request_id: str, lines: tuple[e.Event, ...]) -> dict[str, object]:
        """Write an action's lines and answer with the table as they leave it."""
        answer, lines = self.prepared(lines)
        self.flow.log.append(list(lines))
        return answer

    def keeper_call(self, args: object) -> dict[str, object]:
        """One exported tool, as a Keeper called it. The host names the caller,
        and that name is the seat. A write answers with the table as the caller
        then sees it."""
        # A verified webhook delivery is optional in the envelope. This table binds no source.
        if isinstance(args, dict) and "webhook_event_id" in args:
            raise Refusal("this table binds no sources")
        typed = exact(args, {"tool", "arguments", "caller"}, "lane_call arguments")
        caller = object_arg(typed["caller"], "caller")
        if caller.get("kind") != "keeper":
            raise Refusal("a Keeper identity is required")
        # The name is a Keeper's: what a Keeper declaration may hold, and so text
        # every later write can keep. Anything else seats nobody.
        seat = string(caller.get("name"), "caller.name")
        if not SEAT.fullmatch(seat):
            raise Refusal("the caller is not named as a Keeper is")
        arguments = object_arg(typed["arguments"], "arguments")
        now = time.time()

        def argued(reader: Callable[..., _T], value: object) -> _T:
            """Read one argument. A reader of arguments and a reader of the log raise
            the same error; only the first is the Keeper's to answer for."""
            try:
                return reader(value)
            except LogError as error:
                raise Refusal(str(error)) from error

        def round_of(value: object) -> int:
            return integer(value, "round")

        match typed["tool"]:
            case exports.OPEN:
                # The theme may be left out: the campaign is then played under the default one.
                with_theme = "theme" in arguments
                fields = exact(arguments, {"premise", "language", "theme"} if with_theme else {"premise", "language"},
                               "trpg_open arguments")
                premise, language = string(fields["premise"], "premise"), string(fields["language"], "language")
                theme = DEFAULT_THEME if not with_theme else string(fields["theme"], "theme")
                outcome = self.flow.open("keeper-" + hashlib.sha256(
                    f"{seat}\n{language}\n{premise}".encode("utf-8", "surrogatepass")).hexdigest(),
                    premise, language, (), now, theme)
            case exports.TABLE:
                exact(arguments, set(), "trpg_table arguments")
                return exports.view(self.flow.table(), seat)
            case exports.TURN:
                fields = exact(arguments, {"round", "intent", "ability"}, "trpg_turn arguments")
                outcome = self.flow.declare(seat, string(fields["intent"], "intent"),
                                            argued(ability_of, fields["ability"]), now, argued(round_of, fields["round"]))
            case exports.RESOLVE:
                fields = exact(arguments, {"round"}, "trpg_resolve arguments")
                outcome = self.flow.resolve(now, argued(round_of, fields["round"]))
            case other:
                raise Refusal(f"{other!r} is not a tool of this table")
        if isinstance(outcome, Refused):
            raise Refusal(outcome.reason)
        self.prepared(outcome)
        after = fold((*self.flow.read_events(), *outcome))
        seen = exports.view(None if after is None else after, seat)
        # Measured before anything is written, as the operator's reply is.
        if len((reply(WIDEST_ID, keeper_reply(seen)) + "\n").encode("utf-8")) > self.max_reply_bytes:
            raise TooLarge()
        try:
            self.flow.log.append(list(outcome))
        except OSError as error:
            # The line may or may not be on disk.
            raise Unkept(str(error)) from error
        return seen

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
    declared = next((line for line in lines if isinstance(line, e.Declared)), None)
    if declared is not None:
        roll = declared.roll
        return {"round": declared.round_no, "seat": declared.seat,
                "check": None if roll is None else
                {"die": roll.die, "modifier": roll.modifier, "total": roll.total, "dc": roll.dc,
                 "success": roll.success}}
    first = lines[0] if lines else None
    if isinstance(first, e.CampaignOpened):
        return {"campaign": first.campaign_id, "round": 1}
    if isinstance(first, e.SeatJoined):
        return {"seat": first.seat, "joined": True}
    if isinstance(first, e.RoundClosed):
        return {"round": first.round_no, "closed": True}
    return {}


def port(text: str) -> int:
    """A TCP port; 0 lets the system pick a free one."""
    value = int(text)
    if not 0 <= value <= 65535:
        raise argparse.ArgumentTypeError(f"{text} is not a port")
    return value


def main() -> None:
    parser = argparse.ArgumentParser()
    parser.add_argument("--state-dir", type=Path, required=True)
    parser.add_argument("--screen-port", type=port, required=True)
    options = parser.parse_args()
    manifest = tomllib.loads((HERE / "lane.toml").read_text(encoding="utf-8"))
    resources = cast(dict[str, object], manifest["resources"])
    # A new name each start: a page that followed the worker before this one starts over.
    frames = Frames(options.state_dir, secrets.token_hex(8))
    frames.refresh()
    watch = Watch(frames, options.screen_port, time.time)
    watch.start()
    prompts = Prompts(prompt_of((HERE / "prompts" / "narrate.md").read_text(encoding="utf-8")))
    worker = Worker(options.state_dir, prompts, cast(int, resources["max_reply_bytes"]), watch.observed)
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
        # After the answer, so the host does not wait for the screen.
        frames.refresh()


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
            case "lane_call":
                return keeper_tool(worker, arguments)
            case "lane_tool_effects":
                exact(arguments, set(), "lane_tool_effects arguments")
                return tool_result({"tools": exports.EFFECTS}, "declared")
            case _:
                raise InvalidInput("unknown tool")
    except (InvalidInput, LogError, OSError, InvalidResult) as error:
        return {"content": [{"type": "text", "text": str(error)}], "isError": True}


def keeper_tool(worker: Worker, arguments: object) -> dict[str, object]:
    """One exported tool for a Keeper. What the table refuses is an error the
    Keeper can act on; what the worker failed to do is one it cannot."""
    try:
        return keeper_reply(worker.keeper_call(arguments))
    except (Refusal, InvalidInput) as error:
        return rejected(said(str(error)))
    except Unkept as error:
        return failed(f"the line could not be kept: {error}", written=True)
    except (LogError, OSError, InvalidResult) as error:
        return failed(f"the table cannot be read: {error}", written=False)


if __name__ == "__main__":
    main()
