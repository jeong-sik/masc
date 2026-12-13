"""MASC Multi-Protocol Signal Trigger Bridge & Outbound Emitter.

Listens on real network sockets, OSC, audio frequency (Hz/DTMF/peak),
Bluetooth, Thunderbolt/USB hotplug, filesystem changes, and HTTP Call/Poke
endpoints, then forwards signed events directly to MASC host ingress
(`/api/v1/lane-webhooks/<installation>/<binding>`) to wake Patchbay cables.

Also supports outbound one-shot signal emission (`--send-udp`, `--send-osc`,
`--send-tcp`, `--send-unix`, `--send-wol`).
"""
from __future__ import annotations

import argparse
import base64
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
import hashlib
import hmac
import ipaddress
import json
import os
from pathlib import Path
import platform
import shutil
import signal
import socket
import stat
import subprocess
import sys
import threading
import time
from typing import Any, Callable
from urllib.parse import urlsplit
from urllib.request import Request, urlopen
import uuid

sys.path.insert(0, str(Path(__file__).resolve().parent))
from detectors import (  # noqa: E402
    GoertzelFrequencyDetector,
    build_wol_magic_packet,
    decode_osc_packet,
    decode_udp_payload,
    diff_device_sets,
    diff_fs_snapshots,
    encode_osc_packet,
    parse_call_webhook_payload,
    parse_linux_bluetoothctl,
    parse_linux_lsusb,
    parse_macos_bluetooth_json,
    parse_macos_thunderbolt_usb_json,
    scan_directory_snapshot,
    strict_json_loads,
    validate_fs_glob_pattern,
)

_UMASK_LOCK = threading.Lock()


# ── Signed MASC Webhook Ingress Client ──────────────────────────────────


INBOUND_BRIDGE_PROTOCOLS = (
    "masc_v1",
    "standard_v1",
    "github_v1",
    "stripe_v1",
    "slack_v1",
    "linear_v1",
    "hmac_sha256_v1",
    "bearer_v1",
)


class MascWebhookSender:
    """Signs and POSTs trigger payloads into MASC host webhook ingress."""

    def __init__(
        self,
        *,
        url: str,
        secret: str,
        protocol: str = "masc_v1",
        timeout: float = 5.0,
    ) -> None:
        parsed = urlsplit(url)
        if parsed.scheme not in ("http", "https") or not parsed.netloc:
            raise ValueError(f"Webhook URL must use http:// or https://, got {url!r}")
        self.url = url
        self.secret = secret
        self.protocol = protocol
        self.timeout = timeout

    def build_request(self, payload: dict[str, Any], delivery_id: str | None = None) -> tuple[bytes, dict[str, str]]:
        deliv = delivery_id or f"sig-{uuid.uuid4().hex[:16]}"
        headers: dict[str, str] = {"Content-Type": "application/json"}
        if self.protocol == "masc_v1":
            body = json.dumps(
                {"delivery_id": deliv, "payload": payload},
                separators=(",", ":"),
                allow_nan=False,
            ).encode("utf-8")
            sig = hmac.new(self.secret.encode("utf-8"), body, hashlib.sha256).hexdigest()
            headers["X-MASC-Signature"] = f"sha256={sig}"
            return body, headers
        body = json.dumps(payload, separators=(",", ":"), allow_nan=False).encode("utf-8")
        if self.protocol == "standard_v1":
            if not self.secret.startswith("whsec_"):
                raise ValueError("standard_v1 secret must start with 'whsec_'")
            raw_key = base64.b64decode(self.secret[len("whsec_"):], validate=True)
            ts = str(int(time.time()))
            signed = f"{deliv}.{ts}.".encode("utf-8") + body
            sig_b64 = base64.b64encode(hmac.new(raw_key, signed, hashlib.sha256).digest()).decode("ascii")
            headers["webhook-id"] = deliv
            headers["webhook-timestamp"] = ts
            headers["webhook-signature"] = f"v1,{sig_b64}"
        elif self.protocol == "github_v1":
            sig = hmac.new(self.secret.encode("utf-8"), body, hashlib.sha256).hexdigest()
            headers["X-Hub-Signature-256"] = f"sha256={sig}"
            headers["X-GitHub-Delivery"] = deliv
        elif self.protocol == "stripe_v1":
            ts = str(int(time.time()))
            signed = f"{ts}.".encode("utf-8") + body
            v1 = hmac.new(self.secret.encode("utf-8"), signed, hashlib.sha256).hexdigest()
            headers["Stripe-Signature"] = f"t={ts},v1={v1}"
        elif self.protocol == "slack_v1":
            ts = str(int(time.time()))
            signed = f"v0:{ts}:".encode("utf-8") + body
            v0 = hmac.new(self.secret.encode("utf-8"), signed, hashlib.sha256).hexdigest()
            headers["X-Slack-Request-Timestamp"] = ts
            headers["X-Slack-Signature"] = f"v0={v0}"
        elif self.protocol == "linear_v1":
            linear_payload = dict(payload)
            if "webhookTimestamp" not in linear_payload:
                linear_payload["webhookTimestamp"] = int(time.time() * 1000)
            body = json.dumps(linear_payload, separators=(",", ":"), allow_nan=False).encode("utf-8")
            sig = hmac.new(self.secret.encode("utf-8"), body, hashlib.sha256).hexdigest()
            headers["Linear-Signature"] = sig
            headers["Linear-Delivery"] = deliv
        elif self.protocol == "bearer_v1":
            headers["Authorization"] = f"Bearer {self.secret}"
            headers["Idempotency-Key"] = deliv
        elif self.protocol == "hmac_sha256_v1":
            sig = hmac.new(self.secret.encode("utf-8"), body, hashlib.sha256).hexdigest()
            headers["X-Signature-256"] = f"sha256={sig}"
            headers["X-Delivery-Id"] = deliv
        else:
            raise ValueError(f"Unsupported bridge sender protocol: {self.protocol!r}")
        return body, headers

    def emit(self, payload: dict[str, Any], delivery_id: str | None = None) -> tuple[int, str]:
        body, headers = self.build_request(payload, delivery_id=delivery_id)
        req = Request(self.url, data=body, headers=headers, method="POST")
        with urlopen(req, timeout=self.timeout) as resp:
            return resp.status, resp.read().decode("utf-8", "replace")


