"""Hand one reserved Patchbay signal to the station's native sender."""

import asyncio
import json
import os
from pathlib import Path
import secrets
import stat

from protocol import webhook_event_id as event_id
from models import BINDING_SAFE_RE, SLUG_RE


class NotSent(OSError):
    """This particular attempt could not have reached the webhook receiver."""


class ReceiptMismatch(Exception):
    """The receiver retained an event with a different identity."""


def signing_key(workspace: Path, installation: str, binding: str, *, create: bool = False) -> bytes:
    if not SLUG_RE.fullmatch(installation) or len(installation) > 64:
        raise ValueError("Use a valid installation slug")
    if not BINDING_SAFE_RE.fullmatch(binding) or ".." in binding:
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


def _distinct_fields(fields: list[tuple]) -> dict:
    result = dict(fields)
    if len(fields) != len(result):
        raise ValueError("Repeated field in radio protocol reply")
    return result


def compatible(line: str) -> bool:
    """Read the version advertised by masc-addon-worker radio-patchbay --protocol."""
    if not isinstance(line, str):
        return False
    try:
        value = json.loads(line, object_pairs_hook=_distinct_fields)
    except (ValueError, RecursionError):
        return False
    if not isinstance(value, dict) or len(value) != 1:
        return False
    version = value.get("radio_patchbay")
    return type(version) is int and version == 1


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
        result = json.loads(output, object_pairs_hook=_distinct_fields)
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
