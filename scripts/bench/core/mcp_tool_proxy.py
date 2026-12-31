"""Loopback Streamable-HTTP MCP server (2025-11-25) bridging Python tools or stdio MCP servers to MASC Keepers."""

from __future__ import annotations

from collections import deque
from dataclasses import dataclass, field
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
import json
import os
import queue
import socket
import subprocess
import threading
import time
from typing import Any, Callable
import urllib.request
import uuid


PROTOCOL_VERSION = "2025-11-25"


@dataclass
class ToolSpec:
    name: str
    description: str
    input_schema: dict[str, Any]
    handler: Callable[[dict[str, Any]], Any]
    read_only: bool = False


@dataclass
class ToolCallEvent:
    call_id: str
    name: str
    arguments: dict[str, Any]
    output: str
    is_error: bool
    duration_ms: int
    timestamp: float = field(default_factory=time.time)

    def to_dict(self) -> dict[str, Any]:
        return {
            "call_id": self.call_id,
            "name": self.name,
            "arguments": self.arguments,
            "output": self.output,
            "is_error": self.is_error,
            "duration_ms": self.duration_ms,
            "timestamp": self.timestamp,
        }


def _find_free_loopback_port() -> int:
    with socket.socket(socket.AF_INET, socket.SOCK_STREAM) as sock:
        sock.bind(("127.0.0.1", 0))
        return int(sock.getsockname()[1])


