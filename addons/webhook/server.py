"""Webhook Lane ports. The host owns keys, authenticated intake and HTTP.

A direct MCP send has no host connection grant and reports failed_before_effect.
The worker never turns arbitrary arguments into a destination or a credential.
"""
from __future__ import annotations

import json
from pathlib import Path
import sys

# A standalone installation copies protocol.py beside this file. Repository
# execution finds the same shared module one directory above it.
sys.path.append(str(Path(__file__).resolve().parent.parent))
from protocol import (InvalidInput, OUTPUT_SCHEMA, decode_json, encode_output,
                      object_value, reply_id, string, validate_json)

TEXT = {"type": "string", "minLength": 1}
CONTEXT = {"type": "object", "additionalProperties": False,
           "required": ["instance_id", "incarnation"],
           "properties": {"instance_id": TEXT, "incarnation": TEXT}}
OBSERVE = {"type": "object", "additionalProperties": False,
           "required": ["context", "binding", "sources"],
           "properties": {"context": CONTEXT, "binding": {"type": "object"},
                          "sources": {"type": "array", "items": {"type": "object"}}}}
ACTION = {"type": "object", "additionalProperties": False,
          "required": ["context", "request_id", "action"],
          "properties": {"context": CONTEXT, "request_id": TEXT,
                         "action": {"type": "object", "properties": {}, "additionalProperties": False}}}


def exact(value, names, label):
    value = object_value(value, label)
    if set(value) != set(names):
        raise InvalidInput(f"{label} has missing or unexpected fields")
    return value


def context(value):
    value = exact(value, ("instance_id", "incarnation"), "context")
    for name in ("instance_id", "incarnation"):
        string(value[name], f"context.{name}")


def result(value):
    return {"content": [{"type": "text", "text": encode_output(value)}],
            "structuredContent": value, "isError": False}


def call(name, arguments):
    arguments = object_value(arguments, "arguments")
    validate_json(arguments)
    if name == "lane_observe":
        arguments = exact(arguments, ("context", "binding", "sources"), "observation")
        context(arguments["context"])
        binding = exact(arguments["binding"], ("sources",), "binding")
        if binding["sources"] != [] or arguments["sources"] != []:
            raise InvalidInput("Webhook input must enter the authenticated host endpoint")
        return result({"rows": [], "coverage": [{
            "source_id": "webhook/host", "incarnation": arguments["context"]["incarnation"],
            "cursor": None, "complete": False,
            "detail": "Authenticated input and delivery evidence are retained by the host; this worker has no ingress history"}]})
    if name == "send":
        arguments = exact(arguments, ("context", "request_id", "action"), "send")
        context(arguments["context"])
        request_id = string(arguments["request_id"], "request_id")
        object_value(arguments["action"], "action")
        return result({"status": "failed_before_effect",
                       "result": {"request_id": request_id,
                                  "reason": "No host webhook connection grant: use a cable targeting this installation's bound send port"},
                       "output": {"rows": [], "coverage": []}})
    raise InvalidInput("Unknown tool")


def handle(request):
    request = object_value(request, "request")
    request_id = reply_id(request.get("id"))
    if request.get("jsonrpc") != "2.0":
        raise InvalidInput("Expected JSON-RPC 2.0")
    if "id" not in request:
        return None
    method = request.get("method")
    params = object_value(request.get("params", {}), "params")
    if method == "initialize":
        value = {"protocolVersion": "2025-06-18", "capabilities": {"tools": {}},
                 "serverInfo": {"name": "masc-webhook", "version": "0.1.0"}}
    elif method == "ping":
        value = {}
    elif method == "tools/list":
        value = {"tools": [
            {"name": "lane_observe", "description": "Report host-owned webhook observation coverage",
             "inputSchema": OBSERVE, "outputSchema": OUTPUT_SCHEMA},
            {"name": "send", "description": "Host-bound webhook port; direct worker calls fail before effect",
             "inputSchema": ACTION}]}
    elif method == "tools/call":
        value = call(params.get("name"), params.get("arguments"))
    else:
        return {"jsonrpc": "2.0", "id": request_id,
                "error": {"code": -32601, "message": "Method not found"}}
    return {"jsonrpc": "2.0", "id": request_id, "result": value}


def serve():
    for line in sys.stdin.buffer:
        request_id = None
        try:
            request = object_value(decode_json(line.decode("utf-8")), "request")
            request_id = reply_id(request.get("id"))
            response = handle(request)
        except (json.JSONDecodeError, UnicodeDecodeError):
            response = {"jsonrpc": "2.0", "id": None,
                        "error": {"code": -32700, "message": "Parse error"}}
        except (InvalidInput, RecursionError) as error:
            response = {"jsonrpc": "2.0", "id": request_id,
                        "error": {"code": -32602, "message": str(error)}}
        if response is not None:
            print(encode_output(response), flush=True)


if __name__ == "__main__":
    serve()
