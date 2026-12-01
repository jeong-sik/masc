"""Buffered session client for the Keeper temporal continuity harness."""

from __future__ import annotations

import json
import time
import urllib.error
import urllib.request
from typing import Any

from mcp_http_wire import response_for


# These retries follow rejections before dispatch, so they also apply to writes.
TRANSPORT_RETRY_INTERVAL_SEC = 10.0
TRANSPORT_RETRY_ATTEMPTS = 30
RATE_LIMIT_RETRY_ATTEMPTS = 30
RATE_LIMIT_RETRY_FALLBACK_SEC = 1.0


class AcceptanceError(RuntimeError):
    pass


def retry_after_seconds(error: urllib.error.HTTPError) -> float:
    raw = error.headers.get("Retry-After")
    if raw is None:
        return RATE_LIMIT_RETRY_FALLBACK_SEC
    try:
        return max(0.0, float(raw))
    except ValueError:
        return RATE_LIMIT_RETRY_FALLBACK_SEC


class McpClient:
    def __init__(self, endpoint: str, token: str, timeout: float) -> None:
        self.endpoint = endpoint
        self.token = token
        self.timeout = timeout
        self.session_id: str | None = None
        self.protocol_version = "2025-11-25"
        self._request_id = 0

    def _next_id(self) -> int:
        self._request_id += 1
        return self._request_id

    def request(
        self,
        method: str,
        params: dict[str, Any],
        *,
        _retry_on_stale_session: bool = True,
        _transport_retries: int = TRANSPORT_RETRY_ATTEMPTS,
        _rate_limit_retries: int = RATE_LIMIT_RETRY_ATTEMPTS,
    ) -> dict[str, Any]:
        request_id = self._next_id()
        payload = json.dumps(
            {
                "jsonrpc": "2.0",
                "id": request_id,
                "method": method,
                "params": params,
            },
            ensure_ascii=False,
        ).encode()
        headers = {
            "Content-Type": "application/json",
            "Accept": "application/json, text/event-stream",
        }
        if self.token:
            headers["Authorization"] = f"Bearer {self.token}"
        if self.session_id:
            headers["Mcp-Session-Id"] = self.session_id
            headers["Mcp-Protocol-Version"] = self.protocol_version
        request = urllib.request.Request(
            self.endpoint, data=payload, headers=headers, method="POST"
        )
        try:
            with urllib.request.urlopen(request, timeout=self.timeout) as response:
                response_headers = response.headers.items()
                body = response.read()
                session_id = response.headers.get("Mcp-Session-Id")
                if session_id:
                    self.session_id = session_id
                protocol_version = response.headers.get("Mcp-Protocol-Version")
                if protocol_version:
                    self.protocol_version = protocol_version
        except urllib.error.HTTPError as error:
            detail = error.read().decode("utf-8", errors="replace")
            if error.code == 429 and _rate_limit_retries > 0:
                time.sleep(retry_after_seconds(error))
                return self.request(
                    method,
                    params,
                    _retry_on_stale_session=_retry_on_stale_session,
                    _transport_retries=_transport_retries,
                    _rate_limit_retries=_rate_limit_retries - 1,
                )
            if (
                _retry_on_stale_session
                and error.code == 404
                and self.session_id is not None
                and method != "initialize"
            ):
                # An expired session is rejected before the request is dispatched.
                # Reinitialize once and send the rejected request on the fresh session.
                self.session_id = None
                self.initialize()
                return self.request(
                    method,
                    params,
                    _retry_on_stale_session=False,
                    _rate_limit_retries=_rate_limit_retries,
                )
            raise AcceptanceError(f"MCP HTTP {error.code}: {detail[:1000]}") from error
        except urllib.error.URLError as error:
            refused = isinstance(getattr(error, "reason", None), ConnectionRefusedError)
            if refused and _transport_retries > 0:
                time.sleep(TRANSPORT_RETRY_INTERVAL_SEC)
                return self.request(
                    method,
                    params,
                    _retry_on_stale_session=_retry_on_stale_session,
                    _transport_retries=_transport_retries - 1,
                    _rate_limit_retries=_rate_limit_retries,
                )
            raise AcceptanceError(f"MCP transport failed: {error}") from error
        try:
            value = response_for(body, response_headers, request_id)
        except ValueError as error:
            raise AcceptanceError(f"Invalid MCP response: {error}") from error
        if value.get("error") is not None:
            error_value = value["error"]
            starting_up = (
                isinstance(error_value, dict) and error_value.get("code") == -32002
            )
            if starting_up and _transport_retries > 0:
                time.sleep(TRANSPORT_RETRY_INTERVAL_SEC)
                return self.request(
                    method,
                    params,
                    _retry_on_stale_session=_retry_on_stale_session,
                    _transport_retries=_transport_retries - 1,
                    _rate_limit_retries=_rate_limit_retries,
                )
            raise AcceptanceError(
                f"MCP {method} JSON-RPC error: {json.dumps(error_value, ensure_ascii=False)}"
            )
        return value

    def initialize(self) -> None:
        self.request(
            "initialize",
            {
                "protocolVersion": self.protocol_version,
                "clientInfo": {
                    "name": "keeper-temporal-continuity",
                    "version": "1.0",
                },
                "capabilities": {},
            },
        )
        if not self.session_id:
            raise AcceptanceError("MCP initialize did not return Mcp-Session-Id")