class LoopbackMcpToolProxy:
    """In-process loopback Streamable-HTTP MCP server compatible with MASC's Mcp_client.connect_anonymous."""

    def __init__(
        self,
        *,
        server_name: str = "masc-bench-bridge",
        server_version: str = "1.0.0",
        port: int | None = None,
    ) -> None:
        self.server_name = server_name
        self.server_version = server_version
        self.port = port or _find_free_loopback_port()
        self._tools: dict[str, ToolSpec] = {}
        self._events: list[ToolCallEvent] = []
        self._lock = threading.Lock()
        self._sessions: set[str] = set()
        self._httpd: ThreadingHTTPServer | None = None
        self._thread: threading.Thread | None = None

    @property
    def url(self) -> str:
        return f"http://127.0.0.1:{self.port}/mcp"

    def register_tool(self, spec: ToolSpec) -> None:
        with self._lock:
            self._tools[spec.name] = spec

    def register(
        self,
        *,
        name: str,
        description: str,
        input_schema: dict[str, Any],
        handler: Callable[[dict[str, Any]], Any],
        read_only: bool = False,
    ) -> None:
        self.register_tool(
            ToolSpec(
                name=name,
                description=description,
                input_schema=input_schema,
                handler=handler,
                read_only=read_only,
            )
        )

    def read_only_tool_names(self) -> list[str]:
        with self._lock:
            return sorted(name for name, spec in self._tools.items() if spec.read_only)

    def tool_names(self) -> list[str]:
        with self._lock:
            return sorted(self._tools.keys())

    def recorded_events(self) -> list[dict[str, Any]]:
        with self._lock:
            return [ev.to_dict() for ev in self._events]

    def clear_events(self) -> None:
        with self._lock:
            self._events.clear()

    def _list_tools_payload(self) -> dict[str, Any]:
        with self._lock:
            tools = []
            for spec in self._tools.values():
                item: dict[str, Any] = {
                    "name": spec.name,
                    "description": spec.description,
                    "inputSchema": spec.input_schema,
                }
                if spec.read_only:
                    item["annotations"] = {"readOnlyHint": True}
                tools.append(item)
            return {"tools": tools}

    def _call_tool(self, name: str, arguments: dict[str, Any]) -> tuple[dict[str, Any], bool]:
        with self._lock:
            spec = self._tools.get(name)
        if spec is None:
            return (
                {
                    "content": [{"type": "text", "text": f"Unknown tool: {name}"}],
                    "isError": True,
                },
                True,
            )
        call_id = f"call_{uuid.uuid4().hex[:12]}"
        started = time.monotonic()
        is_error = False
        try:
            raw_result = spec.handler(arguments or {})
            if isinstance(raw_result, dict) and "content" in raw_result and isinstance(raw_result["content"], list):
                payload = dict(raw_result)
                is_error = bool(payload.get("isError", False))
                text_parts = [
                    str(block.get("text", ""))
                    for block in payload["content"]
                    if isinstance(block, dict) and block.get("type") == "text"
                ]
                output_text = "\n".join(text_parts)
            else:
                if isinstance(raw_result, str):
                    output_text = raw_result
                else:
                    output_text = json.dumps(raw_result, ensure_ascii=False, default=str)
                payload = {
                    "content": [{"type": "text", "text": output_text}],
                    "isError": False,
                }
        except Exception as exc:  # noqa: BLE001
            is_error = True
            output_text = f"Tool execution error ({type(exc).__name__}): {exc}"
            payload = {
                "content": [{"type": "text", "text": output_text}],
                "isError": True,
            }
        duration_ms = int((time.monotonic() - started) * 1000)
        with self._lock:
            self._events.append(
                ToolCallEvent(
                    call_id=call_id,
                    name=name,
                    arguments=dict(arguments or {}),
                    output=output_text[:16384],
                    is_error=is_error,
                    duration_ms=duration_ms,
                )
            )
        return payload, False

    def _handle_rpc(self, msg: dict[str, Any]) -> tuple[int, dict[str, Any] | None, str | None]:
        method = msg.get("method")
        req_id = msg.get("id")
        params = msg.get("params") or {}

        if method == "initialize":
            session_id = uuid.uuid4().hex
            with self._lock:
                self._sessions.add(session_id)
            client_version = params.get("protocolVersion") if isinstance(params, dict) else None
            negotiated = client_version if isinstance(client_version, str) and client_version else PROTOCOL_VERSION
            return (
                200,
                {
                    "jsonrpc": "2.0",
                    "id": req_id,
                    "result": {
                        "protocolVersion": negotiated,
                        "capabilities": {"tools": {"listChanged": False}},
                        "serverInfo": {"name": self.server_name, "version": self.server_version},
                    },
                },
                session_id,
            )

        if method in ("notifications/initialized", "notifications/cancelled") or req_id is None:
            return (202, None, None)

        if method == "ping":
            return (200, {"jsonrpc": "2.0", "id": req_id, "result": {}}, None)

        if method == "tools/list":
            return (200, {"jsonrpc": "2.0", "id": req_id, "result": self._list_tools_payload()}, None)

        if method == "tools/call":
            if not isinstance(params, dict) or not isinstance(params.get("name"), str):
                return (
                    200,
                    {
                        "jsonrpc": "2.0",
                        "id": req_id,
                        "error": {"code": -32602, "message": "tools/call requires string name"},
                    },
                    None,
                )
            tool_name = params["name"]
            tool_args = params.get("arguments") or {}
            if not isinstance(tool_args, dict):
                return (
                    200,
                    {
                        "jsonrpc": "2.0",
                        "id": req_id,
                        "error": {"code": -32602, "message": "tools/call arguments must be an object"},
                    },
                    None,
                )
            result_payload, not_found = self._call_tool(tool_name, tool_args)
            if not_found:
                return (
                    200,
                    {
                        "jsonrpc": "2.0",
                        "id": req_id,
                        "error": {"code": -32602, "message": f"Unknown tool: {tool_name}"},
                    },
                    None,
                )
            return (200, {"jsonrpc": "2.0", "id": req_id, "result": result_payload}, None)

        if method == "resources/list":
            return (200, {"jsonrpc": "2.0", "id": req_id, "result": {"resources": []}}, None)

        return (
            200,
            {
                "jsonrpc": "2.0",
                "id": req_id,
                "error": {"code": -32601, "message": f"Method not found: {method}"},
            },
            None,
        )

    def start(self) -> "LoopbackMcpToolProxy":
        proxy = self

        class Handler(BaseHTTPRequestHandler):
            protocol_version = "HTTP/1.1"

            def log_message(self, format: str, *args: Any) -> None:  # noqa: A002
                return

            def do_DELETE(self) -> None:  # noqa: N802
                session = self.headers.get("Mcp-Session-Id")
                if session:
                    with proxy._lock:
                        proxy._sessions.discard(session)
                self.send_response(204)
                self.send_header("Content-Length", "0")
                self.end_headers()

            def do_GET(self) -> None:  # noqa: N802
                if self.path == "/health":
                    body = b'{"ok":true}'
                    self.send_response(200)
                    self.send_header("Content-Type", "application/json")
                    self.send_header("Content-Length", str(len(body)))
                    self.end_headers()
                    self.wfile.write(body)
                    return
                self.send_response(405)
                self.send_header("Content-Length", "0")
                self.end_headers()

            def do_POST(self) -> None:  # noqa: N802
                if self.path != "/mcp":
                    self.send_response(404)
                    self.send_header("Content-Length", "0")
                    self.end_headers()
                    return
                length = int(self.headers.get("Content-Length", "0"))
                raw = self.rfile.read(length) if length > 0 else b""
                try:
                    msg = json.loads(raw.decode("utf-8"))
                except Exception as exc:  # noqa: BLE001
                    err = json.dumps(
                        {"jsonrpc": "2.0", "id": None, "error": {"code": -32700, "message": str(exc)}}
                    ).encode("utf-8")
                    self.send_response(400)
                    self.send_header("Content-Type", "application/json")
                    self.send_header("Content-Length", str(len(err)))
                    self.end_headers()
                    self.wfile.write(err)
                    return

                status, payload, new_session = proxy._handle_rpc(msg)
                if payload is None:
                    self.send_response(status)
                    self.send_header("Content-Length", "0")
                    self.end_headers()
                    return
                body = json.dumps(payload, ensure_ascii=False).encode("utf-8")
                self.send_response(status)
                self.send_header("Content-Type", "application/json")
                if new_session:
                    self.send_header("Mcp-Session-Id", new_session)
                self.send_header("Content-Length", str(len(body)))
                self.end_headers()
                self.wfile.write(body)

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

    def __enter__(self) -> "LoopbackMcpToolProxy":
        return self.start()

    def __exit__(self, *_: Any) -> None:
        self.stop()


