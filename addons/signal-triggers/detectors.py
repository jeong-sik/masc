"""Pure Python 3 signal decoders and hardware/audio/filesystem detectors.

Zero third-party dependencies: uses only Python stdlib so the bridge and tests
work cleanly on macOS and Linux out of the box.
"""
from __future__ import annotations

import base64
from dataclasses import dataclass
from datetime import datetime
import hashlib
import json
import math
import os
from pathlib import Path, PurePath
import re
import stat
import struct
from typing import Any, Callable
from urllib.parse import parse_qs


MAX_JSON_DEPTH = 64


def _reject_non_finite_constant(constant: str) -> Any:
    raise ValueError(f"Non-finite JSON constant: {constant}")


def _check_json_nesting_depth(text: str, *, max_depth: int = MAX_JSON_DEPTH) -> None:
    if max_depth <= 0:
        raise ValueError("max_depth must be positive")
    # Fast upper-bound short-circuit: nesting depth can never exceed total openers.
    if text.count("[") + text.count("{") <= max_depth:
        return
    depth = 0
    in_string = False
    escaped = False
    for ch in text:
        if in_string:
            if escaped:
                escaped = False
            elif ch == "\\":
                escaped = True
            elif ch == '"':
                in_string = False
        else:
            if ch == '"':
                in_string = True
            elif ch in ("[", "{"):
                depth += 1
                if depth > max_depth:
                    raise ValueError(f"JSON nesting depth exceeds limit ({max_depth})")
            elif ch in ("]", "}"):
                if depth > 0:
                    depth -= 1


def strict_json_loads(text: str, *, max_depth: int = MAX_JSON_DEPTH) -> Any:
    """Parse JSON while rejecting NaN/Infinity constants and excessive nesting depth."""
    if isinstance(text, str):
        _check_json_nesting_depth(text, max_depth=max_depth)
    try:
        return json.loads(text, parse_constant=_reject_non_finite_constant)
    except RecursionError as exc:
        raise ValueError(f"JSON nesting depth exceeds limit ({max_depth})") from exc

# ── Wake-on-LAN (UDP magic packet) ──────────────────────────────────────


def detect_wol_magic_packet(raw: bytes) -> str | None:
    """Return target MAC address if `raw` is a standard 102-byte WoL magic packet."""
    if len(raw) < 102:
        return None
    if raw[:6] != b"\xff" * 6:
        return None
    mac = raw[6:12]
    if raw[6:102] != mac * 16:
        return None
    return ":".join(f"{b:02x}" for b in mac)


def build_wol_magic_packet(mac: str) -> bytes:
    """Build a 102-byte Wake-on-LAN magic packet from `AA:BB:CC:DD:EE:FF` or `AA-BB-...`."""
    cleaned = mac.strip().replace(":", "").replace("-", "")
    if len(cleaned) != 12 or not re.fullmatch(r"[0-9a-fA-F]{12}", cleaned):
        raise ValueError(f"Invalid MAC address: {mac!r}")
    mac_bytes = bytes.fromhex(cleaned)
    return b"\xff" * 6 + mac_bytes * 16


# ── Open Sound Control (OSC 1.0 over UDP) ───────────────────────────────


def _read_osc_string(buf: bytes, offset: int) -> tuple[str, int]:
    nul = buf.find(b"\x00", offset)
    if nul < 0:
        raise ValueError("Unterminated OSC string")
    text = buf[offset:nul].decode("utf-8")
    next_offset = (nul + 4) & ~3
    if next_offset > len(buf):
        raise ValueError("Truncated OSC string padding")
    return text, next_offset


def _pad4(data: bytes) -> bytes:
    pad = (4 - (len(data) % 4)) % 4
    return data + (b"\x00" * pad)


def _encode_osc_string(text: str) -> bytes:
    raw = text.encode("utf-8") + b"\x00"
    return _pad4(raw)


def encode_osc_packet(address: str, *args: Any) -> bytes:
    """Encode an OSC 1.0 message packet with int, float, str, bool, or bytes args."""
    if not address.startswith("/"):
        raise ValueError("OSC address must start with '/'")
    tags = [","]
    payload = bytearray()
    for arg in args:
        if isinstance(arg, bool):
            tags.append("T" if arg else "F")
        elif isinstance(arg, int):
            tags.append("i")
            try:
                payload.extend(struct.pack(">i", arg))
            except (struct.error, OverflowError) as exc:
                raise ValueError(f"OSC int32 out of range: {arg}") from exc
        elif isinstance(arg, float):
            if not math.isfinite(arg):
                raise ValueError(f"Non-finite OSC float32: {arg}")
            tags.append("f")
            try:
                payload.extend(struct.pack(">f", arg))
            except (struct.error, OverflowError) as exc:
                raise ValueError(f"OSC float32 out of range: {arg}") from exc
        elif isinstance(arg, str):
            tags.append("s")
            payload.extend(_encode_osc_string(arg))
        elif isinstance(arg, (bytes, bytearray)):
            tags.append("b")
            payload.extend(struct.pack(">i", len(arg)))
            payload.extend(_pad4(bytes(arg)))
        else:
            raise ValueError(f"Unsupported OSC argument type: {type(arg).__name__}")
    return _encode_osc_string(address) + _encode_osc_string("".join(tags)) + bytes(payload)


MAX_OSC_ARGS = 256
MAX_OSC_BUNDLE_ELEMENTS = 128
MAX_OSC_BUNDLE_DEPTH = 8


def decode_osc_message(raw: bytes, *, max_args: int = MAX_OSC_ARGS) -> dict[str, Any]:
    """Decode one OSC 1.0 message into `{"address": str, "args": list}`."""
    if max_args < 0:
        raise ValueError("max_args must be non-negative")
    if not raw or not raw.startswith(b"/"):
        raise ValueError("Not an OSC message")
    address, pos = _read_osc_string(raw, 0)
    if pos >= len(raw):
        return {"address": address, "args": []}
    typetags, pos = _read_osc_string(raw, pos)
    if not typetags.startswith(","):
        raise ValueError("Invalid OSC typetag string")
    if len(typetags) - 1 > max_args:
        raise ValueError(f"Too many OSC arguments (max {max_args})")
    args: list[Any] = []
    for tag in typetags[1:]:
        if tag == "i":
            if pos + 4 > len(raw):
                raise ValueError("Truncated OSC int32")
            args.append(struct.unpack(">i", raw[pos:pos + 4])[0])
            pos += 4
        elif tag == "f":
            if pos + 4 > len(raw):
                raise ValueError("Truncated OSC float32")
            val = struct.unpack(">f", raw[pos:pos + 4])[0]
            if not math.isfinite(val):
                raise ValueError("Non-finite OSC float32")
            args.append(round(val, 6))
            pos += 4
        elif tag == "s":
            text, pos = _read_osc_string(raw, pos)
            args.append(text)
        elif tag == "b":
            if pos + 4 > len(raw):
                raise ValueError("Truncated OSC blob length")
            size = struct.unpack(">i", raw[pos:pos + 4])[0]
            pos += 4
            if size < 0 or pos + size > len(raw):
                raise ValueError("Invalid OSC blob length")
            args.append(raw[pos:pos + size].hex())
            pos = (pos + size + 3) & ~3
            if pos > len(raw):
                raise ValueError("Truncated OSC blob padding")
        elif tag == "T":
            args.append(True)
        elif tag == "F":
            args.append(False)
        elif tag == "N":
            args.append(None)
        else:
            raise ValueError(f"Unsupported OSC type tag: {tag!r}")
    return {"address": address, "args": args}