EmitFn = Callable[[dict[str, Any]], None]

DEFAULT_MAX_LINES_PER_CONNECTION = 64
DEFAULT_RATE_LIMIT_PER_SEC = 20.0
DEFAULT_RATE_LIMIT_BURST = 40.0

_HTTP_METHOD_PREFIXES = (
    "GET ",
    "POST ",
    "PUT ",
    "DELETE ",
    "HEAD ",
    "OPTIONS ",
    "PATCH ",
    "CONNECT ",
    "TRACE ",
)


def _looks_like_http_line(line: str) -> bool:
    return line.startswith(_HTTP_METHOD_PREFIXES) or line.lower().startswith("host:")


def _is_loopback_host(host: str) -> bool:
    cleaned = host.strip()
    if cleaned.startswith("[") and cleaned.endswith("]"):
        cleaned = cleaned[1:-1]
    if cleaned.lower() == "localhost":
        return True
    try:
        return ipaddress.ip_address(cleaned).is_loopback
    except ValueError:
        return False


def _validate_bind_host(host: str, *, allow_remote_bind: bool = False) -> None:
    if allow_remote_bind:
        return
    if not _is_loopback_host(host):
        raise ValueError(
            f"Refusing to bind non-loopback address {host!r} without --allow-remote-bind"
        )


def _parse_host_port(spec: str, *, allow_remote: bool = True) -> tuple[str, int]:
    host, sep, port_str = spec.rpartition(":")
    if not sep:
        raise ValueError(f"Expected HOST:PORT, got {spec!r}")
    cleaned_host = host.strip()
    if cleaned_host.startswith("[") and cleaned_host.endswith("]"):
        cleaned_host = cleaned_host[1:-1]
    resolved_host = cleaned_host or "127.0.0.1"
    port = int(port_str)
    if not (0 <= port <= 65535):
        raise ValueError(f"Port out of range (0-65535): {port}")
    if not allow_remote:
        _validate_bind_host(resolved_host, allow_remote_bind=False)
    return resolved_host, port


class TokenBucketRateLimiter:
    """Thread-safe token-bucket rate limiter shared across trigger listeners."""

    def __init__(
        self,
        *,
        rate_per_sec: float = DEFAULT_RATE_LIMIT_PER_SEC,
        burst: float = DEFAULT_RATE_LIMIT_BURST,
    ) -> None:
        if rate_per_sec <= 0 or burst <= 0:
            raise ValueError("rate_per_sec and burst must be positive")
        self._rate = float(rate_per_sec)
        self._capacity = float(burst)
        self._tokens = float(burst)
        self._last = time.monotonic()
        self._lock = threading.Lock()

    def allow(self, cost: float = 1.0) -> bool:
        with self._lock:
            now = time.monotonic()
            elapsed = max(0.0, now - self._last)
            self._last = now
            self._tokens = min(self._capacity, self._tokens + elapsed * self._rate)
            if self._tokens >= cost:
                self._tokens -= cost
                return True
            return False


# ── Real Socket & Hardware Listeners ────────────────────────────────────


class UdpTriggerListener:
    """Real UDP datagram listener (JSON, text, OSC, Wake-on-LAN)."""

    def __init__(
        self,
        bind_addr: tuple[str, int],
        emit: EmitFn,
        *,
        osc_only: bool = False,
        osc_address_prefix: str | None = None,
        allow_remote_bind: bool = False,
        rate_limiter: TokenBucketRateLimiter | None = None,
    ) -> None:
        _validate_bind_host(bind_addr[0], allow_remote_bind=allow_remote_bind)
        self.emit = emit
        self.osc_only = osc_only
        self.osc_address_prefix = osc_address_prefix
        self._rate_limiter = rate_limiter if rate_limiter is not None else TokenBucketRateLimiter()
        self.sock = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
        try:
            self.sock.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
            self.sock.bind(bind_addr)
            self.sock.settimeout(0.25)
            self.bound_addr: tuple[str, int] = self.sock.getsockname()
        except Exception:
            self.sock.close()
            raise

    def serve(self, stop: threading.Event) -> None:
        try:
            while not stop.is_set():
                try:
                    data, peer = self.sock.recvfrom(65535)
                except socket.timeout:
                    continue
                except OSError:
                    break
                if self.osc_only:
                    try:
                        messages = decode_osc_packet(data)
                    except ValueError:
                        continue
                    if self.osc_address_prefix:
                        messages = [m for m in messages if m["address"].startswith(self.osc_address_prefix)]
                    if not messages:
                        continue
                    if not self._rate_limiter.allow():
                        continue
                    self.emit({
                        "trigger_kind": "osc",
                        "peer": f"{peer[0]}:{peer[1]}",
                        "messages": messages,
                        "observed_at": time.time(),
                    })
                else:
                    decoded = decode_udp_payload(data)
                    if not self._rate_limiter.allow():
                        continue
                    self.emit({
                        "trigger_kind": "udp",
                        "peer": f"{peer[0]}:{peer[1]}",
                        **decoded,
                        "observed_at": time.time(),
                    })
        finally:
            self.sock.close()