class StdioMcpSubprocessBridge:
    """Bridges an external stdio MCP server (e.g., MCP-Bench / MCPMark / MCP-Universe) into LoopbackMcpToolProxy."""

    def __init__(
        self,
        command: list[str],
        *,
        env: dict[str, str] | None = None,
        cwd: str | None = None,
        timeout_sec: float = 60.0,
        name_prefix: str = "",
    ) -> None:
        self.command = command
        self.env = env
        self.cwd = cwd
        self.timeout_sec = timeout_sec
        self.name_prefix = name_prefix
        self._proc: subprocess.Popen[bytes] | None = None
        self._next_id = 1
        self._pending: dict[int, queue.Queue[dict[str, Any]]] = {}
        self._lock = threading.Lock()
        self._reader_thread: threading.Thread | None = None
        self._stderr_thread: threading.Thread | None = None
        self._stderr_tail: deque[str] = deque(maxlen=20)
        self._closed: str | None = None  # why no further reply can arrive

    # Minimal allowlist of non-secret process variables passed to child stdio MCP
    # servers; everything else must be declared explicitly in the manifest `env`.
    _MINIMAL_ENV_KEYS: tuple[str, ...] = (
        "PATH",
        "HOME",
        "LANG",
        "LC_ALL",
        "TMPDIR",
        "TEMP",
        "TMP",
        "TERM",
        "USER",
        "LOGNAME",
        "SYSTEMROOT",
    )

    def start(self) -> list[dict[str, Any]]:
        merged_env = {k: os.environ[k] for k in self._MINIMAL_ENV_KEYS if k in os.environ}
        if self.env:
            merged_env.update(self.env)
        self._proc = subprocess.Popen(
            self.command,
            stdin=subprocess.PIPE,
            stdout=subprocess.PIPE,
            stderr=subprocess.PIPE,
            env=merged_env,
            cwd=self.cwd,
        )
        self._stderr_thread = threading.Thread(target=self._drain_stderr, args=(self._proc,), daemon=True)
        self._stderr_thread.start()
        self._reader_thread = threading.Thread(target=self._read_loop, args=(self._proc,), daemon=True)
        self._reader_thread.start()

        self._rpc(
            "initialize",
            {
                "protocolVersion": PROTOCOL_VERSION,
                "capabilities": {},
                "clientInfo": {"name": "masc-bench-stdio-bridge", "version": "1.0.0"},
            },
        )
        self._notify("notifications/initialized", {})
        listed = self._rpc("tools/list", {})
        return list(listed.get("tools", []))

    def mount_onto(self, proxy: LoopbackMcpToolProxy) -> list[str]:
        tools = self.start()
        mounted: list[str] = []
        for tool in tools:
            raw_name = str(tool["name"])
            exposed_name = f"{self.name_prefix}{raw_name}" if self.name_prefix else raw_name
            schema = tool.get("inputSchema") or {"type": "object", "properties": {}}
            desc = str(tool.get("description") or raw_name)
            read_only = bool((tool.get("annotations") or {}).get("readOnlyHint", False))

            def _make_handler(target: str) -> Callable[[dict[str, Any]], Any]:
                def _invoke(args: dict[str, Any]) -> Any:
                    return self._rpc("tools/call", {"name": target, "arguments": args})

                return _invoke

            proxy.register(
                name=exposed_name,
                description=desc,
                input_schema=schema,
                handler=_make_handler(raw_name),
                read_only=read_only,
            )
            mounted.append(exposed_name)
        return mounted

    def _drain_stderr(self, proc: subprocess.Popen[bytes]) -> None:
        # Unread stderr fills its pipe and blocks the server.
        assert proc.stderr is not None
        for raw_line in proc.stderr:
            self._stderr_tail.append(raw_line.decode("utf-8", errors="replace").rstrip())

    def _read_loop(self, proc: subprocess.Popen[bytes]) -> None:
        assert proc.stdout is not None
        try:
            for raw_line in proc.stdout:
                line = raw_line.decode("utf-8", errors="replace").strip()
                if not line:
                    continue
                try:
                    msg = json.loads(line)
                except json.JSONDecodeError:
                    continue
                msg_id = msg.get("id") if isinstance(msg, dict) else None
                if isinstance(msg_id, int):
                    with self._lock:
                        box = self._pending.pop(msg_id, None)
                    if box is not None:
                        box.put(msg)
        finally:
            self._close_pending(proc)

    def _close_pending(self, proc: subprocess.Popen[bytes]) -> None:
        """No reply can follow the end of stdout, so answer the waiting requests now."""
        try:
            why = f"the server exited ({proc.wait(timeout=1.0)})"
        except subprocess.TimeoutExpired:
            why = "the server closed its output"
        if self._stderr_thread is not None:
            self._stderr_thread.join(timeout=1.0)
        if self._stderr_tail:
            why += "; stderr:\n" + "\n".join(self._stderr_tail)
        with self._lock:
            self._closed = why
            waiting = list(self._pending.values())
            self._pending.clear()
        for box in waiting:
            box.put({"error": why})

    def _notify(self, method: str, params: dict[str, Any]) -> None:
        assert self._proc is not None and self._proc.stdin is not None
        payload = json.dumps({"jsonrpc": "2.0", "method": method, "params": params}) + "\n"
        self._proc.stdin.write(payload.encode("utf-8"))
        self._proc.stdin.flush()

    def _rpc(self, method: str, params: dict[str, Any]) -> dict[str, Any]:
        assert self._proc is not None and self._proc.stdin is not None
        with self._lock:
            if self._closed is not None:
                raise RuntimeError(f"stdio MCP {method} not sent: {self._closed}")
            req_id = self._next_id
            self._next_id += 1
            box: queue.Queue[dict[str, Any]] = queue.Queue(maxsize=1)
            self._pending[req_id] = box
        payload = json.dumps({"jsonrpc": "2.0", "id": req_id, "method": method, "params": params}) + "\n"
        try:
            self._proc.stdin.write(payload.encode("utf-8"))
            self._proc.stdin.flush()
        except BrokenPipeError:
            pass  # the reader reports the exit, with stderr, through the box
        try:
            reply = box.get(timeout=self.timeout_sec)
        except queue.Empty as exc:
            with self._lock:
                self._pending.pop(req_id, None)
            raise TimeoutError(f"stdio MCP {method} timed out after {self.timeout_sec}s") from exc
        if "error" in reply:
            raise RuntimeError(f"stdio MCP {method} error: {reply['error']}")
        return dict(reply.get("result") or {})

    def stop(self) -> None:
        if self._proc is not None:
            try:
                self._proc.terminate()
                self._proc.wait(timeout=5.0)
            except subprocess.TimeoutExpired:
                self._proc.kill()
                self._proc.wait(timeout=2.0)
            finally:
                for thread in (self._reader_thread, self._stderr_thread):
                    if thread is not None:
                        thread.join(timeout=3.0)
                for stream in (self._proc.stdin, self._proc.stdout, self._proc.stderr):
                    if stream is not None:
                        try:
                            stream.close()
                        except Exception:  # noqa: BLE001
                            pass
                self._proc = None


