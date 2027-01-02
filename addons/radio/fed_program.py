"""Programs that read what the radio gives them."""

from __future__ import annotations

from collections.abc import Sequence
import json
import subprocess
import tempfile


def run_fed(
    command: Sequence[str], source: bytes, *, timeout: float, check: bool = False,
    pass_fds: tuple[int, ...] = (),
) -> subprocess.CompletedProcess[bytes]:
    """Run a program that reads `source` from a file.

    A pipe can stop both sides for ever. When macOS runs out of pipe memory, a
    new pipe holds 512 bytes, and select() still calls a full one writable. The
    writer then sleeps until the program reads, the program sleeps until someone
    reads its answer, and the time limit never comes.
    """
    with tempfile.TemporaryFile() as stream:
        stream.write(source)
        stream.seek(0)
        return subprocess.run(command, stdin=stream, capture_output=True, timeout=timeout, check=check,
                              pass_fds=pass_fds)


def distinct_fields(pairs):
    fields = dict(pairs)
    if len(fields) != len(pairs):
        raise ValueError("Duplicate reply field")
    return fields


def decode_decision(line: str | bytes) -> object:
    """Both deciders speak UTF-8 JSON. Never repair a damaged reply."""
    def record(pairs):
        fields = distinct_fields(pairs)
        # Escaped lone surrogates cannot be written to a UTF-8 report.
        for value in fields.values():
            if isinstance(value, str):
                value.encode("utf-8")
        return fields

    def reject_number(value: str) -> None:
        raise ValueError(value)

    text = line.decode("utf-8") if isinstance(line, bytes) else line
    return json.loads(text, object_pairs_hook=record, parse_constant=reject_number)


class BulletinError(ValueError):
    """A bounded station diagnostic, with no page, address or child stderr."""


def read_bulletin(command: Sequence[str], source: bytes, *, timeout: float) -> dict:
    """One companion reply. Never expose a source page or the child's stderr."""
    try:
        result = run_fed(command, source, timeout=timeout)
    except (OSError, subprocess.SubprocessError) as exc:
        raise BulletinError("Bulletin command unavailable") from exc
    if result.returncode:
        raise BulletinError("Bulletin command failed")
    return decode_bulletin(result.stdout)


def decode_bulletin(raw: bytes) -> dict:
    try:
        frame = json.loads(raw.decode(), object_pairs_hook=distinct_fields)
    except (ValueError, RecursionError) as exc:
        raise BulletinError("Invalid bulletin reply") from exc
    if isinstance(frame, dict) and frame.keys() == {"refused"}:
        # The station may log a protocol code. Even a faulty companion
        # cannot pass arbitrary page text through to the diagnostic.
        match frame["refused"]:
            case ("weather_source" | "weather_status" | "weather_size" | "weather_encoding" | "weather_clock"
                  | "html_cpu" | "html_allocation" | "html_recoveries" | "html_depth" | "html_unclosed"
                  | "weather_observation" | "traffic_source" | "traffic_status" | "traffic_content_type"
                  | "traffic_clock" | "traffic_encoding" | "traffic_size" | "traffic_freshness"
                  | "traffic_observation" | "invalid_frame" | "article_unavailable") as reason:
                raise BulletinError(f"Bulletin refused ({reason})")
    if not isinstance(frame, dict) or set(frame) != {"ok"} or not isinstance(frame["ok"], dict):
        raise BulletinError("Bulletin unavailable")
    return frame["ok"]
