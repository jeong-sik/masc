"""Operator edits of one-line [station] values in station.toml.

A setting's kind comes from the value the operator already wrote, so a key
added to station.toml later shows up without a list kept here. Every edit
copies unrelated text verbatim and is checked by parsing the whole result.
"""

from __future__ import annotations

import asyncio
from dataclasses import dataclass
from enum import Enum
import hashlib
import json
from pathlib import Path
import re
import tomllib
from zoneinfo import ZoneInfoNotFoundError

from inputs import fields, require_enum, require_str
from models import MAX_CONFIG_BYTES, LiveConfig, StationConfig, read_private_file, token
from voice_config import replace_station

STALE = "Station settings changed. Read them again before saving."
EDIT_FORM = "Write the setting on its own `key = value` line under a single [station] header to edit it here"
# TOML bare keys need no quotes; anything else is written as a basic string.
BARE_KEY = re.compile(r"[A-Za-z0-9_-]+")
# A JSON number beyond this loses digits in the dashboard, so such a value stays file-only.
JSON_SAFE_INTEGER = 2**53 - 1


class Kind(Enum):
    BOOLEAN = "boolean"
    INTEGER = "integer"
    TEXT = "text"


type Scalar = bool | int | str


@dataclass(frozen=True, slots=True)
class Change:
    key: str
    kind: Kind
    value: Scalar


@dataclass(frozen=True, slots=True)
class Layout:
    """The lines of station.toml and the line span of its single [station] table."""
    lines: tuple[str, ...]
    start: int
    end: int

    def row(self, key: str, current: Scalar) -> int | None:
        rows = [i for i in range(self.start + 1, self.end) if _parse(self.lines[i]) == {key: current}]
        return rows[0] if len(rows) == 1 else None


def _scalar(value: object) -> tuple[Kind, Scalar] | None:
    """Arrays, tables, dates and floats stay file-only; no [station] number is a float."""
    if isinstance(value, bool):
        return Kind.BOOLEAN, value
    if isinstance(value, int):
        return (Kind.INTEGER, value) if abs(value) <= JSON_SAFE_INTEGER else None
    if isinstance(value, str):
        return Kind.TEXT, value
    return None


def _encode(value: Scalar) -> str:
    if isinstance(value, bool):
        return "true" if value else "false"
    if isinstance(value, int):
        return str(value)
    return json.dumps(value, ensure_ascii=False)


def _parse(text: str) -> dict | None:
    try:
        return tomllib.loads(text)
    except tomllib.TOMLDecodeError:
        return None


def _is_header(line: str) -> bool:
    return line.lstrip().startswith("[") and _parse(line) is not None


def _layout(source: str) -> Layout | None:
    lines = tuple(source.splitlines(keepends=True))
    starts = [i for i, line in enumerate(lines) if _is_header(line) and _parse(line) == {"station": {}}]
    if len(starts) != 1:
        return None
    start = starts[0]
    end = next((i for i in range(start + 1, len(lines)) if _is_header(lines[i])), len(lines))
    return Layout(lines, start, end)


def settings(source: str, document: dict) -> list[dict]:
    """Values on their own line under the one [station] header, the lines the save rewrites.

    A look-alike line inside another multi-line string can still list a key whose
    real value spans lines; the whole-document check in edit_settings refuses that save.
    """
    station = document.get("station")
    layout = _layout(source)
    if not isinstance(station, dict) or layout is None:
        return []
    return [{"key": key, "kind": found[0].value, "value": found[1]}
            for key, value in station.items()
            if (found := _scalar(value)) is not None and layout.row(key, found[1]) is not None]


def parse_changes(items: object) -> tuple[Change, ...]:
    """Each item names one key and carries exactly one value field named after its kind."""
    if not isinstance(items, list) or not items:
        raise ValueError("values must name at least one setting")
    changes: list[Change] = []
    for item in items:
        if not isinstance(item, dict):
            raise ValueError("Each value must be an object")
        fields(item, ("key",), tuple(kind.value for kind in Kind))
        given = [kind for kind in Kind if kind.value in item]
        if len(given) != 1:
            raise ValueError("Each value carries exactly one of boolean, integer or text")
        kind = given[0]
        value = item[kind.value]
        match kind:
            case Kind.BOOLEAN:
                valid = isinstance(value, bool)
            case Kind.INTEGER:
                valid = isinstance(value, int) and not isinstance(value, bool) and abs(value) <= JSON_SAFE_INTEGER
            case Kind.TEXT:
                valid = isinstance(value, str)
        if not valid:
            raise ValueError(f"The {kind.value} field of {item['key']!r} holds another type")
        changes.append(Change(require_str(item["key"], "key"), kind, value))
    if len({change.key for change in changes}) != len(changes):
        raise ValueError("Name each setting once")
    return tuple(changes)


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


def edit_settings(data: bytes, changes: tuple[Change, ...]) -> bytes:
    """Replace only the changed assignment lines and verify the entire document after the splice."""
    source = data.decode("utf-8")
    document = tomllib.loads(source)
    station = document.get("station")
    layout = _layout(source)
    if not isinstance(station, dict) or layout is None:
        raise ValueError(EDIT_FORM)
    lines = list(layout.lines)
    expected = {**station}
    for change in changes:
        found = _scalar(station.get(change.key))
        if found is None:
            raise ValueError(f"{change.key} is not a one-line [station] setting in station.toml")
        kind, current = found
        if kind is not change.kind:
            raise ValueError(f"{change.key} takes {kind.value} values in station.toml")
        row = layout.row(change.key, current)
        if row is None:
            raise ValueError(EDIT_FORM)
        lines[row] = _splice(lines[row], change.key, current, change.value)
        expected[change.key] = change.value
    candidate = "".join(lines)
    try:
        output = candidate.encode("utf-8")
    except UnicodeEncodeError as exc:
        raise ValueError("Text values must be valid Unicode") from exc
    if len(output) > MAX_CONFIG_BYTES:
        raise ValueError("Updated station.toml is too large")
    parsed = _parse(candidate)
    if parsed is None:
        raise ValueError("A new value cannot be written as TOML, such as text with a control character")
    if parsed != {**document, "station": expected}:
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

    def _read(self) -> bytes:
        path = self._path()
        raw = read_private_file(path)
        # Reading the property reloads a changed file, so last_error describes these bytes.
        _ = self.config.station
        if self.config.last_error:
            raise ValueError("Fix the station configuration before editing settings")
        if read_private_file(path) != raw:
            raise ValueError(STALE)
        return raw

    def _status(self, raw: bytes) -> dict:
        source = raw.decode("utf-8")
        return {"revision": _revision(raw), "settings": settings(source, tomllib.loads(source))}

    async def invoke(self, args: dict, mark_effect) -> dict:
        action = require_enum(args["action"], "action", {"status", "save"})
        if action == "status":
            fields(args, ("action",))
            return self._status(self._read())
        fields(args, ("action", "revision", "values"))
        changes = parse_changes(args["values"])
        raw = self._read()
        if token(args["revision"]) != _revision(raw):
            raise ValueError(STALE)
        updated = edit_settings(raw, changes)
        await asyncio.to_thread(replace_station, self._path(), raw, updated, mark_effect)
        fresh = self._read()
        if fresh != updated:
            raise ValueError(STALE)
        return self._status(fresh)