class HttpMcpProxyBridge:
    """Bridges an external Streamable-HTTP MCP server into LoopbackMcpToolProxy so all calls are recorded."""

    def __init__(
        self,
        url: str,
        *,
        timeout_sec: float = 60.0,
        name_prefix: str = "",
        read_tools: list[str] | None = None,
        headers: dict[str, str] | None = None,
    ) -> None:
        self.url = url
        self.timeout_sec = timeout_sec
        self.name_prefix = name_prefix
        self.read_tools = set(read_tools or [])
        self.headers = dict(headers or {})
        self._session_id: str | None = None
        self._next_id = 1
        self._lock = threading.Lock()

    def _post(self, payload: dict[str, Any]) -> tuple[int, dict[str, str], dict[str, Any]]:
        req_headers = {
            "Content-Type": "application/json",
            "Accept": "application/json, text/event-stream",
            **self.headers,
        }
        if self._session_id:
            req_headers["Mcp-Session-Id"] = self._session_id
        req = urllib.request.Request(
            self.url,
            data=json.dumps(payload, ensure_ascii=False).encode("utf-8"),
            headers=req_headers,
            method="POST",
        )
        with urllib.request.urlopen(req, timeout=self.timeout_sec) as resp:
            status = int(resp.status)
            resp_headers = {k.lower(): v for k, v in resp.headers.items()}
            raw = resp.read().decode("utf-8", errors="replace").strip()
            if not raw:
                return status, resp_headers, {}
            # Support plain JSON or single-event SSE framing (`data: {...}`).
            if raw.startswith("data:") or "\ndata:" in raw:
                data_lines = [line[5:].strip() for line in raw.splitlines() if line.startswith("data:")]
                for candidate in reversed(data_lines):
                    if candidate and candidate != "[DONE]":
                        return status, resp_headers, json.loads(candidate)
                return status, resp_headers, {}
            return status, resp_headers, json.loads(raw)

    def _rpc(self, method: str, params: dict[str, Any]) -> dict[str, Any]:
        with self._lock:
            req_id = self._next_id
            self._next_id += 1
        _, resp_headers, body = self._post(
            {"jsonrpc": "2.0", "id": req_id, "method": method, "params": params}
        )
        if not self._session_id and resp_headers.get("mcp-session-id"):
            self._session_id = resp_headers["mcp-session-id"]
        if "error" in body:
            raise RuntimeError(f"HTTP MCP {method} error: {body['error']}")
        return dict(body.get("result") or {})

    def start(self) -> list[dict[str, Any]]:
        self._rpc(
            "initialize",
            {
                "protocolVersion": PROTOCOL_VERSION,
                "capabilities": {},
                "clientInfo": {"name": "masc-bench-http-bridge", "version": "1.0.0"},
            },
        )
        self._post({"jsonrpc": "2.0", "method": "notifications/initialized", "params": {}})
        listed = self._rpc("tools/list", {})
        return list(listed.get("tools", []))

    def mount_onto(self, proxy: LoopbackMcpToolProxy) -> list[str]:
        tools = self.start()
        mounted: list[str] = []
        for tool in tools:
            raw_name = str(tool["name"])
            exposed_name = f"{self.name_prefix}{raw_name}" if self.name_prefix else raw_name
            schema = tool.get("inputSchema") or {"type": "object", "properties": {}}
            desc = str(tool.get("description") or raw_name)
            read_only = (
                raw_name in self.read_tools
                or exposed_name in self.read_tools
                or bool((tool.get("annotations") or {}).get("readOnlyHint", False))
            )

            def _make_handler(target: str) -> Callable[[dict[str, Any]], Any]:
                def _invoke(args: dict[str, Any]) -> Any:
                    return self._rpc("tools/call", {"name": target, "arguments": args})

                return _invoke

            proxy.register(
                name=exposed_name,
                description=desc,
                input_schema=schema,
                handler=_make_handler(raw_name),
                read_only=read_only,
            )
            mounted.append(exposed_name)
        return mounted

    def stop(self) -> None:
        if not self._session_id:
            return
        sid = self._session_id
        self._session_id = None
        try:
            req = urllib.request.Request(
                self.url,
                headers={"Mcp-Session-Id": sid, **self.headers},
                method="DELETE",
            )
            with urllib.request.urlopen(req, timeout=5.0):
                pass
        except Exception:  # noqa: BLE001
            pass
