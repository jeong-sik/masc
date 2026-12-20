"""MASC Unified Signal Trigger Hub — Single-Process Multi-Route Runner & Watcher CLI.

Supports two modes:
  1. Direct watcher CLI for the 5 developer/OS triggers:
       MASC_WEBHOOK_SECRET=... python3 addons/signal-triggers/hub.py \\
         --url http://127.0.0.1:8935/api/v1/lane-webhooks/signal-hub/git-watch \\
         --protocol masc_v1 --git-watch .
  2. Multi-route config orchestrator (`--config routes.json` or `--config -`):
     Runs ANY combination of all 22 Signal Triggers concurrently inside ONE
     process, each delivering to its own signed MASC webhook endpoint using
     secrets read strictly from environment variables (`secret_env`) — never
     storing plaintext keys inside config files.
"""
from __future__ import annotations

import argparse
from dataclasses import dataclass, fields
import json
import math
import os
from pathlib import Path
import re
import signal
import sys
import threading
from typing import Any, Callable, Mapping
from urllib.error import HTTPError

sys.path.insert(0, str(Path(__file__).resolve().parent))
import bridge as _bridge  # noqa: E402
from detectors import (  # noqa: E402
    GoertzelFrequencyDetector,
    parse_cron_expression,
    strict_json_loads,
)
from watchers import (  # noqa: E402
    compile_line_matcher,
    run_git_watcher,
    run_http_poll_watcher,
    run_power_battery_watcher,
    run_process_watcher,
    run_stdin_pattern_watcher,
    validate_http_poll_url,
)

ENV_NAME_RE = re.compile(r"^[A-Za-z_][A-Za-z0-9_]*$")
SAFE_ROUTE_ID_RE = re.compile(r"^[A-Za-z0-9._-]+$")
MAX_CONFIG_BYTES = 1_048_576
# Each route reserves a worker and potentially an OS listener.
MAX_HUB_ROUTES = 64

ALL_SIGNAL_KINDS = (
    "udp",
    "port_knock",
    "tcp",
    "unix",
    "net_presence",
    "websocket",
    "mqtt",
    "sse",
    "audio_freq",
    "osc",
    "midi",
    "bluetooth",
    "thunderbolt_usb",
    "serial_uart",
    "fs_watch",
    "call_poke",
    "cron_pulse",
    "git_watch",
    "stdin_pipe",
    "http_poll",
    "process_watch",
    "power_battery",
)


@dataclass(frozen=True)
class HubRouteSpec:
    id: str
    kind: str
    url: str
    protocol: str
    secret_env: str
    arg: str
    inbound_token_env: str | None = None
    interval_sec: float | None = None
    allow_remote_bind: bool = False
    allow_unauthenticated_local: bool = False


def _is_ascii_digits(value: str) -> bool:
    return bool(value) and value.isascii() and value.isdigit()


def _parse_port_knock_arg(spec: str, *, allow_remote: bool) -> tuple[str, list[int]]:
    cleaned = spec.strip() or "127.0.0.1:7001,7002,7003"
    colon_idx = cleaned.rfind(":")
    if colon_idx <= 0:
        raise ValueError(f"port_knock arg must be HOST:PORT1[,PORT2,...], got {spec!r}")
    host_raw = cleaned[:colon_idx].strip()
    ports_raw = cleaned[colon_idx + 1 :].strip()
    ports: list[int] = []
    for raw_port in ports_raw.split(","):
        token = raw_port.strip()
        if not token:
            continue
        if not _is_ascii_digits(token):
            raise ValueError(f"port_knock port must be a valid integer, got {token!r}")
        port = int(token)
        if not (1 <= port <= 65535):
            raise ValueError(f"port_knock port out of range (1..65535): {port}")
        ports.append(port)
    if not ports:
        raise ValueError("port_knock requires at least one port")
    if len(ports) > 16:
        raise ValueError("port_knock supports at most 16 ports")
    host, _ = _bridge._parse_host_port(f"{host_raw}:{ports[0]}", allow_remote=allow_remote)
    return host, ports