def _decode_osc_packet_inner(
    raw: bytes,
    *,
    depth_left: int,
    remaining_elements: list[int],
    max_elements: int,
    max_args: int,
) -> list[dict[str, Any]]:
    if depth_left <= 0:
        raise ValueError("OSC bundle nesting too deep")
    if raw.startswith(b"#bundle\x00"):
        if len(raw) < 16:
            raise ValueError("Truncated OSC bundle header")
        pos = 16
        messages: list[dict[str, Any]] = []
        while pos < len(raw):
            if pos + 4 > len(raw):
                raise ValueError("Truncated OSC bundle element header")
            size = struct.unpack(">i", raw[pos:pos + 4])[0]
            pos += 4
            if size <= 0 or size % 4 != 0 or pos + size > len(raw):
                raise ValueError("Invalid OSC bundle element length")
            remaining_elements[0] -= 1
            if remaining_elements[0] < 0:
                raise ValueError(f"Too many OSC bundle elements (max {max_elements})")
            messages.extend(
                _decode_osc_packet_inner(
                    raw[pos:pos + size],
                    depth_left=depth_left - 1,
                    remaining_elements=remaining_elements,
                    max_elements=max_elements,
                    max_args=max_args,
                )
            )
            pos += size
        return messages
    return [decode_osc_message(raw, max_args=max_args)]


def decode_osc_packet(
    raw: bytes,
    *,
    max_depth: int = MAX_OSC_BUNDLE_DEPTH,
    max_elements: int = MAX_OSC_BUNDLE_ELEMENTS,
    max_args: int = MAX_OSC_ARGS,
) -> list[dict[str, Any]]:
    """Decode an OSC message or `#bundle` packet into a list of OSC messages."""
    if max_elements < 0:
        raise ValueError("max_elements must be non-negative")
    return _decode_osc_packet_inner(
        raw,
        depth_left=max_depth,
        remaining_elements=[max_elements],
        max_elements=max_elements,
        max_args=max_args,
    )


def decode_udp_payload(raw: bytes) -> dict[str, Any]:
    """Decode a UDP datagram as Wake-on-LAN, OSC, JSON, UTF-8 text, or hex."""
    wol_mac = detect_wol_magic_packet(raw)
    if wol_mac is not None:
        return {"format": "wol", "target_mac": wol_mac, "bytes": len(raw)}
    if raw.startswith(b"/") or raw.startswith(b"#bundle\x00"):
        try:
            messages = decode_osc_packet(raw)
            return {"format": "osc", "messages": messages, "bytes": len(raw)}
        except ValueError:
            pass
    try:
        text = raw.decode("utf-8").strip()
        try:
            parsed = strict_json_loads(text)
            return {"format": "json", "data": parsed, "bytes": len(raw)}
        except (json.JSONDecodeError, ValueError):
            return {"format": "text", "text": text, "bytes": len(raw)}
    except UnicodeDecodeError:
        return {"format": "binary", "hex": raw.hex(), "bytes": len(raw)}


# ── Audio Frequency (Hz) / DTMF / Sound Peak Detector (Goertzel DFT) ────


DTMF_ROWS = (697.0, 770.0, 852.0, 941.0)
DTMF_COLS = (1209.0, 1336.0, 1477.0, 1633.0)
DTMF_MAP: dict[tuple[float, float], str] = {
    (697.0, 1209.0): "1", (697.0, 1336.0): "2", (697.0, 1477.0): "3", (697.0, 1633.0): "A",
    (770.0, 1209.0): "4", (770.0, 1336.0): "5", (770.0, 1477.0): "6", (770.0, 1633.0): "B",
    (852.0, 1209.0): "7", (852.0, 1336.0): "8", (852.0, 1477.0): "9", (852.0, 1633.0): "C",
    (941.0, 1209.0): "*", (941.0, 1336.0): "0", (941.0, 1477.0): "#", (941.0, 1633.0): "D",
}


def pcm16_to_floats(pcm: bytes) -> list[float]:
    """Decode signed little-endian 16-bit mono PCM into normalized `[-1.0, 1.0]` floats."""
    count = len(pcm) // 2
    if count == 0:
        return []
    samples = struct.unpack(f"<{count}h", pcm[: count * 2])
    return [s / 32768.0 for s in samples]


def synthesize_pcm16_sine(
    freq_hz: float,
    sample_rate: int = 16000,
    duration_sec: float = 0.1,
    amplitude: float = 0.6,
) -> bytes:
    """Synthesize a clean 16-bit mono sine wave PCM buffer (for testing & tone bursts)."""
    n = int(sample_rate * duration_sec)
    out = bytearray(n * 2)
    for i in range(n):
        v = amplitude * math.sin(2.0 * math.pi * freq_hz * i / sample_rate)
        sample = max(-32768, min(32767, int(round(v * 32767.0))))
        struct.pack_into("<h", out, i * 2, sample)
    return bytes(out)


def synthesize_dtmf_pcm16(
    digit: str,
    sample_rate: int = 16000,
    duration_sec: float = 0.1,
    amplitude: float = 0.4,
) -> bytes:
    """Synthesize a standard dual-tone DTMF PCM16 frame for `digit` in `0-9*#A-D`."""
    pair = next((k for k, v in DTMF_MAP.items() if v == digit.upper()), None)
    if pair is None:
        raise ValueError(f"Unknown DTMF digit: {digit!r}")
    f1, f2 = pair
    n = int(sample_rate * duration_sec)
    out = bytearray(n * 2)
    for i in range(n):
        v = amplitude * (
            math.sin(2.0 * math.pi * f1 * i / sample_rate)
            + math.sin(2.0 * math.pi * f2 * i / sample_rate)
        )
        sample = max(-32768, min(32767, int(round(v * 32767.0))))
        struct.pack_into("<h", out, i * 2, sample)
    return bytes(out)


def goertzel_power(samples: list[float], sample_rate: int, target_hz: float) -> float:
    """Compute normalized Goertzel DFT power at `target_hz` over `samples`."""
    n = len(samples)
    if n < 2 or sample_rate <= 0 or target_hz <= 0 or target_hz >= sample_rate / 2.0:
        return 0.0
    omega = (2.0 * math.pi * target_hz) / sample_rate
    coeff = 2.0 * math.cos(omega)
    s_prev = 0.0
    s_prev2 = 0.0
    for x in samples:
        s = x + coeff * s_prev - s_prev2
        s_prev2 = s_prev
        s_prev = s
    power = s_prev2 * s_prev2 + s_prev * s_prev - coeff * s_prev * s_prev2
    return max(0.0, power) / (n * n)


def rms_dbfs(samples: list[float]) -> float:
    """Compute RMS level in dBFS (`-120.0` for digital silence)."""
    if not samples:
        return -120.0
    mean_sq = sum(s * s for s in samples) / len(samples)
    if mean_sq <= 1e-12:
        return -120.0
    return 10.0 * math.log10(mean_sq)


