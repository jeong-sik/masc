"""Signed local Patchbay webhook signals for the unified Radio Lane Add-on."""

import asyncio
import hmac
import json
import os
from pathlib import Path
import re
import secrets
import shutil
import stat

from protocol import webhook_event_id as event_id
from models import SignalKind
from reserve_desk import Reason as MusicReason

BINDING_RE = re.compile(r"[a-z0-9][a-z0-9_-]{0,62}")
SLUG_RE = re.compile(r"[a-z0-9]+(?:-[a-z0-9]+)*")


class NotSent(OSError):
    """This particular attempt could not have reached the webhook receiver."""


class ReceiptMismatch(Exception):
    """The receiver retained an event with a different identity."""


def signing_key(workspace: Path, installation: str, binding: str, *, create: bool = False) -> bytes:
    if not SLUG_RE.fullmatch(installation) or len(installation) > 64:
        raise ValueError("Use a valid installation slug")
    if not BINDING_RE.fullmatch(binding) or ".." in binding:
        raise ValueError("Use a safe binding name")
    directory = os.open(workspace, os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW)
    try:
        for part in ("secrets", "lane-webhooks", installation, binding):
            if create:
                try:
                    os.mkdir(part, mode=0o700, dir_fd=directory)
                except FileExistsError:
                    pass
            child = os.open(part, os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW, dir_fd=directory)
            os.close(directory)
            directory = child
            info = os.fstat(directory)
            if info.st_uid != os.geteuid() or info.st_mode & 0o022:
                raise ValueError("The radio webhook secret directory must be owner-controlled")
        if create:
            try:
                fd = os.open("signing", os.O_WRONLY | os.O_CREAT | os.O_EXCL, 0o600, dir_fd=directory)
            except FileExistsError:
                pass
            else:
                with os.fdopen(fd, "wb") as output:
                    output.write(secrets.token_hex(32).encode("ascii"))
        fd = os.open("signing", os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK, dir_fd=directory)
        with os.fdopen(fd, "rb") as source:
            info = os.fstat(fd)
            if (not stat.S_ISREG(info.st_mode) or info.st_uid != os.geteuid()
                    or info.st_nlink != 1 or info.st_mode & 0o077 or not 0 < info.st_size <= 4096):
                raise ValueError("Use a private radio webhook signing key")
            return source.read(4096)
    finally:
        os.close(directory)


def delivery_body(delivery_id: str, kind: str, *, context: dict | None, script_ref: dict | None) -> str:
    """The exact public envelope signed by the station."""
    # A receipt identifies a wake. Keep scripts, prompts, names, user
    # messages and handover notes in the booth, never in the webhook.
    payload = {"kind": kind}
    if script_ref is not None:
        payload.update({key: script_ref[key] for key in ("script_id", "revision", "channel")})
    elif context:
        channel = context.get("channel")
        if isinstance(channel, str) and re.fullmatch(r"[a-z0-9][a-z0-9_-]{0,63}", channel):
            payload["channel"] = channel
        for field in ("slot_start", "slot_end"):
            if type(context.get(field)) is int:
                payload[field] = context[field]
        reason = context.get("reason")
        # Existing fill calls can be retried across an upgrade. Keep their
        # signed bytes unchanged and describe the fill only on the new reminder.
        if (reason in ("prepare_script", "pre_break", "pre_break_reminder", "idle",
                       "calendar_review", "news_review", "news_unavailable")
                or (kind == SignalKind.NEWSROOM_BRIEF
                    and reason in ("music_research", "day_plan", MusicReason.NEEDED, MusicReason.OFFER))
                or (kind == SignalKind.BREAK_REMINDER and reason == "station_fill")):
            payload["reason"] = reason
        if (kind == SignalKind.BREAK_REMINDER and reason == "station_fill"
                and context.get("standby_unfilled") is True):
            payload["standby_unfilled"] = True
        # Save only the intent on a new music wake. The signed payload never
        # identifies a guest, quotes a reply or carries production notes.
        if kind == SignalKind.BREAK_DUE and reason in ("prepare_script", "pre_break"):
            for flag in ("prepare_panel", "check_requests", "prepare_story"):
                if context.get(flag) is True:
                    payload[flag] = True
    return json.dumps({"delivery_id": delivery_id, "payload": payload}, separators=(",", ":"))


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
) -> tuple[str | None, bool]:
    """Return (receipt_or_none, terminal_failure). NotSent is safe to retry locally."""
    body = delivery_body(delivery_id, kind, context=context, script_ref=script_ref)
    try:
        key = signing_key(workspace, installation, binding)
    except ValueError:
        return None, True
    except OSError as exc:
        raise NotSent("Signing key unavailable") from exc
    signature = hmac.digest(key, body.encode(), "sha256").hex()
    curl = shutil.which("curl", path=os.defpath)
    if curl is None:
        raise NotSent("curl unavailable")
    config = f'header = "X-MASC-Signature: sha256={signature}"\ndata-binary = {json.dumps(body)}\n'
    # A busy local server can retain an event before its receipt reaches us.
    # Keep the exact same signed event on retry and give that receipt longer.
    try:
        child = await asyncio.create_subprocess_exec(
            curl, "--disable", "--silent", "--noproxy", "*", "--connect-timeout", "5",
            "--max-time", "20" if retry else "5", "--max-filesize", "2048",
            "--header", "Content-Type: application/json", "--write-out", "\\n%{http_code}", "--config", "-",
            f"http://127.0.0.1:{port}/api/v1/lane-webhooks/{installation}/{binding}",
            stdin=asyncio.subprocess.PIPE, stdout=asyncio.subprocess.PIPE, stderr=asyncio.subprocess.DEVNULL,
        )
    except OSError as exc:
        # Only communicate() below supplies the signed request to curl.
        raise NotSent("Could not start curl") from exc
    try:
        output, _ = await child.communicate(config.encode())
    finally:
        if child.returncode is None:
            try:
                child.kill()
            except ProcessLookupError:
                pass
            await child.wait()
    payload, _, status = output.rpartition(b"\n")
    # CURLE_COULDNT_CONNECT on a single, direct loopback URL means no HTTP
    # request was sent. A timeout, truncated receipt or retryable HTTP error
    # can all occur after the receiver has retained the event.
    if child.returncode == 7 and status == b"000" and not payload:
        raise NotSent("Patchbay connection failed")
    if child.returncode:
        return None, False
    if status in (b"400", b"409"):
        return None, True
    if status != b"202":
        return None, False
    try:
        receipt = json.loads(payload)
    except (json.JSONDecodeError, UnicodeDecodeError):
        return None, False
    expected = event_id(installation, binding, delivery_id)
    if isinstance(receipt, dict) and receipt.get("state") in ("retained", "already_retained"):
        reported = receipt.get("event_id")
        if reported == expected:
            return expected, False
        if isinstance(reported, str) and reported:
            raise ReceiptMismatch
    return None, False
