"""MASC Multi-Protocol Signal Trigger Bridge & Outbound Emitter.

Listens on real network sockets (UDP, TCP, Unix, OSC, HTTP Call/Poke,
Port Knock, WebSocket, MQTT, SSE, MIDI/RTP-MIDI), audio frequency
(Hz/DTMF/peak), Bluetooth, Thunderbolt/USB, Serial/UART, Wi-Fi SSID,
filesystem changes, and Cron/Interval schedules, then forwards signed
events directly to MASC host ingress
(`/api/v1/lane-webhooks/<installation>/<binding>`) to wake Patchbay cables.

Also supports outbound one-shot signal emission (`--send-udp`, `--send-osc`,
`--send-tcp`, `--send-unix`, `--send-wol`, `--send-ws`, `--send-mqtt`,
`--send-midi`).
"""
from __future__ import annotations

import argparse
import base64
from datetime import datetime
import http.client
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
import hashlib
import hmac
import ipaddress
import json
import math
import os
from pathlib import Path
import platform
import selectors
import shutil
import signal
import socket
import ssl
import stat
import struct
import subprocess
import sys
try:
    import termios
except ImportError:  # pragma: no cover - non-POSIX
    termios = None  # type: ignore[assignment]
import threading
import time
from typing import Any, Callable
from urllib.parse import urlsplit
from urllib.request import HTTPRedirectHandler, Request, build_opener, urlopen
import uuid