@dataclass(frozen=True)
class FrequencyHit:
    mode: str
    rms_db: float
    target_hz: float | None = None
    energy_ratio: float | None = None
    dtmf_digit: str | None = None

    def to_payload(self) -> dict[str, Any]:
        payload: dict[str, Any] = {
            "trigger_kind": "audio_freq",
            "mode": self.mode,
            "rms_db": round(self.rms_db, 2),
        }
        if self.target_hz is not None:
            payload["frequency_hz"] = round(self.target_hz, 2)
        if self.energy_ratio is not None:
            payload["energy_ratio"] = round(self.energy_ratio, 4)
        if self.dtmf_digit is not None:
            payload["dtmf_digit"] = self.dtmf_digit
        return payload


class GoertzelFrequencyDetector:
    """Detect exact target Hz tones, DTMF digits, or acoustic peaks from PCM16 frames."""

    def __init__(
        self,
        *,
        sample_rate: int = 16000,
        target_hz: float | None = None,
        dtmf: bool = False,
        peak_db: float | None = None,
        min_rms_db: float = -35.0,
        min_energy_ratio: float = 0.25,
    ) -> None:
        if sample_rate <= 0:
            raise ValueError(f"sample_rate must be positive, got {sample_rate}")
        self.sample_rate = sample_rate
        self.target_hz = target_hz
        self.dtmf = dtmf
        self.peak_db = peak_db
        self.min_rms_db = min_rms_db
        self.min_energy_ratio = min_energy_ratio

    def analyze_pcm16(self, pcm: bytes) -> FrequencyHit | None:
        samples = pcm16_to_floats(pcm)
        if not samples:
            return None
        level = rms_dbfs(samples)
        if level >= self.min_rms_db and len(samples) >= 2:
            total_energy = sum(s * s for s in samples) / len(samples)
            if total_energy > 1e-12:
                if self.dtmf:
                    row_scores = [(f, goertzel_power(samples, self.sample_rate, f)) for f in DTMF_ROWS]
                    col_scores = [(f, goertzel_power(samples, self.sample_rate, f)) for f in DTMF_COLS]
                    best_row, row_p = max(row_scores, key=lambda kv: kv[1])
                    best_col, col_p = max(col_scores, key=lambda kv: kv[1])
                    # Dual-tone sine carries 0.25*A^2 per tone while total_energy = A^2 => combined ratio ~1.0
                    combined_ratio = (2.0 * (row_p + col_p)) / total_energy
                    if row_p > 0 and col_p > 0 and combined_ratio >= self.min_energy_ratio:
                        second_row = sorted((p for _, p in row_scores), reverse=True)[1]
                        second_col = sorted((p for _, p in col_scores), reverse=True)[1]
                        if row_p > second_row * 3.0 and col_p > second_col * 3.0:
                            digit = DTMF_MAP[(best_row, best_col)]
                            return FrequencyHit(
                                mode="dtmf",
                                rms_db=level,
                                energy_ratio=combined_ratio,
                                dtmf_digit=digit,
                            )
                if self.target_hz is not None:
                    # For a pure sine wave, Goertzel power = (A^2)/4 while total_energy = (A^2)/2 => ratio ~1.0 when * 2
                    tone_power = goertzel_power(samples, self.sample_rate, self.target_hz)
                    ratio = (2.0 * tone_power) / total_energy
                    if ratio >= self.min_energy_ratio:
                        return FrequencyHit(
                            mode="frequency",
                            rms_db=level,
                            target_hz=self.target_hz,
                            energy_ratio=ratio,
                        )
        if self.peak_db is not None and level >= self.peak_db:
            return FrequencyHit(mode="peak", rms_db=level)
        return None


# ── Bluetooth Device Watcher (macOS system_profiler / Linux bluetoothctl) ──


def parse_macos_bluetooth_json(raw: str) -> dict[str, dict[str, Any]]:
    """Parse `system_profiler SPBluetoothDataType -json` into connected devices by key."""
    data = strict_json_loads(raw)
    if not isinstance(data, dict):
        return {}
    sections = data.get("SPBluetoothDataType")
    if not isinstance(sections, list):
        return {}
    devices: dict[str, dict[str, Any]] = {}
    for section in sections:
        if not isinstance(section, dict):
            continue
        connected = section.get("device_connected", [])
        if not isinstance(connected, list):
            continue
        for entry in connected:
            if not isinstance(entry, dict):
                continue
            for name, info in entry.items():
                if not isinstance(info, dict):
                    continue
                addr = str(info.get("device_address") or name).strip()
                devices[addr] = {
                    "id": addr,
                    "name": str(name),
                    "address": addr,
                    "minor_type": info.get("device_minorType"),
                    "rssi": info.get("device_rssi"),
                    "battery": info.get("device_batteryLevelMain"),
                    "transport": "bluetooth",
                }
    return devices


def parse_linux_bluetoothctl(raw: str) -> dict[str, dict[str, Any]]:
    """Parse `bluetoothctl devices Connected` lines: `Device AA:BB:CC:DD:EE:FF Name`."""
    devices: dict[str, dict[str, Any]] = {}
    for line in raw.splitlines():
        m = re.match(r"^\s*Device\s+([0-9A-Fa-f:]{17})\s+(.+?)\s*$", line)
        if m:
            addr, name = m.group(1), m.group(2)
            devices[addr] = {"id": addr, "name": name, "address": addr, "transport": "bluetooth"}
    return devices


# ── Thunderbolt & USB Hotplug Watcher (macOS / Linux) ───────────────────


def _collect_hardware_nodes(nodes: Any, transport: str, out: dict[str, dict[str, Any]]) -> None:
    if not isinstance(nodes, list):
        return
    for node in nodes:
        if not isinstance(node, dict):
            continue
        name = str(node.get("_name") or node.get("device_name") or "").strip()
        vendor = str(node.get("vendor_id") or node.get("vendor_name") or "").strip()
        product = str(node.get("product_id") or node.get("device_id") or "").strip()
        serial = str(node.get("serial_num") or node.get("domain_uuid") or "").strip()
        if name and (vendor or product or serial or transport == "thunderbolt"):
            dev_id = "|".join(part for part in (transport, vendor, product, serial or name) if part)
            out[dev_id] = {
                "id": dev_id,
                "name": name,
                "vendor": vendor or None,
                "product": product or None,
                "serial": serial or None,
                "transport": transport,
            }
        for child_key in ("_items", "items"):
            if child_key in node:
                _collect_hardware_nodes(node[child_key], transport, out)


def parse_macos_thunderbolt_usb_json(raw: str) -> dict[str, dict[str, Any]]:
    """Parse `system_profiler SPThunderboltDataType SPUSBDataType -json`."""
    data = strict_json_loads(raw)
    if not isinstance(data, dict):
        return {}
    devices: dict[str, dict[str, Any]] = {}
    _collect_hardware_nodes(data.get("SPThunderboltDataType"), "thunderbolt", devices)
    _collect_hardware_nodes(data.get("SPUSBDataType"), "usb", devices)
    return devices


