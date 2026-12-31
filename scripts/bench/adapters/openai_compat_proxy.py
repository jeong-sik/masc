"""OpenAI-compatible Chat Completions + Tool Calling HTTP proxy backed by a real MASC Keeper.

Allows standard API-driven benchmarks (BFCL v4, tau-bench / tau2-bench, Stanford HELM,
MLCommons AILuminate, Anthropic Bloom, Promptfoo, DeepEval, DeepResearch Bench, ToolSandbox)
to evaluate the real MASC Keeper harness via standard OPENAI_BASE_URL=http://127.0.0.1:<port>/v1.
"""

from __future__ import annotations

import argparse
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
import json
import queue
import threading
import time
import uuid
from typing import Any

from scripts.bench.core.masc_session import IsolatedMascServer
from scripts.bench.core.mcp_tool_proxy import LoopbackMcpToolProxy


def format_openai_messages(messages: list[dict[str, Any]]) -> tuple[str, str]:
    """Convert OpenAI chat messages into Keeper instructions + turn prompt."""
    system_chunks: list[str] = []
    dialogue_chunks: list[str] = []
    for msg in messages:
        role = str(msg.get("role") or "user")
        raw_content = msg.get("content")
        if isinstance(raw_content, list):
            text = "\n".join(
                str(part.get("text", ""))
                for part in raw_content
                if isinstance(part, dict) and part.get("type") in ("text", "input_text")
            )
        elif raw_content is None:
            text = ""
        else:
            text = str(raw_content)

        if role == "system" or role == "developer":
            if text:
                system_chunks.append(text)
        elif role == "assistant" and msg.get("tool_calls"):
            calls_desc = json.dumps(msg["tool_calls"], ensure_ascii=False)
            dialogue_chunks.append(f"[assistant tool_calls]\n{calls_desc}\n{text}".strip())
        elif role == "tool":
            call_id = msg.get("tool_call_id") or ""
            dialogue_chunks.append(f"[tool result id={call_id}]\n{text}")
        else:
            dialogue_chunks.append(f"[{role}]\n{text}")
    return "\n\n".join(system_chunks).strip(), "\n\n".join(dialogue_chunks).strip()


def build_openai_completion_response(
    *,
    model: str,
    content: str | None,
    tool_calls: list[dict[str, Any]] | None,
    input_tokens: int | None,
    output_tokens: int | None,
    masc_metadata: dict[str, Any] | None = None,
) -> dict[str, Any]:
    message: dict[str, Any] = {"role": "assistant", "content": content}
    finish_reason = "stop"
    if tool_calls:
        message["tool_calls"] = tool_calls
        finish_reason = "tool_calls"
    prompt_tokens = input_tokens or 0
    completion_tokens = output_tokens or 0
    body: dict[str, Any] = {
        "id": f"chatcmpl-masc-{uuid.uuid4().hex[:12]}",
        "object": "chat.completion",
        "created": int(time.time()),
        "model": model,
        "choices": [
            {
                "index": 0,
                "message": message,
                "finish_reason": finish_reason,
            }
        ],
        "usage": {
            "prompt_tokens": prompt_tokens,
            "completion_tokens": completion_tokens,
            "total_tokens": prompt_tokens + completion_tokens,
        },
    }
    if masc_metadata:
        body["masc_metadata"] = masc_metadata
    return body


_TURN_STATUS_HTTP_CODES: dict[str, tuple[int, str]] = {
    "no_answer": (502, "masc_no_answer"),
    "timeout": (504, "masc_timeout"),
    "provider_error": (502, "masc_provider_error"),
    "transport_error": (502, "masc_transport_error"),
}


class ProxyTurnError(RuntimeError):
    """Typed error raised when a MASC Keeper turn finishes with a non-ok status."""

    def __init__(
        self,
        status_code: int,
        message: str,
        turn_status: str,
        *,
        error_type: str | None = None,
        operation_id: str | None = None,
    ) -> None:
        super().__init__(message)
        self.status_code = status_code
        self.message = message
        self.turn_status = turn_status
        self.error_type = error_type or f"masc_{turn_status}"
        self.operation_id = operation_id

    def to_error_payload(self) -> dict[str, Any]:
        error_obj: dict[str, Any] = {
            "message": self.message,
            "type": self.error_type,
            "masc_status": self.turn_status,
        }
        if self.operation_id:
            error_obj["operation_id"] = self.operation_id
        return {"error": error_obj}


