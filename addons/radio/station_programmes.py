"""What each programme in station.toml is about and who is on it, for the operator's page.

station.toml is the only place that says this. The page shows the texts as the
file has them, and a save rewrites the lines of one programme.
"""

from __future__ import annotations

import tomllib

from inputs import fields
from models import SHOW_TEXT_LIMITS, SlotFormat, StationConfig
from station_lines import assignment, checked, is_header, parse, splice, statements

PROGRAMME_FORM = "Write each programme below its own [[channels.shows]] header to edit it here"
HOST = "host"
PANEL = "panelists"

type Said = str | list[str]


def _nothing(key: str) -> Said:
    """What a key that the file leaves out says."""
    return [] if key == PANEL else ""


def _channels(document: dict) -> list[dict]:
    """The tables that hold programmes, in the order of StationConfig.channels."""
    return document["channels"] if "channels" in document else [document]


def _shown(row: dict) -> dict:
    return {"start_hour": row["start_hour"], "end_hour": row["end_hour"],
            "format": row.get("format", SlotFormat.HOSTED.value),
            **{key: row.get(key, _nothing(key)) for key in (*SHOW_TEXT_LIMITS, HOST, PANEL)}}


def programmes(document: dict) -> dict:
    station = StationConfig._parse_station_doc(document)
    hosts, panel = station.all_participants()
    return {
        "limits": dict(SHOW_TEXT_LIMITS),
        "people": [{"name": name, "credit": station.credits.get(name, name), "host": name in hosts,
                    "panel": name in panel} for name in sorted({*hosts, *panel})],
        "channels": [{"id": channel.id, "name": channel.name, "default_host": channel.default_host or "",
                      "programmes": [_shown(row) for row in sorted(table.get("shows", []),
                                                                   key=lambda row: row["start_hour"])]}
                     for channel, table in zip(station.channels, _channels(document), strict=True)],
    }


def parse_programme(items: object) -> dict[str, Said]:
    """Each item names one key of a programme and carries its text, or the names of its panel."""
    if not isinstance(items, list) or not items:
        raise ValueError("values must change something about the programme")
    values: dict[str, Said] = {}
    for item in items:
        if not isinstance(item, dict):
            raise ValueError("Each value must be an object")
        fields(item, ("key",), ("text", "names"))
        said: Said
        match item:
            case {"key": str(key), "text": str(text)} if len(item) == 2 and (key == HOST or key in SHOW_TEXT_LIMITS):
                said = text
            case {"key": str(key), "names": list(names)} if (
                    len(item) == 2 and key == PANEL and all(isinstance(name, str) for name in names)):
                said = names
            case _:
                raise ValueError("A programme takes a text for each of its keys, and names for its panelists")
        if key in values:
            raise ValueError("Name each value once")
        values[key] = said
    return values


def _below_header(lines: list[str], document: dict, channel: int, programme: int) -> tuple[int, int]:
    """The lines of one programme: below its own header, up to the next one."""
    nested = "channels" in document
    opening = {"channels": {"shows": [{}]}} if nested else {"shows": [{}]}
    # Without [[channels]] the file is the only channel.
    at_channel, at_programme, start = -1 if nested else 0, -1, None
    for number, line in enumerate(lines):
        if not is_header(line):
            continue
        if start is not None:
            return start, number
        header = parse(line)
        if header == {"channels": [{}]}:
            at_channel, at_programme = at_channel + 1, -1
        elif header == opening:
            at_programme += 1
            if (at_channel, at_programme) == (channel, programme):
                start = number + 1
    if start is None:
        raise ValueError(PROGRAMME_FORM)
    return start, len(lines)


def edit_programme(data: bytes, channel_id: str, start_hour: int, values: dict[str, Said]) -> bytes:
    source = data.decode("utf-8")
    document = tomllib.loads(source)
    station = StationConfig._parse_station_doc(document)
    place = next(((c, s, row) for c, (channel, table) in enumerate(
                      zip(station.channels, _channels(document), strict=True)) if channel.id == channel_id
                  for s, row in enumerate(table.get("shows", [])) if row["start_hour"] == start_hour), None)
    if place is None:
        raise ValueError("No programme of that channel starts at this hour")
    channel, programme, row = place
    changes = {key: value for key, value in values.items() if row.get(key, _nothing(key)) != value}
    if not changes:
        return data
    lines = source.splitlines(keepends=True)
    start, end = _below_header(lines, document, channel, programme)
    written = [(at, past, said) for at, past, said in statements(lines, start, end) if said]
    if not written:
        raise ValueError(PROGRAMME_FORM)
    for at, past, said in written:
        for key in said.keys() & changes.keys():
            text = splice("".join(lines[at:past]), key, said[key], changes[key])
            lines[at:past] = [text, *[""] * (past - at - 1)]
    # New keys go below the last one, above the comments that describe the next programme.
    first, past = lines[written[0][0]], written[-1][1]
    indent = first[:len(first) - len(first.lstrip())]
    above, below = "".join(lines[:past]), "".join(lines[past:])
    added = "".join(f"{indent}{assignment(key, value)}\n" for key, value in changes.items() if key not in row)
    if added and not above.endswith("\n"):
        above += "\n"
    row.update(changes)
    return checked(f"{above}{added}{below}", document, PROGRAMME_FORM)