def parse_linux_lsusb(raw: str) -> dict[str, dict[str, Any]]:
    """Parse `lsusb` lines: `Bus 001 Device 002: ID 1d6b:0002 Linux Foundation 2.0 root hub`."""
    devices: dict[str, dict[str, Any]] = {}
    for line in raw.splitlines():
        m = re.match(r"^Bus\s+(\d+)\s+Device\s+(\d+):\s+ID\s+([0-9a-fA-F:]+)\s*(.*)$", line.strip())
        if m:
            bus, dev, vidpid, name = m.groups()
            dev_id = f"usb|{vidpid}|{bus}:{dev}"
            devices[dev_id] = {
                "id": dev_id,
                "name": name.strip() or vidpid,
                "vendor": vidpid.split(":")[0],
                "product": vidpid.split(":")[1] if ":" in vidpid else None,
                "transport": "usb",
            }
    return devices


def diff_device_sets(
    previous: dict[str, dict[str, Any]],
    current: dict[str, dict[str, Any]],
    *,
    name_filter: str | None = None,
) -> list[dict[str, Any]]:
    """Diff two device maps into `connected`/`disconnected` trigger events."""
    needle = name_filter.lower().strip() if name_filter else ""
    events: list[dict[str, Any]] = []
    for dev_id, info in current.items():
        if dev_id not in previous:
            if not needle or needle in str(info.get("name", "")).lower() or needle in dev_id.lower():
                events.append({"event": "connected", "device": info})
    for dev_id, info in previous.items():
        if dev_id not in current:
            if not needle or needle in str(info.get("name", "")).lower() or needle in dev_id.lower():
                events.append({"event": "disconnected", "device": info})
    return events


# ── Filesystem Watcher ──────────────────────────────────────────────────


def validate_fs_glob_pattern(glob_pattern: str) -> str:
    """Validate that `glob_pattern` is a safe relative pattern with no `..` traversal."""
    if not glob_pattern or "\x00" in glob_pattern:
        raise ValueError(f"Invalid glob pattern: {glob_pattern!r}")
    if PurePath(glob_pattern).is_absolute() or glob_pattern.startswith(("/", "\\")):
        raise ValueError(f"Absolute glob pattern is forbidden: {glob_pattern!r}")
    parts = re.split(r"[/\\]", glob_pattern)
    if ".." in parts:
        raise ValueError(f"Parent traversal ('..') in glob pattern is forbidden: {glob_pattern!r}")
    return glob_pattern


def scan_directory_snapshot(root: Path, glob_pattern: str = "*") -> dict[str, tuple[int, int]]:
    """Return `{relative_path: (mtime_ns, size)}` for matching regular files under `root`."""
    validate_fs_glob_pattern(glob_pattern)
    snap: dict[str, tuple[int, int]] = {}
    try:
        root_res = root.resolve(strict=True)
    except OSError:
        return snap
    if not root_res.is_dir():
        return snap
    for path in root_res.glob(glob_pattern):
        try:
            rel = path.relative_to(root_res)
            cur = root_res
            escaped = False
            for part in rel.parts[:-1]:
                cur = cur / part
                parent_st = os.lstat(cur)
                if stat.S_ISLNK(parent_st.st_mode) or not stat.S_ISDIR(parent_st.st_mode):
                    escaped = True
                    break
            if escaped:
                continue
            st = os.lstat(path)
            if not stat.S_ISREG(st.st_mode):
                continue
            resolved = path.resolve(strict=True)
            if not resolved.is_relative_to(root_res):
                continue
            res_st = os.stat(resolved)
            if (res_st.st_dev, res_st.st_ino) != (st.st_dev, st.st_ino):
                continue
            snap[str(rel)] = (st.st_mtime_ns, st.st_size)
        except (OSError, ValueError):
            continue
    return snap


def diff_fs_snapshots(
    previous: dict[str, tuple[int, int]],
    current: dict[str, tuple[int, int]],
) -> list[dict[str, Any]]:
    """Return `created`, `modified`, and `deleted` file events between two snapshots."""
    events: list[dict[str, Any]] = []
    for rel, meta in current.items():
        if rel not in previous:
            events.append({"event": "created", "path": rel, "size": meta[1]})
        elif previous[rel] != meta:
            events.append({"event": "modified", "path": rel, "size": meta[1]})
    for rel in previous:
        if rel not in current:
            events.append({"event": "deleted", "path": rel})
    return events


# ── Inbound Call / Twilio / HTTP Poke Parser ────────────────────────────


def parse_call_webhook_payload(content_type: str, raw_body: bytes, query_string: str = "") -> dict[str, Any]:
    """Decode inbound call/Twilio form-urlencoded, JSON, or query/text poke payloads."""
    ctype = content_type.split(";")[0].strip().lower()
    if ctype == "application/x-www-form-urlencoded":
        parsed = {k: (v[0] if len(v) == 1 else v) for k, v in parse_qs(raw_body.decode("utf-8", "replace")).items()}
        kind = "twilio_call" if ("CallSid" in parsed or "SmsSid" in parsed) else "form_call"
        return {"format": kind, "fields": parsed}
    if raw_body:
        text = raw_body.decode("utf-8", "replace").strip()
        if text:
            try:
                return {"format": "json", "data": strict_json_loads(text)}
            except (json.JSONDecodeError, ValueError):
                return {"format": "text", "text": text}
    if query_string:
        params = {k: (v[0] if len(v) == 1 else v) for k, v in parse_qs(query_string).items()}
        return {"format": "query_poke", "params": params}
    return {"format": "poke", "trigger": "manual"}


# ── Port Knocking / Connection Attempt Sequence Tracker ─────────────────


class PortKnockTracker:
    """Bounded per-peer port-knock sequence state machine (1..16 ports)."""

    def __init__(
        self,
        sequence: tuple[int, ...] | list[int],
        *,
        window_sec: float = 10.0,
        max_peers: int = 1024,
    ) -> None:
        ports = tuple(int(p) for p in sequence)
        if not (1 <= len(ports) <= 16):
            raise ValueError("Port knock sequence must contain 1 to 16 ports")
        for port in ports:
            if not (0 <= port <= 65535):
                raise ValueError(f"Port out of range (0-65535): {port}")
        if not math.isfinite(window_sec) or window_sec <= 0:
            raise ValueError("window_sec must be a positive finite number")
        if max_peers <= 0:
            raise ValueError("max_peers must be positive")
        self.sequence = ports
        self.window_sec = float(window_sec)
        self.max_peers = max_peers
        # peer -> recent (port, monotonic_ts) knocks (len <= len(sequence))
        self._state: dict[str, list[tuple[int, float]]] = {}

    def record_knock(self, peer: str, port: int, now: float) -> bool:
        """Record a connection attempt to `port` from `peer`. Returns True when sequence completes."""
        seq_len = len(self.sequence)
        if seq_len == 1:
            return port == self.sequence[0]

        history = self._state.get(peer)
        if history is None:
            # Never allocate or evict active peers for a non-initial port knock.
            if port != self.sequence[0]:
                return False
            if len(self._state) >= self.max_peers:
                expired = [
                    k for k, items in self._state.items()
                    if not items or (now - items[-1][1]) > self.window_sec
                ]
                for k in expired:
                    del self._state[k]
                if len(self._state) >= self.max_peers:
                    oldest = min(self._state.items(), key=lambda kv: kv[1][-1][1])[0]
                    del self._state[oldest]
            self._state[peer] = [(port, now)]
            return False

        recent = [(p, ts) for (p, ts) in history if (now - ts) <= self.window_sec]
        recent.append((port, now))
        if len(recent) > seq_len:
            recent = recent[-seq_len:]

        # Check full sequence completion within window_sec.
        if (
            len(recent) == seq_len
            and tuple(p for p, _ in recent) == self.sequence
            and (recent[-1][1] - recent[0][1]) <= self.window_sec
        ):
            self._state.pop(peer, None)
            return True

        # Keep the longest valid suffix of `recent` that is a prefix of `self.sequence`.
        best_keep: list[tuple[int, float]] = []
        for k in range(min(len(recent), seq_len - 1), 0, -1):
            suffix = recent[-k:]
            if tuple(p for p, _ in suffix) == self.sequence[:k]:
                best_keep = suffix
                break
        if best_keep:
            self._state[peer] = best_keep
        else:
            self._state.pop(peer, None)
        return False


