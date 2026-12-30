"""UC Berkeley RDI AgentBeats A2A / MCP Purple Agent adapter for MASC Keepers.

Exposes the AgentBeats A2A Agent Card (`GET /.well-known/agent.json`) and JSON-RPC 2.0
task handler (`POST /` for `tasks/send` and `message/send`) backed by an isolated MASC Keeper.
"""

from __future__ import annotations

import argparse
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
import json
import threading
import time
import uuid
from typing import Any

from scripts.bench.core.masc_session import IsolatedMascServer, git_head_sha


def build_agent_card(*, name: str, url: str, arm: str) -> dict[str, Any]:
    return {
        "name": name,
        "description": f"MASC (Multi-Agent Shared Context) Keeper Purple Agent running arm={arm}",
        "url": url,
        "version": (git_head_sha() or "dev")[:12],
        "protocolVersion": "0.2.5",
        "capabilities": {"streaming": False, "pushNotifications": False, "stateTransitionHistory": True},
        "defaultInputModes": ["text/plain"],
        "defaultOutputModes": ["text/plain"],
        "skills": [
            {
                "id": "masc-keeper-general",
                "name": "MASC Keeper General & Tool Execution",
                "description": "Autonomous multi-turn problem solving via MASC Keeper harness.",
                "tags": ["masc", "agent", "mcp", "multi-agent"],
            }
        ],
    }


def extract_a2a_text(params: dict[str, Any]) -> str:
    message = params.get("message") or {}
    parts = message.get("parts") or []
    texts = []
    for part in parts:
        if isinstance(part, dict) and part.get("kind") in (None, "text") and isinstance(part.get("text"), str):
            texts.append(part["text"])
        elif isinstance(part, dict) and part.get("type") == "text" and isinstance(part.get("text"), str):
            texts.append(part["text"])
    return "\n".join(texts).strip()


class AgentBeatsPurpleServer:
    def __init__(self, *, arm: str, port: int = 0, timeout_sec: float = 300.0, server: IsolatedMascServer | None = None) -> None:
        self.arm = arm
        self.port = port
        self.timeout_sec = timeout_sec
        self._owns_server = server is None
        self._server = server
        self._httpd: ThreadingHTTPServer | None = None
        self._thread: threading.Thread | None = None

    @property
    def url(self) -> str:
        return f"http://127.0.0.1:{self.port}"

    def handle_a2a_rpc(self, msg: dict[str, Any]) -> dict[str, Any]:
        assert self._server is not None
        req_id = msg.get("id")
        method = str(msg.get("method") or "")
        params = msg.get("params") or {}
        if method not in ("tasks/send", "message/send"):
            return {
                "jsonrpc": "2.0",
                "id": req_id,
                "error": {"code": -32601, "message": f"Unsupported A2A method: {method}"},
            }
        task_id = str(params.get("id") or f"task-{uuid.uuid4().hex[:10]}")
        prompt = extract_a2a_text(params)
        keeper_name = f"ab-{uuid.uuid4().hex[:10]}"
        try:
            self._server.create_keeper(
                name=keeper_name,
                arm=self.arm,
                instructions="You are a MASC Keeper Purple Agent being evaluated by an AgentBeats Green Agent.",
                network_mode="none",
                disable_native_tools=True,
                disable_web_tools=True,
            )
            turn = self._server.send_and_wait(
                keeper_name=keeper_name,
                message=prompt,
                timeout_sec=self.timeout_sec,
            )
            state = "completed" if turn.status == "ok" else "failed"
            return {
                "jsonrpc": "2.0",
                "id": req_id,
                "result": {
                    "id": task_id,
                    "status": {
                        "state": state,
                        "message": {
                            "role": "agent",
                            "parts": [{"kind": "text", "text": turn.reply_text}],
                        },
                    },
                    "metadata": {
                        "masc_arm": self.arm,
                        "operation_id": turn.operation_id,
                        "duration_ms": turn.duration_ms,
                        "input_tokens": turn.input_tokens,
                        "output_tokens": turn.output_tokens,
                        "cost_usd": turn.cost_usd,
                    },
                },
            }
        finally:
            self._server.shutdown_keeper(keeper_name)

    def start(self) -> "AgentBeatsPurpleServer":
        if self._server is None:
            self._server = IsolatedMascServer(models=[self.arm]).start()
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
                if self.path in ("/.well-known/agent.json", "/.well-known/agent-card.json"):
                    self._write_json(200, build_agent_card(name="MASC Keeper Purple Agent", url=outer.url, arm=outer.arm))
                elif self.path == "/health":
                    self._write_json(200, {"ok": True, "arm": outer.arm})
                else:
                    self._write_json(404, {"error": "not found"})

            def do_POST(self) -> None:  # noqa: N802
                length = int(self.headers.get("Content-Length", "0"))
                raw = self.rfile.read(length) if length > 0 else b"{}"
                msg = json.loads(raw.decode("utf-8"))
                self._write_json(200, outer.handle_a2a_rpc(msg))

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
    parser.add_argument("--arm", required=True)
    parser.add_argument("--port", type=int, default=18090)
    args = parser.parse_args()
    srv = AgentBeatsPurpleServer(arm=args.arm, port=args.port).start()
    print(f"AgentBeats Purple Agent listening at {srv.url} (arm={args.arm})", flush=True)
    try:
        while True:
            time.sleep(1.0)
    except KeyboardInterrupt:
        pass
    finally:
        srv.stop()


if __name__ == "__main__":
    main()