sys.path.insert(0, str(Path(__file__).resolve().parent))
from detectors import (  # noqa: E402
    CronSchedule,
    GoertzelFrequencyDetector,
    MQTT_CONNACK,
    MQTT_PINGRESP,
    MQTT_PUBLISH,
    MQTT_SUBACK,
    PortKnockTracker,
    SseEventParser,
    WS_OP_BINARY,
    WS_OP_CLOSE,
    WS_OP_CONT,
    WS_OP_PING,
    WS_OP_PONG,
    WS_OP_TEXT,
    build_wol_magic_packet,
    decode_midi_bytes,
    decode_osc_packet,
    decode_udp_payload,
    diff_device_sets,
    diff_fs_snapshots,
    encode_midi_message,
    encode_osc_packet,
    mqtt_decode_publish,
    mqtt_decode_remaining_length,
    mqtt_encode_connect,
    mqtt_encode_disconnect,
    mqtt_encode_pingreq,
    mqtt_encode_puback,
    mqtt_encode_publish,
    mqtt_encode_subscribe,
    mqtt_topic_matches,
    parse_call_webhook_payload,
    parse_cron_expression,
    parse_linux_bluetoothctl,
    parse_linux_lsusb,
    parse_linux_wifi_ssid,
    parse_macos_bluetooth_json,
    parse_macos_thunderbolt_usb_json,
    parse_macos_wifi_ssid,
    scan_directory_snapshot,
    strict_json_loads,
    validate_fs_glob_pattern,
    ws_accept_key,
    ws_decode_frame,
    ws_encode_frame,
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


def _format_peer_addr(peer: tuple[Any, ...]) -> str:
    ip = str(peer[0])
    port = int(peer[1])
    return f"[{ip}]:{port}" if ":" in ip else f"{ip}:{port}"


def _open_bound_socket(
    host: str,
    port: int,
    sock_type: int,
    *,
    backlog: int | None = None,
) -> tuple[socket.socket, tuple[str, int]]:
    """Bind a TCP or UDP socket across IPv4, IPv6 (e.g. `::1`), or hostnames."""
    cleaned_host = host.strip()
    if cleaned_host.startswith("[") and cleaned_host.endswith("]"):
        cleaned_host = cleaned_host[1:-1]
    infos = socket.getaddrinfo(cleaned_host, port, socket.AF_UNSPEC, sock_type)
    last_err: OSError | None = None
    for family, stype, proto, _canon, sockaddr in infos:
        s = socket.socket(family, stype, proto)
        try:
            s.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
            if family == socket.AF_INET6 and hasattr(socket, "IPV6_V6ONLY"):
                try:
                    s.setsockopt(socket.IPPROTO_IPV6, socket.IPV6_V6ONLY, 1)
                except OSError:
                    pass
            s.bind(sockaddr)
            if backlog is not None:
                s.listen(backlog)
            bound = s.getsockname()
            return s, (str(bound[0]), int(bound[1]))
        except OSError as err:
            s.close()
            last_err = err
    if last_err is not None:
        raise last_err
    raise OSError(f"Could not resolve bind address {host!r}:{port}")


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
        self.sock, self.bound_addr = _open_bound_socket(
            bind_addr[0], int(bind_addr[1]), socket.SOCK_DGRAM
        )
        self.sock.settimeout(0.25)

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
                        "peer": _format_peer_addr(peer),
                        "messages": messages,
                        "observed_at": time.time(),
                    })
                else:
                    decoded = decode_udp_payload(data)
                    if not self._rate_limiter.allow():
                        continue
                    self.emit({
                        "trigger_kind": "udp",
                        "peer": _format_peer_addr(peer),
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
        self.sock, self.bound_addr = _open_bound_socket(
            bind_addr[0], int(bind_addr[1]), socket.SOCK_STREAM, backlog=16
        )
        self.sock.settimeout(0.25)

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
                        args=(conn, _format_peer_addr(peer)),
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
        host, port = server_address
        cleaned_host = host.strip()
        if cleaned_host.startswith("[") and cleaned_host.endswith("]"):
            cleaned_host = cleaned_host[1:-1]
        infos = socket.getaddrinfo(cleaned_host, port, socket.AF_UNSPEC, socket.SOCK_STREAM)
        last_err: OSError | None = None
        for family, _stype, _proto, _canon, sockaddr in infos:
            self.address_family = family
            super().__init__(sockaddr, RequestHandlerClass, bind_and_activate=False)
            try:
                if family == socket.AF_INET6 and hasattr(socket, "IPV6_V6ONLY"):
                    try:
                        self.socket.setsockopt(socket.IPPROTO_IPV6, socket.IPV6_V6ONLY, 1)
                    except OSError:
                        pass
                self.server_bind()
                self.server_activate()
                return
            except OSError as err:
                last_err = err
                self.server_close()
        raise last_err if last_err is not None else OSError(f"Failed to bind HTTP listener on {server_address!r}")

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


# ── Extended Protocol Listeners (Port Knock, WS, MQTT, SSE, MIDI, UART, Net, Cron) ──


def _recv_exact(sock: socket.socket, n: int, *, deadline: float | None = None) -> bytes:
    buf = bytearray()
    while len(buf) < n:
        if deadline is not None:
            remaining = deadline - time.monotonic()
            if remaining <= 0:
                raise socket.timeout("Timed out reading exact bytes")
            sock.settimeout(remaining)
        chunk = sock.recv(n - len(buf))
        if not chunk:
            raise EOFError("Connection closed prematurely")
        buf.extend(chunk)
    return bytes(buf)


def _reject_header_crlf(value: str, label: str) -> str:
    if "\r" in value or "\n" in value or "\x00" in value:
        raise ValueError(f"{label} must not contain CR, LF, or NUL bytes")
    return value


class _SafeSseRedirectHandler(HTTPRedirectHandler):
    """Allow only http/https redirects and strip Authorization on cross-origin redirects."""

    def redirect_request(self, req: Request, fp: Any, code: int, msg: str, headers: Any, newurl: str) -> Request | None:
        parsed_new = urlsplit(newurl)
        if parsed_new.scheme not in ("http", "https") or not parsed_new.netloc:
            raise ValueError(f"Refusing SSE redirect to unsupported URL scheme: {newurl!r}")
        new_req = super().redirect_request(req, fp, code, msg, headers, newurl)
        if new_req is None:
            return None
        parsed_old = urlsplit(req.full_url)
        if (parsed_old.scheme, parsed_old.netloc) != (parsed_new.scheme, parsed_new.netloc):
            new_req.remove_header("Authorization")
        return new_req


class PortKnockListener:
    """Real TCP or UDP socket-attempt / multi-port knock sequence listener."""

    def __init__(
        self,
        host: str,
        ports: list[int],
        emit: EmitFn,
        *,
        protocol: str = "tcp",
        window_sec: float = 10.0,
        allow_remote_bind: bool = False,
        rate_limiter: TokenBucketRateLimiter | None = None,
    ) -> None:
        _validate_bind_host(host, allow_remote_bind=allow_remote_bind)
        proto = protocol.strip().lower()
        if proto not in ("tcp", "udp"):
            raise ValueError(f"Port knock protocol must be 'tcp' or 'udp', got {protocol!r}")
        if not (1 <= len(ports) <= 16):
            raise ValueError("Port knock requires 1 to 16 ports")
        if not math.isfinite(window_sec) or window_sec <= 0:
            raise ValueError("window_sec must be a positive finite number")
        for req_port in ports:
            if not (0 <= int(req_port) <= 65535):
                raise ValueError(f"Port out of range (0-65535): {req_port}")
        self.protocol = proto
        self.emit = emit
        self._rate_limiter = rate_limiter if rate_limiter is not None else TokenBucketRateLimiter()
        self._sockets: dict[socket.socket, int] = {}
        bound_sequence: list[int] = []
        opened_by_req: dict[int, socket.socket] = {}
        try:
            for req_port in ports:
                req_int = int(req_port)
                if req_int != 0 and req_int in opened_by_req:
                    bound_sequence.append(self._sockets[opened_by_req[req_int]])
                    continue
                sock_type = socket.SOCK_STREAM if proto == "tcp" else socket.SOCK_DGRAM
                s, (_bound_ip, actual_port) = _open_bound_socket(
                    host, req_int, sock_type, backlog=16 if proto == "tcp" else None
                )
                s.setblocking(False)
                self._sockets[s] = actual_port
                if req_int != 0:
                    opened_by_req[req_int] = s
                bound_sequence.append(actual_port)
            self.bound_ports: tuple[int, ...] = tuple(bound_sequence)
            self._tracker = PortKnockTracker(self.bound_ports, window_sec=window_sec)
        except Exception:
            self.close()
            raise

    def close(self) -> None:
        for s in list(self._sockets):
            try:
                s.close()
            except OSError:
                pass
        self._sockets.clear()

    def serve(self, stop: threading.Event) -> None:
        sel = selectors.DefaultSelector()
        try:
            for s, port in self._sockets.items():
                sel.register(s, selectors.EVENT_READ, data=port)
            while not stop.is_set() and self._sockets:
                try:
                    ready = sel.select(timeout=0.25)
                except (OSError, ValueError):
                    break
                now = time.monotonic()
                for key, _mask in ready:
                    s = key.fileobj
                    assert isinstance(s, socket.socket)
                    port = int(key.data)
                    peer_ip: str | None = None
                    if self.protocol == "tcp":
                        try:
                            conn, peer = s.accept()
                        except OSError:
                            continue
                        try:
                            peer_ip = str(peer[0])
                        finally:
                            conn.close()
                    else:
                        try:
                            _data, peer = s.recvfrom(1024)
                            peer_ip = str(peer[0])
                        except OSError:
                            continue
                    if peer_ip is not None and self._tracker.record_knock(peer_ip, port, now):
                        if self._rate_limiter.allow():
                            self.emit({
                                "trigger_kind": "port_knock",
                                "protocol": self.protocol,
                                "peer": peer_ip,
                                "sequence": list(self.bound_ports),
                                "observed_at": time.time(),
                            })
        finally:
            sel.close()
            self.close()


class WebSocketTriggerListener:
    """Real pure-Python RFC 6455 WebSocket server forwarding text/binary frames to MASC."""

    def __init__(
        self,
        bind_addr: tuple[str, int],
        emit: EmitFn,
        *,
        auth_token: str | None = None,
        allow_unauthenticated_local: bool = False,
        allow_remote_bind: bool = False,
        max_payload: int = 65536,
        max_clients: int = 32,
        max_frames_per_connection: int = 256,
        idle_timeout_sec: float = 60.0,
        rate_limiter: TokenBucketRateLimiter | None = None,
    ) -> None:
        _validate_bind_host(bind_addr[0], allow_remote_bind=allow_remote_bind)
        cleaned_token = auth_token.strip() if auth_token is not None else ""
        if not cleaned_token:
            if not allow_unauthenticated_local:
                raise ValueError(
                    "WebSocketTriggerListener requires auth_token unless "
                    "allow_unauthenticated_local=True on a loopback address"
                )
            if not _is_loopback_host(bind_addr[0]):
                raise ValueError(
                    "allow_unauthenticated_local=True is only permitted on loopback addresses"
                )
            expected_bytes: bytes | None = None
        else:
            expected_bytes = cleaned_token.encode("utf-8")
        self.emit = emit
        self._expected_token = expected_bytes
        self.max_payload = max_payload
        self.max_frames = max_frames_per_connection
        self.idle_timeout_sec = idle_timeout_sec
        self._client_slots = threading.BoundedSemaphore(max_clients)
        self._rate_limiter = rate_limiter if rate_limiter is not None else TokenBucketRateLimiter()
        self.sock, self.bound_addr = _open_bound_socket(
            bind_addr[0], int(bind_addr[1]), socket.SOCK_STREAM, backlog=16
        )
        self.sock.settimeout(0.25)

    def close(self) -> None:
        try:
            self.sock.close()
        except OSError:
            pass

    def _is_authorized(self, headers: dict[str, list[str]]) -> bool:
        if self._expected_token is None:
            return True
        auth_vals = headers.get("authorization", [])
        sig_vals = headers.get("x-signal-token", [])
        if len(auth_vals) > 1 or len(sig_vals) > 1:
            return False
        candidates: list[str] = []
        if auth_vals:
            parts = auth_vals[0].strip().split(None, 1)
            if len(parts) != 2 or parts[0].lower() != "bearer" or not parts[1]:
                return False
            candidates.append(parts[1])
        if sig_vals:
            if not sig_vals[0]:
                return False
            candidates.append(sig_vals[0])
        if not candidates:
            return False
        return all(hmac.compare_digest(c.encode("utf-8"), self._expected_token) for c in candidates)

    def _handle_client(self, conn: socket.socket, peer_label: str, stop: threading.Event) -> None:
        try:
            with conn:
                handshake_deadline = time.monotonic() + 5.0
                req_buf = bytearray()
                while b"\r\n\r\n" not in req_buf:
                    remaining = handshake_deadline - time.monotonic()
                    if remaining <= 0:
                        return
                    conn.settimeout(min(0.5, remaining))
                    try:
                        chunk = conn.recv(4096)
                    except socket.timeout:
                        if stop.is_set():
                            return
                        continue
                    if not chunk:
                        return
                    req_buf.extend(chunk)
                    if len(req_buf) > 8192 and b"\r\n\r\n" not in req_buf[:8192]:
                        conn.sendall(b"HTTP/1.1 431 Request Header Fields Too Large\r\nConnection: close\r\n\r\n")
                        return
                head_end = req_buf.index(b"\r\n\r\n")
                if head_end > 8192:
                    conn.sendall(b"HTTP/1.1 431 Request Header Fields Too Large\r\nConnection: close\r\n\r\n")
                    return
                head_text = bytes(req_buf[:head_end]).decode("iso-8859-1", "replace")
                leftover = bytearray(req_buf[head_end + 4:])
                lines = head_text.split("\r\n")
                if not lines or not lines[0].startswith("GET "):
                    conn.sendall(b"HTTP/1.1 405 Method Not Allowed\r\nConnection: close\r\n\r\n")
                    return
                headers: dict[str, list[str]] = {}
                for line in lines[1:]:
                    if ":" in line:
                        k, v = line.split(":", 1)
                        headers.setdefault(k.strip().lower(), []).append(v.strip())
                if "origin" in headers:
                    conn.sendall(b"HTTP/1.1 403 Forbidden\r\nConnection: close\r\n\r\n")
                    return
                sec_fetch_vals = [v.lower() for v in headers.get("sec-fetch-site", [])]
                if any(v == "cross-site" for v in sec_fetch_vals):
                    conn.sendall(b"HTTP/1.1 403 Forbidden\r\nConnection: close\r\n\r\n")
                    return
                if not self._is_authorized(headers):
                    conn.sendall(
                        b"HTTP/1.1 401 Unauthorized\r\nWWW-Authenticate: Bearer\r\nConnection: close\r\n\r\n"
                    )
                    return
                upgrade_vals = headers.get("upgrade", [])
                conn_tokens = {
                    tok.strip().lower()
                    for hdr in headers.get("connection", [])
                    for tok in hdr.split(",")
                    if tok.strip()
                }
                ver_vals = headers.get("sec-websocket-version", [])
                key_vals = headers.get("sec-websocket-key", [])
                if (
                    len(upgrade_vals) != 1
                    or upgrade_vals[0].lower() != "websocket"
                    or "upgrade" not in conn_tokens
                    or ver_vals != ["13"]
                    or len(key_vals) != 1
                ):
                    conn.sendall(b"HTTP/1.1 400 Bad Request\r\nConnection: close\r\n\r\n")
                    return
                try:
                    accept = ws_accept_key(key_vals[0])
                except ValueError:
                    conn.sendall(b"HTTP/1.1 400 Bad Request\r\nConnection: close\r\n\r\n")
                    return
                handshake = (
                    "HTTP/1.1 101 Switching Protocols\r\n"
                    "Upgrade: websocket\r\n"
                    "Connection: Upgrade\r\n"
                    f"Sec-WebSocket-Accept: {accept}\r\n\r\n"
                ).encode("ascii")
                conn.sendall(handshake)

                def read_exact_with_deadline(n: int, frame_deadline: float) -> bytes:
                    while len(leftover) < n:
                        rem = frame_deadline - time.monotonic()
                        if rem <= 0 or stop.is_set():
                            raise socket.timeout("Frame read deadline exceeded")
                        conn.settimeout(min(0.5, rem))
                        try:
                            more = conn.recv(max(4096, n - len(leftover)))
                        except socket.timeout:
                            continue
                        if not more:
                            raise EOFError("WebSocket peer disconnected")
                        leftover.extend(more)
                    out = bytes(leftover[:n])
                    del leftover[:n]
                    return out

                frames_handled = 0
                last_activity = time.monotonic()
                frag_opcode: int | None = None
                frag_buf = bytearray()
                while not stop.is_set() and frames_handled < self.max_frames:
                    # Wait cleanly for at least 1 byte before entering frame decoding so
                    # idle timeouts never tear a frame header mid-stream.
                    while not leftover:
                        if stop.is_set() or (time.monotonic() - last_activity) >= self.idle_timeout_sec:
                            return
                        conn.settimeout(0.5)
                        try:
                            more = conn.recv(4096)
                        except socket.timeout:
                            continue
                        except OSError:
                            return
                        if not more:
                            return
                        leftover.extend(more)

                    frame_deadline = time.monotonic() + 5.0
                    try:
                        fin, opcode, payload = ws_decode_frame(
                            lambda n, dl=frame_deadline: read_exact_with_deadline(n, dl),
                            require_masked=True,
                            max_payload=self.max_payload,
                        )
                    except (EOFError, OSError, ValueError, socket.timeout):
                        break
                    last_activity = time.monotonic()
                    frames_handled += 1
                    if opcode == WS_OP_CLOSE:
                        try:
                            conn.sendall(ws_encode_frame(b"", opcode=WS_OP_CLOSE, mask=False))
                        except OSError:
                            pass
                        break
                    if opcode == WS_OP_PING:
                        if not self._rate_limiter.allow():
                            break
                        try:
                            conn.sendall(ws_encode_frame(payload[:125], opcode=WS_OP_PONG, mask=False))
                        except OSError:
                            break
                        continue
                    if opcode == WS_OP_PONG:
                        if not self._rate_limiter.allow():
                            break
                        continue

                    if opcode in (WS_OP_TEXT, WS_OP_BINARY):
                        if frag_opcode is not None:
                            break  # RFC 6455 §5.4: interleaved data frame during fragmentation
                        if not fin:
                            frag_opcode = opcode
                            frag_buf = bytearray(payload)
                            continue
                        msg_opcode = opcode
                        msg_payload = payload
                    elif opcode == WS_OP_CONT:
                        if frag_opcode is None:
                            break  # Unexpected continuation frame
                        if len(frag_buf) + len(payload) > self.max_payload:
                            break
                        frag_buf.extend(payload)
                        if not fin:
                            continue
                        msg_opcode = frag_opcode
                        msg_payload = bytes(frag_buf)
                        frag_opcode = None
                        frag_buf.clear()
                    else:
                        break

                    if not self._rate_limiter.allow():
                        continue
                    if msg_opcode == WS_OP_TEXT:
                        text = msg_payload.decode("utf-8", "replace").strip()
                        try:
                            body: dict[str, Any] = {"format": "json", "data": strict_json_loads(text)}
                        except (json.JSONDecodeError, ValueError):
                            body = {"format": "text", "text": text}
                    else:
                        body = {"format": "binary", "hex": msg_payload.hex(), "bytes": len(msg_payload)}
                    self.emit({
                        "trigger_kind": "websocket",
                        "peer": peer_label,
                        **body,
                        "observed_at": time.time(),
                    })
        except (OSError, ValueError):
            pass
        finally:
            self._client_slots.release()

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
                        args=(conn, _format_peer_addr(peer), stop),
                        daemon=True,
                    ).start()
                except Exception:  # noqa: BLE001
                    self._client_slots.release()
                    conn.close()
        finally:
            self.close()


def run_mqtt_subscriber(
    *,
    broker: str,
    topics: list[str],
    emit: EmitFn,
    stop: threading.Event,
    username: str | None = None,
    password: str | None = None,
    tls: bool = False,
    keepalive: int = 30,
    rate_limiter: TokenBucketRateLimiter | None = None,
) -> None:
    """Real pure-Python MQTT 3.1.1 subscriber forwarding PUBLISH messages to MASC."""
    host, port = _parse_host_port(broker)
    if password is not None and username is None:
        raise ValueError("MQTT password requires username (MQTT 3.1.1 §3.1.2.9)")
    if not topics:
        raise ValueError("MQTT subscriber requires at least one topic")
    subscribe_packet = mqtt_encode_subscribe(1, topics, qos=0)
    limiter = rate_limiter if rate_limiter is not None else TokenBucketRateLimiter()
    backoff = 1.0
    last_err_log = 0.0
    while not stop.is_set():
        raw_sock: socket.socket | None = None
        sock: socket.socket | None = None
        try:
            raw_sock = socket.create_connection((host, port), timeout=5.0)
            if tls:
                ctx = ssl.create_default_context()
                sock = ctx.wrap_socket(raw_sock, server_hostname=host)
            else:
                sock = raw_sock
            conn_deadline = time.monotonic() + 5.0
            client_id = f"masc-sig-{uuid.uuid4().hex[:10]}"
            sock.settimeout(5.0)
            sock.sendall(mqtt_encode_connect(client_id, keepalive=keepalive, username=username, password=password))
            hdr = _recv_exact(sock, 2, deadline=conn_deadline)
            if (hdr[0] >> 4) != MQTT_CONNACK or hdr[1] != 2:
                raise RuntimeError("Invalid MQTT CONNACK header")
            connack = _recv_exact(sock, 2, deadline=conn_deadline)
            if connack[1] != 0:
                raise RuntimeError(f"MQTT broker refused connection (code={connack[1]})")
            sock.sendall(subscribe_packet)
            sock.settimeout(0.5)
            last_ping = time.monotonic()
            awaiting_pingresp_since: float | None = None
            backoff = 1.0
            while not stop.is_set():
                now = time.monotonic()
                if awaiting_pingresp_since is not None and (now - awaiting_pingresp_since) >= max(5.0, float(keepalive)):
                    raise RuntimeError("MQTT keepalive PINGRESP timed out")
                if awaiting_pingresp_since is None and (now - last_ping) >= max(5.0, keepalive * 0.6):
                    sock.sendall(mqtt_encode_pingreq())
                    last_ping = now
                    awaiting_pingresp_since = now
                try:
                    first = sock.recv(1)
                except socket.timeout:
                    continue
                if not first:
                    break
                pkt_type = first[0] >> 4
                flags = first[0] & 0x0F
                pkt_deadline = time.monotonic() + 5.0
                rem_len = mqtt_decode_remaining_length(lambda n, dl=pkt_deadline: _recv_exact(sock, n, deadline=dl))
                body = _recv_exact(sock, rem_len, deadline=pkt_deadline) if rem_len > 0 else b""
                sock.settimeout(0.5)
                if pkt_type == MQTT_PUBLISH:
                    decoded = mqtt_decode_publish(flags, body)
                    if decoded.get("qos") == 1 and "packet_id" in decoded:
                        sock.sendall(mqtt_encode_puback(int(decoded["packet_id"])))
                    pub_topic = str(decoded.get("topic") or "")
                    if not any(mqtt_topic_matches(pat, pub_topic) for pat in topics):
                        continue
                    if limiter.allow():
                        emit({
                            "trigger_kind": "mqtt",
                            "broker": broker,
                            **decoded,
                            "observed_at": time.time(),
                        })
                elif pkt_type == MQTT_SUBACK:
                    if len(body) < 3 or any(rc == 0x80 for rc in body[2:]):
                        raise RuntimeError("MQTT broker rejected topic subscription (SUBACK 0x80)")
                elif pkt_type == MQTT_PINGRESP:
                    awaiting_pingresp_since = None
            try:
                sock.sendall(mqtt_encode_disconnect())
            except OSError:
                pass
        except (OSError, EOFError, ValueError, RuntimeError) as err:
            now = time.monotonic()
            if (now - last_err_log) >= 5.0:
                sys.stderr.write(f"[signal-triggers] MQTT reconnect ({broker}): {err}\n")
                sys.stderr.flush()
                last_err_log = now
        finally:
            if sock is not None:
                try:
                    sock.close()
                except OSError:
                    pass
            elif raw_sock is not None:
                try:
                    raw_sock.close()
                except OSError:
                    pass
        if not stop.is_set():
            stop.wait(backoff)
            backoff = min(15.0, backoff * 2.0)


def run_sse_subscriber(
    *,
    url: str,
    emit: EmitFn,
    stop: threading.Event,
    event_filter: str | None = None,
    auth_token: str | None = None,
    rate_limiter: TokenBucketRateLimiter | None = None,
    connect_timeout: float = 5.0,
) -> None:
    """Real Server-Sent Events (`text/event-stream`) subscriber with reconnect backoff."""
    parsed = urlsplit(url)
    if parsed.scheme not in ("http", "https") or not parsed.netloc:
        raise ValueError(f"SSE URL must use http:// or https://, got {url!r}")
    if auth_token is not None:
        _reject_header_crlf(auth_token, "SSE auth_token")
    opener = build_opener(_SafeSseRedirectHandler())
    limiter = rate_limiter if rate_limiter is not None else TokenBucketRateLimiter()
    parser = SseEventParser()
    backoff = 1.0
    last_err_log = 0.0
    max_sse_line = 262144
    while not stop.is_set():
        parser.reset_event()
        headers: dict[str, str] = {
            "Accept": "text/event-stream",
            "Cache-Control": "no-cache",
        }
        if auth_token:
            headers["Authorization"] = f"Bearer {auth_token}"
        if parser.last_event_id:
            headers["Last-Event-ID"] = parser.last_event_id
        req = Request(url, headers=headers, method="GET")
        try:
            with opener.open(req, timeout=connect_timeout) as resp:
                backoff = 1.0
                # Clear the initial connect timeout before streaming so idle SSE
                # periods do not poison urllib's SocketIO wrapper with
                # `_timeout_occurred = True`. A watcher thread interrupts the
                # blocking read immediately when `stop` is signalled.
                raw_sock = getattr(
                    getattr(getattr(resp, "fp", None), "raw", None), "_sock", None
                )
                stream_done = threading.Event()
                stopper: threading.Thread | None = None
                if isinstance(raw_sock, socket.socket):
                    try:
                        raw_sock.setsockopt(socket.SOL_SOCKET, socket.SO_KEEPALIVE, 1)
                    except OSError:
                        pass
                    raw_sock.settimeout(None)

                    def _close_on_stop(sock_obj: socket.socket = raw_sock) -> None:
                        while not stream_done.is_set():
                            if stop.wait(0.1):
                                # Call base socket.socket.shutdown so SSLSocket._sslobj is
                                # never mutated cross-thread and leave resp.close()/sock.close()
                                # to the reader thread's context manager.
                                try:
                                    socket.socket.shutdown(sock_obj, socket.SHUT_RDWR)
                                except OSError:
                                    pass
                                return

                    stopper = threading.Thread(target=_close_on_stop, daemon=True)
                    stopper.start()
                try:
                    skipping_long_line = False
                    while not stop.is_set():
                        raw_line = resp.readline(max_sse_line + 1)
                        if not raw_line:
                            break
                        if skipping_long_line:
                            if raw_line.endswith(b"\n"):
                                skipping_long_line = False
                            continue
                        if len(raw_line) > max_sse_line or (
                            len(raw_line) == max_sse_line and not raw_line.endswith(b"\n")
                        ):
                            parser.mark_oversized()
                            if not raw_line.endswith(b"\n"):
                                skipping_long_line = True
                            continue
                        ev = parser.feed_line(raw_line.decode("utf-8", "replace"))
                        if ev is None:
                            continue
                        if event_filter and ev.get("event") != event_filter:
                            continue
                        if limiter.allow():
                            emit({
                                "trigger_kind": "sse",
                                "url": url,
                                **ev,
                                "observed_at": time.time(),
                            })
                finally:
                    stream_done.set()
                    if stopper is not None:
                        stopper.join(timeout=1.0)
        except (OSError, ValueError, http.client.HTTPException) as err:
            if not stop.is_set():
                now = time.monotonic()
                if (now - last_err_log) >= 5.0:
                    sys.stderr.write(f"[signal-triggers] SSE reconnect ({url}): {err}\n")
                    sys.stderr.flush()
                    last_err_log = now
        if not stop.is_set():
            wait_sec = (parser.retry_ms / 1000.0) if parser.retry_ms is not None else backoff
            stop.wait(max(0.2, min(15.0, wait_sec)))
            backoff = min(15.0, backoff * 2.0)


class MidiUdpTriggerListener:
    """Real UDP raw MIDI 1.0 & RTP-MIDI (Apple Network MIDI) listener."""

    def __init__(
        self,
        bind_addr: tuple[str, int],
        emit: EmitFn,
        *,
        channel_filter: int | None = None,
        note_filter: int | None = None,
        allow_remote_bind: bool = False,
        rate_limiter: TokenBucketRateLimiter | None = None,
    ) -> None:
        _validate_bind_host(bind_addr[0], allow_remote_bind=allow_remote_bind)
        if channel_filter is not None and not (1 <= channel_filter <= 16):
            raise ValueError(f"MIDI channel_filter must be 1..16, got {channel_filter}")
        if note_filter is not None and not (0 <= note_filter <= 127):
            raise ValueError(f"MIDI note_filter must be 0..127, got {note_filter}")
        self.emit = emit
        self.channel_filter = channel_filter
        self.note_filter = note_filter
        self._rate_limiter = rate_limiter if rate_limiter is not None else TokenBucketRateLimiter()
        self.sock, self.bound_addr = _open_bound_socket(
            bind_addr[0], int(bind_addr[1]), socket.SOCK_DGRAM
        )
        self.sock.settimeout(0.25)

    def close(self) -> None:
        try:
            self.sock.close()
        except OSError:
            pass

    def serve(self, stop: threading.Event) -> None:
        try:
            while not stop.is_set():
                try:
                    data, peer = self.sock.recvfrom(4096)
                except socket.timeout:
                    continue
                except OSError:
                    break
                messages = decode_midi_bytes(data)
                if self.channel_filter is not None:
                    messages = [m for m in messages if m.get("channel") == self.channel_filter]
                if self.note_filter is not None:
                    messages = [m for m in messages if m.get("note") == self.note_filter]
                if not messages:
                    continue
                if not self._rate_limiter.allow():
                    continue
                self.emit({
                    "trigger_kind": "midi",
                    "peer": _format_peer_addr(peer),
                    "messages": messages,
                    "observed_at": time.time(),
                })
        finally:
            self.close()


def _configure_serial_termios(fd: int, baudrate: int) -> None:
    if termios is None or not os.isatty(fd):
        return
    baud_const = getattr(termios, f"B{baudrate}", None)
    if baud_const is None:
        raise ValueError(f"Unsupported serial baudrate: {baudrate}")
    attrs = termios.tcgetattr(fd)
    attrs[0] = 0  # iflag: raw input
    attrs[1] = 0  # oflag: raw output
    attrs[2] = (attrs[2] & ~(termios.CSIZE | termios.PARENB | termios.CSTOPB)) | termios.CS8 | termios.CREAD | termios.CLOCAL
    attrs[3] = 0  # lflag: non-canonical, no echo
    attrs[4] = baud_const  # ispeed
    attrs[5] = baud_const  # ospeed
    termios.tcsetattr(fd, termios.TCSANOW, attrs)


def run_serial_uart_watcher(
    *,
    device: str,
    emit: EmitFn,
    stop: threading.Event,
    baudrate: int = 115200,
    max_line_bytes: int = 65536,
    fd: int | None = None,
    configure_termios: bool = True,
    rate_limiter: TokenBucketRateLimiter | None = None,
) -> None:
    """Read newline-delimited JSON/text frames from a POSIX serial/UART character device."""
    if max_line_bytes <= 0:
        raise ValueError(f"max_line_bytes must be positive, got {max_line_bytes}")
    limiter = rate_limiter if rate_limiter is not None else TokenBucketRateLimiter()
    owned_fd = fd is None
    active_fd = os.open(device, os.O_RDONLY | os.O_NOCTTY | os.O_NONBLOCK) if fd is None else fd
    sel: selectors.BaseSelector | None = None
    try:
        st = os.fstat(active_fd)
        if not stat.S_ISCHR(st.st_mode):
            raise PermissionError(f"Refusing to open non-character-device serial path: {device}")
        if configure_termios:
            _configure_serial_termios(active_fd, baudrate)
        sel = selectors.DefaultSelector()
        sel.register(active_fd, selectors.EVENT_READ)
        buf = bytearray()
        oversized = False
        while not stop.is_set():
            try:
                ready = sel.select(timeout=0.25)
            except (OSError, ValueError):
                break
            if not ready:
                continue
            try:
                chunk = os.read(active_fd, 4096)
            except BlockingIOError:
                continue
            except OSError:
                break
            if not chunk:
                break
            buf.extend(chunk)
            while b"\n" in buf:
                nl = buf.index(b"\n")
                raw_line = bytes(buf[:nl])
                del buf[: nl + 1]
                if oversized or len(raw_line) > max_line_bytes:
                    oversized = False
                    continue
                text = raw_line.decode("utf-8", "replace").strip()
                if not text or not limiter.allow():
                    continue
                try:
                    payload: dict[str, Any] = {"format": "json", "data": strict_json_loads(text)}
                except (json.JSONDecodeError, ValueError):
                    payload = {"format": "text", "text": text}
                emit({
                    "trigger_kind": "serial_uart",
                    "device": device,
                    "baudrate": baudrate,
                    **payload,
                    "observed_at": time.time(),
                })
            if len(buf) > max_line_bytes:
                buf.clear()
                oversized = True
    finally:
        if sel is not None:
            sel.close()
        if owned_fd:
            try:
                os.close(active_fd)
            except OSError:
                pass


def _detect_macos_wifi_interface() -> str:
    try:
        out = subprocess.check_output(
            ["networksetup", "-listallhardwareports"],
            stderr=subprocess.DEVNULL,
            timeout=5,
        ).decode("utf-8", "replace")
        lines = out.splitlines()
        for idx, line in enumerate(lines):
            if "Wi-Fi" in line or "AirPort" in line:
                for sub in lines[idx + 1:idx + 4]:
                    if sub.strip().startswith("Device:"):
                        dev = sub.split(":", 1)[1].strip()
                        if dev:
                            return dev
    except (OSError, subprocess.SubprocessError):
        pass
    return "en0"


def _probe_wifi_ssid() -> str | None:
    if platform.system() == "Darwin":
        iface = _detect_macos_wifi_interface()
        res = subprocess.run(
            ["networksetup", "-getairportnetwork", iface],
            stdout=subprocess.PIPE,
            stderr=subprocess.DEVNULL,
            timeout=5,
            check=False,
        )
        out = res.stdout.decode("utf-8", "replace")
        if "You are not associated" in out:
            return None
        ssid = parse_macos_wifi_ssid(out)
        if ssid is not None:
            return ssid
        res2 = subprocess.run(
            ["ipconfig", "getsummary", iface],
            stdout=subprocess.PIPE,
            stderr=subprocess.DEVNULL,
            timeout=5,
            check=False,
        )
        if res2.returncode != 0:
            return None
        return parse_macos_wifi_ssid(res2.stdout.decode("utf-8", "replace"))
    if shutil.which("iwgetid"):
        res = subprocess.run(
            ["iwgetid", "-r"],
            stdout=subprocess.PIPE,
            stderr=subprocess.DEVNULL,
            timeout=5,
            check=False,
        )
        out = res.stdout.decode("utf-8", "replace").strip()
        return out or None
    env = {**os.environ, "LC_ALL": "C"}
    res = subprocess.run(
        ["nmcli", "-t", "-f", "active,ssid", "dev", "wifi"],
        stdout=subprocess.PIPE,
        stderr=subprocess.DEVNULL,
        timeout=5,
        env=env,
        check=False,
    )
    if res.returncode != 0:
        raise OSError("nmcli wifi probe failed")
    return parse_linux_wifi_ssid(res.stdout.decode("utf-8", "replace"), nmcli=True)


def _probe_tcp_reachable(target: tuple[str, int], timeout: float = 2.0) -> bool:
    try:
        with socket.create_connection(target, timeout=timeout):
            return True
    except OSError:
        return False


def run_net_presence_watcher(
    *,
    emit: EmitFn,
    stop: threading.Event,
    tcp_target: tuple[str, int] | None = None,
    watch_wifi: bool = False,
    poll_interval: float = 5.0,
    wifi_probe: Callable[[], str | None] = _probe_wifi_ssid,
    tcp_probe: Callable[[tuple[str, int]], bool] = _probe_tcp_reachable,
) -> None:
    """Watch LAN host TCP reachability and/or Wi-Fi SSID transitions."""
    if not math.isfinite(poll_interval) or poll_interval <= 0:
        raise ValueError(f"poll_interval must be a positive finite number, got {poll_interval}")
    prev_up: bool | None = tcp_probe(tcp_target) if tcp_target is not None else None
    prev_ssid: str | None = None
    ssid_initialized = False
    if watch_wifi:
        try:
            prev_ssid = wifi_probe()
            ssid_initialized = True
        except (OSError, subprocess.SubprocessError, ValueError):
            ssid_initialized = False
    while not stop.wait(poll_interval):
        if tcp_target is not None:
            now_up = tcp_probe(tcp_target)
            if prev_up is not None and now_up != prev_up:
                emit({
                    "trigger_kind": "net_presence",
                    "event": "online" if now_up else "offline",
                    "target": _format_peer_addr(tcp_target),
                    "observed_at": time.time(),
                })
            prev_up = now_up
        if watch_wifi:
            try:
                cur_ssid = wifi_probe()
            except (OSError, subprocess.SubprocessError, ValueError):
                continue
            if not ssid_initialized:
                prev_ssid = cur_ssid
                ssid_initialized = True
                continue
            if cur_ssid != prev_ssid:
                emit({
                    "trigger_kind": "net_presence",
                    "event": "ssid_changed",
                    "previous_ssid": prev_ssid,
                    "ssid": cur_ssid,
                    "observed_at": time.time(),
                })
                prev_ssid = cur_ssid


def run_cron_pulse_watcher(
    *,
    emit: EmitFn,
    stop: threading.Event,
    cron_schedule: CronSchedule | None = None,
    interval_sec: float | None = None,
    now_fn: Callable[[], datetime] = lambda: datetime.now().astimezone(),
) -> None:
    """Emit periodic Patchbay ticks on a 5-field cron schedule and/or fixed interval."""
    if cron_schedule is None and interval_sec is None:
        raise ValueError("Provide cron_schedule or interval_sec")
    if interval_sec is not None and (not math.isfinite(interval_sec) or interval_sec <= 0):
        raise ValueError(f"interval_sec must be a positive finite number, got {interval_sec}")
    tick = 0
    last_cron_key: tuple[int, int, int, int, int] | None = None
    next_interval = (time.monotonic() + interval_sec) if interval_sec is not None else None
    while not stop.is_set():
        now_mono = time.monotonic()
        if next_interval is not None and now_mono >= next_interval:
            tick += 1
            emit({
                "trigger_kind": "cron_pulse",
                "mode": "interval",
                "interval_sec": interval_sec,
                "tick": tick,
                "observed_at": time.time(),
            })
            assert interval_sec is not None
            # Advance on fixed cadence without accumulating wait jitter.
            next_interval += interval_sec
            now_after = time.monotonic()
            while next_interval <= now_after:
                next_interval += interval_sec
        if cron_schedule is not None:
            dt = now_fn()
            minute_key = (dt.year, dt.month, dt.day, dt.hour, dt.minute)
            if minute_key != last_cron_key and cron_schedule.matches(dt):
                last_cron_key = minute_key
                tick += 1
                emit({
                    "trigger_kind": "cron_pulse",
                    "mode": "cron",
                    "expression": cron_schedule.expression,
                    "tick": tick,
                    "observed_at": time.time(),
                })
        if next_interval is not None:
            wait_step = max(0.01, min(0.25, next_interval - time.monotonic()))
        else:
            wait_step = 0.25
        stop.wait(wait_step)


# ── Outbound One-Shot Emitters ──────────────────────────────────────────


def send_udp(target: str, data: bytes, *, broadcast: bool = False) -> None:
    host, port = _parse_host_port(target)
    infos = socket.getaddrinfo(host, port, socket.AF_UNSPEC, socket.SOCK_DGRAM)
    last_err: OSError | None = None
    for family, stype, proto, _canon, sockaddr in infos:
        try:
            with socket.socket(family, stype, proto) as s:
                if broadcast and family == socket.AF_INET:
                    s.setsockopt(socket.SOL_SOCKET, socket.SO_BROADCAST, 1)
                s.sendto(data, sockaddr)
                return
        except OSError as err:
            last_err = err
    if last_err is not None:
        raise last_err
    raise OSError(f"Could not resolve UDP target {target!r}")


def send_tcp(target: str, data: bytes) -> None:
    host, port = _parse_host_port(target)
    with socket.create_connection((host, port), timeout=5.0) as s:
        s.sendall(data if data.endswith(b"\n") else data + b"\n")


def send_unix(socket_path: str, data: bytes) -> None:
    with socket.socket(socket.AF_UNIX, socket.SOCK_STREAM) as s:
        s.settimeout(5.0)
        s.connect(socket_path)
        s.sendall(data if data.endswith(b"\n") else data + b"\n")


def send_ws(url: str, data: bytes, *, token: str | None = None) -> None:
    """One-shot pure-Python RFC 6455 WebSocket client frame sender (`ws://` / `wss://`)."""
    parsed = urlsplit(url)
    if parsed.scheme not in ("ws", "wss") or not parsed.hostname:
        raise ValueError(f"WebSocket URL must use ws:// or wss://, got {url!r}")
    hostname = _reject_header_crlf(parsed.hostname, "WebSocket hostname")
    port = parsed.port or (443 if parsed.scheme == "wss" else 80)
    path = _reject_header_crlf(parsed.path or "/", "WebSocket path")
    if parsed.query:
        path = f"{path}?{_reject_header_crlf(parsed.query, 'WebSocket query')}"
    if token is not None:
        _reject_header_crlf(token, "WebSocket token")
    ws_key = base64.b64encode(os.urandom(16)).decode("ascii")
    expected_accept = ws_accept_key(ws_key)
    raw = socket.create_connection((hostname, port), timeout=5.0)
    sock: socket.socket = raw
    try:
        if parsed.scheme == "wss":
            sock = ssl.create_default_context().wrap_socket(raw, server_hostname=hostname)
        sock.settimeout(5.0)
        formatted_host = f"[{hostname}]" if ":" in hostname else hostname
        default_port = 443 if parsed.scheme == "wss" else 80
        host_hdr = formatted_host if port == default_port else f"{formatted_host}:{port}"
        req_lines = [
            f"GET {path} HTTP/1.1",
            f"Host: {host_hdr}",
            "Upgrade: websocket",
            "Connection: Upgrade",
            f"Sec-WebSocket-Key: {ws_key}",
            "Sec-WebSocket-Version: 13",
        ]
        if token:
            req_lines.append(f"Authorization: Bearer {token}")
        sock.sendall(("\r\n".join(req_lines) + "\r\n\r\n").encode("ascii"))
        resp = bytearray()
        handshake_deadline = time.monotonic() + 5.0
        while b"\r\n\r\n" not in resp:
            if len(resp) >= 8192:
                raise RuntimeError("WebSocket handshake response too large")
            remaining = handshake_deadline - time.monotonic()
            if remaining <= 0:
                raise TimeoutError("WebSocket handshake timed out")
            sock.settimeout(remaining)
            chunk = sock.recv(4096)
            if not chunk:
                raise EOFError("WebSocket server closed before handshake")
            resp.extend(chunk)
        head = bytes(resp[:resp.index(b"\r\n\r\n")]).decode("iso-8859-1", "replace")
        lines = head.split("\r\n")
        status_parts = lines[0].split(" ", 2) if lines else []
        if len(status_parts) < 2 or status_parts[0] != "HTTP/1.1" or status_parts[1] != "101":
            raise RuntimeError(f"WebSocket upgrade rejected: {lines[0] if lines else 'empty'}")
        resp_headers = {
            k.strip().lower(): v.strip()
            for line in lines[1:]
            if ":" in line
            for k, v in [line.split(":", 1)]
        }
        conn_tokens = {t.strip().lower() for t in resp_headers.get("connection", "").split(",") if t.strip()}
        if resp_headers.get("upgrade", "").lower() != "websocket" or "upgrade" not in conn_tokens:
            raise RuntimeError("WebSocket server response missing Upgrade/Connection headers")
        if resp_headers.get("sec-websocket-accept") != expected_accept:
            raise RuntimeError("WebSocket Sec-WebSocket-Accept mismatch")
        sock.settimeout(5.0)
        sock.sendall(ws_encode_frame(data, opcode=WS_OP_TEXT, mask=True))
        sock.sendall(ws_encode_frame(b"", opcode=WS_OP_CLOSE, mask=True))
    finally:
        sock.close()


def send_mqtt(
    target: str,
    topic: str,
    data: bytes,
    *,
    username: str | None = None,
    password: str | None = None,
    tls: bool = False,
) -> None:
    """One-shot pure-Python MQTT 3.1.1 publisher (`CONNECT` -> `PUBLISH` -> `DISCONNECT`)."""
    host, port = _parse_host_port(target)
    raw = socket.create_connection((host, port), timeout=5.0)
    sock: socket.socket = raw
    try:
        if tls:
            sock = ssl.create_default_context().wrap_socket(raw, server_hostname=host)
        sock.settimeout(5.0)
        sock.sendall(mqtt_encode_connect(f"masc-pub-{uuid.uuid4().hex[:8]}", username=username, password=password))
        hdr = _recv_exact(sock, 2)
        if (hdr[0] >> 4) != MQTT_CONNACK or hdr[1] != 2:
            raise RuntimeError("Invalid MQTT CONNACK")
        ack = _recv_exact(sock, 2)
        if ack[1] != 0:
            raise RuntimeError(f"MQTT CONNACK rejected (code={ack[1]})")
        sock.sendall(mqtt_encode_publish(topic, data, qos=0))
        sock.sendall(mqtt_encode_disconnect())
    finally:
        sock.close()


def send_midi_udp(target: str, kind: str, channel: int, data1: int, data2: int = 0) -> None:
    send_udp(target, encode_midi_message(kind, channel, data1, data2))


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
        help="Allow UDP/OSC/TCP/HTTP/Port-Knock/WebSocket/MIDI listeners to bind non-loopback addresses (e.g. 0.0.0.0)",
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
    parser.add_argument("--port-knock", help="TCP/UDP port-knock sequence: HOST:PORT1,PORT2,... (e.g. 127.0.0.1:7001,7002,7003)")
    parser.add_argument("--port-knock-proto", default="tcp", choices=["tcp", "udp"], help="Protocol for --port-knock (default: tcp)")
    parser.add_argument("--port-knock-window", type=float, default=10.0, help="Seconds allowed to complete multi-port knock")
    parser.add_argument("--ws-listen", help="RFC 6455 WebSocket server bind HOST:PORT (uses --http-call-token / MASC_SIGNAL_HTTP_TOKEN)")
    parser.add_argument("--mqtt-broker", help="MQTT 3.1.1 broker HOST:PORT (e.g. 127.0.0.1:1883)")
    parser.add_argument("--mqtt-topic", action="append", default=[], help="MQTT topic filter to subscribe (repeatable, default: #)")
    parser.add_argument("--mqtt-user", default=os.environ.get("MASC_MQTT_USER"), help="Optional MQTT username")
    parser.add_argument("--mqtt-password", default=os.environ.get("MASC_MQTT_PASSWORD"), help="Optional MQTT password")
    parser.add_argument("--mqtt-tls", action="store_true", help="Connect to MQTT broker over TLS")
    parser.add_argument("--sse-url", help="Server-Sent Events stream URL (http:// or https://)")
    parser.add_argument("--sse-event", help="Optional SSE event name filter")
    parser.add_argument("--sse-token", default=os.environ.get("MASC_SIGNAL_SSE_TOKEN", ""), help="Optional Bearer token for --sse-url")
    parser.add_argument("--midi-udp", help="UDP raw/RTP-MIDI bind HOST:PORT (e.g. 127.0.0.1:5004)")
    parser.add_argument("--midi-channel", type=int, help="Optional MIDI channel filter (1-16)")
    parser.add_argument("--midi-note", type=int, help="Optional MIDI note filter (0-127)")
    parser.add_argument("--serial-device", help="Serial/UART device path (e.g. /dev/cu.usbmodem1101)")
    parser.add_argument("--serial-baud", type=int, default=115200, help="Serial baudrate (default: 115200)")
    parser.add_argument("--net-watch", help="Watch TCP host reachability transitions (HOST:PORT)")
    parser.add_argument("--wifi-watch", action="store_true", help="Watch local Wi-Fi SSID changes")
    parser.add_argument("--cron", help="5-field cron schedule (e.g. '*/5 * * * *')")
    parser.add_argument("--interval-sec", type=float, help="Fixed interval pulse in seconds (e.g. 30)")
    parser.add_argument("--test-poke", action="store_true", help="Send one signed test trigger immediately and exit")

    parser.add_argument("--send-udp", help="One-shot send UDP payload to HOST:PORT")
    parser.add_argument("--send-osc", nargs="+", metavar="ARG", help="One-shot send OSC: HOST:PORT /addr [args...]")
    parser.add_argument("--send-tcp", help="One-shot send TCP line to HOST:PORT")
    parser.add_argument("--send-unix", help="One-shot send Unix socket line to PATH")
    parser.add_argument("--send-wol", nargs=2, metavar=("BROADCAST_HOST:PORT", "MAC"), help="Send Wake-on-LAN magic packet")
    parser.add_argument("--send-ws", help="One-shot send RFC 6455 WebSocket text frame to ws:// or wss:// URL")
    parser.add_argument("--send-mqtt", nargs=2, metavar=("BROKER_HOST:PORT", "TOPIC"), help="One-shot MQTT 3.1.1 publish")
    parser.add_argument("--send-midi", nargs="+", metavar="ARG", help="One-shot MIDI UDP: HOST:PORT kind channel data1 [data2]")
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
    def _load_http_token() -> str | None:
        if args.http_call_token_file:
            tok = Path(args.http_call_token_file).read_text(encoding="utf-8").strip()
            if not tok:
                parser.error("--http-call-token-file is empty")
            return tok
        cleaned = (args.http_call_token or "").strip()
        return cleaned or None

    if args.send_ws:
        send_ws(args.send_ws, args.data.encode("utf-8"), token=_load_http_token())
        return 0
    if args.send_mqtt:
        send_mqtt(
            args.send_mqtt[0],
            args.send_mqtt[1],
            args.data.encode("utf-8"),
            username=args.mqtt_user,
            password=args.mqtt_password,
            tls=args.mqtt_tls,
        )
        return 0
    if args.send_midi:
        if len(args.send_midi) not in (4, 5):
            parser.error("--send-midi requires HOST:PORT kind channel data1 [data2]")
        m_target, m_kind, m_ch_s, m_d1_s = args.send_midi[:4]
        try:
            m_ch = int(m_ch_s)
            m_d1 = int(m_d1_s)
            m_d2 = int(args.send_midi[4]) if len(args.send_midi) == 5 else 0
        except ValueError as err:
            parser.error(f"--send-midi channel/data values must be integers: {err}")
        send_midi_udp(m_target, m_kind, m_ch, m_d1, m_d2)
        return 0

    if not args.url or not args.secret:
        parser.error("Inbound trigger listeners require --url and --secret (or MASC_WEBHOOK_SECRET)")

    sender = MascWebhookSender(url=args.url, secret=args.secret, protocol=args.protocol)

    # Pre-validate all CLI arguments BEFORE binding any sockets or spawning any threads.
    http_ws_token: str | None = None
    if args.http_call_listen or args.ws_listen:
        http_ws_token = _load_http_token()
        if not http_ws_token and not args.allow_unauthenticated_local_http:
            parser.error(
                "--http-call-listen / --ws-listen require --http-call-token, --http-call-token-file, "
                "MASC_SIGNAL_HTTP_TOKEN, or explicit --allow-unauthenticated-local-http on loopback"
            )
    if args.fs_watch:
        validate_fs_glob_pattern(args.fs_glob)
    knock_bind_host: str | None = None
    knock_ports: list[int] = []
    if args.port_knock:
        host_part, sep, ports_part = args.port_knock.rpartition(":")
        if not sep or not ports_part:
            parser.error("--port-knock expects HOST:PORT1[,PORT2,...]")
        knock_bind_host = host_part.strip() or "127.0.0.1"
        if knock_bind_host.startswith("[") and knock_bind_host.endswith("]"):
            knock_bind_host = knock_bind_host[1:-1]
        try:
            knock_ports = [int(p.strip()) for p in ports_part.split(",") if p.strip()]
        except ValueError as err:
            parser.error(f"Invalid --port-knock port list: {err}")
        if not math.isfinite(args.port_knock_window) or args.port_knock_window <= 0:
            parser.error("--port-knock-window must be a positive finite number")
    if args.mqtt_broker:
        _parse_host_port(args.mqtt_broker)
        if args.mqtt_password is not None and args.mqtt_user is None:
            parser.error("--mqtt-password requires --mqtt-user (MQTT 3.1.1 §3.1.2.9)")
        try:
            mqtt_encode_subscribe(1, args.mqtt_topic or ["#"], qos=0)
        except ValueError as err:
            parser.error(f"Invalid --mqtt-topic filter: {err}")
    if args.sse_url:
        parsed_sse = urlsplit(args.sse_url)
        if parsed_sse.scheme not in ("http", "https") or not parsed_sse.netloc:
            parser.error(f"--sse-url must use http:// or https://, got {args.sse_url!r}")
        if args.sse_token:
            _reject_header_crlf(args.sse_token, "--sse-token")
    if args.serial_device:
        if termios is not None and getattr(termios, f"B{args.serial_baud}", None) is None:
            parser.error(f"Unsupported --serial-baud: {args.serial_baud}")
        try:
            st = os.stat(args.serial_device)
        except OSError as err:
            parser.error(f"Cannot access --serial-device {args.serial_device!r}: {err}")
        if not stat.S_ISCHR(st.st_mode):
            parser.error(f"--serial-device must be a character device, got {args.serial_device!r}")
    net_target_addr = _parse_host_port(args.net_watch) if args.net_watch else None
    cron_sched: CronSchedule | None = None
    if args.cron:
        try:
            cron_sched = parse_cron_expression(args.cron)
        except ValueError as err:
            parser.error(f"Invalid --cron expression: {err}")
    if args.interval_sec is not None:
        if not math.isfinite(args.interval_sec) or args.interval_sec < 1.0:
            parser.error("--interval-sec must be a finite number >= 1.0")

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
    closers: list[Callable[[], None]] = []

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
            closers.append(listener.sock.close)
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
            closers.append(osc.sock.close)
            sys.stderr.write(f"[signal-triggers] OSC listening on {osc.bound_addr}\n")
            spawn("osc", lambda o=osc: o.serve(stop))
        if args.tcp_listen:
            tcp = TcpTriggerListener(
                _parse_host_port(args.tcp_listen, allow_remote=args.allow_remote_bind),
                emit,
                allow_remote_bind=args.allow_remote_bind,
                rate_limiter=shared_rate_limiter,
            )
            closers.append(tcp.sock.close)
            sys.stderr.write(f"[signal-triggers] TCP listening on {tcp.bound_addr}\n")
            spawn("tcp", lambda c=tcp: c.serve(stop))
        if args.unix_socket:
            unix_l = UnixSocketTriggerListener(
                Path(args.unix_socket),
                emit,
                rate_limiter=shared_rate_limiter,
            )
            closers.append(unix_l.close)
            sys.stderr.write(f"[signal-triggers] Unix socket listening on {unix_l.socket_path}\n")
            spawn("unix", lambda u=unix_l: u.serve(stop))
        if args.http_call_listen:
            call_l = HttpCallPokeListener(
                _parse_host_port(args.http_call_listen, allow_remote=args.allow_remote_bind),
                emit_checked,
                auth_token=http_ws_token,
                allow_unauthenticated_local=args.allow_unauthenticated_local_http,
                allow_remote_bind=args.allow_remote_bind,
                rate_limiter=shared_rate_limiter,
            )
            closers.append(call_l.server.server_close)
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
            sys.stderr.write(f"[signal-triggers] Filesystem watcher active on {args.fs_watch}\n")
            spawn("fs_watch", lambda: run_fs_watcher(
                directory=Path(args.fs_watch), glob_pattern=args.fs_glob, emit=emit, stop=stop))
        if args.port_knock and knock_bind_host is not None:
            knock_l = PortKnockListener(
                knock_bind_host,
                knock_ports,
                emit,
                protocol=args.port_knock_proto,
                window_sec=args.port_knock_window,
                allow_remote_bind=args.allow_remote_bind,
                rate_limiter=shared_rate_limiter,
            )
            closers.append(knock_l.close)
            sys.stderr.write(f"[signal-triggers] Port knock ({args.port_knock_proto}) listening on {knock_bind_host}:{knock_l.bound_ports}\n")
            spawn("port-knock", lambda k=knock_l: k.serve(stop))
        if args.ws_listen:
            ws_l = WebSocketTriggerListener(
                _parse_host_port(args.ws_listen, allow_remote=args.allow_remote_bind),
                emit,
                auth_token=http_ws_token,
                allow_unauthenticated_local=args.allow_unauthenticated_local_http,
                allow_remote_bind=args.allow_remote_bind,
                rate_limiter=shared_rate_limiter,
            )
            closers.append(ws_l.close)
            sys.stderr.write(f"[signal-triggers] WebSocket listening on {ws_l.bound_addr}\n")
            spawn("websocket", lambda w=ws_l: w.serve(stop))
        if args.mqtt_broker:
            topics = args.mqtt_topic or ["#"]
            sys.stderr.write(f"[signal-triggers] MQTT subscribing to {args.mqtt_broker} topics={topics}\n")
            spawn("mqtt", lambda t=topics: run_mqtt_subscriber(
                broker=args.mqtt_broker,
                topics=t,
                emit=emit,
                stop=stop,
                username=args.mqtt_user,
                password=args.mqtt_password,
                tls=args.mqtt_tls,
                rate_limiter=shared_rate_limiter,
            ))
        if args.sse_url:
            sys.stderr.write(f"[signal-triggers] SSE subscribing to {args.sse_url}\n")
            spawn("sse", lambda: run_sse_subscriber(
                url=args.sse_url,
                emit=emit,
                stop=stop,
                event_filter=args.sse_event,
                auth_token=args.sse_token or None,
                rate_limiter=shared_rate_limiter,
            ))
        if args.midi_udp:
            midi_l = MidiUdpTriggerListener(
                _parse_host_port(args.midi_udp, allow_remote=args.allow_remote_bind),
                emit,
                channel_filter=args.midi_channel,
                note_filter=args.midi_note,
                allow_remote_bind=args.allow_remote_bind,
                rate_limiter=shared_rate_limiter,
            )
            closers.append(midi_l.close)
            sys.stderr.write(f"[signal-triggers] MIDI UDP listening on {midi_l.bound_addr}\n")
            spawn("midi", lambda m=midi_l: m.serve(stop))
        if args.serial_device:
            sys.stderr.write(f"[signal-triggers] Serial UART watching {args.serial_device} @ {args.serial_baud}\n")
            spawn("serial", lambda: run_serial_uart_watcher(
                device=args.serial_device,
                emit=emit,
                stop=stop,
                baudrate=args.serial_baud,
                rate_limiter=shared_rate_limiter,
            ))
        if args.net_watch or args.wifi_watch:
            sys.stderr.write(f"[signal-triggers] Network presence watcher active (tcp={net_target_addr}, wifi={args.wifi_watch})\n")
            spawn("net-presence", lambda ta=net_target_addr: run_net_presence_watcher(
                emit=emit,
                stop=stop,
                tcp_target=ta,
                watch_wifi=args.wifi_watch,
            ))
        if cron_sched is not None or args.interval_sec is not None:
            sys.stderr.write(f"[signal-triggers] Cron/pulse watcher active (cron={args.cron}, interval={args.interval_sec})\n")
            spawn("cron-pulse", lambda sc=cron_sched: run_cron_pulse_watcher(
                emit=emit,
                stop=stop,
                cron_schedule=sc,
                interval_sec=args.interval_sec,
            ))
    except BaseException:
        stop.set()
        for t in threads:
            t.join(timeout=2.0)
        for closer in closers:
            try:
                closer()
            except OSError:
                pass
        raise

    if not threads:
        parser.error(
            "Enable at least one trigger listener (--udp-listen, --osc-listen, --tcp-listen, "
            "--unix-socket, --audio-freq, --bluetooth, --thunderbolt-usb, --fs-watch, "
            "--http-call-listen, --port-knock, --ws-listen, --mqtt-broker, --sse-url, "
            "--midi-udp, --serial-device, --net-watch, --wifi-watch, --cron, --interval-sec)"
        )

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