def _build_audio_detector(arg: str) -> GoertzelFrequencyDetector:
    low = arg.strip().lower()
    if low == "dtmf":
        return GoertzelFrequencyDetector(sample_rate=16000, dtmf=True)
    if low.startswith("-"):
        raw_db = low.removesuffix("db").strip()
        try:
            db_val = float(raw_db)
        except ValueError as exc:
            raise ValueError(f"audio_freq peak dB must be a finite negative number, got {arg!r}") from exc
        if not math.isfinite(db_val) or db_val >= 0.0:
            raise ValueError(f"audio_freq peak dB must be finite and < 0, got {arg!r}")
        return GoertzelFrequencyDetector(sample_rate=16000, peak_db=db_val)
    raw_hz = arg.strip() or "1000"
    try:
        hz = float(raw_hz)
    except ValueError as exc:
        raise ValueError(f"audio_freq frequency must be a finite positive Hz value, got {arg!r}") from exc
    if not math.isfinite(hz) or hz <= 0.0:
        raise ValueError(f"audio_freq frequency must be a finite positive Hz value, got {arg!r}")
    rate = 48000 if hz >= 7500 else 16000
    return GoertzelFrequencyDetector(sample_rate=rate, target_hz=hz)


def _parse_cron_pulse_arg(arg: str) -> tuple[Any | None, float | None]:
    cleaned = arg.strip()
    tokens = cleaned.split()
    if len(tokens) == 5:
        return parse_cron_expression(cleaned), None
    if not cleaned:
        return None, 300.0
    try:
        interval = float(cleaned)
    except ValueError as exc:
        raise ValueError(f"cron_pulse arg must be a 5-field cron expression or interval seconds, got {arg!r}") from exc
    if not math.isfinite(interval) or interval < 1:
        raise ValueError(f"cron_pulse interval must be a finite number >= 1, got {arg!r}")
    return None, interval


def _parse_serial_arg(arg: str) -> tuple[str, int]:
    cleaned = arg.strip()
    at_idx = cleaned.rfind("@")
    if at_idx > 0:
        dev = cleaned[:at_idx].strip() or "/dev/cu.usbmodem1101"
        baud_raw = cleaned[at_idx + 1 :].strip()
        if not _is_ascii_digits(baud_raw):
            raise ValueError(f"serial_uart baudrate must be a positive integer, got {baud_raw!r}")
        baud = int(baud_raw)
        if baud <= 0:
            raise ValueError(f"serial_uart baudrate must be positive, got {baud}")
        return dev, baud
    return cleaned or "/dev/cu.usbmodem1101", 115200


