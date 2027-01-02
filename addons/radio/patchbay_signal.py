"""Private station connections to the installed companion."""

import asyncio
import base64
import json
import logging
import math
from pathlib import Path

from fed_program import distinct_fields
from inputs import Refusal
from models import (
    HOST_PIPE_TIMEOUT_SECONDS, KEY_RE, STANDALONE_ROSTER, STATION_HANDSHAKE_TIMEOUT,
    LiveConfig, ReactionKind, identity, slug,
)
from protocol import webhook_event_id as event_id
from stdio_decider import ExchangeFailure, StdioLineProcess


class NotSent(OSError):
    """This particular attempt could not have reached the webhook receiver."""


class ReceiptMismatch(Exception):
    """The receiver retained an event with a different identity."""


def decode_reply(line: str | bytes):
    return json.loads(line, object_pairs_hook=distinct_fields)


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
    return has_protocol(line, "radio_patchbay", 8)


class Audience(StdioLineProcess[str]):
    """One pipe for listener writes and station totals. Never replay a write."""

    def __init__(self, program: str, state: Path, config: LiveConfig, clock):
        self.config = config
        station = config.station_path or STANDALONE_ROSTER
        super().__init__(
            program, name="radio-audience", logger=logging.getLogger("radio.audience"),
            greeting_timeout=STATION_HANDSHAKE_TIMEOUT,
            same_names=lambda line: has_protocol(line, "radio_audience", 2),
            not_runnable="unavailable", other_names="incompatible",
            arguments=("radio-audience", "--state", str(state), "--station", str(station)),
            stream_limit=2 * 1024 * 1024, retry_incomplete_greeting=True,
        )
        self.clock = clock

    async def _ask(self, request: list):
        at = None if self.clock is None else float(self.clock())
        line = json.dumps([at, request], allow_nan=False, separators=(",", ":"))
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

    async def _receipt(self, action: str, body: dict, *extra, success: int, effect: str) -> tuple[int, dict, bool]:
        """Only a complete public response can carry a committed effect to the host."""
        # Only the station supplies the last file accepted for playout. Even
        # the largest allowed document fits the pipe after base64 encoding.
        await self.config.refresh()
        active = self.config.active_document
        document = base64.b64encode(active).decode("ascii") if active is not None else None
        try:
            frame = await self._ask([action, body, *extra, document])
        except Refusal:
            # A private tool refusal has no public representation on these routes.
            raise OSError("Unexpected audience refusal") from None
        if (not isinstance(frame, dict) or frame.keys() != {"status", "body", effect}
                or type(frame["status"]) is not int or not isinstance(frame["body"], dict)
                or type(frame[effect]) is not bool):
            raise OSError("Invalid audience receipt")
        status, reply, changed = frame["status"], frame["body"], frame[effect]
        if status == success:
            try:
                channel = slug(reply.get("channel"), "channel")
            except ValueError:
                raise OSError("Invalid audience channel") from None
            if body.get("channel") not in (None, "", channel):
                raise OSError("Unexpected audience channel")
        else:
            if (status not in (400, 404, 409, 429, 500) or changed
                    or reply.keys() not in ({"error"}, {"error", "reason"})
                    or not isinstance(reply["error"], str) or not reply["error"]):
                raise OSError("Invalid audience error")
            if "reason" in reply and (status, reply["reason"]) not in (
                (404, "receipt_not_found"), (409, "reading_programme"), (409, "submission_mismatch"),
            ):
                raise OSError("Invalid audience error reason")
            if status == 500:
                logging.getLogger("radio.audience").error("Station rejected the %s transaction", action)
        return status, reply, changed

    async def submit(self, body: dict, outputs: set[str]) -> tuple[int, dict, bool]:
        status, reply, ready = await self._receipt(
            "submit", body, sorted(outputs), success=201, effect="signals_ready",
        )
        if status == 201:
            fields = {"accepted", "request_id", "channel", "query"}
            if "submission_id" in body:
                fields.add("repeated")
            repeated = reply.get("repeated", False)
            if (reply.keys() != fields or reply["accepted"] is not True
                    or not isinstance(reply["request_id"], str) or not KEY_RE.fullmatch(reply["request_id"])
                    or not isinstance(reply["query"], str) or not reply["query"]
                    or type(repeated) is not bool or (repeated and ready)
                    or (body.get("receipt_only") is True and not repeated)):
                raise OSError("Invalid listener request receipt")
            if ("submission_id" in body
                    and reply["request_id"] != identity("radio-request-submission-v1", body["submission_id"])):
                raise OSError("Receipt for a different listener submission")
        return status, reply, ready

    async def react(self, body: dict) -> tuple[int, dict, bool]:
        status, reply, counted = await self._receipt("react", body, success=200, effect="counted")
        if status == 200:
            counts = reply.get("reactions")
            if (reply.keys() != {"channel", "reactions"} or not isinstance(counts, dict)
                    or counts.keys() != {kind.value for kind in ReactionKind}
                    or any(type(n) is not int or n < 0 for n in counts.values())):
                raise OSError("Invalid listener reaction receipt")
        return status, reply, counted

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
