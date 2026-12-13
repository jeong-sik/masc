"""Pure Python 3 signal decoders and hardware/audio/filesystem detectors.

Zero third-party dependencies: uses only Python stdlib so the bridge and tests
work cleanly on macOS and Linux out of the box.
"""
from __future__ import annotations

from dataclasses import dataclass
import json
import math
from pathlib import Path
import re
import struct
from typing import Any
from urllib.parse import parse_qs


def _reject_non_finite_constant(constant: str) -> Any:
    raise ValueError(f"Non-finite JSON constant: {constant}")


def strict_json_loads(text: str) -> Any:
    """Parse JSON while rejecting NaN/Infinity constants."""
    return json.loads(text, parse_constant=_reject_non_finite_constant)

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


def decode_osc_message(raw: bytes) -> dict[str, Any]:
    """Decode one OSC 1.0 message into `{"address": str, "args": list}`."""
    if not raw or not raw.startswith(b"/"):
        raise ValueError("Not an OSC message")
    address, pos = _read_osc_string(raw, 0)
    if pos >= len(raw):
        return {"address": address, "args": []}
    typetags, pos = _read_osc_string(raw, pos)
    if not typetags.startswith(","):
        raise ValueError("Invalid OSC typetag string")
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


def decode_osc_packet(raw: bytes, *, max_depth: int = 16) -> list[dict[str, Any]]:
    """Decode an OSC message or `#bundle` packet into a list of OSC messages."""
    if max_depth <= 0:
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
            messages.extend(decode_osc_packet(raw[pos:pos + size], max_depth=max_depth - 1))
            pos += size
        return messages
    return [decode_osc_message(raw)]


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
    data = json.loads(raw)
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
    data = json.loads(raw)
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


def scan_directory_snapshot(root: Path, glob_pattern: str = "*") -> dict[str, tuple[int, int]]:
    """Return `{relative_path: (mtime_ns, size)}` for matching regular files under `root`."""
    snap: dict[str, tuple[int, int]] = {}
    if not root.exists():
        return snap
    for path in root.glob(glob_pattern):
        try:
            if path.is_symlink():
                continue
            if path.is_file():
                st = path.stat()
                snap[str(path.relative_to(root))] = (st.st_mtime_ns, st.st_size)
        except OSError:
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