def validate_route_spec(route: HubRouteSpec, *, label: str | None = None) -> None:
    prefix = f"{label}: " if label else f"route {route.id!r}: "
    if not isinstance(route.id, str) or not SAFE_ROUTE_ID_RE.fullmatch(route.id):
        raise ValueError(f"{prefix}id must match [A-Za-z0-9._-]+")
    if not isinstance(route.kind, str) or route.kind not in ALL_SIGNAL_KINDS:
        raise ValueError(f"{prefix}kind must be one of {ALL_SIGNAL_KINDS}, got {route.kind!r}")
    if not isinstance(route.url, str) or not route.url.strip():
        raise ValueError(f"{prefix}url must be a non-empty http(s) URL")
    if not isinstance(route.protocol, str) or route.protocol not in _bridge.INBOUND_BRIDGE_PROTOCOLS:
        raise ValueError(f"{prefix}protocol must be one of {_bridge.INBOUND_BRIDGE_PROTOCOLS}")
    if not isinstance(route.secret_env, str) or not ENV_NAME_RE.fullmatch(route.secret_env):
        raise ValueError(f"{prefix}secret_env must be a valid env var name")
    if route.inbound_token_env is not None and (
        not isinstance(route.inbound_token_env, str) or not ENV_NAME_RE.fullmatch(route.inbound_token_env)
    ):
        raise ValueError(f"{prefix}inbound_token_env must be a valid env var name or null")
    for key in ("allow_remote_bind", "allow_unauthenticated_local"):
        if not isinstance(getattr(route, key), bool):
            raise ValueError(f"{prefix}{key} must be a boolean")
    if not isinstance(route.arg, str):
        raise ValueError(f"{prefix}arg must be a string")
    if route.interval_sec is not None:
        if (
            not isinstance(route.interval_sec, (int, float))
            or isinstance(route.interval_sec, bool)
            or not math.isfinite(route.interval_sec)
            or route.interval_sec < 0.05
        ):
            raise ValueError(f"{prefix}interval_sec must be a finite number >= 0.05 or null")

    # Validate outbound MASC webhook URL and kind-specific configuration eagerly.
    _bridge.MascWebhookSender(url=route.url.strip(), secret="placeholder", protocol=route.protocol)
    kind = route.kind
    arg = route.arg
    if kind == "http_poll":
        validate_http_poll_url(arg)
    elif kind == "stdin_pipe":
        compile_line_matcher(arg or None)
    elif kind == "process_watch":
        if not arg.strip():
            raise ValueError(f"{prefix}process_watch target filter must not be empty")
    elif kind == "power_battery":
        if arg.strip():
            if not _is_ascii_digits(arg.strip()) or not (1 <= int(arg.strip()) <= 99):
                raise ValueError(f"{prefix}arg for power_battery must be an integer 1..99")
    elif kind == "audio_freq":
        _build_audio_detector(arg)
    elif kind == "cron_pulse":
        _parse_cron_pulse_arg(arg)
    elif kind == "serial_uart":
        _parse_serial_arg(arg)
    elif kind == "port_knock":
        _parse_port_knock_arg(arg, allow_remote=route.allow_remote_bind)
    elif kind == "mqtt":
        parts = (arg.strip() or "127.0.0.1:1883 home/#").split()
        _bridge._parse_host_port(parts[0], allow_remote=True)
    elif kind == "sse":
        validate_http_poll_url(arg or "http://127.0.0.1:8080/events")
    elif kind in ("udp", "osc", "tcp", "websocket", "call_poke", "midi"):
        defaults = {
            "udp": "127.0.0.1:9100",
            "osc": "127.0.0.1:9000",
            "tcp": "127.0.0.1:9101",
            "websocket": "127.0.0.1:9103",
            "call_poke": "127.0.0.1:9102",
            "midi": "127.0.0.1:5004",
        }
        host, _ = _bridge._parse_host_port(arg or defaults[kind], allow_remote=route.allow_remote_bind)
        if kind in ("websocket", "call_poke") and route.allow_unauthenticated_local and not _bridge._is_loopback_host(host):
            raise ValueError(f"{prefix}allow_unauthenticated_local requires a loopback listener")
    elif kind == "net_presence":
        if arg and arg.lower() != "wifi" and ":" in arg:
            _bridge._parse_host_port(arg, allow_remote=True)