# ── WebSocket RFC 6455 Pure Python Frame Codec ──────────────────────────

_WS_GUID = "258EAFA5-E914-47DA-95CA-C5AB0DC85B11"
WS_OP_CONT = 0x0
WS_OP_TEXT = 0x1
WS_OP_BINARY = 0x2
WS_OP_CLOSE = 0x8
WS_OP_PING = 0x9
WS_OP_PONG = 0xA


_WS_VALID_OPCODES = frozenset((WS_OP_CONT, WS_OP_TEXT, WS_OP_BINARY, WS_OP_CLOSE, WS_OP_PING, WS_OP_PONG))


def ws_accept_key(sec_websocket_key: str) -> str:
    """Compute RFC 6455 `Sec-WebSocket-Accept` from a 16-byte base64 `Sec-WebSocket-Key`."""
    cleaned = sec_websocket_key.strip()
    if not cleaned or not cleaned.isascii():
        raise ValueError("Invalid Sec-WebSocket-Key")
    try:
        raw_key = base64.b64decode(cleaned.encode("ascii"), validate=True)
    except (ValueError, UnicodeEncodeError) as exc:
        raise ValueError("Invalid base64 Sec-WebSocket-Key") from exc
    if len(raw_key) != 16:
        raise ValueError("Sec-WebSocket-Key must decode to 16 bytes (RFC 6455 §4.1)")
    digest = hashlib.sha1((cleaned + _WS_GUID).encode("ascii")).digest()
    return base64.b64encode(digest).decode("ascii")


def ws_encode_frame(payload: bytes, *, opcode: int = WS_OP_TEXT, mask: bool = False) -> bytes:
    """Encode a single FIN RFC 6455 WebSocket frame."""
    if not (0 <= opcode <= 0xF):
        raise ValueError(f"Invalid WebSocket opcode: {opcode}")
    length = len(payload)
    header = bytearray([0x80 | opcode])
    mask_bit = 0x80 if mask else 0x00
    if length < 126:
        header.append(mask_bit | length)
    elif length <= 0xFFFF:
        header.append(mask_bit | 126)
        header.extend(struct.pack("!H", length))
    else:
        header.append(mask_bit | 127)
        header.extend(struct.pack("!Q", length))
    if mask:
        key = os.urandom(4)
        header.extend(key)
        masked = bytes(b ^ key[i & 3] for i, b in enumerate(payload))
        return bytes(header) + masked
    return bytes(header) + payload


def ws_decode_frame(
    read_exact: Callable[[int], bytes],
    *,
    require_masked: bool = True,
    max_payload: int = 65536,
) -> tuple[bool, int, bytes]:
    """Decode one RFC 6455 frame from `read_exact(n)` into `(fin, opcode, payload)`."""
    head = read_exact(2)
    b0, b1 = head[0], head[1]
    fin = bool(b0 & 0x80)
    rsv = b0 & 0x70
    if rsv != 0:
        raise ValueError("Non-zero WebSocket RSV bits are not supported")
    opcode = b0 & 0x0F
    if opcode not in _WS_VALID_OPCODES:
        raise ValueError(f"Unsupported WebSocket opcode: 0x{opcode:x}")
    if opcode >= 0x8 and not fin:
        raise ValueError("Fragmented WebSocket control frames are forbidden (RFC 6455 §5.5)")
    masked = bool(b1 & 0x80)
    if require_masked and not masked:
        raise ValueError("Client WebSocket frames must be masked (RFC 6455 §5.1)")
    length = b1 & 0x7F
    if length == 126:
        length = struct.unpack("!H", read_exact(2))[0]
    elif length == 127:
        length = struct.unpack("!Q", read_exact(8))[0]
    if opcode >= 0x8 and length > 125:
        raise ValueError("WebSocket control frame exceeds 125 bytes")
    if length > max_payload:
        raise ValueError(f"WebSocket payload exceeds limit ({length} > {max_payload})")
    mask_key = read_exact(4) if masked else b""
    data = read_exact(length) if length > 0 else b""
    if masked:
        data = bytes(b ^ mask_key[i & 3] for i, b in enumerate(data))
    return fin, opcode, data


# ── MQTT 3.1.1 Pure Python Wire Codec ───────────────────────────────────

MQTT_CONNECT = 1
MQTT_CONNACK = 2
MQTT_PUBLISH = 3
MQTT_PUBACK = 4
MQTT_SUBSCRIBE = 8
MQTT_SUBACK = 9
MQTT_PINGREQ = 12
MQTT_PINGRESP = 13
MQTT_DISCONNECT = 14


def mqtt_encode_remaining_length(length: int) -> bytes:
    """Encode an MQTT 3.1.1 variable-byte remaining length (0..268,435,455)."""
    if not (0 <= length <= 268435455):
        raise ValueError(f"MQTT remaining length out of range: {length}")
    out = bytearray()
    while True:
        encoded = length % 128
        length //= 128
        if length > 0:
            encoded |= 0x80
        out.append(encoded)
        if length == 0:
            break
    return bytes(out)


def mqtt_decode_remaining_length(
    read_exact: Callable[[int], bytes],
    *,
    max_length: int = 262144,
) -> int:
    """Decode an MQTT 3.1.1 variable-byte remaining length from `read_exact`."""
    multiplier = 1
    value = 0
    for _ in range(4):
        byte = read_exact(1)[0]
        value += (byte & 0x7F) * multiplier
        if value > max_length:
            raise ValueError(f"MQTT packet exceeds max length ({value} > {max_length})")
        if (byte & 0x80) == 0:
            return value
        multiplier *= 128
    raise ValueError("Malformed MQTT remaining length (exceeds 4 bytes)")


def _mqtt_str(text: str) -> bytes:
    raw = text.encode("utf-8")
    if len(raw) > 0xFFFF:
        raise ValueError("MQTT UTF-8 string exceeds 65535 bytes")
    return struct.pack("!H", len(raw)) + raw


def mqtt_encode_connect(
    client_id: str,
    *,
    keepalive: int = 30,
    username: str | None = None,
    password: str | None = None,
) -> bytes:
    """Build an MQTT 3.1.1 CONNECT packet (CleanSession=1)."""
    flags = 0x02  # Clean Session
    payload = bytearray(_mqtt_str(client_id))
    if password is not None and username is None:
        raise ValueError("MQTT password requires username (MQTT 3.1.1 §3.1.2.9)")
    if username is not None:
        flags |= 0x80
        payload.extend(_mqtt_str(username))
        if password is not None:
            flags |= 0x40
            payload.extend(_mqtt_str(password))
    var_header = _mqtt_str("MQTT") + bytes([0x04, flags]) + struct.pack("!H", max(5, min(65535, keepalive)))
    body = var_header + bytes(payload)
    return bytes([MQTT_CONNECT << 4]) + mqtt_encode_remaining_length(len(body)) + body


