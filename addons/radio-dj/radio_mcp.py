"""MCP framing for MASC's two radio workers."""

import asyncio
import json
import os
import stat
import sys

from protocol import InvalidInput, decode_json, encode_output, object_value, reply_id


def closed(properties, required=()):
    return {"type": "object", "properties": properties, "required": list(required), "additionalProperties": False}


def tool_description(name, description, schema, readonly=False, **additional):
    return {"name": name, "description": description, "inputSchema": schema,
            "annotations": {"readOnlyHint": readonly}, **additional}


def tool_result(result, *, error=False, effect="proven_pre_effect", error_class="workflow_rejection", summary=None):
    reply = {"structuredContent": result, "isError": error,
             "content": [{"type": "text", "text": encode_output(result) if summary is None else summary}]}
    if error:
        reply["_meta"] = {"io.github.jeong-sik/masc.lane.failure": {"class": error_class, "effect": effect}}
    return reply


def frame_bytes(reply):
    return (encode_output(reply) + "\n").encode("utf-8")


def response(worker, raw, name, version, *, call_with_id=None):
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
                result = {"protocolVersion": "2025-06-18", "capabilities": {"tools": {}},
                          "serverInfo": {"name": name, "version": version}}
            case "ping":
                result = {}
            case "tools/list":
                result = {"tools": worker.tools}
            case "tools/call":
                tool, args = params.get("name"), params.get("arguments", {})
                result = (worker.call(tool, args) if call_with_id is None
                          else call_with_id(tool, args, request_id))
            case _:
                return {**envelope, "error": {"code": -32601, "message": "Method not found"}}
        return {**envelope, "result": result}
    except (json.JSONDecodeError, UnicodeDecodeError):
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


async def write_frame(fd, frame, transport):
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
            # One in-flight frame. Let the clock and signal handlers run, but
            # don't read more commands until the host can take more output.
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


async def requests(worker, limit, name, version, *, call_with_id=None):
    loop = asyncio.get_running_loop()
    # The host owns tool input admission. The package envelope bounds its replies.
    reader = asyncio.StreamReader(limit=sys.maxsize)
    fd = output_pipe()
    blocking = fd is not None and os.get_blocking(fd)
    transport, _ = await loop.connect_read_pipe(lambda: asyncio.StreamReaderProtocol(reader), sys.stdin.buffer)
    try:
        if blocking:
            os.set_blocking(fd, False)
        while line := await reader.readline():
            reply = response(worker, line, name, version, call_with_id=call_with_id)
            if reply is None:
                continue
            frame = frame_bytes(reply)
            if len(frame) > limit:
                error = {"jsonrpc": "2.0", "id": reply["id"],
                         "error": {"code": -32603, "message": "Radio reply exceeds frame size"}}
                frame = frame_bytes(error)
                if len(frame) > limit:
                    raise InvalidInput("Request ID exceeds reply envelope")
            try:
                await write_frame(fd, frame, transport)
            except BrokenPipeError:
                return
    finally:
        transport.close()
        if blocking:
            os.set_blocking(fd, True)
