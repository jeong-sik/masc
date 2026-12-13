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


def _parse_host_port(spec: str) -> tuple[str, int]:
    host, sep, port_str = spec.rpartition(":")
    if not sep:
        raise ValueError(f"Expected HOST:PORT, got {spec!r}")
    return host or "127.0.0.1", int(port_str)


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
    ) -> None:
        self.emit = emit
        self.osc_only = osc_only
        self.osc_address_prefix = osc_address_prefix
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
                    self.emit({
                        "trigger_kind": "osc",
                        "peer": f"{peer[0]}:{peer[1]}",
                        "messages": messages,
                        "observed_at": time.time(),
                    })
                else:
                    decoded = decode_udp_payload(data)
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
    ) -> None:
        self.emit = emit
        self.max_line_bytes = max_line_bytes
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
                            continue
                        line = raw_line.decode("utf-8", "replace").strip()
                        if line:
                            self._dispatch_line(line, peer_label)
                    if len(buf) > self.max_line_bytes:
                        oversized = True
                        break
                if not oversized and buf:
                    leftover = bytes(buf).decode("utf-8", "replace").strip()
                    if leftover:
                        self._dispatch_line(leftover, peer_label)
        finally:
            self._client_slots.release()

    def _dispatch_line(self, line: str, peer_label: str) -> None:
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
                threading.Thread(
                    target=self._handle_client,
                    args=(conn, f"{peer[0]}:{peer[1]}"),
                    daemon=True,
                ).start()
        finally:
            self.sock.close()


def _safe_unlink_owned_socket(path: Path) -> None:
    try:
        st = os.lstat(path)
    except FileNotFoundError:
        return
    if not stat.S_ISSOCK(st.st_mode):
        raise PermissionError(f"Refusing to overwrite non-socket path: {path}")
    if st.st_uid != os.geteuid():
        raise PermissionError(f"Refusing to remove socket not owned by current user: {path}")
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
    ) -> None:
        self.socket_path = socket_path
        self.emit = emit
        self.max_bytes = max_bytes
        self._client_slots = threading.BoundedSemaphore(max_clients)
        socket_path.parent.mkdir(parents=True, exist_ok=True)
        _safe_unlink_owned_socket(socket_path)
        self.sock = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
        try:
            # Create the socket node atomically with mode 0o600 (no post-bind chmod race).
            with _UMASK_LOCK:
                prev_umask = os.umask(0o177)
                try:
                    self.sock.bind(str(socket_path))
                finally:
                    os.umask(prev_umask)
            self.sock.listen(16)
            self.sock.settimeout(0.25)
        except Exception:
            self.sock.close()
            try:
                _safe_unlink_owned_socket(socket_path)
            except OSError:
                pass
            raise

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
                for line in text.splitlines():
                    line = line.strip()
                    if not line:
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
                threading.Thread(target=self._handle_client, args=(conn,), daemon=True).start()
        finally:
            self.sock.close()
            try:
                _safe_unlink_owned_socket(self.socket_path)
            except OSError:
                pass


class HttpCallPokeListener:
    """Real HTTP listener for Twilio Voice/SMS calls, Apple Shortcuts, and local Poke triggers."""

    def __init__(self, bind_addr: tuple[str, int], emit: EmitFn, *, max_concurrent: int = 32) -> None:
        self.emit = emit
        slots = threading.BoundedSemaphore(max_concurrent)

        class Handler(BaseHTTPRequestHandler):
            timeout = 5.0

            def _send_json(self_h, status: int, body: dict[str, Any]) -> None:
                raw = json.dumps(body).encode("utf-8")
                self_h.send_response(status)
                self_h.send_header("Content-Type", "application/json")
                self_h.send_header("Content-Length", str(len(raw)))
                self_h.end_headers()
                self_h.wfile.write(raw)

            def _handle(self_h) -> None:
                if not slots.acquire(blocking=False):
                    self_h._send_json(503, {"ok": False, "error": "too many concurrent requests"})
                    return
                try:
                    raw_len = self_h.headers.get("Content-Length")
                    if raw_len is None or raw_len.strip() == "":
                        length = 0
                    else:
                        try:
                            length = int(raw_len.strip())
                        except ValueError:
                            self_h._send_json(400, {"ok": False, "error": "invalid Content-Length"})
                            return
                    if length < 0:
                        self_h._send_json(400, {"ok": False, "error": "negative Content-Length"})
                        return
                    if length > 262144:
                        self_h._send_json(413, {"ok": False, "error": "payload too large"})
                        return
                    try:
                        raw_body = self_h.rfile.read(length) if length > 0 else b""
                    except (socket.timeout, OSError):
                        self_h._send_json(408, {"ok": False, "error": "request body timeout"})
                        return
                    if len(raw_body) < length:
                        self_h._send_json(400, {"ok": False, "error": "truncated request body"})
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
                finally:
                    slots.release()

            def do_GET(self_h) -> None:
                self_h._handle()

            def do_POST(self_h) -> None:
                self_h._handle()

            def log_message(self_h, _fmt: str, *_args: Any) -> None:
                return

        self.server = ThreadingHTTPServer(bind_addr, Handler)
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
    try:
        previous = probe()
    except (OSError, subprocess.SubprocessError, ValueError):
        previous = {}
    while not stop.wait(poll_interval):
        try:
            current = probe()
        except (OSError, subprocess.SubprocessError, ValueError):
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

    try:
        if args.udp_listen:
            listener = UdpTriggerListener(_parse_host_port(args.udp_listen), emit)
            sys.stderr.write(f"[signal-triggers] UDP listening on {listener.bound_addr}\n")
            spawn("udp", lambda l=listener: l.serve(stop))
        if args.osc_listen:
            osc = UdpTriggerListener(_parse_host_port(args.osc_listen), emit, osc_only=True, osc_address_prefix=args.osc_prefix)
            sys.stderr.write(f"[signal-triggers] OSC listening on {osc.bound_addr}\n")
            spawn("osc", lambda o=osc: o.serve(stop))
        if args.tcp_listen:
            tcp = TcpTriggerListener(_parse_host_port(args.tcp_listen), emit)
            sys.stderr.write(f"[signal-triggers] TCP listening on {tcp.bound_addr}\n")
            spawn("tcp", lambda c=tcp: c.serve(stop))
        if args.unix_socket:
            unix_l = UnixSocketTriggerListener(Path(args.unix_socket), emit)
            sys.stderr.write(f"[signal-triggers] Unix socket listening on {unix_l.socket_path}\n")
            spawn("unix", lambda u=unix_l: u.serve(stop))
        if args.http_call_listen:
            call_l = HttpCallPokeListener(_parse_host_port(args.http_call_listen), emit_checked)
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
