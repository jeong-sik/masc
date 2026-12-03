"""Operator-installed MCP worker for one existing Music Studio library."""
import argparse
from contextlib import closing
import hashlib
import json
from pathlib import Path
import subprocess
import sys
import time
import tomllib

sys.dont_write_bytecode = True
HERE = Path(__file__).resolve().parent
if not (HERE / "protocol.py").exists():
    sys.path.insert(0, str(HERE.parent))
from protocol import InvalidInput, OUTPUT_SCHEMA, decode_json, encode_output, object_value, reply_id, validate_json

TEXT = {"type": "string", "minLength": 1}
OFFSET = {"type": "integer", "minimum": 0, "maximum": 9007199254740991}


def closed(fields, required=None):
    return {"type": "object", "properties": fields, "required": list(fields) if required is None else required,
            "additionalProperties": False}


def action(kind, fields, *, optional=()):
    values = {"kind": {"type": "string", "const": kind}, **fields}
    return closed(values, [key for key in values if key not in optional])


ACTIONS = {
    "list": action("list", {"offset": OFFSET}, optional=("offset",)),
    "inspect": action("inspect", {"project_id": TEXT, "offset": OFFSET}, optional=("offset",)),
    "create": action("create", {"title": {"type": "string", "minLength": 1, "maxLength": 192}}),
    "edit_audio": action("edit_audio", {"project_id": TEXT, "revision": TEXT,
                                      "start_frame": OFFSET, "end_frame": OFFSET,
                                      "gain_db": {"type": "number"},
                                      "fade_in_frames": OFFSET, "fade_out_frames": OFFSET}),
    "add_note": action("add_note", {"project_id": TEXT, "part_id": TEXT, "revision": TEXT, "tick": OFFSET,
                                    "duration": {**OFFSET, "minimum": 1},
                                    "pitch": {"type": "integer", "minimum": 0, "maximum": 127},
                                    "velocity": {"type": "integer", "minimum": 1, "maximum": 127}}),
}
SOURCES = {"type": "array", "items": closed({}), "maxItems": 0}
OBSERVE = closed({"binding": closed({"sources": SOURCES}), "sources": SOURCES})
OPERATOR = closed({"action": {"type": "object", "oneOf": list(ACTIONS.values())}})
TOOLS = [{"name": "lane_observe", "description": "Read the number of projects available in this Music Studio library.",
          "inputSchema": OBSERVE, "outputSchema": OUTPUT_SCHEMA, "annotations": {"readOnlyHint": True}},
         {"name": "lane_operator", "description": "List or inspect projects, create a phrase, add a note, or trim and adjust a WAV clip at its expected revision.",
          "inputSchema": OPERATOR, "annotations": {"readOnlyHint": False, "destructiveHint": False, "idempotentHint": False}}]


def checked(obj, schema):
    obj = object_value(obj, "arguments")
    fields = schema["properties"]
    if set(obj) - fields.keys() or not set(schema["required"]) <= obj.keys():
        raise InvalidInput("Unexpected or missing Music Studio argument")
    for key, val in obj.items():
        f = fields[key]
        if f["type"] == "string" and (not isinstance(val, str) or not val.strip() or len(val) > f.get("maxLength", len(val))):
            raise InvalidInput(f"Invalid {key}")
        if f["type"] == "number" and type(val) not in (int, float):
            raise InvalidInput(f"Invalid {key}")
        if f["type"] == "integer" and (type(val) is not int or not f["minimum"] <= val <= f["maximum"]):
            raise InvalidInput(f"Invalid {key}")
    return obj


def output_row(lane, subject, title, fields):
    digest = hashlib.sha256(encode_output(fields).encode()).hexdigest()
    return {"rows": [{"id": digest, "kind": "value", "lane_id": lane, "title": title, "subject_id": subject,
                      "observed_at": time.time(), "clock": None, "actor": None,
                      "fields": fields, "evidence": [], "related_ids": []}], "coverage": []}