def parse_hub_config_text(raw_text: str) -> list[HubRouteSpec]:
    if len(raw_text.encode("utf-8")) > MAX_CONFIG_BYTES:
        raise ValueError(f"Hub config exceeds {MAX_CONFIG_BYTES} bytes")
    parsed = strict_json_loads(raw_text)
    if isinstance(parsed, dict):
        if set(parsed) != {"routes"} or not isinstance(parsed["routes"], list):
            raise ValueError("Hub config object must contain a 'routes' array")
        raw_routes = parsed["routes"]
    elif isinstance(parsed, list):
        raw_routes = parsed
    else:
        raise ValueError("Hub config must be a JSON array or an object with 'routes'")

    if not raw_routes:
        raise ValueError("Hub config must contain at least one route")
    if len(raw_routes) > MAX_HUB_ROUTES:
        raise ValueError(f"Hub config cannot exceed {MAX_HUB_ROUTES} routes")

    known_fields = {field.name for field in fields(HubRouteSpec)}
    seen_ids: set[str] = set()
    stdin_count = 0
    routes: list[HubRouteSpec] = []
    for idx, item in enumerate(raw_routes):
        if not isinstance(item, dict):
            raise ValueError(f"routes[{idx}] must be an object")
        if "secret" in item or "inbound_token" in item:
            raise ValueError(
                f"routes[{idx}]: plaintext 'secret'/'inbound_token' is forbidden in hub config; "
                "use 'secret_env' (and 'inbound_token_env') to reference environment variables"
            )
        unknown = item.keys() - known_fields
        if unknown:
            raise ValueError(f"routes[{idx}]: unknown fields {sorted(unknown)}")
        route_id = item.get("id")
        if not isinstance(route_id, str) or not SAFE_ROUTE_ID_RE.fullmatch(route_id):
            raise ValueError(f"routes[{idx}].id must match [A-Za-z0-9._-]+")
        if route_id in seen_ids:
            raise ValueError(f"Duplicate route id {route_id!r}")
        seen_ids.add(route_id)

        kind = item.get("kind")
        if not isinstance(kind, str) or kind not in ALL_SIGNAL_KINDS:
            raise ValueError(f"routes[{idx}].kind must be one of {ALL_SIGNAL_KINDS}, got {kind!r}")
        if kind == "stdin_pipe":
            stdin_count += 1
            if stdin_count > 1:
                raise ValueError("Hub config can contain at most one 'stdin_pipe' route")

        url = item.get("url")
        if not isinstance(url, str) or not url.strip():
            raise ValueError(f"routes[{idx}].url must be a non-empty http(s) URL")
        protocol = item.get("protocol", "masc_v1")
        if not isinstance(protocol, str):
            raise ValueError(f"routes[{idx}].protocol must be a string")

        secret_env = item.get("secret_env")
        if not isinstance(secret_env, str):
            raise ValueError(f"routes[{idx}].secret_env must be a valid env var name")

        inbound_token_env = item.get("inbound_token_env")
        if inbound_token_env is not None and not isinstance(inbound_token_env, str):
            raise ValueError(f"routes[{idx}].inbound_token_env must be a valid env var name or null")

        arg = item.get("arg", "")
        if not isinstance(arg, str):
            raise ValueError(f"routes[{idx}].arg must be a string")

        route = HubRouteSpec(
            id=route_id,
            kind=kind,
            url=url.strip(),
            protocol=protocol,
            secret_env=secret_env,
            arg=arg if kind == "stdin_pipe" else arg.strip(),
            inbound_token_env=inbound_token_env,
            interval_sec=item.get("interval_sec"),
            allow_remote_bind=item.get("allow_remote_bind", False),
            allow_unauthenticated_local=item.get("allow_unauthenticated_local", False),
        )
        validate_route_spec(route, label=f"routes[{idx}]")
        routes.append(route)
    return routes


def resolve_route_secrets(
    routes: list[HubRouteSpec],
    env: Mapping[str, str],
) -> dict[str, tuple[str, str | None]]:
    resolved: dict[str, tuple[str, str | None]] = {}
    for route in routes:
        secret = env.get(route.secret_env, "").strip()
        if not secret:
            raise ValueError(
                f"Route {route.id!r} requires non-empty environment variable {route.secret_env}"
            )
        inbound_token: str | None = None
        if route.inbound_token_env is not None:
            inbound_token = env.get(route.inbound_token_env, "").strip()
            if not inbound_token:
                raise ValueError(f"Route {route.id!r} requires non-empty environment variable {route.inbound_token_env}")
        if route.kind in ("websocket", "call_poke") and inbound_token is None and not route.allow_unauthenticated_local:
            raise ValueError(f"Route {route.id!r} ({route.kind}) requires inbound_token_env or an explicit local opt-out")
        resolved[route.id] = (secret, inbound_token)
    return resolved


def _make_route_emitters(
    route_id: str,
    sender: _bridge.MascWebhookSender,
) -> tuple[Callable[[dict[str, Any]], None], Callable[[dict[str, Any]], None]]:
    def emit_checked(payload: dict[str, Any]) -> None:
        try:
            status, _ = sender.emit(payload)
        except HTTPError as exc:
            code = exc.code
            exc.close()
            raise RuntimeError(f"MASC webhook rejected trigger with HTTP {code}") from None
        if not 200 <= status < 300:
            raise RuntimeError(f"MASC webhook rejected trigger with HTTP {status}")
        sys.stderr.write(f"[signal-hub:{route_id}] delivered ({status})\n")
        sys.stderr.flush()

    def emit(payload: dict[str, Any]) -> None:
        try:
            emit_checked(payload)
        except Exception as exc:
            sys.stderr.write(f"[signal-hub:{route_id}] delivery failed: {exc}\n")
            sys.stderr.flush()

    return emit, emit_checked


