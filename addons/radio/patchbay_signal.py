"""Private station connections to the installed companion."""

import asyncio
import json
import logging
import math
from pathlib import Path

from inputs import Refusal
from models import HOST_PIPE_TIMEOUT_SECONDS, STATION_HANDSHAKE_TIMEOUT
from protocol import webhook_event_id as event_id
from stdio_decider import ExchangeFailure, StdioLineProcess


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
    return has_protocol(line, "radio_patchbay", 7)


class Audience(StdioLineProcess[str]):
    """One pipe for browser reports and station totals. Never replay a report."""

    def __init__(self, program: str, state: Path, station: Path, clock):
        super().__init__(
            program, name="radio-audience", logger=logging.getLogger("radio.audience"),
            greeting_timeout=STATION_HANDSHAKE_TIMEOUT,
            same_names=lambda line: has_protocol(line, "radio_audience", 1),
            not_runnable="unavailable", other_names="incompatible",
            arguments=("radio-audience", "--state", str(state), "--station", str(station)),
            stream_limit=2 * 1024 * 1024, retry_incomplete_greeting=True,
        )
        self.clock = clock

    async def _ask(self, request: list):
        line = json.dumps([float(self.clock()), request], allow_nan=False, separators=(",", ":"))
        reply = await self.request_until(line, asyncio.get_running_loop().time() + HOST_PIPE_TIMEOUT_SECONDS)
        if isinstance(reply, ExchangeFailure):
            raise OSError("The audience service did not reply")
        try:
            frame = decode_reply(reply)
        except (ValueError, RecursionError):
            raise OSError("Invalid audience response") from None
        match frame:
            case {"ok": value} if len(frame) == 1:
                return value
            case {"refused": {"code": str(code), "reason": str(reason)}} if len(frame) == 1:
                raise Refusal(code, reason)
            case _:
                raise OSError("The audience is unavailable")

    async def report(self, body: dict) -> str:
        result = await self._ask(["report", body])
        if result not in ("recorded", "invalid", "off", "full"):
            raise OSError("Invalid report receipt")
        return result

    async def sample(self) -> int:
        seconds = await self._ask(["sample"])
        if type(seconds) is not int or seconds <= 0:
            raise OSError("Invalid audience sampling period")
        return seconds

    async def observe(self) -> dict:
        values = await self._ask(["observe"])
        current = {"listeners", "listeners_hidden", "listeners_apple", "listeners_station"}
        last = {"listeners_last_hour_low", "listeners_last_hour_high", "listeners_last_hour_average"}
        if not isinstance(values, dict) or values.keys() not in (set(), current, current | last):
            raise OSError("Invalid audience observation")
        for name, value in values.items():
            if name == "listeners_last_hour_average":
                if type(value) not in (int, float) or value < 0 or (type(value) is float and not math.isfinite(value)):
                    raise OSError("Invalid audience average")
            elif type(value) is not int or value < 0:
                raise OSError("Invalid listener count")
        return values

    async def hours(self, actor: str | None, args: dict) -> dict:
        # This bounds only the private line. The host still measures its
        # complete MCP envelope, including escaping and operator metadata.
        result = await self._ask(["hours", actor, args, self._stream_limit])
        if not isinstance(result, dict) or not isinstance(result.get("hours"), list):
            raise OSError("Invalid audience history")
        return result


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
