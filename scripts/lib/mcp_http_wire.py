"""MASC harness readers for a UTF-8 event stream and an MCP HTTP response."""

import argparse
import codecs
import io
import json
import sys
from pathlib import Path


def sse_data(stream, *, require_complete=False):
    """Yield complete SSE data blocks promptly, even across split UTF-8 or CRLF."""
    if isinstance(stream, bytes):
        stream = io.BytesIO(stream)
    decoder = codecs.getincrementaldecoder("utf-8-sig")(errors="replace")
    partial = []
    data = []
    after_cr = False
    while True:
        chunk = stream.read1(8192)
        text = decoder.decode(chunk, final=not chunk)
        if text:
            if after_cr and text.startswith("\n"):
                text = text[1:]
            after_cr = text.endswith("\r")
            lines = text.replace("\r\n", "\n").replace("\r", "\n").split("\n")
            tail = lines.pop()
            if lines and partial:
                partial.append(lines[0])
                lines[0] = "".join(partial)
                partial.clear()
            if tail:
                partial.append(tail)
            for field in lines:
                if field == "":
                    if data:
                        yield "\n".join(data)
                    data = []
                else:
                    name, _, value = field.partition(":")
                    if name == "data":
                        data.append(value.removeprefix(" "))
        if not chunk:
            if require_complete and (data or partial):
                raise ValueError("stream ended in the middle of an SSE frame")
            return


class AmbiguousEnvelope(dict):
    """JSON object with repeated JSON-RPC control fields."""


def rpc_object(fields):
    obj = dict(fields)
    if len(obj) < len(fields):
        names = [name for name, _ in fields]
        if any(names.count(name) > 1 for name in ("jsonrpc", "id", "method", "params", "result", "error")):
            return AmbiguousEnvelope(obj)
    return obj


def response_for(stream, headers, request_id):
    """Read the matching response. The body may also carry MCP notifications."""
    def matches(value):
        return (type(value) is dict and value.get("jsonrpc") == "2.0"
                and "id" in value and type(value["id"]) is type(request_id) and value["id"] == request_id
                and (("result" in value) != ("error" in value)) and "method" not in value)

    types = [value for name, value in headers if name.lower() == "content-type"]
    if len(types) != 1:
        raise ValueError("MCP response requires one Content-Type header")
    media_type = types[0].partition(";")[0].strip().lower()
    if isinstance(stream, bytes):
        stream = io.BytesIO(stream)
    if media_type == "application/json":
        value = json.load(stream, object_pairs_hook=rpc_object)
        if matches(value):
            return value
    elif media_type == "text/event-stream":
        reply = None
        for data in sse_data(stream):
            try:
                value = json.loads(data, object_pairs_hook=rpc_object)
            except json.JSONDecodeError:
                continue
            if matches(value):
                if reply is not None:
                    raise ValueError(f"multiple MCP responses for request {request_id!r}")
                reply = value
        if reply is not None:
            return reply
    else:
        raise ValueError(f"unexpected MCP response media type {media_type!r}")
    raise ValueError(f"MCP response for request {request_id!r} was missing")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("request_id", type=json.loads)
    parser.add_argument("--headers", type=Path, required=True, help="curl response header dump")
    args = parser.parse_args()
    headers = []
    for line in args.headers.read_bytes().decode("latin-1").splitlines():
        if line.startswith("HTTP/"):
            headers.clear()
        name, separator, value = line.partition(":")
        if separator:
            headers.append((name, value))
    try:
        result = response_for(sys.stdin.buffer, headers, args.request_id)
    except ValueError as error:
        parser.exit(1, f"{error}\n")
    print(json.dumps(result, ensure_ascii=False))


if __name__ == "__main__":
    main()
