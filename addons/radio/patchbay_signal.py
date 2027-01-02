"""Hand one reserved Patchbay signal to the station's native sender."""

import asyncio
import json
from pathlib import Path

from protocol import webhook_event_id as event_id


class NotSent(OSError):
    """This particular attempt could not have reached the webhook receiver."""


class ReceiptMismatch(Exception):
    """The receiver retained an event with a different identity."""


def _distinct_fields(fields: list[tuple]) -> dict:
    result = dict(fields)
    if len(fields) != len(result):
        raise ValueError("Repeated field in radio protocol reply")
    return result


def decode_reply(line: str | bytes):
    return json.loads(line, object_pairs_hook=_distinct_fields)


def has_protocol(line: str, name: str, expected: int) -> bool:
    """A private helper greets the station with one named integer version."""
    if not isinstance(line, str):
        return False
    try:
        value = decode_reply(line)
    except (ValueError, RecursionError):
        return False
    if not isinstance(value, dict) or len(value) != 1:
        return False
    version = value.get(name)
    return type(version) is int and version == expected


def compatible(line: str) -> bool:
    return has_protocol(line, "radio_patchbay", 5)


async def deliver(
    workspace: Path,
    port: int,
    installation: str,
    binding: str,
    delivery_id: str,
    kind: str,
    *,
    context: dict | None = None,
    script_ref: dict | None = None,
    retry: bool = False,
    program: str | Path | None = None,
) -> tuple[str | None, bool]:
    """Only a confirmed receipt settles this reservation. A lost pipe leaves it pinned."""
    request = json.dumps({
        "workspace": str(workspace.absolute()), "port": port, "installation": installation,
        "binding": binding, "delivery_id": delivery_id, "kind": kind, "retry": retry,
        "payload": script_ref if script_ref is not None else context or {},
    }, ensure_ascii=False, allow_nan=False, separators=(",", ":")).encode()
    try:
        child = await asyncio.create_subprocess_exec(
            "masc-addon-worker" if program is None else program, "radio-signal",
            stdin=asyncio.subprocess.PIPE, stdout=asyncio.subprocess.PIPE, stderr=asyncio.subprocess.DEVNULL,
        )
    except OSError as exc:
        raise NotSent("Could not start the radio sender") from exc
    try:
        output, _ = await child.communicate(request)
    except OSError:
        return None, False
    finally:
        if child.returncode is None:
            try:
                child.kill()
            except ProcessLookupError:
                pass
            await child.wait()
    if child.returncode != 0:
        return None, False
    try:
        result = decode_reply(output)
    except (ValueError, RecursionError):
        return None, False
    if result == {"outcome": "never_left"}:
        raise NotSent("Radio sender could not reach Patchbay")
    if result == {"outcome": "taken_for_another"}:
        raise ReceiptMismatch
    if result == {"outcome": "refused"}:
        return None, True
    expected = event_id(installation, binding, delivery_id)
    if result == {"outcome": "arrived", "event_id": expected}:
        return expected, False
    # Includes unknown, malformed and unsupported replies. None proves
    # that the event failed to reach the receiver.
    return None, False
