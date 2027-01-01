"""Changing single values of station.toml and keeping every other character.

The operator's pages use this: station_settings for the [station] table and
station_programmes for the timetable. Each edit is checked by reading the whole
result again, so a file written in a form not expected here is refused.
"""

from __future__ import annotations

from collections.abc import Iterator
import json
import re
import tomllib
from zoneinfo import ZoneInfoNotFoundError

from models import MAX_CONFIG_BYTES, StationConfig

# TOML bare keys need no quotes; anything else is written as a basic string.
BARE_KEY = re.compile(r"[A-Za-z0-9_-]+")

type Value = bool | int | str | list[str]


def encode(value: Value) -> str:
    if isinstance(value, bool):
        return "true" if value else "false"
    if isinstance(value, int):
        return str(value)
    return json.dumps(value, ensure_ascii=False)


def parse(text: str) -> dict | None:
    try:
        return tomllib.loads(text)
    except tomllib.TOMLDecodeError:
        return None


def is_header(line: str) -> bool:
    return line.lstrip().startswith("[") and parse(line) is not None


def assignment(key: str, value: Value) -> str:
    name = key if BARE_KEY.fullmatch(key) else json.dumps(key, ensure_ascii=False)
    return f"{name} = {encode(value)}"


def splice(text: str, key: str, current: object, value: Value) -> str:
    """The same assignment with another value, its indent and the comment behind it."""
    body = text.rstrip("\r\n")
    ending = text[len(body):]
    # The first `#` after which the text still reads as the same assignment starts the comment.
    comment = next((i for i, ch in enumerate(body) if ch == "#" and parse(body[:i]) == {key: current}), len(body))
    kept = body[comment:]
    spacing = body[:comment][len(body[:comment].rstrip()):] if kept else ""
    indent = body[:len(body) - len(body.lstrip())]
    notes = []
    if isinstance(current, list):
        # Preserve comments from the old elements above the new list. A
        # hash inside a quoted string cannot terminate a valid list prefix.
        prefix = ""
        for line in body.splitlines(keepends=True)[:-1]:
            for i, ch in enumerate(line):
                if ch == "#" and parse(prefix + line[:i] + "]") is not None:
                    notes.append(indent + line[i:])
                    break
            prefix += line
    return "".join(notes) + f"{indent}{assignment(key, value)}{spacing}{kept}{ending}"


def statements(lines: list[str], start: int, end: int) -> Iterator[tuple[int, int, dict]]:
    """What each assignment says and the lines it takes. An array can take several."""
    at = start
    while at < end:
        past, said = next(((past, said) for past in range(at + 1, end + 1)
                           if (said := parse("".join(lines[at:past]))) is not None), (end, {}))
        yield at, past, said
        at = past


def checked(candidate: str, expected: dict, form: str) -> bytes:
    """The edited file, when it says what was asked for and the station takes it."""
    try:
        output = candidate.encode("utf-8")
    except UnicodeEncodeError as exc:
        raise ValueError("Text values must be valid Unicode") from exc
    if len(output) > MAX_CONFIG_BYTES:
        raise ValueError("Updated station.toml is too large")
    said = parse(candidate)
    if said is None:
        raise ValueError("A new value cannot be written as TOML, such as text with a control character")
    if said != expected:
        raise ValueError(form)
    try:
        StationConfig._parse_station_doc(said)
    except (KeyError, ZoneInfoNotFoundError) as exc:
        raise ValueError(f"Invalid station.toml: {exc}") from exc
    return output