def _spawn_route(
    route: HubRouteSpec,
    *,
    emit: Callable[[dict[str, Any]], None],
    emit_checked: Callable[[dict[str, Any]], None],
    stop: threading.Event,
    inbound_token: str | None,
    closers: list[Callable[[], None]],
    on_error: Callable[[str, BaseException], None],
) -> threading.Thread:
    limiter = _bridge.TokenBucketRateLimiter()
    kind = route.kind
    arg = route.arg

    def start_thread(target: Callable[[], None]) -> threading.Thread:
        def run_guarded() -> None:
            try:
                target()
                # Only piped input has a natural end. A closed serial device,
                # audio subprocess or listener is a lost route.
                if kind != "stdin_pipe" and not stop.is_set():
                    raise RuntimeError(f"{kind} stopped unexpectedly")
            except Exception as exc:
                on_error(route.id, exc)
                sys.stderr.write(f"[signal-hub:{route.id}] worker failed: {exc}\n")
                sys.stderr.flush()

        t = threading.Thread(target=run_guarded, name=f"hub-{route.id}", daemon=True)
        t.start()
        return t

    if kind == "udp":
        listener = _bridge.UdpTriggerListener(
            _bridge._parse_host_port(arg or "127.0.0.1:9100", allow_remote=route.allow_remote_bind),
            emit,
            allow_remote_bind=route.allow_remote_bind,
            rate_limiter=limiter,
        )
        closers.append(listener.sock.close)
        return start_thread(lambda l=listener: l.serve(stop))

    if kind == "osc":
        listener = _bridge.UdpTriggerListener(
            _bridge._parse_host_port(arg or "127.0.0.1:9000", allow_remote=route.allow_remote_bind),
            emit,
            osc_only=True,
            osc_address_prefix="/masc/",
            allow_remote_bind=route.allow_remote_bind,
            rate_limiter=limiter,
        )
        closers.append(listener.sock.close)
        return start_thread(lambda l=listener: l.serve(stop))

    if kind == "tcp":
        listener = _bridge.TcpTriggerListener(
            _bridge._parse_host_port(arg or "127.0.0.1:9101", allow_remote=route.allow_remote_bind),
            emit,
            allow_remote_bind=route.allow_remote_bind,
            rate_limiter=limiter,
        )
        closers.append(listener.sock.close)
        return start_thread(lambda l=listener: l.serve(stop))

    if kind == "unix":
        listener = _bridge.UnixSocketTriggerListener(
            Path(arg or "./.masc/signal-trigger.sock"),
            emit,
            rate_limiter=limiter,
        )
        closers.append(listener.close)
        return start_thread(lambda l=listener: l.serve(stop))

    if kind == "port_knock":
        host, ports = _parse_port_knock_arg(arg, allow_remote=route.allow_remote_bind)
        listener = _bridge.PortKnockListener(
            host,
            ports,
            emit,
            allow_remote_bind=route.allow_remote_bind,
            rate_limiter=limiter,
        )
        closers.append(listener.close)
        return start_thread(lambda l=listener: l.serve(stop))

    if kind == "websocket":
        listener = _bridge.WebSocketTriggerListener(
            _bridge._parse_host_port(arg or "127.0.0.1:9103", allow_remote=route.allow_remote_bind),
            emit,
            auth_token=inbound_token,
            allow_unauthenticated_local=route.allow_unauthenticated_local,
            allow_remote_bind=route.allow_remote_bind,
            rate_limiter=limiter,
        )
        closers.append(listener.close)
        return start_thread(lambda l=listener: l.serve(stop))

    if kind == "call_poke":
        listener = _bridge.HttpCallPokeListener(
            _bridge._parse_host_port(arg or "127.0.0.1:9102", allow_remote=route.allow_remote_bind),
            emit_checked,
            auth_token=inbound_token,
            allow_unauthenticated_local=route.allow_unauthenticated_local,
            allow_remote_bind=route.allow_remote_bind,
            rate_limiter=limiter,
        )
        closers.append(listener.server.server_close)
        return start_thread(lambda l=listener: l.serve(stop))

    if kind == "midi":
        listener = _bridge.MidiUdpTriggerListener(
            _bridge._parse_host_port(arg or "127.0.0.1:5004", allow_remote=route.allow_remote_bind),
            emit,
            allow_remote_bind=route.allow_remote_bind,
            rate_limiter=limiter,
        )
        closers.append(listener.close)
        return start_thread(lambda l=listener: l.serve(stop))

    if kind == "mqtt":
        parts = (arg.strip() or "127.0.0.1:1883 home/#").split()
        broker = parts[0]
        topics = parts[1:] or ["home/#"]
        return start_thread(
            lambda b=broker, t=topics: _bridge.run_mqtt_subscriber(
                broker=b, topics=t, emit=emit, stop=stop, rate_limiter=limiter
            )
        )

    if kind == "sse":
        sse_url = arg or "http://127.0.0.1:8080/events"
        return start_thread(
            lambda u=sse_url: _bridge.run_sse_subscriber(
                url=u, emit=emit, stop=stop, auth_token=inbound_token, rate_limiter=limiter
            )
        )

    if kind == "audio_freq":
        det = _build_audio_detector(arg)
        return start_thread(
            lambda d=det: _bridge.run_audio_frequency_watcher(detector=d, emit=emit, stop=stop)
        )

    if kind == "bluetooth":
        return start_thread(
            lambda f=arg or None: _bridge.run_device_watcher(
                kind="bluetooth", probe=_bridge._probe_bluetooth, emit=emit, stop=stop, name_filter=f
            )
        )

    if kind == "thunderbolt_usb":
        return start_thread(
            lambda f=arg or None: _bridge.run_device_watcher(
                kind="thunderbolt_usb", probe=_bridge._probe_thunderbolt_usb, emit=emit, stop=stop, name_filter=f
            )
        )

    if kind == "serial_uart":
        dev, baud = _parse_serial_arg(arg)
        return start_thread(
            lambda d=dev, b=baud: _bridge.run_serial_uart_watcher(
                device=d, emit=emit, stop=stop, baudrate=b, rate_limiter=limiter
            )
        )

    if kind == "fs_watch":
        return start_thread(
            lambda p=Path(arg or "./inbox"): _bridge.run_fs_watcher(
                directory=p, glob_pattern="*", emit=emit, stop=stop
            )
        )

    if kind == "net_presence":
        if arg and arg.lower() != "wifi" and ":" in arg:
            target_addr = _bridge._parse_host_port(arg, allow_remote=True)
            return start_thread(
                lambda ta=target_addr: _bridge.run_net_presence_watcher(
                    emit=emit, stop=stop, tcp_target=ta, watch_wifi=True
                )
            )
        return start_thread(
            lambda: _bridge.run_net_presence_watcher(emit=emit, stop=stop, tcp_target=None, watch_wifi=True)
        )

    if kind == "cron_pulse":
        sched, interval = _parse_cron_pulse_arg(arg)
        if sched is not None:
            return start_thread(lambda s=sched: _bridge.run_cron_pulse_watcher(emit=emit, stop=stop, cron_schedule=s))
        return start_thread(lambda iv=interval: _bridge.run_cron_pulse_watcher(emit=emit, stop=stop, interval_sec=iv))

    # These sources pull local observations synchronously. A rejected delivery
    # must fail the route before its next row or snapshot can be consumed.
    if kind == "git_watch":
        iv = route.interval_sec if route.interval_sec is not None else 2.0
        return start_thread(
            lambda p=Path(arg or "."): run_git_watcher(
                repo_path=p, emit=emit_checked, stop=stop, interval_sec=iv
            )
        )

    if kind == "stdin_pipe":
        return start_thread(
            lambda pat=arg or None: run_stdin_pattern_watcher(
                stream=sys.stdin, emit=emit_checked, stop=stop, pattern=pat
            )
        )

    if kind == "http_poll":
        iv = route.interval_sec if route.interval_sec is not None else 30.0
        return start_thread(
            lambda u=arg: run_http_poll_watcher(
                url=u, auth_token=inbound_token, emit=emit_checked, stop=stop, interval_sec=iv
            )
        )

    if kind == "process_watch":
        iv = route.interval_sec if route.interval_sec is not None else 2.0
        return start_thread(
            lambda target=arg: run_process_watcher(
                target_filter=target, emit=emit_checked, stop=stop, interval_sec=iv
            )
        )

    if kind == "power_battery":
        iv = route.interval_sec if route.interval_sec is not None else 10.0
        cleaned_arg = arg.strip()
        thresh = int(cleaned_arg) if _is_ascii_digits(cleaned_arg) and 1 <= int(cleaned_arg) <= 99 else 20
        return start_thread(
            lambda th=thresh: run_power_battery_watcher(
                emit=emit_checked, stop=stop, low_threshold=th, interval_sec=iv
            )
        )

    raise ValueError(f"Unsupported route kind: {kind!r}")