def validate_mqtt_topic_filter(topic: str) -> None:
    """Validate an MQTT 3.1.1 §4.7 topic filter."""
    if not topic or "\x00" in topic:
        raise ValueError(f"Invalid MQTT SUBSCRIBE topic filter: {topic!r}")
    parts = topic.split("/")
    for i, part in enumerate(parts):
        if "#" in part and (part != "#" or i != len(parts) - 1):
            raise ValueError(f"Invalid MQTT '#' wildcard in topic filter: {topic!r}")
        if "+" in part and part != "+":
            raise ValueError(f"Invalid MQTT '+' wildcard in topic filter: {topic!r}")


_validate_mqtt_topic_filter = validate_mqtt_topic_filter


def mqtt_encode_subscribe(packet_id: int, topics: list[str], *, qos: int = 0) -> bytes:
    """Build an MQTT 3.1.1 SUBSCRIBE packet for one or more topic filters."""
    if not topics:
        raise ValueError("MQTT SUBSCRIBE requires at least one topic")
    if qos not in (0, 1):
        raise ValueError(f"Unsupported MQTT QoS: {qos}")
    body = bytearray(struct.pack("!H", packet_id & 0xFFFF))
    for topic in topics:
        validate_mqtt_topic_filter(topic)
        body.extend(_mqtt_str(topic))
        body.append(qos)
    return bytes([(MQTT_SUBSCRIBE << 4) | 0x02]) + mqtt_encode_remaining_length(len(body)) + bytes(body)


def mqtt_encode_publish(
    topic: str,
    payload: bytes,
    *,
    qos: int = 0,
    packet_id: int | None = None,
    retain: bool = False,
) -> bytes:
    """Build an MQTT 3.1.1 PUBLISH packet (QoS 0 or 1)."""
    if not topic or "\x00" in topic or "+" in topic or "#" in topic:
        raise ValueError(f"Invalid MQTT publish topic: {topic!r}")
    if qos not in (0, 1):
        raise ValueError(f"Unsupported MQTT QoS: {qos}")
    flags = (qos << 1) | (1 if retain else 0)
    body = bytearray(_mqtt_str(topic))
    if qos == 1:
        if packet_id is None or not (1 <= packet_id <= 0xFFFF):
            raise ValueError("MQTT QoS 1 PUBLISH requires packet_id in 1..65535")
        body.extend(struct.pack("!H", packet_id))
    body.extend(payload)
    return bytes([(MQTT_PUBLISH << 4) | flags]) + mqtt_encode_remaining_length(len(body)) + bytes(body)


def mqtt_encode_puback(packet_id: int) -> bytes:
    return bytes([MQTT_PUBACK << 4, 2]) + struct.pack("!H", packet_id & 0xFFFF)


def mqtt_encode_pingreq() -> bytes:
    return bytes([MQTT_PINGREQ << 4, 0])


def mqtt_encode_disconnect() -> bytes:
    return bytes([MQTT_DISCONNECT << 4, 0])


def mqtt_decode_publish(flags: int, body: bytes) -> dict[str, Any]:
    """Decode an MQTT 3.1.1 PUBLISH packet body into structured dict."""
    if len(body) < 2:
        raise ValueError("Truncated MQTT PUBLISH topic length")
    topic_len = struct.unpack("!H", body[:2])[0]
    pos = 2 + topic_len
    if pos > len(body):
        raise ValueError("Truncated MQTT PUBLISH topic")
    topic = body[2:pos].decode("utf-8")
    if not topic or "\x00" in topic or "+" in topic or "#" in topic:
        raise ValueError(f"Invalid MQTT PUBLISH topic: {topic!r}")
    qos = (flags >> 1) & 0x03
    if qos > 2:
        raise ValueError(f"Invalid MQTT QoS bits: {qos}")
    packet_id: int | None = None
    if qos > 0:
        if pos + 2 > len(body):
            raise ValueError("Truncated MQTT PUBLISH packet identifier")
        packet_id = struct.unpack("!H", body[pos:pos + 2])[0]
        if packet_id == 0:
            raise ValueError("MQTT PUBLISH QoS > 0 packet_id must be non-zero")
        pos += 2
    raw_payload = body[pos:]
    result: dict[str, Any] = {
        "topic": topic,
        "qos": qos,
        "retain": bool(flags & 0x01),
        "dup": bool(flags & 0x08),
        "bytes": len(raw_payload),
    }
    if packet_id is not None:
        result["packet_id"] = packet_id
    try:
        text = raw_payload.decode("utf-8").strip()
        try:
            result["format"] = "json"
            result["data"] = strict_json_loads(text)
        except (json.JSONDecodeError, ValueError):
            result["format"] = "text"
            result["text"] = text
    except UnicodeDecodeError:
        result["format"] = "binary"
        result["hex"] = raw_payload.hex()
    return result


def mqtt_topic_matches(pattern: str, topic: str) -> bool:
    """Match an MQTT topic against a subscription filter (`+` single-level, `#` multi-level)."""
    if not pattern or not topic or "\x00" in pattern or "\x00" in topic:
        return False
    # MQTT 3.1.1 §4.7.1: published topic names must not contain wildcard characters.
    if "+" in topic or "#" in topic:
        return False
    # MQTT 3.1.1 §4.7.2: leading '#' or '+' wildcards must never match '$'-prefixed topics.
    if topic.startswith("$") and (pattern.startswith("#") or pattern.startswith("+")):
        return False
    p_parts = pattern.split("/")
    t_parts = topic.split("/")
    for i, part in enumerate(p_parts):
        if "#" in part and (part != "#" or i != len(p_parts) - 1):
            return False
        if "+" in part and part != "+":
            return False
    for i, part in enumerate(p_parts):
        if part == "#":
            return True
        if i >= len(t_parts):
            return False
        if part != "+" and part != t_parts[i]:
            return False
    return len(p_parts) == len(t_parts)


# ── SSE (Server-Sent Events) Incremental Parser ─────────────────────────


