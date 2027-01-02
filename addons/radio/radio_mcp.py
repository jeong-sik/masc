"""MCP stdio JSON-RPC framing for the Radio Lane Add-on."""

import asyncio
from collections.abc import Callable
from contextvars import ContextVar
import json
import os
from pathlib import Path
import stat
import sys
import tomllib

from protocol import InvalidInput, decode_json, encode_output, object_value, reply_id


_sent: ContextVar[list[Callable[[], None]] | None] = ContextVar("radio_frame_sent", default=None)


def after_send(commit: Callable[[], None]) -> None:
    """Defer a local observation until the controller accepts this reply."""
    pending = _sent.get()
    if pending is None:
        commit()  # In-process callers receive the result directly.
    else:
        pending.append(commit)


def closed(properties, required=()):
    return {
        "type": "object",
        "properties": properties,
        "required": list(required),
        "additionalProperties": False,
    }


def read_tool_guidance(path: Path) -> tuple[dict[str, str], dict[str, str]]:
    """Read packaged text. Only a separate include table can refer to a passage."""
    with path.open("rb") as source:
        document = tomllib.load(source)
    if document.keys() != {"shared", "tools"}:
        raise ValueError(f"{path.name} needs [shared] and [tools]")
    shared, tools = document["shared"], document["tools"]
    if not isinstance(shared, dict) or shared.keys() != {"authored", "music_break"}:
        raise ValueError(f"{path.name} needs shared.authored and shared.music_break")
    if not isinstance(tools, dict):
        raise ValueError(f"{path.name} needs a [tools] table")

    def passage(name: str, parts: object, references: dict[str, str]) -> str:
        if not isinstance(parts, list) or not parts:
            raise ValueError(f"{path.name} {name} needs a nonempty list")
        words = []
        for part in parts:
            if isinstance(part, str) and part.strip():
                words.append(part)
            elif (isinstance(part, dict) and part.keys() == {"include"}
                  and isinstance(part["include"], str) and part["include"] in references):
                words.append(references[part["include"]])
            else:
                raise ValueError(f"{path.name} invalid entry in {name}")
        return " ".join(words)

    passages = {name: passage(f"shared.{name}", parts, {}) for name, parts in shared.items()}
    return passages, {name: passage(f"tools.{name}", parts, passages) for name, parts in tools.items()}


SHARED_GUIDANCE, TOOL_DESCRIPTIONS = read_tool_guidance(Path(__file__).with_name("tool-guidance.toml"))


def tool_description(name, description, schema, readonly=False, **additional):
    return {
        "name": name,
        "description": description,
        "inputSchema": schema,
        "annotations": {"readOnlyHint": readonly},
        **additional,
    }


def tool_result(result, *, error=False, effect="proven_pre_effect",
                error_class="workflow_rejection", summary=None):
    reply = {
        "structuredContent": result,
        "isError": error,
        "content": [{"type": "text", "text": encode_output(result) if summary is None else summary}],
    }
    if error:
        reply["_meta"] = {
            "io.github.jeong-sik/masc.lane.failure": {
                "class": error_class,
                "effect": effect,
            }
        }
    return reply


class HostResult(dict):
    """The native host already measured this result as compact UTF-8 JSON."""


class _HostFrame(dict):
    """Use the same encoding as the host's check before a write."""


def frame_bytes(reply) -> bytes:
    if isinstance(reply, _HostFrame):
        return (json.dumps(reply, ensure_ascii=False, allow_nan=False, separators=(",", ":")) + "\n").encode("utf-8")
    return (encode_output(reply) + "\n").encode("utf-8")


def _read_page(envelope, result, args, *, operator, limit):
    """Fit whole invitations or script revisions to the escaped MCP frame.

    Use the one authorized snapshot. Retrying the worker here could change
    ordering while an invitation goes live or a guest answers.
    """
    content = result["structuredContent"]
    page = content["result"] if operator else content
    scripts = args["tool"] == "radio_scripts"
    rows = page.get("history", []) if scripts else page["questions"]
    if len(rows) < 2 or len(frame_bytes({**envelope, "result": result})) <= limit:
        return result
    low, high = 1, len(rows) - 1
    best = result  # Preserve the frame error if even the first row cannot fit.
    while low <= high:
        count = (low + high) // 2
        if scripts:
            part = {**page, "history": rows[:count], "next_before_revision": rows[count - 1]["revision"]}
        else:
            offset = args["arguments"].get("question_offset", 0)
            part = {**page, "questions": rows[:count], "next_question_offset": offset + count}
            if "today_by_channel" in page:
                part["today_by_channel"] = {
                    q["channel"]: page["today_by_channel"][q["channel"]] for q in part["questions"]
                }
        payload = {**content, "result": part} if operator else part
        candidate = {**result, **tool_result(payload)}
        if len(frame_bytes({**envelope, "result": candidate})) <= limit:
            best, low = candidate, count + 1
        else:
            high = count - 1
    return best


def _newest_hours(envelope, result, limit, *, operator):
    """Keep the newest hours of a listener record that fit the escaped MCP frame."""
    content = result["structuredContent"]
    page = content["result"] if operator else content
    rows = page["hours"]
    low, high = 1, len(rows) - 1
    best = result  # Preserve the frame error if not even the newest hour fits.
    while low <= high:
        kept = (low + high) // 2
        omitted = page.get("older_hours_omitted", 0) + len(rows) - kept
        part = {**page, "hours": rows[len(rows) - kept:], "older_hours_omitted": omitted}
        candidate = {**result, **tool_result({**content, "result": part} if operator else part)}
        if len(frame_bytes({**envelope, "result": candidate})) <= limit:
            best, low = candidate, kept + 1
        else:
            high = kept - 1
    return best