def run_hub_routes(
    routes: list[HubRouteSpec],
    *,
    env: Mapping[str, str],
    stop: threading.Event,
    sender_factory: Callable[[HubRouteSpec, str], _bridge.MascWebhookSender] | None = None,
) -> int:
    for route in routes:
        validate_route_spec(route)
    secrets = resolve_route_secrets(routes, env)
    threads: list[threading.Thread] = []
    closers: list[Callable[[], None]] = []
    worker_errors: list[tuple[str, BaseException]] = []
    err_lock = threading.Lock()

    def record_error(route_id: str, exc: BaseException) -> None:
        with err_lock:
            worker_errors.append((route_id, exc))
        stop.set()

    try:
        for route in routes:
            if stop.is_set():
                break
            secret, inbound_token = secrets[route.id]
            sender = (
                sender_factory(route, secret)
                if sender_factory is not None
                else _bridge.MascWebhookSender(url=route.url, secret=secret, protocol=route.protocol)
            )
            emit, emit_checked = _make_route_emitters(route.id, sender)
            sys.stderr.write(f"[signal-hub] starting route={route.id} kind={route.kind} -> {route.url}\n")
            threads.append(
                _spawn_route(
                    route,
                    emit=emit,
                    emit_checked=emit_checked,
                    stop=stop,
                    inbound_token=inbound_token,
                    closers=closers,
                    on_error=record_error,
                )
            )
        sys.stderr.flush()
        # A finite stdin route may reach EOF while other routes stay live.
        # An exception signals the shared stop event from the failing worker.
        for worker in threads:
            worker.join()
    finally:
        stop.set()
        for worker in threads:
            if worker.is_alive():
                worker.join()
        for closer in closers:
            try:
                closer()
            except Exception:
                pass
    with err_lock:
        return 1 if worker_errors else 0