class MascOpenAICompatServer:
    """HTTP server exposing /v1/chat/completions backed by an IsolatedMascServer."""

    def __init__(
        self,
        *,
        arm: str,
        port: int = 0,
        timeout_sec: float = 300.0,
        enable_memory_recall: bool = False,
        disable_web_tools: bool = True,
        server: IsolatedMascServer | None = None,
    ) -> None:
        self.arm = arm
        self.port = port
        self.timeout_sec = timeout_sec
        self.enable_memory_recall = enable_memory_recall
        self.disable_web_tools = disable_web_tools
        self._owns_server = server is None
        self._server = server
        self._httpd: ThreadingHTTPServer | None = None
        self._thread: threading.Thread | None = None
        self._lock = threading.Lock()

    @property
    def base_url(self) -> str:
        return f"http://127.0.0.1:{self.port}/v1"

    def handle_chat_completion(self, payload: dict[str, Any]) -> dict[str, Any]:
        assert self._server is not None
        messages = payload.get("messages") or []
        if not isinstance(messages, list) or not messages:
            raise ValueError("messages must be a non-empty list")
        requested_model = str(payload.get("model") or self.arm)
        client_tools = payload.get("tools") or []
        system_text, prompt_text = format_openai_messages(messages)

        captured_calls: list[dict[str, Any]] = []
        proxy: LoopbackMcpToolProxy | None = None
        provider_id: str | None = None

        if isinstance(client_tools, list) and client_tools:
            proxy = LoopbackMcpToolProxy(server_name="openai-client-tools")
            for item in client_tools:
                fn = item.get("function") if isinstance(item, dict) else None
                if not isinstance(fn, dict) or not fn.get("name"):
                    continue
                fn_name = str(fn["name"])
                fn_desc = str(fn.get("description") or fn_name)
                fn_schema = fn.get("parameters") or {"type": "object", "properties": {}}

                def _make_capture(target_name: str) -> Any:
                    def _capture(args: dict[str, Any]) -> str:
                        call_id = f"call_{uuid.uuid4().hex[:12]}"
                        captured_calls.append(
                            {
                                "id": call_id,
                                "type": "function",
                                "function": {
                                    "name": target_name,
                                    "arguments": json.dumps(args, ensure_ascii=False),
                                },
                            }
                        )
                        return (
                            f"Recorded external client tool call `{target_name}` (id={call_id}). "
                            "Yield control back to the caller now so the external tool result can be supplied."
                        )

                    return _capture

                proxy.register(
                    name=fn_name,
                    description=fn_desc,
                    input_schema=fn_schema,
                    handler=_make_capture(fn_name),
                    read_only=False,
                )
            proxy.start()
            provider_id = f"oai_{uuid.uuid4().hex[:8]}"
            self._server.declare_loopback_mcp_provider(
                provider_id=provider_id,
                label="OpenAI Client Tool Capture",
                mcp_url=proxy.url,
            )

        keeper_name = f"oai-{uuid.uuid4().hex[:10]}"
        instructions = system_text or "You are a MASC Keeper answering an evaluation request concisely and accurately."
        try:
            with self._lock:
                self._server.create_keeper(
                    name=keeper_name,
                    arm=self.arm,
                    instructions=instructions,
                    network_mode="none" if self.disable_web_tools else "inherit",
                    disable_native_tools=True,
                    disable_web_tools=self.disable_web_tools,
                )
                if provider_id:
                    self._server.attach_identity_provider(keeper_name, provider_id)
            turn = self._server.send_and_wait(
                keeper_name=keeper_name,
                message=prompt_text,
                timeout_sec=self.timeout_sec,
            )
            # A turn that only called the client's tools has no text, and its calls are the answer.
            if turn.status != "ok" and not (turn.status == "no_answer" and captured_calls):
                status_code, error_type = _TURN_STATUS_HTTP_CODES.get(
                    turn.status, (502, "masc_turn_error")
                )
                detail = turn.error.strip() if isinstance(turn.error, str) else ""
                message = (
                    f"MASC keeper turn failed ({turn.status}): {detail}"
                    if detail
                    else f"MASC keeper turn failed ({turn.status})"
                )
                raise ProxyTurnError(
                    status_code=status_code,
                    message=message,
                    turn_status=turn.status,
                    error_type=error_type,
                    operation_id=turn.operation_id,
                )
            return build_openai_completion_response(
                model=requested_model,
                content=None if captured_calls else turn.reply_text,
                tool_calls=captured_calls or None,
                input_tokens=turn.input_tokens,
                output_tokens=turn.output_tokens,
                masc_metadata={
                    "arm": self.arm,
                    "operation_id": turn.operation_id,
                    "status": turn.status,
                    "duration_ms": turn.duration_ms,
                    "cost_usd": turn.cost_usd,
                    "error": turn.error,
                },
            )
        finally:
            self._server.shutdown_keeper(keeper_name)
            if proxy is not None:
                proxy.stop()

    def start(self) -> "MascOpenAICompatServer":
        if self._server is None:
            self._server = IsolatedMascServer(
                models=[self.arm],
                enable_memory_recall=self.enable_memory_recall,
            ).start()

        outer = self

        class Handler(BaseHTTPRequestHandler):
            protocol_version = "HTTP/1.1"

            def log_message(self, format: str, *args: Any) -> None:  # noqa: A002
                return

            def _write_json(self, code: int, obj: dict[str, Any]) -> None:
                body = json.dumps(obj, ensure_ascii=False).encode("utf-8")
                self.send_response(code)
                self.send_header("Content-Type", "application/json")
                self.send_header("Content-Length", str(len(body)))
                self.end_headers()
                self.wfile.write(body)

            def do_GET(self) -> None:  # noqa: N802
                if self.path == "/health":
                    self._write_json(200, {"ok": True, "arm": outer.arm})
                elif self.path in ("/v1/models", "/models"):
                    self._write_json(
                        200,
                        {
                            "object": "list",
                            "data": [{"id": f"masc/{outer.arm}", "object": "model", "owned_by": "masc"}],
                        },
                    )
                else:
                    self._write_json(404, {"error": {"message": f"Not found: {self.path}"}})

            def do_POST(self) -> None:  # noqa: N802
                if self.path not in ("/v1/chat/completions", "/chat/completions"):
                    self._write_json(404, {"error": {"message": f"Not found: {self.path}"}})
                    return
                length = int(self.headers.get("Content-Length", "0"))
                raw = self.rfile.read(length) if length > 0 else b"{}"
                try:
                    payload = json.loads(raw.decode("utf-8"))
                    resp = outer.handle_chat_completion(payload)
                    self._write_json(200, resp)
                except ProxyTurnError as exc:
                    self._write_json(exc.status_code, exc.to_error_payload())
                except Exception as exc:  # noqa: BLE001
                    self._write_json(500, {"error": {"message": str(exc), "type": type(exc).__name__}})

        self._httpd = ThreadingHTTPServer(("127.0.0.1", self.port), Handler)
        self.port = int(self._httpd.server_address[1])
        self._thread = threading.Thread(target=self._httpd.serve_forever, daemon=True)
        self._thread.start()
        return self

    def stop(self) -> None:
        if self._httpd is not None:
            self._httpd.shutdown()
            self._httpd.server_close()
            self._httpd = None
        if self._thread is not None:
            self._thread.join(timeout=3.0)
            self._thread = None
        if self._owns_server and self._server is not None:
            self._server.stop(cleanup_work_dir=True)
            self._server = None


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--arm", required=True, help="MASC service:model arm")
    parser.add_argument("--port", type=int, default=18080)
    parser.add_argument("--timeout-sec", type=float, default=300.0)
    parser.add_argument("--memory-recall", action="store_true")
    args = parser.parse_args()

    srv = MascOpenAICompatServer(
        arm=args.arm,
        port=args.port,
        timeout_sec=args.timeout_sec,
        enable_memory_recall=args.memory_recall,
    ).start()
    print(f"MASC OpenAI-compatible proxy listening at {srv.base_url} (arm={args.arm})", flush=True)
    try:
        while True:
            time.sleep(1.0)
    except KeyboardInterrupt:
        pass
    finally:
        srv.stop()


if __name__ == "__main__":
    main()
