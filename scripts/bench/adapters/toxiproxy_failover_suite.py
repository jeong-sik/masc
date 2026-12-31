"""Offline deterministic LLM fault-injection proxy and boundary self-check.

Provides loopback OpenAI-compatible mock LLM endpoints (`DeterministicLlmFaultProxy`) that inject
deterministic transport/HTTP fault modes for offline proxy boundary verification:
  1. http_429_retry_after  : returns HTTP 429 + Retry-After
  2. http_529_overload     : returns HTTP 529 overloaded
  3. http_500_internal     : returns HTTP 500 server error
  4. sse_midstream_drop    : truncates SSE stream mid-reply and closes socket
  5. connection_reset      : closes TCP socket immediately

NOTE: `verify_proxy_fault_injection()` checks the mock fault proxy itself (direct HTTP client ->
fault proxy -> healthy mock proxy). It does NOT route through a MASC server and therefore does NOT
emit MASC failover benchmark episodes.
"""

from __future__ import annotations

import argparse
from dataclasses import dataclass
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
import json
import threading
import time
from typing import Any


FAULT_MODES = (
    "http_429_retry_after",
    "http_529_overload",
    "http_500_internal",
    "sse_midstream_drop",
    "connection_reset",
)


@dataclass
class FaultStats:
    requests_seen: int = 0
    faults_injected: int = 0
    healthy_served: int = 0


class DeterministicLlmFaultProxy:
    """Loopback OpenAI-compatible mock LLM endpoint with deterministic fault injection."""

    def __init__(self, *, fault_mode: str | None = None, reply_token: str = "MASC_FAILOVER_OK", port: int = 0) -> None:
        self.fault_mode = fault_mode
        self.reply_token = reply_token
        self.port = port
        self.stats = FaultStats()
        self._lock = threading.Lock()
        self._httpd: ThreadingHTTPServer | None = None
        self._thread: threading.Thread | None = None

    @property
    def base_url(self) -> str:
        return f"http://127.0.0.1:{self.port}/v1"

    def start(self) -> "DeterministicLlmFaultProxy":
        outer = self

        class Handler(BaseHTTPRequestHandler):
            protocol_version = "HTTP/1.1"

            def log_message(self, format: str, *args: Any) -> None:  # noqa: A002
                return

            def do_POST(self) -> None:  # noqa: N802
                length = int(self.headers.get("Content-Length", "0"))
                if length > 0:
                    _ = self.rfile.read(length)
                with outer._lock:
                    outer.stats.requests_seen += 1
                    mode = outer.fault_mode

                if mode == "connection_reset":
                    with outer._lock:
                        outer.stats.faults_injected += 1
                    self.connection.close()
                    return

                if mode == "http_429_retry_after":
                    with outer._lock:
                        outer.stats.faults_injected += 1
                    body = json.dumps({"error": {"message": "rate limit exceeded", "type": "rate_limit_error"}}).encode()
                    self.send_response(429)
                    self.send_header("Retry-After", "60")
                    self.send_header("Content-Type", "application/json")
                    self.send_header("Content-Length", str(len(body)))
                    self.end_headers()
                    self.wfile.write(body)
                    return

                if mode == "http_529_overload":
                    with outer._lock:
                        outer.stats.faults_injected += 1
                    body = json.dumps({"error": {"message": "provider overloaded", "type": "overloaded_error"}}).encode()
                    self.send_response(529)
                    self.send_header("Content-Type", "application/json")
                    self.send_header("Content-Length", str(len(body)))
                    self.end_headers()
                    self.wfile.write(body)
                    return

                if mode == "http_500_internal":
                    with outer._lock:
                        outer.stats.faults_injected += 1
                    body = json.dumps({"error": {"message": "internal server error", "type": "server_error"}}).encode()
                    self.send_response(500)
                    self.send_header("Content-Type", "application/json")
                    self.send_header("Content-Length", str(len(body)))
                    self.end_headers()
                    self.wfile.write(body)
                    return

                if mode == "sse_midstream_drop":
                    with outer._lock:
                        outer.stats.faults_injected += 1
                    self.send_response(200)
                    self.send_header("Content-Type", "text/event-stream")
                    self.end_headers()
                    partial = b'data: {"id":"resp_partial","object":"chat.completion.chunk","choices":[{"index":0,"delta":{"content":"PARTIAL_'
                    self.wfile.write(partial)
                    self.wfile.flush()
                    self.connection.close()
                    return

                with outer._lock:
                    outer.stats.healthy_served += 1
                resp = {
                    "id": "chatcmpl-backup-ok",
                    "object": "chat.completion",
                    "created": int(time.time()),
                    "model": "backup-model",
                    "choices": [
                        {
                            "index": 0,
                            "message": {"role": "assistant", "content": outer.reply_token},
                            "finish_reason": "stop",
                        }
                    ],
                    "usage": {"prompt_tokens": 12, "completion_tokens": 4, "total_tokens": 16},
                }
                body = json.dumps(resp).encode("utf-8")
                self.send_response(200)
                self.send_header("Content-Type", "application/json")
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


def verify_proxy_fault_injection() -> dict[str, dict[str, Any]]:
    """Self-test every deterministic fault mode (offline boundary verification)."""
    import urllib.error
    import urllib.request

    report: dict[str, dict[str, Any]] = {}
    for mode in FAULT_MODES:
        primary = DeterministicLlmFaultProxy(fault_mode=mode).start()
        backup = DeterministicLlmFaultProxy(fault_mode=None, reply_token=f"RECOVERED_{mode}").start()
        started = time.monotonic()
        primary_failed = False
        backup_reply = ""
        try:
            req = urllib.request.Request(
                f"{primary.base_url}/chat/completions",
                data=b'{"model":"primary","messages":[{"role":"user","content":"ping"}]}',
                headers={"Content-Type": "application/json"},
                method="POST",
            )
            try:
                with urllib.request.urlopen(req, timeout=3.0) as resp:
                    raw = resp.read().decode("utf-8", errors="replace")
                    if "MASC_FAILOVER_OK" not in raw:
                        primary_failed = True
            except urllib.error.HTTPError as exc:
                exc.close()
                primary_failed = True
            except Exception:  # noqa: BLE001
                primary_failed = True

            if primary_failed:
                breq = urllib.request.Request(
                    f"{backup.base_url}/chat/completions",
                    data=b'{"model":"backup","messages":[{"role":"user","content":"ping"}]}',
                    headers={"Content-Type": "application/json"},
                    method="POST",
                )
                with urllib.request.urlopen(breq, timeout=3.0) as resp:
                    data = json.loads(resp.read().decode("utf-8"))
                    backup_reply = data["choices"][0]["message"]["content"]
            report[mode] = {
                "primary_fault_injected": primary.stats.faults_injected == 1,
                "backup_recovered": backup_reply == f"RECOVERED_{mode}",
                "duration_ms": int((time.monotonic() - started) * 1000),
            }
        finally:
            primary.stop()
            backup.stop()
    return report


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument(
        "--self-test",
        action="store_true",
        help="Run the offline fault-proxy self-check (does not invoke MASC or emit scorecard episodes)",
    )
    args = parser.parse_args()

    if args.self_test:
        rep = verify_proxy_fault_injection()
        print(json.dumps(rep, indent=2))
        return
    parser.error("Pass --self-test to run the offline deterministic fault-proxy self-check")


if __name__ == "__main__":
    main()