async def response(worker, raw, name, version, *, limit=None):
    request_id = None
    try:
        request = object_value(decode_json(raw.decode("utf-8")), "request")
        request_id = reply_id(request.get("id"))
        if "id" not in request:
            return None
        if request.get("jsonrpc") != "2.0":
            raise InvalidInput("Expected JSON-RPC 2.0")
        envelope = {"jsonrpc": "2.0", "id": request_id}
        params = object_value(request.get("params", {}), "params")
        match request.get("method"):
            case "initialize":
                result = {
                    "protocolVersion": "2025-06-18",
                    "capabilities": {"tools": {}},
                    "serverInfo": {"name": name, "version": version},
                }
            case "ping":
                result = {}
            case "tools/list":
                result = {"tools": worker.tools}
            case "tools/call":
                tool, args = params.get("name"), params.get("arguments", {})
                called = worker.call(tool, args)
                result = await called if asyncio.iscoroutine(called) else called
                if isinstance(result, HostResult) or tool in ("lane_host_requests", "lane_host_result"):
                    return _HostFrame(envelope, result=result)
                if (limit is not None and tool in ("lane_call", "lane_operator")
                        and isinstance(args, dict)
                        and (args.get("tool") == "radio_scripts" or
                             (args.get("tool") == "radio_inbox" and "webhook_event_id" not in args))
                        and result.get("isError") is False
                        and (tool == "lane_call" or result["structuredContent"]["status"] == "confirmed")):
                    result = _read_page(envelope, result, args, operator=tool == "lane_operator", limit=limit)
                elif (limit is not None and tool == "lane_call" and isinstance(args, dict)
                      and args.get("tool") == "radio_newsroom" and result.get("isError") is False
                      and isinstance(page := result.get("structuredContent"), dict)
                      and "my_reserve_request" in page and len(frame_bytes({**envelope, "result": result})) > limit):
                    # Keep the original read intact if the optional link alone
                    # would push a newsroom page over the negotiated frame limit.
                    result = {**result, **tool_result({k: v for k, v in page.items() if k != "my_reserve_request"})}
                elif (limit is not None and tool in ("lane_call", "lane_operator") and isinstance(args, dict)
                      and args.get("tool") == "radio_listeners" and result.get("isError") is False
                      and (tool == "lane_call" or result["structuredContent"]["status"] == "confirmed")
                      and len(frame_bytes({**envelope, "result": result})) > limit):
                    # Many channels over many hours can outgrow the frame. The
                    # newest hours stay; asking for one channel reads the rest.
                    result = _newest_hours(envelope, result, limit, operator=tool == "lane_operator")
            case _:
                return {**envelope, "error": {"code": -32601, "message": "Method not found"}}
        return {**envelope, "result": result}
    except (json.JSONDecodeError, UnicodeDecodeError, RecursionError):
        return {"jsonrpc": "2.0", "id": None, "error": {"code": -32700, "message": "Parse error"}}
    except InvalidInput as error:
        return {"jsonrpc": "2.0", "id": request_id, "error": {"code": -32602, "message": str(error)}}


def output_pipe():
    if os.name != "posix":
        return None
    try:
        fd = sys.stdout.fileno()
    except (AttributeError, OSError):
        return None
    return fd if stat.S_ISFIFO(os.fstat(fd).st_mode) else None


async def write_frame(fd, frame: bytes, transport):
    if fd is None:
        sys.stdout.write(frame.decode("utf-8"))
        sys.stdout.flush()
        return
    loop = asyncio.get_running_loop()
    pending = memoryview(frame)
    while pending:
        try:
            count = os.write(fd, pending)
        except BlockingIOError:
            writable = asyncio.Event()
            loop.add_writer(fd, writable.set)
            transport.pause_reading()
            try:
                await writable.wait()
            finally:
                loop.remove_writer(fd)
                transport.resume_reading()
        else:
            if not count:
                raise BrokenPipeError
            pending = pending[count:]


def frame_limit(limit: int) -> int:
    return max(limit * 2, 1024 * 1024)


async def serve_frames(reader, send, worker, limit: int, name: str, version: str):
    while True:
        try:
            line = await reader.readline()
        except ValueError:
            err = frame_bytes({
                "jsonrpc": "2.0", "id": None,
                "error": {"code": -32700, "message": "Request line exceeds size limit"},
            })
            try:
                await send(err)
            except BrokenPipeError:
                return
            return
        if not line:
            break
        callbacks = []
        token = _sent.set(callbacks)
        try:
            reply = await response(worker, line, name, version, limit=limit)
        finally:
            _sent.reset(token)
        if reply is None:
            continue
        frame = frame_bytes(reply)
        if len(frame) > limit:
            callbacks.clear()
            fallback = {
                "jsonrpc": "2.0",
                "id": reply.get("id"),
                "error": {"code": -32603, "message": "Radio reply exceeds frame size"},
            }
            frame = frame_bytes(fallback)
            if len(frame) > limit:
                fallback["id"] = None
                frame = frame_bytes(fallback)
        try:
            await send(frame)
        except BrokenPipeError:
            return
        if "result" in reply:
            for commit in callbacks:
                commit()


async def requests(worker, limit: int, name: str, version: str):
    loop = asyncio.get_running_loop()
    reader = asyncio.StreamReader(limit=frame_limit(limit))
    fd = output_pipe()
    blocking = fd is not None and os.get_blocking(fd)
    transport, _ = await loop.connect_read_pipe(
        lambda: asyncio.StreamReaderProtocol(reader), sys.stdin.buffer
    )
    try:
        if blocking:
            os.set_blocking(fd, False)
        await serve_frames(reader, lambda data: write_frame(fd, data, transport), worker, limit, name, version)
    finally:
        transport.close()
        if blocking:
            os.set_blocking(fd, True)