class SseEventParser:
    """Spec-compliant incremental `text/event-stream` line parser with size cap."""

    def __init__(self, *, max_data_bytes: int = 262144) -> None:
        self.max_data_bytes = max_data_bytes
        self.last_event_id: str | None = None
        self.retry_ms: int | None = None
        self._event_name: str = "message"
        self._data_lines: list[str] = []
        self._data_bytes: int = 0
        self._oversized: bool = False

    def feed_line(self, raw_line: str) -> dict[str, Any] | None:
        """Feed one decoded line (without or with trailing CRLF). Returns event dict on blank line."""
        line = raw_line.rstrip("\r\n")
        if line == "":
            if self._oversized or not self._data_lines:
                self._reset_current()
                return None
            joined = "\n".join(self._data_lines)
            ev_name = self._event_name or "message"
            ev_id = self.last_event_id
            self._reset_current()
            try:
                parsed = strict_json_loads(joined)
                return {"event": ev_name, "id": ev_id, "format": "json", "data": parsed}
            except (json.JSONDecodeError, ValueError):
                return {"event": ev_name, "id": ev_id, "format": "text", "text": joined}
        if line.startswith(":"):
            return None
        field, sep, value = line.partition(":")
        if sep and value.startswith(" "):
            value = value[1:]
        if field == "event":
            self._event_name = value or "message"
        elif field == "data":
            self._data_bytes += len(value.encode("utf-8")) + 1
            if self._data_bytes > self.max_data_bytes:
                self._oversized = True
                self._data_lines.clear()
            elif not self._oversized:
                self._data_lines.append(value)
        elif field == "id":
            if (
                len(value) <= 4096
                and "\x00" not in value
                and "\r" not in value
                and "\n" not in value
                and value.isascii()
                and all(0x20 <= ord(ch) <= 0x7E for ch in value)
            ):
                self.last_event_id = value
        elif field == "retry":
            if value.isascii() and value.isdigit():
                self.retry_ms = min(300_000, int(value))
        return None

    def mark_oversized(self) -> None:
        self._oversized = True
        self._data_lines.clear()

    def reset_event(self) -> None:
        self._reset_current()

    def _reset_current(self) -> None:
        self._event_name = "message"
        self._data_lines.clear()
        self._data_bytes = 0
        self._oversized = False


# ── MIDI 1.0 & RTP-MIDI (Apple Network MIDI) Pure Python Codec ──────────

_MIDI_NOTE_NAMES = ("C", "C#", "D", "D#", "E", "F", "F#", "G", "G#", "A", "A#", "B")


def midi_note_name(note: int) -> str:
    """Convert MIDI note number (0..127) to scientific pitch notation (e.g. 60 -> 'C4')."""
    if not (0 <= note <= 127):
        raise ValueError(f"MIDI note out of range (0-127): {note}")
    return f"{_MIDI_NOTE_NAMES[note % 12]}{(note // 12) - 1}"


def encode_midi_message(kind: str, channel: int, data1: int, data2: int = 0) -> bytes:
    """Encode a 2- or 3-byte MIDI 1.0 channel message (channel 1..16)."""
    if not (1 <= channel <= 16):
        raise ValueError(f"MIDI channel must be 1..16, got {channel}")
    ch = channel - 1
    k = kind.strip().lower()
    if k == "note_off":
        return bytes([0x80 | ch, data1 & 0x7F, data2 & 0x7F])
    if k == "note_on":
        return bytes([0x90 | ch, data1 & 0x7F, data2 & 0x7F])
    if k in ("cc", "control_change"):
        return bytes([0xB0 | ch, data1 & 0x7F, data2 & 0x7F])
    if k in ("pc", "program_change"):
        return bytes([0xC0 | ch, data1 & 0x7F])
    if k == "pitch_bend":
        val = max(0, min(16383, int(data1)))
        return bytes([0xE0 | ch, val & 0x7F, (val >> 7) & 0x7F])
    raise ValueError(f"Unsupported MIDI message kind: {kind!r}")


def _decode_raw_midi_stream(buf: bytes, *, delta_prefixed: bool = False, max_messages: int = 128) -> list[dict[str, Any]]:
    messages: list[dict[str, Any]] = []
    pos = 0
    running_status = 0
    first_event = True
    while pos < len(buf) and len(messages) < max_messages:
        if delta_prefixed and not first_event:
            # Skip RFC 6295 variable-length delta-time (up to 4 bytes).
            for _ in range(4):
                if pos >= len(buf):
                    return messages
                b = buf[pos]
                pos += 1
                if (b & 0x80) == 0:
                    break
        first_event = False
        if pos >= len(buf):
            break
        byte = buf[pos]
        if byte >= 0xF8:
            # Real-time single-byte MIDI message (clock/start/stop).
            pos += 1
            continue
        if byte == 0xF0:
            # Skip SysEx until 0xF7.
            end = buf.find(b"\xF7", pos + 1)
            if end < 0:
                break
            pos = end + 1
            running_status = 0
            continue
        if byte >= 0x80:
            status = byte
            pos += 1
            if status < 0xF0:
                running_status = status
            else:
                running_status = 0
                if status in (0xF1, 0xF3):
                    if pos < len(buf) and buf[pos] < 0x80:
                        pos += 1
                elif status == 0xF2:
                    if pos + 2 <= len(buf) and buf[pos] < 0x80 and buf[pos + 1] < 0x80:
                        pos += 2
                continue
        elif running_status:
            status = running_status
        else:
            pos += 1
            continue

        msg_type = status & 0xF0
        channel = (status & 0x0F) + 1
        if msg_type in (0xC0, 0xD0):
            if pos >= len(buf):
                break
            if buf[pos] >= 0x80:
                if delta_prefixed:
                    break
                continue
            d1 = buf[pos]
            pos += 1
            if msg_type == 0xC0:
                messages.append({"type": "program_change", "channel": channel, "program": d1})
            else:
                messages.append({"type": "channel_pressure", "channel": channel, "pressure": d1})
        elif msg_type in (0x80, 0x90, 0xA0, 0xB0, 0xE0):
            if pos + 2 > len(buf):
                break
            if buf[pos] >= 0x80:
                if delta_prefixed:
                    break
                continue
            if buf[pos + 1] >= 0x80:
                if delta_prefixed:
                    break
                pos += 1
                continue
            d1 = buf[pos]
            d2 = buf[pos + 1]
            pos += 2
            if msg_type == 0x80 or (msg_type == 0x90 and d2 == 0):
                messages.append({
                    "type": "note_off",
                    "channel": channel,
                    "note": d1,
                    "note_name": midi_note_name(d1),
                    "velocity": d2,
                })
            elif msg_type == 0x90:
                messages.append({
                    "type": "note_on",
                    "channel": channel,
                    "note": d1,
                    "note_name": midi_note_name(d1),
                    "velocity": d2,
                })
            elif msg_type == 0xA0:
                messages.append({
                    "type": "poly_aftertouch",
                    "channel": channel,
                    "note": d1,
                    "note_name": midi_note_name(d1),
                    "pressure": d2,
                })
            elif msg_type == 0xB0:
                messages.append({"type": "control_change", "channel": channel, "controller": d1, "value": d2})
            elif msg_type == 0xE0:
                messages.append({"type": "pitch_bend", "channel": channel, "value": ((d2 << 7) | d1) - 8192})
    return messages


