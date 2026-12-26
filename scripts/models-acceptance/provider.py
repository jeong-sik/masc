"""A stand-in for every model service that is called over HTTP.

One server answers in the shape of the OpenAI chat API, on a plain port and,
when a certificate is given, on 443 for the real host names. Which account a
call is for is read from its key, and what the account does (answers, asks to
come back later, refuses the key) is set per key. Every call is kept, so a
task can be judged by what really went out.
"""

from __future__ import annotations

import json
import ssl
import threading
import time
from collections.abc import Mapping
from dataclasses import dataclass, field
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path
from typing import Literal

CHALLENGE_TOOL = "runtime_readiness_challenge"
MODELS = {
    "glm": ("glm-5.4", "glm-5.3-flash", "glm-5.3"),
    "kimi": ("kimi-for-coding", "k3.1-pro", "k3"),
    "openrouter": ("deepseek/deepseek-v4-flash", "deepseek/deepseek-v4-pro"),
    "own": ("Inkling-2-Mini", "Inkling-2-Base"),
}
Says = Literal["answers", "busy", "refused"]
Asked = Literal["models", "usage", "check", "job", "turn", "other"]


@dataclass(frozen=True, slots=True)
class Key:
    label: str
    family: str
    says: Says = "answers"
    retry_after_s: int = 0


@dataclass(frozen=True, slots=True)
class Call:
    at: float
    asked: Asked
    host: str
    path: str
    key: str
    says: str
    status: int
    model: str | None = None
    sent: Mapping[str, object] = field(default_factory=dict)

    def line(self) -> str:
        sent = " ".join(f"{name}={value}" for name, value in self.sent.items())
        return f"{self.asked} {self.host}{self.path} key={self.key} -> {self.status} {self.model or ''} {sent}".strip()


# What of a request a task may ask about. The words of the prompt stay out.
REPORTED = ("reasoning_effort", "reasoning", "thinking", "enable_thinking", "temperature",
            "max_tokens", "max_completion_tokens", "stream")


class Provider:
    def __init__(self) -> None:
        self.keys: dict[str, Key] = {}
        self.calls: list[Call] = []
        self._lock = threading.Lock()
        self.port = 0

    def set_keys(self, keys: Mapping[str, Key]) -> None:
        with self._lock:
            self.keys = dict(keys)
            self.calls = []

    def add_key(self, value: str, key: Key) -> None:
        with self._lock:
            self.keys[value] = key

    def taken(self) -> tuple[Call, ...]:
        with self._lock:
            return tuple(self.calls)

    def _keep(self, call: Call) -> None:
        with self._lock:
            self.calls.append(call)

    def _key(self, handler: BaseHTTPRequestHandler) -> Key | None:
        bearer = handler.headers.get("Authorization", "").removeprefix("Bearer ").strip()
        value = bearer or handler.headers.get("x-api-key", "")
        with self._lock:
            return self.keys.get(value)

    def serve(self, certificate: tuple[Path, Path] | None = None) -> None:
        plain = ThreadingHTTPServer(("127.0.0.1", 0), self._handler())
        self.port = plain.server_port
        threading.Thread(target=plain.serve_forever, daemon=True).start()
        if certificate is not None:
            secure = ThreadingHTTPServer(("127.0.0.1", 443), self._handler())
            context = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
            context.load_cert_chain(*map(str, certificate))
            secure.socket = context.wrap_socket(secure.socket, server_side=True)
            threading.Thread(target=secure.serve_forever, daemon=True).start()

    def _handler(self) -> type[BaseHTTPRequestHandler]:
        provider = self

        class Handler(BaseHTTPRequestHandler):
            protocol_version = "HTTP/1.1"

            def log_message(self, format: str, *args: object) -> None:
                pass

            def do_GET(self) -> None:
                provider.answer(self, None)

            def do_POST(self) -> None:
                size = int(self.headers.get("Content-Length") or 0)
                provider.answer(self, json.loads(self.rfile.read(size) or b"{}"))

        return Handler

    def answer(self, handler: BaseHTTPRequestHandler, body: dict[str, object] | None) -> None:
        host = (handler.headers.get("Host") or "").split(":")[0]
        path = handler.path.split("?")[0]
        key = self._key(handler)
        asked = kind_of(path, body)
        status, headers, payload = respond(key, path, asked, body)
        self._keep(Call(
            at=time.time(), asked=asked, host=host, path=path,
            key=key.label if key else "unknown", says=key.says if key else "refused",
            status=status, model=text(body, "model"),
            sent={name: body[name] for name in REPORTED if body and body.get(name) is not None}))
        handler.send_response(status)
        for name, value in headers.items():
            handler.send_header(name, value)
        handler.send_header("Content-Length", str(len(payload)))
        handler.end_headers()
        handler.wfile.write(payload)


def text(body: Mapping[str, object] | None, name: str) -> str | None:
    value = body.get(name) if body else None
    return value if isinstance(value, str) else None