class TcpTriggerListener:
    """Real TCP server accepting newline-delimited JSON or raw text triggers."""

    def __init__(
        self,
        bind_addr: tuple[str, int],
        emit: EmitFn,
        *,
        max_line_bytes: int = 65536,
        max_clients: int = 32,
        max_lines_per_connection: int = DEFAULT_MAX_LINES_PER_CONNECTION,
        allow_remote_bind: bool = False,
        rate_limiter: TokenBucketRateLimiter | None = None,
    ) -> None:
        _validate_bind_host(bind_addr[0], allow_remote_bind=allow_remote_bind)
        if max_lines_per_connection <= 0:
            raise ValueError("max_lines_per_connection must be positive")
        self.emit = emit
        self.max_line_bytes = max_line_bytes
        self.max_lines_per_connection = max_lines_per_connection
        self._rate_limiter = rate_limiter if rate_limiter is not None else TokenBucketRateLimiter()
        self._client_slots = threading.BoundedSemaphore(max_clients)
        self.sock = socket.socket(socket.AF_INET, socket.SOCK_STREAM)
        try:
            self.sock.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
            self.sock.bind(bind_addr)
            self.sock.listen(16)
            self.sock.settimeout(0.25)
            self.bound_addr: tuple[str, int] = self.sock.getsockname()
        except Exception:
            self.sock.close()
            raise

    def _handle_client(self, conn: socket.socket, peer_label: str) -> None:
        try:
            with conn:
                conn.settimeout(2.0)
                buf = bytearray()
                oversized = False
                aborted = False
                first_line_seen = False
                lines_emitted = 0
                while True:
                    try:
                        chunk = conn.recv(4096)
                    except (socket.timeout, OSError):
                        break
                    if not chunk:
                        break
                    buf.extend(chunk)
                    while b"\n" in buf:
                        nl = buf.index(b"\n")
                        raw_line = bytes(buf[:nl])
                        del buf[: nl + 1]
                        if len(raw_line) > self.max_line_bytes:
                            if not first_line_seen:
                                aborted = True
                                break
                            continue
                        line = raw_line.decode("utf-8", "replace").strip()
                        if not line:
                            continue
                        if not first_line_seen:
                            first_line_seen = True
                            if _looks_like_http_line(line):
                                aborted = True
                                break
                        if lines_emitted >= self.max_lines_per_connection:
                            aborted = True
                            break
                        lines_emitted += 1
                        self._dispatch_line(line, peer_label)
                    if aborted:
                        break
                    if len(buf) > self.max_line_bytes:
                        oversized = True
                        break
                if not aborted and not oversized and buf:
                    leftover = bytes(buf).decode("utf-8", "replace").strip()
                    if leftover:
                        if not first_line_seen and _looks_like_http_line(leftover):
                            return
                        if lines_emitted < self.max_lines_per_connection:
                            self._dispatch_line(leftover, peer_label)
        finally:
            self._client_slots.release()

    def _dispatch_line(self, line: str, peer_label: str) -> None:
        if not self._rate_limiter.allow():
            return
        try:
            payload: dict[str, Any] = {"format": "json", "data": strict_json_loads(line)}
        except (json.JSONDecodeError, ValueError):
            payload = {"format": "text", "text": line}
        self.emit({
            "trigger_kind": "tcp",
            "peer": peer_label,
            **payload,
            "observed_at": time.time(),
        })

    def serve(self, stop: threading.Event) -> None:
        try:
            while not stop.is_set():
                try:
                    conn, peer = self.sock.accept()
                except socket.timeout:
                    continue
                except OSError:
                    break
                if not self._client_slots.acquire(blocking=False):
                    conn.close()
                    continue
                try:
                    threading.Thread(
                        target=self._handle_client,
                        args=(conn, f"{peer[0]}:{peer[1]}"),
                        daemon=True,
                    ).start()
                except Exception as err:  # noqa: BLE001
                    self._client_slots.release()
                    try:
                        conn.close()
                    except OSError:
                        pass
                    sys.stderr.write(f"[signal-triggers] TCP worker thread failed to start: {err}\n")
                    sys.stderr.flush()
        finally:
            self.sock.close()


def _prepare_unix_socket_path(path: Path) -> None:
    """Validate an existing path before bind; unlink only stale owned sockets."""
    try:
        st = os.lstat(path)
    except FileNotFoundError:
        return
    if not stat.S_ISSOCK(st.st_mode):
        raise PermissionError(f"Refusing to overwrite non-socket path: {path}")
    if st.st_uid != os.geteuid():
        raise PermissionError(f"Refusing to remove socket not owned by current user: {path}")
    probe = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
    stale = False
    try:
        probe.settimeout(0.2)
        probe.connect(str(path))
    except ConnectionRefusedError:
        stale = True
    except OSError:
        stale = False
    finally:
        probe.close()
    if stale:
        try:
            cur_st = os.lstat(path)
        except FileNotFoundError:
            return
        if (
            stat.S_ISSOCK(cur_st.st_mode)
            and cur_st.st_uid == os.geteuid()
            and (cur_st.st_dev, cur_st.st_ino) == (st.st_dev, st.st_ino)
        ):
            path.unlink()