def build_parser() -> argparse.ArgumentParser:
    p = argparse.ArgumentParser(description="MASC Unified Signal Trigger Hub & Developer/OS Watcher CLI")
    p.add_argument("--config", help="Path to multi-route JSON manifest, or '-' for stdin")
    p.add_argument("--dry-run", action="store_true", help="Validate --config and required env vars without starting")
    p.add_argument("--url", help="Single-watcher mode: MASC webhook URL")
    p.add_argument("--protocol", default="masc_v1", choices=_bridge.INBOUND_BRIDGE_PROTOCOLS)
    p.add_argument("--secret-env", default="MASC_WEBHOOK_SECRET")
    p.add_argument("--interval-sec", type=float, default=None, help="Polling interval in seconds")
    p.add_argument("--git-watch", help="Watch a local Git repository path for commits/branch/tag changes")
    p.add_argument("--stdin-pattern", help="Watch stdin lines matching regex (use '' for every non-empty line)")
    p.add_argument("--http-poll", help="Poll an HTTP/HTTPS URL for status or content SHA-256 changes")
    p.add_argument("--process-watch", help="Watch OS process start/exit transitions matching name")
    p.add_argument("--power-watch", action="store_true", help="Watch AC/Battery power changes & low battery")
    p.add_argument("--battery-below", type=int, default=20, help="Low-battery alert percentage (1..99, default 20)")
    return p