class Worker:
    def __init__(self, options, limit):
        self.command = [str(options.node), str(HERE / "studio-action.mjs"), str(options.companion), str(options.project_root)]
        self.process = None
        self.library = None
        self.limit = limit

    def close(self):
        process, self.process = self.process, None
        if process is not None:
            try:
                process.stdin.close()
            except BrokenPipeError:
                pass
            process.stdout.close()
            process.wait()

    def query(self, request):
        if self.process is None:
            self.process = subprocess.Popen(self.command, stdin=subprocess.PIPE, stdout=subprocess.PIPE)
        self.process.stdin.write((encode_output(request) + "\n").encode())
        self.process.stdin.flush()
        data = self.process.stdout.readline(self.limit + 1)
        if not data.endswith(b"\n"):
            raise OSError("Studio companion did not return a complete bounded reply")
        return object_value(decode_json(data.decode()), "Studio reply")

    def call(self, name, args):
        observe = name == "lane_observe"
        if not observe and name != "lane_operator":
            raise InvalidInput("Unknown Music Studio tool")
        try:
            checked(args, OBSERVE if observe else OPERATOR)
            if observe:
                if args["sources"] != [] or args["binding"] != {"sources": []}:
                    raise InvalidInput("Music Studio takes no external sources")
                request = {"kind": "count"}
            else:
                # The host admits lane_operator against the current incarnation
                # and an operator credential immediately before this call.
                request = object_value(args["action"], "action")
                kind = request.get("kind")
                if not isinstance(kind, str) or kind not in ACTIONS:
                    raise InvalidInput("Unknown Music Studio action")
                checked(request, ACTIONS[kind])
        except InvalidInput as error:
            if observe:
                raise
            return {"status": "failed_before_effect", "result": {"code": "invalid", "message": str(error)}}
        try:
            answer = self.query(request)
        except (OSError, ValueError, UnicodeError) as error:
            self.close()
            if observe:
                raise InvalidInput("Music Studio companion unavailable") from error
            status = "outcome_unknown" if request["kind"] in {"create", "add_note", "edit_audio"} else "failed_before_effect"
            return {"status": status, "result": {"code": "unavailable", "message": "Music Studio companion unavailable"}}
        if answer["status"] != "confirmed":
            if observe:
                raise InvalidInput("Music Studio library count is unavailable")
            return answer
        if not observe:
            return answer
        fields = answer["result"]
        if self.library is None or self.library["rows"][0]["fields"] != fields:
            self.library = output_row("music/library", "library", "Studio projects", fields)
        return self.library


def main():
    parser = argparse.ArgumentParser(description="Install Music Studio through the host installer to configure trusted paths.")
    for flag in ("node", "companion", "project-root"):
        parser.add_argument("--" + flag, type=Path, required=True)
    options = parser.parse_args()
    if not all(path.is_absolute() for path in vars(options).values()):
        parser.error("Music Studio requires absolute installation paths")
    manifest = tomllib.loads((HERE / "lane.toml").read_text())
    limit = manifest["resources"]["max_reply_bytes"]
    with closing(Worker(options, limit)) as worker:
        for line in sys.stdin.buffer:
            rpc_id = None
            try:
                msg = object_value(decode_json(line.decode()), "request")
                rpc_id = reply_id(msg.get("id"))
                if "id" not in msg or "method" not in msg:
                    continue
                if msg.get("jsonrpc") != "2.0":
                    raise InvalidInput("Expected JSON-RPC 2.0")
                method = msg["method"]
                if method == "initialize":
                    result = {"protocolVersion": "2025-06-18", "capabilities": {"tools": {}},
                              "serverInfo": {"name": "music-studio", "version": manifest["revision"]}}
                elif method == "ping":
                    result = {}
                elif method == "tools/list":
                    result = {"tools": TOOLS}
                elif method == "tools/call":
                    try:
                        params = object_value(msg.get("params"), "params")
                        args = object_value(params.get("arguments"), "arguments")
                        validate_json(args)
                        out = worker.call(params.get("name"), args)
                        result = {"content": [], "structuredContent": out, "isError": False}
                    except InvalidInput as error:
                        result = {"isError": True, "content": [{"type": "text", "text": str(error)}]}
                else:
                    print(encode_output({"jsonrpc": "2.0", "id": rpc_id, "error": {"code": -32601, "message": "Method not found"}}), flush=True)
                    continue
                response = {"jsonrpc": "2.0", "id": rpc_id, "result": result}
            except (json.JSONDecodeError, UnicodeDecodeError):
                response = {"jsonrpc": "2.0", "id": None, "error": {"code": -32700, "message": "Parse error"}}
            except InvalidInput as error:
                response = {"jsonrpc": "2.0", "id": rpc_id, "error": {"code": -32602, "message": str(error)}}
            encoded = encode_output(response)
            if len(encoded.encode()) + 1 > limit:
                encoded = encode_output({"jsonrpc": "2.0", "id": rpc_id, "error": {"code": -32603, "message": "Music Studio reply exceeds frame size"}})
                if len(encoded.encode()) + 1 > limit:
                    raise RuntimeError("MCP request ID cannot fit its reply")
            print(encoded, flush=True)


if __name__ == "__main__":
    main()
