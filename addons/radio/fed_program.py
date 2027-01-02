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


def read_bulletin(command: Sequence[str], source: bytes, *, timeout: float) -> dict:
    """One companion reply. Never expose a source page or the child's stderr."""
    try:
        result = run_fed(command, source, timeout=timeout)
    except subprocess.SubprocessError as exc:
        raise ValueError("Bulletin command unavailable") from exc
    if result.returncode:
        raise ValueError("Bulletin command failed")
    try:
        frame = json.loads(result.stdout.decode(), object_pairs_hook=distinct_fields)
    except (ValueError, RecursionError) as exc:
        raise ValueError("Invalid bulletin reply") from exc
    if not isinstance(frame, dict) or set(frame) != {"ok"} or not isinstance(frame["ok"], dict):
        raise ValueError("Bulletin unavailable")
    return frame["ok"]
