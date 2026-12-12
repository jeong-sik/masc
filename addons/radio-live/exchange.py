"""Versioned, private directory shared by a booking desk and an independent station."""

from contextlib import contextmanager
import json
import os
from pathlib import Path
import stat
import tempfile

from radio_plan import COUNT, HANDLE, KEY, SLOT, canonical, exact, identity, number, plain, slot

VERSION = 1
MAX_PACKET = 128 * 1024
BOOKINGS = "bookings.json"
APPROVAL = "bookings-approval.json"


def workspace_root(base):
    # MASC may store .masc on another volume. Resolve only that boundary;
    # webhook children are opened relative to this root with O_NOFOLLOW.
    root = (base / ".masc").resolve(strict=True)
    info = root.lstat()
    if not stat.S_ISDIR(info.st_mode) or info.st_uid != os.geteuid() or info.st_mode & 0o022:
        raise ValueError("The MASC workspace must be an owner-controlled directory")
    return root


def directory(root):
    root = Path(root)
    root.mkdir(parents=True, exist_ok=True, mode=0o700)
    info = root.lstat()
    if not stat.S_ISDIR(info.st_mode) or info.st_uid != os.geteuid() or info.st_mode & 0o077:
        raise ValueError("The exchange must be an owner-only directory")
    return root


@contextmanager
def publishing_committed_change():
    """A rejected exchange file does not undo the committed desk record."""
    try:
        yield
    except ValueError as exc:
        # The adapter reserves ValueError for requests refused before a write.
        raise OSError("Recorded at the desk, publication unconfirmed") from exc


def publish(path, data, *, before_replace=None):
    raw = canonical({"version": VERSION, "value": data})
    if len(raw) > MAX_PACKET:
        raise ValueError("Exchange packet too large")
    with tempfile.TemporaryDirectory(dir=directory(path.parent)) as staging:
        temp = Path(staging) / path.name
        with temp.open("xb") as stream:
            os.fchmod(stream.fileno(), 0o600)
            stream.write(raw)
            stream.flush()
            os.fsync(stream.fileno())
        if before_replace is not None:
            before_replace()
        temp.replace(path)
        sync_folder(path.parent)


def sync_folder(folder):
    fd = os.open(folder, os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW)
    try:
        os.fsync(fd)
    finally:
        os.close(fd)


def suspend(folder):
    # Removing the approval does not require space for a replacement snapshot.
    try:
        (directory(folder) / APPROVAL).unlink()
    except FileNotFoundError:
        return
    sync_folder(folder)


def packet(path):
    directory(path.parent)
    try:
        fd = os.open(path, os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK)
    except FileNotFoundError:
        return None
    with os.fdopen(fd, "rb") as stream:
        info = os.fstat(fd)
        if (not stat.S_ISREG(info.st_mode) or info.st_uid != os.geteuid() or info.st_mode & 0o077
                or not 0 < info.st_size <= MAX_PACKET):
            raise ValueError("Invalid exchange file")
        raw = stream.read(MAX_PACKET + 1)
    if len(raw) != info.st_size:
        raise ValueError("Truncated exchange file")
    envelope = exact(json.loads(raw), ("version", "value"))
    if type(envelope["version"]) is not int or envelope["version"] != VERSION:
        raise ValueError("Incompatible exchange protocol")
    return envelope["value"]


def handle(value):
    if not isinstance(value, str) or not HANDLE.fullmatch(value):
        raise ValueError("Invalid presenter")
    return value


def token(value):
    if not isinstance(value, str) or not KEY.fullmatch(value):
        raise ValueError("Invalid ticket")
    return value


def slots(items):
    if (not isinstance(items, list) or not 1 <= len(items) <= COUNT
            or any(type(i) is not int or not 0 <= i < COUNT for i in items)
            or len(set(items)) != len(items)):
        raise ValueError("Choose distinct daily slot indexes 0 to 11")
    return sorted(items)


def roster(folder, plan):
    value = packet(folder / BOOKINGS)
    if value is None:
        return {}
    exact(value, ("format", "assignments"))
    if value["format"] != plan.revision or not isinstance(value["assignments"], list):
        raise ValueError("Different station format")
    if packet(folder / APPROVAL) != identity("live-bookings-v1", value):
        return {}
    result = {}
    for entry in value["assignments"]:
        exact(entry, ("index", "host", "credit", "invitation", "since", "accepted"))
        i, = slots([entry["index"]])
        number(entry["since"])
        slot(entry["accepted"])
        if i in result:
            raise ValueError("Overlapping bookings")
        result[i] = {"host": handle(entry["host"]), "credit": plain(entry["credit"], 40),
                     "invitation": token(entry["invitation"]), "since": entry["since"],
                     "accepted": entry["accepted"]}
    return result


def assignment(bookings, start):
    host = bookings.get(number(start))
    return host if host and start >= host["since"] else None


def current_call(folder, plan, now, bookings):
    call = packet(folder / "microphone.json")
    if call is None:
        return None
    exact(call, ("ticket", "host", "start", "format", "invitation", "mode", "issued", "deadline", "context"))
    if token(call["ticket"]) != identity("live-mic-v1", {k: v for k, v in call.items() if k != "ticket"}):
        return None
    host = assignment(bookings, call["start"])
    published = roster(folder, plan)
    if (not host or host != assignment(published, call["start"])
            or host["host"] != call["host"] or host["invitation"] != call["invitation"]
            or call["mode"] not in ("rehearsal", "live") or call["format"] != plan.revision
            or type(call["issued"]) is not int or type(call["deadline"]) is not int
            or call["issued"] < host["accepted"]
            or not call["start"] <= call["issued"] <= now < call["deadline"] <= call["start"] + SLOT):
        return None
    context = call["context"]
    if not isinstance(context, dict):
        raise ValueError("Invalid microphone context")
    if "next_invitation" in context or "next_show" in context:
        start = call["start"] + SLOT
        following = assignment(bookings, start)
        if (not following or following != assignment(published, start)
                or following["invitation"] != context.get("next_invitation")
                or following["accepted"] > call["issued"]):
            return None
    return call


def response_path(folder, ticket):
    return folder / ("answer-" + token(ticket) + ".json")
