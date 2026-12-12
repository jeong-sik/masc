"""Operator-triggered reads and copies using only Lane host requests."""
import base64
import hashlib
from pathlib import Path
import re
import sys
import time
import tomllib

HERE = Path(__file__).resolve().parent
sys.path.insert(0, str(HERE.parent))
from protocol import (INPUT_SCHEMA, OUTPUT_SCHEMA, InvalidInput, decode_json, encode_output,  # noqa: E402
                      object_value, reply_id, stable_id, string, validate_json)

MANIFEST = tomllib.loads((HERE / "lane.toml").read_text(encoding="utf-8"))
FRAME = MANIFEST["resources"]["max_reply_bytes"]
TEXT = {"type": "string", "minLength": 1}


def closed(**fields):
    return {"type": "object", "additionalProperties": False,
            "properties": fields, "required": list(fields)}


def operation(kind, title, **extra):
    return {"title": title, **closed(kind={"type": "string", "const": kind},
                                    source=TEXT, name=TEXT, **extra)}


CONTEXT = closed(instance_id=TEXT, incarnation=TEXT)
ACTION = {"type": "object", "oneOf": [
    operation("inspect", "Read a file and show its digest"),
    operation("copy", "Copy a file to a new name", destination=TEXT, new_name=TEXT),
]}
TOOLS = [
    {"name": "lane_observe", "description": "Last transfer status and digest, without file contents.",
     "inputSchema": closed(context=CONTEXT, **INPUT_SCHEMA["properties"]), "outputSchema": OUTPUT_SCHEMA},
    {"name": "lane_act", "description": "Queue one inspection or copy. The next observation reports the result.",
     "inputSchema": closed(context=CONTEXT, request_id=TEXT, action=ACTION)},
    {"name": "lane_host_requests", "description": "List the current file request.", "inputSchema": closed()},
    {"name": "lane_host_result", "description": "Advance the transfer after the host answers.",
     "inputSchema": closed(request_id=TEXT, result={"type": "object"})},
]


def folder(value):
    if not re.fullmatch(r"[a-z0-9._-]+", string(value, "folder")) or value in (".", ".."):
        raise InvalidInput("Choose a registered folder name.")
    return value


def leaf(value):
    if (not string(value, "file").strip() or value in (".", "..")
            or re.search(r"[/\\\x00-\x1f\x7f]", value)):
        raise InvalidInput("Use one file name in the registered folder.")
    return value


def tool_result(body):
    return {"content": [{"type": "text", "text": "Shared folders"}],
            "structuredContent": body, "isError": False}


def reply(request_id, result):
    return encode_output({"jsonrpc": "2.0", "id": request_id, "result": result})


class Worker:
    def __init__(self):
        self.pending = None
        self.target = None
        self.latest = None
        self.terminal_unobserved = False

    def output(self):
        return {"rows": [self.latest] if self.latest else [], "coverage": []}

    def record(self, request_id, stage, status, **fields):
        self.latest = {
            "id": stable_id(request_id, stage, status), "lane_id": "storage/transfers",
            "kind": "event", "title": f"{stage} · {status}", "observed_at": time.time(),
            "subject_id": request_id, "actor": None, "clock": None,
            "fields": {"request_id": request_id, "stage": stage, "status": status, **fields},
            "evidence": [], "related_ids": [],
        }

    def queue(self, request):
        listing = tool_result({"requests": [request]})
        if len((reply(2**63 - 1, listing) + "\n").encode()) > FRAME:
            return False
        self.pending = request
        return True

    def act(self, args):
        try:
            if self.pending or self.terminal_unobserved:
                raise InvalidInput("Wait for the outstanding transfer.")
            request_id = string(args.get("request_id"), "request_id")
            action = object_value(args.get("action"), "action")
            kind = action.get("kind")
            if kind not in ("inspect", "copy"):
                raise InvalidInput("Expected inspect or copy.")
            target = None
            if kind == "copy":
                target = {"storage": folder(action.get("destination")), "name": leaf(action.get("new_name"))}
            if not self.queue({"kind": "storage_read", "request_id": request_id,
                               "storage": folder(action.get("source")), "name": leaf(action.get("name"))}):
                raise InvalidInput("File request exceeds the worker frame.")
        except InvalidInput as error:
            return {"status": "failed_before_effect", "result": {"reason": str(error)}, "output": self.output()}
        self.target = target
        self.record(request_id, kind, "queued")
        return {"status": "confirmed", "result": {"queued": True}, "output": self.output()}

    def deliver(self, args):
        if not self.pending or args.get("request_id") != self.pending["request_id"]:
            return {"accepted": False}
        result = object_value(args.get("result"), "result")
        status = string(result.get("status"), "status")
        stage = self.pending["kind"]
        request_id = self.latest["subject_id"]
        self.pending = None
        target, self.target = self.target, None
        fields = {}
        if status == "ok" and stage == "storage_read":
            encoded = result.get("content_base64")
            try:
                raw = base64.b64decode(encoded, validate=True)
                if len(raw) != result.get("bytes") or hashlib.sha256(raw).hexdigest() != result.get("sha256"):
                    status = "invalid_content"
            except (TypeError, ValueError):
                status = "invalid_content"
            if status == "ok" and target:
                if self.queue({"kind": "storage_add", "request_id": stable_id(request_id, "add"),
                               "content_base64": encoded, **target}):
                    self.record(request_id, "storage_add", "queued")
                    return {"accepted": True}
                status = "too_large"
        if status == "ok":
            fields = {"bytes": result["bytes"], "sha256": result["sha256"]}
        self.record(request_id, stage, status, **fields)
        # The host can dispatch a queued action before its next observation.
        # Preserve this terminal result until lane_observe returns it.
        self.terminal_unobserved = True
        return {"accepted": True}

    def call(self, name, args):
        if name == "lane_observe":
            self.terminal_unobserved = False
            return self.output()
        if name == "lane_act":
            return self.act(args)
        if name == "lane_host_requests":
            return {"requests": [self.pending] if self.pending else []}
        if name == "lane_host_result":
            return self.deliver(args)
        raise InvalidInput("Unknown tool.")


def main():
    worker = Worker()
    for line in sys.stdin.buffer:
        request_id = None
        try:
            request = object_value(decode_json(line.decode()), "request")
            validate_json(request)
            if "id" not in request or "method" not in request:
                continue
            request_id = reply_id(request["id"])
            method = request["method"]
            if method == "initialize":
                result = {"protocolVersion": "2025-06-18", "capabilities": {"tools": {}},
                          "serverInfo": {"name": MANIFEST["id"], "version": MANIFEST["revision"]}}
            elif method == "tools/list":
                result = {"tools": TOOLS}
            elif method == "tools/call":
                params = object_value(request.get("params"), "params")
                body = worker.call(params.get("name"), object_value(params.get("arguments"), "arguments"))
                result = tool_result(body)
            elif method == "ping":
                result = {}
            else:
                print(encode_output({"jsonrpc": "2.0", "id": request_id,
                                     "error": {"code": -32601, "message": "Method not found"}}), flush=True)
                continue
            response = reply(request_id, result)
        except (UnicodeError, ValueError, RecursionError):
            response = reply(request_id, {"isError": True, "content": [{"type": "text", "text": "Invalid request."}]})
        print(response, flush=True)


if __name__ == "__main__":
    main()