def _try_decode_rtp_midi(raw: bytes) -> list[dict[str, Any]] | None:
    """Attempt RFC 6295 RTP-MIDI decoding; return None if packet is not valid RTP-MIDI."""
    if len(raw) < 13 or (raw[0] & 0xC0) != 0x80 or (raw[1] & 0x7F) != 97:
        return None
    csrc_count = raw[0] & 0x0F
    offset = 12 + (4 * csrc_count)
    if raw[0] & 0x10:
        # RTP header extension: 4-byte header + 4 * ext_words bytes.
        if offset + 4 > len(raw):
            return None
        ext_words = struct.unpack("!H", raw[offset + 2:offset + 4])[0]
        offset += 4 + (4 * ext_words)
    if offset >= len(raw):
        return None
    header_byte = raw[offset]
    long_len = bool(header_byte & 0x80)
    j_flag = bool(header_byte & 0x40)
    z_flag = bool(header_byte & 0x20)
    if long_len:
        if offset + 2 > len(raw):
            return None
        cmd_len = ((header_byte & 0x0F) << 8) | raw[offset + 1]
        cmd_start = offset + 2
    else:
        cmd_len = header_byte & 0x0F
        cmd_start = offset + 1
    cmd_end = cmd_start + cmd_len
    if cmd_end > len(raw):
        return None
    # If J=0 (no recovery journal), RTP-MIDI payload must match packet boundary (unless P bit padding).
    has_padding = bool(raw[0] & 0x20)
    if not j_flag and not has_padding and cmd_end != len(raw):
        return None
    if cmd_len == 0:
        # RFC 6295 §3.1: when LEN == 0, Z must be 0; valid keepalive/journal-only packet has no MIDI events.
        return None if z_flag else []
    cmd_slice = raw[cmd_start:cmd_end]
    if z_flag:
        pos = 0
        for _ in range(4):
            if pos >= len(cmd_slice):
                return None
            b = cmd_slice[pos]
            pos += 1
            if (b & 0x80) == 0:
                break
        cmd_slice = cmd_slice[pos:]
    decoded = _decode_raw_midi_stream(cmd_slice, delta_prefixed=True)
    return decoded if decoded else None


_APPLE_MIDI_CONTROL_CMDS = frozenset((b"IN", b"OK", b"NO", b"BY", b"CK", b"RS", b"RL"))


def decode_midi_bytes(raw: bytes) -> list[dict[str, Any]]:
    """Decode raw MIDI 1.0 bytes OR an RTP-MIDI (RFC 6295) UDP packet."""
    if not raw:
        return []
    # AppleMIDI / Network MIDI session control packets (0xFFFF + 2-byte command).
    if len(raw) >= 4 and raw[:2] == b"\xff\xff" and raw[2:4] in _APPLE_MIDI_CONTROL_CMDS:
        return []
    rtp = _try_decode_rtp_midi(raw)
    if rtp is not None:
        return rtp
    return _decode_raw_midi_stream(raw, delta_prefixed=False)


# ── Wi-Fi SSID Parsers (macOS / Linux) ──────────────────────────────────


def parse_macos_wifi_ssid(raw: str) -> str | None:
    """Parse `networksetup -getairportnetwork` or `ipconfig getsummary` output for Wi-Fi SSID."""
    for line in raw.splitlines():
        m = re.match(r"^\s*Current Wi-Fi Network:\s*(.+?)\s*$", line)
        if m:
            ssid = m.group(1).strip()
            if not ssid or ssid == "<redacted>" or ssid.startswith("You are not associated"):
                return None
            return ssid
        m2 = re.match(r"^\s*SSID\s*:\s*(.+?)\s*$", line)
        if m2:
            ssid = m2.group(1).strip()
            if ssid and ssid != "<redacted>":
                return ssid
    return None


def parse_linux_wifi_ssid(raw: str, *, nmcli: bool = False) -> str | None:
    """Parse `iwgetid -r` or `nmcli -t -f active,ssid dev wifi` output for Wi-Fi SSID."""
    if nmcli:
        for line in raw.splitlines():
            cleaned = line.strip()
            if cleaned.startswith("yes:"):
                ssid = cleaned[4:].replace("\\:", ":").strip()
                return ssid or None
        return None
    for line in raw.splitlines():
        cleaned = line.strip()
        if not cleaned:
            continue
        if cleaned.startswith("yes:"):
            ssid = cleaned[4:].replace("\\:", ":").strip()
            return ssid or None
        if cleaned.startswith("no:"):
            continue
        return cleaned
    return None


# ── 5-Field Cron Expression Matcher ─────────────────────────────────────


def _parse_cron_field(spec: str, lo: int, hi: int, *, map_seven_to_zero: bool = False) -> frozenset[int]:
    values: set[int] = set()
    for part in spec.split(","):
        part = part.strip()
        if not part:
            raise ValueError(f"Empty cron field element in {spec!r}")
        step = 1
        has_step = "/" in part
        if has_step:
            base, step_str = part.split("/", 1)
            if not step_str.isdigit() or int(step_str) <= 0:
                raise ValueError(f"Invalid cron step in {part!r}")
            step = int(step_str)
        else:
            base = part
        if base == "*":
            start, end = lo, hi
        elif "-" in base:
            a_str, b_str = base.split("-", 1)
            if not a_str.isdigit() or not b_str.isdigit():
                raise ValueError(f"Invalid cron range in {part!r}")
            start, end = int(a_str), int(b_str)
        elif base.isdigit():
            val = int(base)
            if map_seven_to_zero and val == 7:
                val = 0
            if not (lo <= val <= hi):
                raise ValueError(f"Cron value {val} out of bounds [{lo}..{hi}]")
            if has_step:
                start, end = val, hi
            else:
                values.add(val)
                continue
        else:
            raise ValueError(f"Invalid cron token {part!r}")
        if map_seven_to_zero and end == 7:
            # Allow ranges ending at 7 (Sunday) like 5-7 -> 5, 6, 0.
            if start < lo or start > 7 or start > end:
                raise ValueError(f"Cron range {start}-{end} out of bounds")
            for v in range(start, end + 1, step):
                values.add(0 if v == 7 else v)
        else:
            if start < lo or end > hi or start > end:
                raise ValueError(f"Cron range {start}-{end} out of bounds [{lo}..{hi}]")
            for v in range(start, end + 1, step):
                values.add(v)
    if not values:
        raise ValueError(f"Cron field produced empty set: {spec!r}")
    return frozenset(values)


@dataclass(frozen=True)
class CronSchedule:
    expression: str
    minutes: frozenset[int]
    hours: frozenset[int]
    days_of_month: frozenset[int]
    months: frozenset[int]
    days_of_week: frozenset[int]
    dom_wildcard: bool
    dow_wildcard: bool

    def matches(self, dt: datetime) -> bool:
        if dt.minute not in self.minutes or dt.hour not in self.hours or dt.month not in self.months:
            return False
        cron_dow = (dt.weekday() + 1) % 7  # Sun=0, Mon=1, ..., Sat=6
        dom_ok = dt.day in self.days_of_month
        dow_ok = cron_dow in self.days_of_week
        # Standard POSIX cron: if both dom and dow are restricted, either match triggers.
        if not self.dom_wildcard and not self.dow_wildcard:
            return dom_ok or dow_ok
        return dom_ok and dow_ok


def parse_cron_expression(expression: str) -> CronSchedule:
    """Parse a standard 5-field cron expression (`min hour dom month dow`)."""
    fields = expression.strip().split()
    if len(fields) != 5:
        raise ValueError(f"Expected 5-field cron expression, got {expression!r}")
    return CronSchedule(
        expression=expression.strip(),
        minutes=_parse_cron_field(fields[0], 0, 59),
        hours=_parse_cron_field(fields[1], 0, 23),
        days_of_month=_parse_cron_field(fields[2], 1, 31),
        months=_parse_cron_field(fields[3], 1, 12),
        days_of_week=_parse_cron_field(fields[4], 0, 6, map_seven_to_zero=True),
        dom_wildcard=fields[2].strip() in ("*", "*/1"),
        dow_wildcard=fields[4].strip() in ("*", "*/1"),
    )