class UnixSocketTriggerListener:
    """Real AF_UNIX local domain socket listener (owner-only 0o600)."""

    def __init__(
        self,
        socket_path: Path,
        emit: EmitFn,
        *,
        max_bytes: int = 65536,
        max_clients: int = 32,
        max_lines_per_connection: int = DEFAULT_MAX_LINES_PER_CONNECTION,
        rate_limiter: TokenBucketRateLimiter | None = None,
    ) -> None:
        if max_lines_per_connection <= 0:
            raise ValueError("max_lines_per_connection must be positive")
        self.socket_path = socket_path
        self.emit = emit
        self.max_bytes = max_bytes
        self.max_lines_per_connection = max_lines_per_connection
        self._rate_limiter = rate_limiter if rate_limiter is not None else TokenBucketRateLimiter()
        self._client_slots = threading.BoundedSemaphore(max_clients)
        self._bound_inode: tuple[int, int] | None = None
        socket_path.parent.mkdir(parents=True, exist_ok=True)
        _prepare_unix_socket_path(socket_path)
        self.sock = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
        try:
            # Create the socket node atomically with mode 0o600 (no post-bind chmod race).
            with _UMASK_LOCK:
                prev_umask = os.umask(0o177)
                try:
                    self.sock.bind(str(socket_path))
                finally:
                    os.umask(prev_umask)
            bound_st = os.lstat(socket_path)
            self._bound_inode = (bound_st.st_dev, bound_st.st_ino)
            self.sock.listen(16)
            self.sock.settimeout(0.25)
        except Exception:
            self.sock.close()
            self._unlink_bound_socket()
            raise

    def _unlink_bound_socket(self) -> None:
        bound_inode = self._bound_inode
        if bound_inode is None:
            return
        self._bound_inode = None
        try:
            st = os.lstat(self.socket_path)
        except FileNotFoundError:
            return
        except OSError:
            return
        if (
            stat.S_ISSOCK(st.st_mode)
            and st.st_uid == os.geteuid()
            and (st.st_dev, st.st_ino) == bound_inode
        ):
            try:
                self.socket_path.unlink()
            except OSError:
                pass

    def close(self) -> None:
        try:
            self.sock.close()
        finally:
            self._unlink_bound_socket()

    def _handle_client(self, conn: socket.socket) -> None:
        try:
            with conn:
                conn.settimeout(2.0)
                chunks = bytearray()
                while True:
                    try:
                        chunk = conn.recv(4096)
                    except (socket.timeout, OSError):
                        break
                    if not chunk:
                        break
                    chunks.extend(chunk)
                    if len(chunks) > self.max_bytes:
                        return
                text = bytes(chunks).decode("utf-8", "replace").strip()
                if not text:
                    return
                lines_emitted = 0
                for line in text.splitlines():
                    line = line.strip()
                    if not line:
                        continue
                    if lines_emitted >= self.max_lines_per_connection:
                        break
                    lines_emitted += 1
                    if not self._rate_limiter.allow():
                        continue
                    try:
                        body: dict[str, Any] = {"format": "json", "data": strict_json_loads(line)}
                    except (json.JSONDecodeError, ValueError):
                        body = {"format": "text", "text": line}
                    self.emit({
                        "trigger_kind": "unix",
                        "socket": str(self.socket_path),
                        **body,
                        "observed_at": time.time(),
                    })
        finally:
            self._client_slots.release()

    def serve(self, stop: threading.Event) -> None:
        try:
            while not stop.is_set():
                try:
                    conn, _ = self.sock.accept()
                except socket.timeout:
                    continue
                except OSError:
                    break
                if not self._client_slots.acquire(blocking=False):
                    conn.close()
                    continue
                try:
                    threading.Thread(
                        target=self._handle_client,
                        args=(conn,),
                        daemon=True,
                    ).start()
                except Exception as err:  # noqa: BLE001
                    self._client_slots.release()
                    try:
                        conn.close()
                    except OSError:
                        pass
                    sys.stderr.write(f"[signal-triggers] Unix worker thread failed to start: {err}\n")
                    sys.stderr.flush()
        finally:
            self.close()


class _BoundedThreadingHTTPServer(ThreadingHTTPServer):
    """ThreadingHTTPServer that bounds concurrency BEFORE spawning worker threads."""

    daemon_threads = True
    allow_reuse_address = True

    def __init__(
        self,
        server_address: tuple[str, int],
        RequestHandlerClass: type[BaseHTTPRequestHandler],
        *,
        max_concurrent: int = 32,
    ) -> None:
        if max_concurrent <= 0:
            raise ValueError("max_concurrent must be positive")
        self._slots = threading.BoundedSemaphore(max_concurrent)
        super().__init__(server_address, RequestHandlerClass)

    def process_request_thread(self, request: Any, client_address: Any) -> None:
        try:
            super().process_request_thread(request, client_address)
        finally:
            self._slots.release()

    def process_request(self, request: Any, client_address: Any) -> None:
        if not self._slots.acquire(blocking=False):
            try:
                body = b'{"ok":false,"error":"too many concurrent requests"}'
                resp = (
                    b"HTTP/1.1 503 Service Unavailable\r\n"
                    b"Content-Type: application/json\r\n"
                    b"Connection: close\r\n"
                    + f"Content-Length: {len(body)}\r\n\r\n".encode("ascii")
                    + body
                )
                request.settimeout(0.5)
                request.sendall(resp)
            except OSError:
                pass
            finally:
                self.shutdown_request(request)
            return
        try:
            super().process_request(request, client_address)
        except Exception as err:  # noqa: BLE001
            self._slots.release()
            self.shutdown_request(request)
            sys.stderr.write(f"[signal-triggers] HTTP worker thread failed to start: {err}\n")
            sys.stderr.flush()


