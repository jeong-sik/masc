"""Targeted edits of operator-owned [participants.speech.<handle>] TOML tables."""

from __future__ import annotations

import fcntl
import json
import os
from pathlib import Path
import secrets
import tomllib

from models import MAX_CONFIG_BYTES, SpeechProfile, StationConfig, handle, read_private_file

EDIT_FORM = "Use a separate [participants.speech.\"name\"] table in station.toml to edit this speaker"
STALE = "Station settings changed. Reload the voices before saving."


def _header(line: str) -> dict | None:
    if line.lstrip().startswith("["):
        try:
            return tomllib.loads(line)
        except tomllib.TOMLDecodeError:
            pass
    return None


def _table(speaker: str, profile: SpeechProfile, newline: str) -> str:
    def quote(value):
        return json.dumps(value, ensure_ascii=False)

    def route(item):
        fields = ", ".join(f"{key} = {quote(value)}" for key, value in item.items())
        return "{ " + fields + " }"

    lines = [f"[participants.speech.{quote(handle(speaker))}]"]
    for key, value in profile.document().items():
        encoded = quote(value) if isinstance(value, str) else "[" + ", ".join(map(route, value)) + "]"
        lines.append(f"{key} = {encoded}")
    return newline.join(lines) + newline


def edit_profile(data: bytes, speaker: str, profile: SpeechProfile) -> bytes:
    """Copy unrelated text verbatim and verify the entire document after the splice."""
    source = data.decode("utf-8")
    document = tomllib.loads(source)
    speech = document.setdefault("participants", {}).setdefault("speech", {})
    if speech.get(speaker) == profile.document():
        return data
    newline = "\r\n" if "\r\n" in source else "\n"
    replacement = _table(speaker, profile, newline)
    if speaker not in speech:
        if not profile.document():
            return data
        candidate = source + newline + replacement
    else:
        lines = source.splitlines(keepends=True)
        wanted = {"participants": {"speech": {speaker: {}}}}
        starts = [i for i, line in enumerate(lines) if _header(line) == wanted]
        if len(starts) != 1:
            raise ValueError(EDIT_FORM)
        start = starts[0]
        end = next((i for i in range(start + 1, len(lines)) if _header(lines[i])), len(lines))
        # Keep standalone operator notes inside the edited table and trailing whitespace.
        notes = [line for line in lines[start + 1:end] if not line.strip() or line.lstrip().startswith("#")]
        candidate = "".join(lines[:start]) + replacement + "".join(notes + lines[end:])
    speech[speaker] = profile.document()
    output = candidate.encode("utf-8")
    if len(output) > MAX_CONFIG_BYTES:
        raise ValueError("Updated station.toml is too large")
    try:
        parsed = tomllib.loads(candidate)
    except tomllib.TOMLDecodeError as exc:
        raise ValueError(EDIT_FORM) from exc
    if parsed != document:
        raise ValueError(EDIT_FORM)
    StationConfig._parse_station_doc(parsed)
    return output


def replace_station(path: Path, original: bytes, updated: bytes, mark_effect):
    """Serialize dashboard writers and refuse stale content, including comment-only edits."""
    if updated == original:
        return
    parent = os.open(path.parent, os.O_DIRECTORY | os.O_RDONLY | os.O_NOFOLLOW)
    tmp = ".voice-" + secrets.token_hex(16) + ".tmp"
    created = False
    try:
        try:
            fcntl.flock(parent, fcntl.LOCK_EX | fcntl.LOCK_NB)
        except BlockingIOError as exc:
            raise ValueError("Another station edit is in progress") from exc
        fd = os.open(tmp, os.O_WRONLY | os.O_CREAT | os.O_EXCL | os.O_NOFOLLOW, 0o600, dir_fd=parent)
        created = True
        with os.fdopen(fd, "wb") as out:
            out.write(updated)
            out.flush()
            os.fsync(out.fileno())
        if read_private_file(path) != original or not os.path.samestat(os.fstat(parent), path.parent.lstat()):
            raise ValueError(STALE)
        mark_effect()
        os.replace(tmp, path.name, src_dir_fd=parent, dst_dir_fd=parent)
        created = False
    finally:
        if created:
            os.unlink(tmp, dir_fd=parent)
        os.close(parent)