def main(argv: list[str] | None = None) -> int:
    parser = build_parser()
    args = parser.parse_args(argv)
    routes: list[HubRouteSpec] = []

    if args.config:
        if args.config == "-":
            raw = sys.stdin.read(MAX_CONFIG_BYTES + 1)
        else:
            cfg_path = Path(args.config)
            if not cfg_path.is_file():
                parser.error(f"Config file not found: {cfg_path}")
            try:
                with cfg_path.open("r", encoding="utf-8") as fh:
                    raw = fh.read(MAX_CONFIG_BYTES + 1)
            except (OSError, UnicodeDecodeError) as exc:
                parser.error(f"Failed to read config file {cfg_path}: {exc}")
        try:
            routes = parse_hub_config_text(raw)
        except ValueError as exc:
            parser.error(str(exc))
        if args.config == "-" and any(r.kind == "stdin_pipe" for r in routes):
            parser.error(
                "stdin_pipe route cannot be combined with '--config -' because stdin is already consumed; "
                "save the config to a file and pass --config <file>"
            )
    else:
        if not args.url or not args.url.strip():
            parser.error("Provide either --config <file> or --url <MASC webhook URL> with a watcher flag")
        clean_url = args.url.strip()
        if args.git_watch is not None:
            routes.append(
                HubRouteSpec(
                    id="git-watch",
                    kind="git_watch",
                    url=clean_url,
                    protocol=args.protocol,
                    secret_env=args.secret_env,
                    arg=args.git_watch.strip(),
                    interval_sec=args.interval_sec,
                )
            )
        if args.stdin_pattern is not None:
            routes.append(
                HubRouteSpec(
                    id="stdin-pipe",
                    kind="stdin_pipe",
                    url=clean_url,
                    protocol=args.protocol,
                    secret_env=args.secret_env,
                    arg=args.stdin_pattern,
                )
            )
        if args.http_poll is not None:
            routes.append(
                HubRouteSpec(
                    id="http-poll",
                    kind="http_poll",
                    url=clean_url,
                    protocol=args.protocol,
                    secret_env=args.secret_env,
                    arg=args.http_poll.strip(),
                    interval_sec=args.interval_sec,
                )
            )
        if args.process_watch is not None:
            routes.append(
                HubRouteSpec(
                    id="process-watch",
                    kind="process_watch",
                    url=clean_url,
                    protocol=args.protocol,
                    secret_env=args.secret_env,
                    arg=args.process_watch.strip(),
                    interval_sec=args.interval_sec,
                )
            )
        if args.power_watch:
            routes.append(
                HubRouteSpec(
                    id="power-battery",
                    kind="power_battery",
                    url=clean_url,
                    protocol=args.protocol,
                    secret_env=args.secret_env,
                    arg=str(args.battery_below),
                    interval_sec=args.interval_sec,
                )
            )
        if not routes:
            parser.error(
                "Enable at least one watcher (--git-watch, --stdin-pattern, --http-poll, --process-watch, --power-watch)"
            )
        try:
            for route in routes:
                validate_route_spec(route)
        except ValueError as exc:
            parser.error(str(exc))

    if args.dry_run:
        try:
            resolve_route_secrets(routes, os.environ)
        except ValueError as exc:
            sys.stderr.write(f"[signal-hub] config validation failed: {exc}\n")
            return 2
        sys.stdout.write(json.dumps({"valid": True, "route_count": len(routes), "routes": [r.id for r in routes]}, allow_nan=False) + "\n")
        return 0

    stop = threading.Event()

    def handle_sig(_signum: int, _frame: Any) -> None:
        stop.set()

    signal.signal(signal.SIGINT, handle_sig)
    signal.signal(signal.SIGTERM, handle_sig)
    try:
        return run_hub_routes(routes, env=os.environ, stop=stop)
    except ValueError as exc:
        sys.stderr.write(f"[signal-hub] error: {exc}\n")
        return 2
    except OSError as exc:
        sys.stderr.write(f"[signal-hub] OS error: {exc}\n")
        return 1


if __name__ == "__main__":
    raise SystemExit(main())