def tool_names(body: Mapping[str, object]) -> list[str]:
    tools = body.get("tools")
    if not isinstance(tools, list):
        return []
    return [str(tool.get("function", {}).get("name")) for tool in tools if isinstance(tool, dict)]


def kind_of(path: str, body: Mapping[str, object] | None
            ) -> Asked:
    if path.endswith("/models"):
        return "models"
    if path.endswith(("/quota/limit", "/usages", "/v1/key", "/v1/credits")):
        return "usage"
    if body is not None and path.endswith("/chat/completions"):
        # A job wants its answer in a shape; the turn of a Keeper does not.
        return "check" if CHALLENGE_TOOL in tool_names(body) else "job" if body.get("response_format") else "turn"
    return "other"


def as_json(status: int, value: object, **headers: str) -> tuple[int, dict[str, str], bytes]:
    return status, {"Content-Type": "application/json", **headers}, json.dumps(value).encode()


def respond(key: Key | None, path: str, asked: str, body: dict[str, object] | None
            ) -> tuple[int, dict[str, str], bytes]:
    if key is None or key.says == "refused":
        return as_json(401, {"error": {"message": "Incorrect API key provided.",
                                       "type": "invalid_request_error", "code": "invalid_api_key"}})
    if asked == "models":
        return as_json(200, {"object": "list", "data": [
            {"id": name, "object": "model", "created": 0, "owned_by": "stand-in"}
            for name in MODELS[key.family]]})
    if asked == "usage":
        return as_json(200, usage(key, path))
    if asked == "other" or body is None:
        return as_json(404, {"error": {"message": f"nothing at {path}"}})
    if key.says == "busy":
        return as_json(429, {"error": {"message": "Rate limit reached for requests",
                                       "type": "rate_limit_error", "code": "rate_limit_exceeded"}},
                       **{"Retry-After": str(key.retry_after_s)})
    return completion(key, asked, body)


def usage(key: Key, path: str) -> object:
    now = int(time.time())
    spent = 100 if key.says == "busy" else 27
    if path.endswith("/quota/limit"):
        reset = now + (key.retry_after_s if key.says == "busy" else 3 * 3600)
        return {"code": 200, "msg": "ok", "success": True, "data": {"limits": [
            {"type": "TOKENS_LIMIT", "unit": 3, "number": 5, "percentage": spent,
             "nextResetTime": reset * 1000}]}}
    if path.endswith("/usages"):
        def stamp(seconds: int) -> str:
            return time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime(seconds))
        return {"usage": {"limit": "100", "used": "12", "resetTime": stamp(now + 5 * 86400)},
                "limits": [{"window": {"duration": 300, "timeUnit": "TIME_UNIT_MINUTE"},
                            "detail": {"limit": "100", "used": str(spent),
                                       "resetTime": stamp(now + 2 * 3600)}}]}
    if path.endswith("/credits"):
        return {"data": {"total_credits": 50.0, "total_usage": 12.5}}
    return {"data": {"label": key.label, "limit": 20.0, "limit_remaining": 14.0, "usage": 6.0}}


def completion(key: Key, asked: str, body: dict[str, object]) -> tuple[int, dict[str, str], bytes]:
    messages = body.get("messages")
    results = [message for message in messages if isinstance(message, dict)
               and message.get("role") == "tool"] if isinstance(messages, list) else []
    if asked == "check" and not results:
        message: dict[str, object] = {"role": "assistant", "content": None, "tool_calls": [{
            "id": "stand-in-call", "type": "function",
            "function": {"name": CHALLENGE_TOOL, "arguments": "{}"}}]}
        finish = "tool_calls"
    else:
        said = results[-1].get("content") if asked == "check" else f"stand-in answer from {key.label}"
        if isinstance(said, list):
            said = "".join(part.get("text", "") for part in said if isinstance(part, dict))
        message, finish = {"role": "assistant", "content": said}, "stop"
    head = {"id": f"stand-in-{time.monotonic_ns()}", "created": int(time.time()),
            "model": body.get("model")}
    counts = {"prompt_tokens": 12, "completion_tokens": 3, "total_tokens": 15}
    if not body.get("stream"):
        return as_json(200, {**head, "object": "chat.completion", "usage": counts, "choices": [
            {"index": 0, "message": message, "finish_reason": finish}]})
    delta = dict(message)
    calls = delta.get("tool_calls")
    if isinstance(calls, list):
        delta["tool_calls"] = [dict(call, index=index) for index, call in enumerate(calls)]
    chunks = [{**head, "object": "chat.completion.chunk",
               "choices": [{"index": 0, "delta": delta, "finish_reason": None}]},
              {**head, "object": "chat.completion.chunk", "usage": counts,
               "choices": [{"index": 0, "delta": {}, "finish_reason": finish}]}]
    events = "".join(f"data: {json.dumps(chunk)}\n\n" for chunk in chunks) + "data: [DONE]\n\n"
    return 200, {"Content-Type": "text/event-stream"}, events.encode()