class HttpCallPokeListener:
    """Real HTTP listener for Twilio Voice/SMS calls, Apple Shortcuts, and local Poke triggers."""

    def __init__(
        self,
        bind_addr: tuple[str, int],
        emit: EmitFn,
        *,
        auth_token: str | None = None,
        allow_unauthenticated_local: bool = False,
        allow_remote_bind: bool = False,
        max_concurrent: int = 32,
        rate_limiter: TokenBucketRateLimiter | None = None,
    ) -> None:
        _validate_bind_host(bind_addr[0], allow_remote_bind=allow_remote_bind)
        if auth_token is not None:
            if not auth_token.strip():
                raise ValueError("HttpCallPokeListener auth_token must be non-empty")
            expected_token_bytes: bytes | None = auth_token.encode("utf-8")
        elif allow_unauthenticated_local:
            if not _is_loopback_host(bind_addr[0]):
                raise ValueError(
                    "allow_unauthenticated_local is only permitted on loopback addresses"
                )
            expected_token_bytes = None
        else:
            raise ValueError(
                "HttpCallPokeListener requires auth_token (set --http-call-token / "
                "MASC_SIGNAL_HTTP_TOKEN or pass --allow-unauthenticated-local-http on loopback)"
            )

        self.emit = emit
        limiter = rate_limiter if rate_limiter is not None else TokenBucketRateLimiter()

        class Handler(BaseHTTPRequestHandler):
            timeout = 5.0

            def _send_json(
                self_h,
                status: int,
                body: dict[str, Any],
                *,
                extra_headers: dict[str, str] | None = None,
                send_body: bool = True,
                close: bool = False,
            ) -> None:
                raw = json.dumps(body).encode("utf-8")
                if close:
                    self_h.close_connection = True
                self_h.send_response(status)
                self_h.send_header("Content-Type", "application/json")
                self_h.send_header("Content-Length", str(len(raw)))
                if extra_headers:
                    for key, value in extra_headers.items():
                        self_h.send_header(key, value)
                if close:
                    self_h.send_header("Connection", "close")
                self_h.end_headers()
                if send_body:
                    self_h.wfile.write(raw)

            def _reject_method_not_allowed(self_h, *, send_body: bool = True) -> None:
                self_h._send_json(
                    405,
                    {"ok": False, "error": "method not allowed; use POST"},
                    extra_headers={"Allow": "POST"},
                    send_body=send_body,
                    close=True,
                )

            def _is_authorized(self_h) -> bool:
                if expected_token_bytes is None:
                    return True
                auth_header = self_h.headers.get("Authorization")
                signal_token = self_h.headers.get("X-Signal-Token")
                candidates: list[str] = []
                if auth_header is not None:
                    parts = auth_header.strip().split(None, 1)
                    if len(parts) != 2 or parts[0].lower() != "bearer" or not parts[1]:
                        return False
                    candidates.append(parts[1])
                if signal_token is not None:
                    if not signal_token:
                        return False
                    candidates.append(signal_token)
                if not candidates:
                    return False
                return all(
                    hmac.compare_digest(c.encode("utf-8"), expected_token_bytes)
                    for c in candidates
                )

            def do_POST(self_h) -> None:
                if self_h.headers.get("Origin") is not None:
                    self_h._send_json(
                        403,
                        {"ok": False, "error": "cross-origin requests are forbidden"},
                        close=True,
                    )
                    return
                sec_fetch_site = (self_h.headers.get("Sec-Fetch-Site") or "").strip().lower()
                if sec_fetch_site == "cross-site":
                    self_h._send_json(
                        403,
                        {"ok": False, "error": "cross-site requests are forbidden"},
                        close=True,
                    )
                    return
                if not self_h._is_authorized():
                    self_h._send_json(
                        401,
                        {"ok": False, "error": "unauthorized"},
                        extra_headers={"WWW-Authenticate": "Bearer"},
                        close=True,
                    )
                    return
                if self_h.headers.get("Transfer-Encoding") is not None:
                    self_h._send_json(
                        411,
                        {"ok": False, "error": "Transfer-Encoding is not supported; send Content-Length"},
                        close=True,
                    )
                    return
                cl_headers = self_h.headers.get_all("Content-Length") or []
                if len(cl_headers) > 1:
                    self_h._send_json(400, {"ok": False, "error": "duplicate Content-Length"}, close=True)
                    return
                raw_len = cl_headers[0] if cl_headers else None
                if raw_len is None or raw_len.strip() == "":
                    length = 0
                else:
                    try:
                        length = int(raw_len.strip())
                    except ValueError:
                        self_h._send_json(400, {"ok": False, "error": "invalid Content-Length"}, close=True)
                        return
                if length < 0:
                    self_h._send_json(400, {"ok": False, "error": "negative Content-Length"}, close=True)
                    return
                if length > 262144:
                    self_h._send_json(413, {"ok": False, "error": "payload too large"}, close=True)
                    return
                try:
                    raw_body = self_h.rfile.read(length) if length > 0 else b""
                except (socket.timeout, OSError):
                    self_h._send_json(408, {"ok": False, "error": "request body timeout"}, close=True)
                    return
                if len(raw_body) < length:
                    self_h._send_json(400, {"ok": False, "error": "truncated request body"}, close=True)
                    return
                if not limiter.allow():
                    self_h._send_json(429, {"ok": False, "error": "rate limit exceeded"})
                    return
                parsed_url = urlsplit(self_h.path)
                ctype = self_h.headers.get("Content-Type", "")
                decoded = parse_call_webhook_payload(ctype, raw_body, parsed_url.query)
                try:
                    emit({
                        "trigger_kind": "call_poke",
                        "method": self_h.command,
                        "path": parsed_url.path,
                        **decoded,
                        "observed_at": time.time(),
                    })
                except Exception:  # noqa: BLE001
                    self_h._send_json(502, {"ok": False, "error": "upstream MASC delivery failed"})
                    return
                self_h._send_json(202, {"ok": True, "triggered": True})

            def do_GET(self_h) -> None:
                self_h._reject_method_not_allowed(send_body=True)

            def do_HEAD(self_h) -> None:
                self_h._reject_method_not_allowed(send_body=False)

            def do_PUT(self_h) -> None:
                self_h._reject_method_not_allowed(send_body=True)

            def do_DELETE(self_h) -> None:
                self_h._reject_method_not_allowed(send_body=True)

            def do_PATCH(self_h) -> None:
                self_h._reject_method_not_allowed(send_body=True)

            def do_OPTIONS(self_h) -> None:
                self_h._reject_method_not_allowed(send_body=True)

            def log_message(self_h, _fmt: str, *_args: Any) -> None:
                return

        self.server = _BoundedThreadingHTTPServer(bind_addr, Handler, max_concurrent=max_concurrent)
        self.server.timeout = 0.25
        self.bound_addr: tuple[str, int] = (self.server.server_address[0], int(self.server.server_address[1]))

    def serve(self, stop: threading.Event) -> None:
        try:
            while not stop.is_set():
                self.server.handle_request()
        finally:
            self.server.server_close()


def _probe_bluetooth() -> dict[str, dict[str, Any]]:
    if platform.system() == "Darwin":
        out = subprocess.check_output(
            ["system_profiler", "SPBluetoothDataType", "-json"],
            stderr=subprocess.DEVNULL,
            timeout=10,
        ).decode("utf-8", "replace")
        return parse_macos_bluetooth_json(out)
    out = subprocess.check_output(
        ["bluetoothctl", "devices", "Connected"],
        stderr=subprocess.DEVNULL,
        timeout=5,
    ).decode("utf-8", "replace")
    return parse_linux_bluetoothctl(out)


def _probe_thunderbolt_usb() -> dict[str, dict[str, Any]]:
    if platform.system() == "Darwin":
        out = subprocess.check_output(
            ["system_profiler", "SPThunderboltDataType", "SPUSBDataType", "-json"],
            stderr=subprocess.DEVNULL,
            timeout=10,
        ).decode("utf-8", "replace")
        return parse_macos_thunderbolt_usb_json(out)
    out = subprocess.check_output(
        ["lsusb"],
        stderr=subprocess.DEVNULL,
        timeout=5,
    ).decode("utf-8", "replace")
    return parse_linux_lsusb(out)


