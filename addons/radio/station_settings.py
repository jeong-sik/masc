"""Operator edits of one-line [station] values in station.toml.

A setting's kind comes from the value the operator already wrote, so a key
added to station.toml later shows up without a list kept here. Every edit
copies unrelated text verbatim and is checked by parsing the whole result.
"""

from __future__ import annotations

import asyncio
from enum import Enum
import hashlib
import json
import math
from pathlib import Path
import re
import tomllib
from zoneinfo import ZoneInfoNotFoundError

from inputs import fields, require_enum
from models import MAX_CONFIG_BYTES, LiveConfig, StationConfig, read_private_file, token
from voice_config import replace_station

STALE = "Station settings changed. Read them again before saving."
EDIT_FORM = "Write the setting on its own `key = value` line under a single [station] header to edit it here"
# TOML bare keys need no quotes; anything else is written as a basic string.
BARE_KEY = re.compile(r"[A-Za-z0-9_-]+")


class Kind(Enum):
    BOOLEAN = "boolean"
    INTEGER = "integer"
    NUMBER = "number"
    TEXT = "text"


type Scalar = bool | int | float | str


def _scalar(value: object) -> tuple[Kind, Scalar] | None:
    """Arrays, tables and dates stay file-only; so do inf and nan, which JSON cannot carry."""
    if isinstance(value, bool):
        return Kind.BOOLEAN, value
    if isinstance(value, int):
        return Kind.INTEGER, value
    if isinstance(value, float):
        return (Kind.NUMBER, value) if math.isfinite(value) else None
    if isinstance(value, str):
        return Kind.TEXT, value
    return None


def _coerce(kind: Kind, key: str, value: object) -> Scalar:
    match kind:
        case Kind.BOOLEAN:
            if isinstance(value, bool):
                return value
        case Kind.INTEGER:
            if isinstance(value, int) and not isinstance(value, bool):
                return value
        case Kind.NUMBER:
            if isinstance(value, (int, float)) and not isinstance(value, bool) and math.isfinite(value):
                return float(value)
        case Kind.TEXT:
            if isinstance(value, str):
                return value
    raise ValueError(f"{key} needs a value of kind {kind.value}")


def _encode(value: Scalar) -> str:
    if isinstance(value, bool):
        return "true" if value else "false"
    if isinstance(value, (int, float)):
        return repr(value)
    return json.dumps(value, ensure_ascii=False)


def _parse(text: str) -> dict | None:
    try:
        return tomllib.loads(text)
    except tomllib.TOMLDecodeError:
        return None


def _is_header(line: str) -> bool:
    return line.lstrip().startswith("[") and _parse(line) is not None


def settings(document: dict) -> list[dict]:
    station = document.get("station", {})
    if not isinstance(station, dict):
        return []
    return [{"key": key, "kind": found[0].value, "value": found[1]}
            for key, value in station.items() if (found := _scalar(value)) is not None]


def _splice(line: str, key: str, current: Scalar, value: Scalar) -> str:
    body = line.rstrip("\r\n")
    ending = line[len(body):]
    # The first `#` after which the line still reads as the same assignment starts the comment.
    comment = next((i for i, ch in enumerate(body) if ch == "#" and _parse(body[:i]) == {key: current}), len(body))
    kept = body[comment:]
    spacing = body[:comment][len(body[:comment].rstrip()):] if kept else ""
    indent = body[:len(body) - len(body.lstrip())]
    name = key if BARE_KEY.fullmatch(key) else json.dumps(key, ensure_ascii=False)
    return f"{indent}{name} = {_encode(value)}{spacing}{kept}{ending}"


def edit_settings(data: bytes, changes: dict[str, object]) -> bytes:
    """Replace only the changed assignment lines and verify the entire document after the splice."""
    source = data.decode("utf-8")
    document = tomllib.loads(source)
    station = document.get("station")
    if not isinstance(station, dict):
        raise ValueError(EDIT_FORM)
    lines = source.splitlines(keepends=True)
    starts = [i for i, line in enumerate(lines) if _is_header(line) and _parse(line) == {"station": {}}]
    if len(starts) != 1:
        raise ValueError(EDIT_FORM)
    start = starts[0]
    end = next((i for i in range(start + 1, len(lines)) if _is_header(lines[i])), len(lines))
    expected = {**station}
    for key, raw in changes.items():
        found = _scalar(station.get(key))
        if found is None:
            raise ValueError(f"{key} is not a one-line [station] setting in station.toml")
        kind, current = found
        value = _coerce(kind, key, raw)
        rows = [i for i in range(start + 1, end) if _parse(lines[i]) == {key: current}]
        if len(rows) != 1:
            raise ValueError(EDIT_FORM)
        lines[rows[0]] = _splice(lines[rows[0]], key, current, value)
        expected[key] = value
    candidate = "".join(lines)
    output = candidate.encode("utf-8")
    if len(output) > MAX_CONFIG_BYTES:
        raise ValueError("Updated station.toml is too large")
    parsed = _parse(candidate)
    if parsed is None or parsed != {**document, "station": expected}:
        raise ValueError(EDIT_FORM)
    try:
        StationConfig._parse_station_doc(parsed)
    except (KeyError, ZoneInfoNotFoundError) as exc:
        raise ValueError(f"Invalid station.toml: {exc}") from exc
    return output


def _revision(raw: bytes) -> str:
    return hashlib.sha256(raw).hexdigest()


class StationSettings:
    """The radio_settings operator tool: read the [station] values, then save a changed few."""

    def __init__(self, config: LiveConfig):
        self.config = config

    def _path(self) -> Path:
        path = self.config.station_path
        if path is None:
            raise ValueError("Configure a radio data directory and station.toml first")
        return path

    def _read(self) -> tuple[bytes, dict]:
        path = self._path()
        raw = read_private_file(path)
        # Reading the property reloads a changed file, so last_error describes these bytes.
        _ = self.config.station
        if self.config.last_error:
            raise ValueError("Fix the station configuration before editing settings")
        if read_private_file(path) != raw:
            raise ValueError(STALE)
        return raw, tomllib.loads(raw.decode("utf-8"))

    def _status(self, raw: bytes, document: dict) -> dict:
        return {"revision": _revision(raw), "settings": settings(document)}

    async def invoke(self, args: dict, mark_effect) -> dict:
        action = require_enum(args["action"], "action", {"status", "save"})
        if action == "status":
            fields(args, ("action",))
            return self._status(*self._read())
        fields(args, ("action", "revision", "values"))
        changes = args["values"]
        if not isinstance(changes, dict) or not changes:
            raise ValueError("values must name at least one setting")
        raw, _ = self._read()
        if token(args["revision"]) != _revision(raw):
            raise ValueError(STALE)
        updated = edit_settings(raw, changes)
        await asyncio.to_thread(replace_station, self._path(), raw, updated, mark_effect)
        fresh, document = self._read()
        if fresh != updated:
            raise ValueError(STALE)
        return self._status(fresh, document)
