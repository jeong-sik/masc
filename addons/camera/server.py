"""Camera Lane worker. The action receipt confirms a request, never a device."""

import argparse
from pathlib import Path
import sys

HERE = Path(__file__).resolve().parent
sys.path.append(str(HERE.parent))
from protocol import (OUTPUT_SCHEMA, InvalidInput, decode_json, encode_output,
                      object_value, reply_id, string, validate_json)
from local import listen
import changes

TEXT = {"type": "string", "minLength": 1}


def closed(**fields):
    return {"type": "object", "additionalProperties": False,
            "properties": fields, "required": list(fields)}


CONTEXT = closed(instance_id=TEXT, incarnation=TEXT)
OP = {"type": "string", "enum": ["request_preview", "disconnect"]}
REF = closed(kind=TEXT, id=TEXT, revision_digest=TEXT)
CABLE = closed(action_id=OP, refs={"type": "array", "items": REF},
               subject_key=TEXT, source_event_id=TEXT, patch_id=TEXT, cable_id=TEXT)
ROW = closed(action_id=OP, revision={"type": "integer", "minimum": 0})
ACTION = {"type": "object", "oneOf": [ROW, CABLE]}
TOOLS = [
    {"name": "lane_observe", "description": "Read local camera connection status only.",
     "inputSchema": closed(context=CONTEXT, binding={"type": "object"},
                           sources={"type": "array", "items": {"type": "object"}}),
     "outputSchema": OUTPUT_SCHEMA},
    {"name": "request_preview", "description": "Ask the local operator to preview or disconnect.",
     "inputSchema": closed(context=CONTEXT, request_id=TEXT, action=ACTION)},
]


def exact(value, keys):
    if set(object_value(value, "object")) != set(keys):
        raise InvalidInput("unexpected fields")


def check_action(action):
    if set(action) == set(ROW["required"]):
        if type(action["revision"]) is not int or action["revision"] < 0:
            raise InvalidInput("invalid revision")
        return
    exact(action, CABLE["required"])
    if not isinstance(action["refs"], list):
        raise InvalidInput("expected refs")
    for ref in action["refs"]:
        exact(ref, REF["required"])
        for k, value in ref.items():
            string(value, k)
    for k in ("subject_key", "source_event_id", "patch_id", "cable_id"):
        string(action[k], k)


class Worker:
    def __init__(self, preview):
        self.preview = preview
        self.context = None

    def call(self, name, args):
        context = args.get("context")
        exact(context, CONTEXT["required"])
        for k, value in context.items():
            string(value, k)
        if self.context is not None and self.context != context:
            raise InvalidInput("wrong worker incarnation")
        if name == "lane_observe":
            exact(args, ("context", "binding", "sources"))
            if args["binding"] != {"sources": []} or args["sources"] != []:
                raise InvalidInput("camera has no sources")
            self.context = context
            return self.preview.observe()
        if name == "request_preview":
            try:
                exact(args, ("context", "request_id", "action"))
                if not string(args["request_id"], "request_id").strip():
                    raise InvalidInput("empty request")
                action = object_value(args["action"], "action")
                check_action(action)
                if action["action_id"] not in OP["enum"]:
                    raise InvalidInput("unknown action")
            except InvalidInput:
                return {"status": "failed_before_effect", "result": {"reason": "invalid_request"},
                        "output": self.preview.observe()}
            self.context = context
            return self.preview.ask(action["action_id"], revision=action.get("revision"))
        raise InvalidInput("unknown tool")

    def dispatch(self, method, params):
        if method == "initialize":
            return {"protocolVersion": "2025-06-18", "capabilities": {"tools": {}},
                    "serverInfo": {"name": "camera", "version": "0.1.0"}}
        if method == "tools/list":
            return {"tools": TOOLS}
        if method == "ping":
            return {}
        if method == "tools/call":
            body = self.call(params.get("name"), object_value(params.get("arguments"), "arguments"))
            return {"content": [{"type": "text", "text": "Camera connection"}],
                    "structuredContent": body, "isError": False}
        raise InvalidInput("unknown method")


def serve(worker):
    for line in sys.stdin.buffer:
        key = None
        try:
            req = object_value(decode_json(line.decode("utf-8")), "request")
            validate_json(req)
            if "id" not in req or "method" not in req:
                continue
            key = reply_id(req["id"])
            result = worker.dispatch(req["method"], object_value(req.get("params", {}), "params"))
        except (ValueError, RecursionError):
            result = {"isError": True, "content": [{"type": "text", "text": "Invalid camera request."}]}
        print(encode_output({"jsonrpc": "2.0", "id": key, "result": result}), flush=True)


if __name__ == "__main__":
    parser = argparse.ArgumentParser()
    parser.add_argument("--port", type=int, default=19473)
    parser.add_argument("--webhook-key", type=Path)
    parser.add_argument("--masc-port", type=int)
    options = parser.parse_args()
    if (options.webhook_key is None) != (options.masc_port is None):
        parser.error("--webhook-key and --masc-port must be passed together")
    target = changes.ConnectionPort(options.webhook_key, options.masc_port) if options.webhook_key else None
    http = listen(options.port)
    try:
        if target:
            changes.start(http.preview, target)
        serve(Worker(http.preview))
    finally:
        http.preview.close()
        http.shutdown()
        http.server_close()