def run_device_watcher(
    *,
    kind: str,
    probe: Callable[[], dict[str, dict[str, Any]]],
    emit: EmitFn,
    stop: threading.Event,
    poll_interval: float = 2.0,
    name_filter: str | None = None,
) -> None:
    """Poll hardware bus (Bluetooth or Thunderbolt/USB) and emit connect/disconnect diffs."""
    previous: dict[str, dict[str, Any]] | None = None
    try:
        previous = probe()
    except (OSError, subprocess.SubprocessError, ValueError):
        previous = None
    while not stop.wait(poll_interval):
        try:
            current = probe()
        except (OSError, subprocess.SubprocessError, ValueError):
            continue
        if previous is None:
            previous = current
            continue
        for ev in diff_device_sets(previous, current, name_filter=name_filter):
            emit({"trigger_kind": kind, **ev, "observed_at": time.time()})
        previous = current


def run_fs_watcher(
    *,
    directory: Path,
    glob_pattern: str,
    emit: EmitFn,
    stop: threading.Event,
    poll_interval: float = 1.0,
) -> None:
    previous = scan_directory_snapshot(directory, glob_pattern)
    while not stop.wait(poll_interval):
        current = scan_directory_snapshot(directory, glob_pattern)
        for ev in diff_fs_snapshots(previous, current):
            emit({"trigger_kind": "fs_watch", "directory": str(directory), **ev, "observed_at": time.time()})
        previous = current


def _audio_capture_command(sample_rate: int, device: str | None) -> list[str]:
    if device is not None and shutil.which("ffmpeg"):
        if platform.system() == "Darwin":
            return ["ffmpeg", "-loglevel", "quiet", "-f", "avfoundation", "-i", device,
                    "-ac", "1", "-ar", str(sample_rate), "-f", "s16le", "pipe:1"]
        return ["ffmpeg", "-loglevel", "quiet", "-f", "alsa", "-i", device,
                "-ac", "1", "-ar", str(sample_rate), "-f", "s16le", "pipe:1"]
    if device is not None and shutil.which("arecord"):
        return ["arecord", "-q", "-D", device, "-t", "raw", "-r", str(sample_rate), "-f", "S16_LE", "-c", "1"]
    if shutil.which("rec"):
        return ["rec", "-q", "-t", "raw", "-r", str(sample_rate), "-e", "signed", "-b", "16", "-c", "1", "-"]
    if shutil.which("ffmpeg"):
        if platform.system() == "Darwin":
            return ["ffmpeg", "-loglevel", "quiet", "-f", "avfoundation", "-i", ":0",
                    "-ac", "1", "-ar", str(sample_rate), "-f", "s16le", "pipe:1"]
        return ["ffmpeg", "-loglevel", "quiet", "-f", "alsa", "-i", "default",
                "-ac", "1", "-ar", str(sample_rate), "-f", "s16le", "pipe:1"]
    if shutil.which("arecord"):
        return ["arecord", "-q", "-t", "raw", "-r", str(sample_rate), "-f", "S16_LE", "-c", "1"]
    raise RuntimeError("Audio capture requires `rec` (sox), `ffmpeg`, or `arecord` in PATH")


def _stop_subprocess(proc: subprocess.Popen[bytes]) -> None:
    if proc.poll() is not None:
        return
    try:
        proc.terminate()
    except OSError:
        return
    try:
        proc.wait(timeout=1.5)
    except subprocess.TimeoutExpired:
        try:
            proc.kill()
        except OSError:
            pass
        try:
            proc.wait(timeout=1.5)
        except subprocess.TimeoutExpired:
            pass


def run_audio_frequency_watcher(
    *,
    detector: GoertzelFrequencyDetector,
    emit: EmitFn,
    stop: threading.Event,
    cooldown_sec: float = 1.5,
    frame_ms: int = 100,
    device: str | None = None,
    pcm_stream: Any = None,
) -> None:
    """Continuously analyze live PCM16 audio frames for exact Hz tones, DTMF, or peaks."""
    if frame_ms <= 0:
        raise ValueError(f"frame_ms must be positive, got {frame_ms}")
    frame_bytes = int(detector.sample_rate * (frame_ms / 1000.0)) * 2
    if frame_bytes < 4:
        raise ValueError("Audio frame must contain at least 2 PCM16 samples")
    proc: subprocess.Popen[bytes] | None = None
    stream = pcm_stream
    done = threading.Event()
    if stream is None:
        cmd = _audio_capture_command(detector.sample_rate, device)
        proc = subprocess.Popen(cmd, stdout=subprocess.PIPE, stderr=subprocess.DEVNULL)
        stream = proc.stdout

        def _watch_stop() -> None:
            while not done.is_set():
                if stop.wait(0.2):
                    _stop_subprocess(proc)
                    return

        threading.Thread(target=_watch_stop, name="audio-stop-reaper", daemon=True).start()
    last_emit = 0.0
    try:
        while not stop.is_set() and stream is not None:
            chunk = stream.read(frame_bytes)
            if not chunk or len(chunk) < frame_bytes:
                break
            hit = detector.analyze_pcm16(chunk)
            now = time.time()
            if hit is not None and (now - last_emit) >= cooldown_sec:
                last_emit = now
                emit({**hit.to_payload(), "observed_at": now})
    finally:
        done.set()
        if proc is not None:
            _stop_subprocess(proc)
            if proc.stdout is not None:
                try:
                    proc.stdout.close()
                except OSError:
                    pass


# ── Outbound One-Shot Emitters ──────────────────────────────────────────


def send_udp(target: str, data: bytes, *, broadcast: bool = False) -> None:
    host, port = _parse_host_port(target)
    with socket.socket(socket.AF_INET, socket.SOCK_DGRAM) as s:
        if broadcast:
            s.setsockopt(socket.SOL_SOCKET, socket.SO_BROADCAST, 1)
        s.sendto(data, (host, port))


def send_tcp(target: str, data: bytes) -> None:
    host, port = _parse_host_port(target)
    with socket.create_connection((host, port), timeout=5.0) as s:
        s.sendall(data if data.endswith(b"\n") else data + b"\n")


def send_unix(socket_path: str, data: bytes) -> None:
    with socket.socket(socket.AF_UNIX, socket.SOCK_STREAM) as s:
        s.connect(socket_path)
        s.sendall(data if data.endswith(b"\n") else data + b"\n")


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description="MASC Multi-Protocol Patchbay Signal Trigger Bridge")
    parser.add_argument("--url", help="MASC inbound webhook URL (POST /api/v1/lane-webhooks/<inst>/<binding>)")
    parser.add_argument("--secret", default=os.environ.get("MASC_WEBHOOK_SECRET", ""), help="Signing key or token")
    parser.add_argument("--protocol", default="masc_v1", choices=list(INBOUND_BRIDGE_PROTOCOLS))

    parser.add_argument("--udp-listen", help="UDP bind HOST:PORT (JSON/text/OSC/Wake-on-LAN)")
    parser.add_argument("--osc-listen", help="OSC-only UDP bind HOST:PORT")
    parser.add_argument("--osc-prefix", help="Optional OSC address prefix filter (e.g. /masc/)")
    parser.add_argument("--tcp-listen", help="TCP bind HOST:PORT (newline-delimited JSON/text)")
    parser.add_argument("--unix-socket", help="AF_UNIX local socket path")
    parser.add_argument("--http-call-listen", help="HTTP Call/Twilio/Poke bind HOST:PORT")
    parser.add_argument(
        "--http-call-token",
        default=os.environ.get("MASC_SIGNAL_HTTP_TOKEN", ""),
        help="Shared inbound bearer/X-Signal-Token required by --http-call-listen (or MASC_SIGNAL_HTTP_TOKEN)",
    )
    parser.add_argument(
        "--http-call-token-file",
        help="Read inbound token for --http-call-listen from file (strips trailing newline)",
    )
    parser.add_argument(
        "--allow-unauthenticated-local-http",
        action="store_true",
        help="Explicitly allow unauthenticated --http-call-listen on loopback addresses only",
    )
    parser.add_argument(
        "--allow-remote-bind",
        action="store_true",
        help="Allow UDP/OSC/TCP/HTTP listeners to bind non-loopback addresses (e.g. 0.0.0.0)",
    )
    parser.add_argument("--audio-freq", type=float, help="Target audio frequency in Hz (e.g. 1000)")
    parser.add_argument("--audio-dtmf", action="store_true", help="Enable DTMF dual-tone keypad decoder")
    parser.add_argument("--audio-peak-db", type=float, help="Acoustic sound peak threshold in dBFS (e.g. -20)")
    parser.add_argument("--sample-rate", type=int, help="Audio capture sample rate in Hz (auto 48000 for >=7500Hz, else 16000)")
    parser.add_argument("--audio-device", help="Optional ffmpeg/arecord audio capture device")
    parser.add_argument("--bluetooth", action="store_true", help="Watch Bluetooth device connect/disconnect")
    parser.add_argument("--bluetooth-filter", help="Optional Bluetooth device name/address filter")
    parser.add_argument("--thunderbolt-usb", action="store_true", help="Watch Thunderbolt & USB hotplug events")
    parser.add_argument("--usb-filter", help="Optional Thunderbolt/USB device filter")
    parser.add_argument("--fs-watch", help="Watch directory for file create/modify/delete events")
    parser.add_argument("--fs-glob", default="*", help="Glob pattern for --fs-watch (default: *)")
    parser.add_argument("--test-poke", action="store_true", help="Send one signed test trigger immediately and exit")

    parser.add_argument("--send-udp", help="One-shot send UDP payload to HOST:PORT")
    parser.add_argument("--send-osc", nargs="+", metavar="ARG", help="One-shot send OSC: HOST:PORT /addr [args...]")
    parser.add_argument("--send-tcp", help="One-shot send TCP line to HOST:PORT")
    parser.add_argument("--send-unix", help="One-shot send Unix socket line to PATH")
    parser.add_argument("--send-wol", nargs=2, metavar=("BROADCAST_HOST:PORT", "MAC"), help="Send Wake-on-LAN magic packet")
    parser.add_argument("--data", default='{"trigger":"manual"}', help="Payload string for one-shot --send-*")

    args = parser.parse_args(argv)

    # One-shot outbound emitters do not require --url.
    if args.send_udp:
        send_udp(args.send_udp, args.data.encode("utf-8"))
        return 0
    if args.send_osc:
        if len(args.send_osc) < 2:
            parser.error("--send-osc requires HOST:PORT /address [args...]")
        target, addr, *raw_vals = args.send_osc
        coerced: list[Any] = []
        for v in raw_vals:
            try:
                coerced.append(int(v))
            except ValueError:
                try:
                    coerced.append(float(v))
                except ValueError:
                    coerced.append(v)
        send_udp(target, encode_osc_packet(addr, *coerced))
        return 0
    if args.send_tcp:
        send_tcp(args.send_tcp, args.data.encode("utf-8"))
        return 0
    if args.send_unix:
        send_unix(args.send_unix, args.data.encode("utf-8"))
        return 0
    if args.send_wol:
        send_udp(args.send_wol[0], build_wol_magic_packet(args.send_wol[1]), broadcast=True)
        return 0

    if not args.url or not args.secret:
        parser.error("Inbound trigger listeners require --url and --secret (or MASC_WEBHOOK_SECRET)")

    sender = MascWebhookSender(url=args.url, secret=args.secret, protocol=args.protocol)

    def emit_checked(payload: dict[str, Any]) -> None:
        status, reply = sender.emit(payload)
        sys.stderr.write(f"[signal-triggers] {payload.get('trigger_kind')} -> HTTP {status} {reply}\n")
        sys.stderr.flush()
        if status >= 400:
            raise RuntimeError(f"MASC webhook rejected trigger with HTTP {status}")

    def emit(payload: dict[str, Any]) -> None:
        try:
            emit_checked(payload)
        except Exception as err:  # noqa: BLE001
            sys.stderr.write(f"[signal-triggers] delivery failed: {err}\n")
            sys.stderr.flush()

    if args.test_poke:
        status, reply = sender.emit({"trigger_kind": "call_poke", "format": "cli_poke", "observed_at": time.time()})
        print(f"HTTP {status}: {reply}")
        return 0

    stop = threading.Event()
    threads: list[threading.Thread] = []

    def spawn(name: str, target: Callable[[], None]) -> None:
        t = threading.Thread(target=target, name=name, daemon=True)
        t.start()
        threads.append(t)

    shared_rate_limiter = TokenBucketRateLimiter()
    try:
        if args.udp_listen:
            listener = UdpTriggerListener(
                _parse_host_port(args.udp_listen, allow_remote=args.allow_remote_bind),
                emit,
                allow_remote_bind=args.allow_remote_bind,
                rate_limiter=shared_rate_limiter,
            )
            sys.stderr.write(f"[signal-triggers] UDP listening on {listener.bound_addr}\n")
            spawn("udp", lambda l=listener: l.serve(stop))
        if args.osc_listen:
            osc = UdpTriggerListener(
                _parse_host_port(args.osc_listen, allow_remote=args.allow_remote_bind),
                emit,
                osc_only=True,
                osc_address_prefix=args.osc_prefix,
                allow_remote_bind=args.allow_remote_bind,
                rate_limiter=shared_rate_limiter,
            )
            sys.stderr.write(f"[signal-triggers] OSC listening on {osc.bound_addr}\n")
            spawn("osc", lambda o=osc: o.serve(stop))
        if args.tcp_listen:
            tcp = TcpTriggerListener(
                _parse_host_port(args.tcp_listen, allow_remote=args.allow_remote_bind),
                emit,
                allow_remote_bind=args.allow_remote_bind,
                rate_limiter=shared_rate_limiter,
            )
            sys.stderr.write(f"[signal-triggers] TCP listening on {tcp.bound_addr}\n")
            spawn("tcp", lambda c=tcp: c.serve(stop))
        if args.unix_socket:
            unix_l = UnixSocketTriggerListener(
                Path(args.unix_socket),
                emit,
                rate_limiter=shared_rate_limiter,
            )
            sys.stderr.write(f"[signal-triggers] Unix socket listening on {unix_l.socket_path}\n")
            spawn("unix", lambda u=unix_l: u.serve(stop))
        if args.http_call_listen:
            http_token: str | None = None
            if args.http_call_token_file:
                http_token = Path(args.http_call_token_file).read_text(encoding="utf-8").strip()
                if not http_token:
                    parser.error("--http-call-token-file is empty")
            elif args.http_call_token:
                http_token = args.http_call_token
            if not http_token and not args.allow_unauthenticated_local_http:
                parser.error(
                    "--http-call-listen requires --http-call-token, --http-call-token-file, "
                    "MASC_SIGNAL_HTTP_TOKEN, or explicit --allow-unauthenticated-local-http on loopback"
                )
            call_l = HttpCallPokeListener(
                _parse_host_port(args.http_call_listen, allow_remote=args.allow_remote_bind),
                emit_checked,
                auth_token=http_token or None,
                allow_unauthenticated_local=args.allow_unauthenticated_local_http,
                allow_remote_bind=args.allow_remote_bind,
                rate_limiter=shared_rate_limiter,
            )
            sys.stderr.write(f"[signal-triggers] HTTP Call/Poke listening on {call_l.bound_addr}\n")
            spawn("http-call", lambda h=call_l: h.serve(stop))
        if args.audio_freq is not None or args.audio_dtmf or args.audio_peak_db is not None:
            sample_rate = args.sample_rate or (48000 if (args.audio_freq or 0.0) >= 7500.0 else 16000)
            det = GoertzelFrequencyDetector(
                sample_rate=sample_rate,
                target_hz=args.audio_freq,
                dtmf=args.audio_dtmf,
                peak_db=args.audio_peak_db,
            )
            sys.stderr.write(
                f"[signal-triggers] Audio detector active (rate={sample_rate}, hz={args.audio_freq}, dtmf={args.audio_dtmf}, peak_db={args.audio_peak_db})\n"
            )
            spawn("audio", lambda d=det: run_audio_frequency_watcher(detector=d, emit=emit, stop=stop, device=args.audio_device))
        if args.bluetooth:
            sys.stderr.write("[signal-triggers] Bluetooth device watcher active\n")
            spawn("bluetooth", lambda: run_device_watcher(
                kind="bluetooth", probe=_probe_bluetooth, emit=emit, stop=stop, name_filter=args.bluetooth_filter))
        if args.thunderbolt_usb:
            sys.stderr.write("[signal-triggers] Thunderbolt/USB hotplug watcher active\n")
            spawn("thunderbolt_usb", lambda: run_device_watcher(
                kind="thunderbolt_usb", probe=_probe_thunderbolt_usb, emit=emit, stop=stop, name_filter=args.usb_filter))
        if args.fs_watch:
            validate_fs_glob_pattern(args.fs_glob)
            sys.stderr.write(f"[signal-triggers] Filesystem watcher active on {args.fs_watch}\n")
            spawn("fs_watch", lambda: run_fs_watcher(
                directory=Path(args.fs_watch), glob_pattern=args.fs_glob, emit=emit, stop=stop))
    except Exception:
        stop.set()
        for t in threads:
            t.join(timeout=2.0)
        raise

    if not threads:
        parser.error("Enable at least one trigger listener (--udp-listen, --osc-listen, --tcp-listen, --unix-socket, --audio-freq, --bluetooth, --thunderbolt-usb, --fs-watch, --http-call-listen)")

    def handle_sig(_signum: int, _frame: Any) -> None:
        stop.set()

    signal.signal(signal.SIGINT, handle_sig)
    signal.signal(signal.SIGTERM, handle_sig)
    sys.stderr.flush()
    while not stop.wait(0.5):
        pass
    for t in threads:
        t.join(timeout=2.0)
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
