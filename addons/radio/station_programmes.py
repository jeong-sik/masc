"""The timetable in station.toml, for the operator's page: when each programme
is on, what it is about and who is on it.

station.toml is the only place that says this. The page shows the texts as the
file has them. A save can change, add and remove several programmes at once,
because moving one usually moves its neighbour, and only the whole timetable
has to be one that the station takes.
"""

from __future__ import annotations

from dataclasses import dataclass
from itertools import count
import tomllib

from inputs import fields, require_int, require_str
from models import SHOW_TEXT_LIMITS, SlotFormat, StationConfig
from station_lines import assignment, checked, is_header, parse, splice, statements

PROGRAMME_FORM = "Write each programme below its own [[channels.shows]] header to edit it here"
HOURS = ("start_hour", "end_hour")
HOST = "host"
PANEL = "panelists"

type Said = str | int | list[str]
type Values = dict[str, Said]


@dataclass(frozen=True, slots=True)
class Change:
    channel: str
    start_hour: int
    values: Values


@dataclass(frozen=True, slots=True)
class Removal:
    channel: str
    start_hour: int


@dataclass(frozen=True, slots=True)
class Addition:
    channel: str
    values: Values


type Edit = Change | Removal | Addition


def _nothing(key: str) -> Said:
    """What a key that the file leaves out says."""
    return [] if key == PANEL else ""


def _tables(document: dict) -> list[dict]:
    """The tables that hold programmes, in the order of StationConfig.channels."""
    return document["channels"] if "channels" in document else [document]


def _shown(position: int, row: dict) -> dict:
    return {"index": row.get("index", position), "format": row.get("format", SlotFormat.HOSTED.value),
            **{key: row[key] for key in HOURS},
            **{key: row.get(key, _nothing(key)) for key in (*SHOW_TEXT_LIMITS, HOST, PANEL)}}


def programmes(document: dict) -> dict:
    station = StationConfig._parse_station_doc(document)
    hosts, panel = station.all_participants()
    return {
        "limits": dict(SHOW_TEXT_LIMITS),
        "people": [{"name": name, "credit": station.credits.get(name, name), "host": name in hosts,
                    "panel": name in panel} for name in sorted({*hosts, *panel})],
        "channels": [{"id": channel.id, "name": channel.name, "enabled": channel.enabled,
                      "default_host": channel.default_host or "",
                      "programmes": sorted((_shown(i, row) for i, row in enumerate(table.get("shows", []))),
                                           key=lambda row: row["start_hour"])}
                     for channel, table in zip(station.channels, _tables(document), strict=True)],
    }


def _values(items: object) -> Values:
    """Each item names one key of a programme and carries its text, its hour or the names of its panel."""
    if not isinstance(items, list) or not items:
        raise ValueError("values must say something about the programme")
    values: Values = {}
    for item in items:
        match item:
            case {"key": str(key), "text": str(text)} if len(item) == 2 and (key == HOST or key in SHOW_TEXT_LIMITS):
                said: Said = text
            case {"key": str(key), "hour": int(hour)} if (
                    len(item) == 2 and key in HOURS and not isinstance(hour, bool)):
                said = hour
            case {"key": str(key), "names": list(names)} if (
                    len(item) == 2 and key == PANEL and all(isinstance(name, str) for name in names)):
                said = names
            case _:
                raise ValueError("A programme takes an hour for when it starts and ends, names for its panelists "
                                 "and a text for its other keys")
        if key in values:
            raise ValueError("Name each value once")
        values[key] = said
    return values


def parse_edits(items: object) -> tuple[Edit, ...]:
    """A start_hour is the one in the file. With values it changes that programme, and without one it adds another."""
    if not isinstance(items, list) or not items:
        raise ValueError("programmes must name at least one programme")
    edits: list[Edit] = []
    for item in items:
        if not isinstance(item, dict):
            raise ValueError("Each programme must be an object")
        fields(item, ("channel",), ("start_hour", "values", "remove"))
        channel = require_str(item["channel"], "channel")
        match item:
            case {"start_hour": hour, "values": values} if len(item) == 3:
                edits.append(Change(channel, require_int(hour, "start_hour"), _values(values)))
            case {"start_hour": hour, "remove": True} if len(item) == 3:
                edits.append(Removal(channel, require_int(hour, "start_hour")))
            case {"values": values} if len(item) == 2:
                edits.append(Addition(channel, _values(values)))
            case _:
                raise ValueError("Give a programme values, or its start_hour with values or with remove")
    named = [(edit.channel, edit.start_hour) for edit in edits if not isinstance(edit, Addition)]
    if len(set(named)) != len(named):
        raise ValueError("Name each programme once")
    return tuple(edits)


def _blocks(lines: list[str], nested: bool) -> dict[tuple[int, int | None], tuple[int, int]]:
    """The lines of each channel and of each programme in it, from its header to the next header."""
    programme_header = {"channels": {"shows": [{}]}} if nested else {"shows": [{}]}
    headers = [(number, parse(line)) for number, line in enumerate(lines) if is_header(line)]
    ends = [number for number, _ in headers[1:]] + [len(lines)]
    # Without [[channels]] the file is the only channel.
    channel, programme = -1 if nested else 0, -1
    blocks: dict[tuple[int, int | None], tuple[int, int]] = {}
    for (number, header), end in zip(headers, ends, strict=True):
        if nested and header == {"channels": [{}]}:
            channel, programme = channel + 1, -1
            blocks[channel, None] = number, end
        elif header == programme_header:
            programme += 1
            blocks[channel, programme] = number, end
    return blocks


@dataclass(frozen=True, slots=True)
class _Block:
    """One of them with its statements."""
    lines: list[str]
    header: int
    end: int
    written: list[tuple[int, int, dict]]

    @classmethod
    def of(cls, source: str, nested: bool, channel: int, programme: int | None) -> _Block:
        lines = source.splitlines(keepends=True)
        block = _blocks(lines, nested).get((channel, programme))
        if block is None:
            raise ValueError(PROGRAMME_FORM)
        header, end = block
        written = [(at, past, said) for at, past, said in statements(lines, header + 1, end) if said]
        if not written:
            raise ValueError(PROGRAMME_FORM)
        return cls(lines, header, end, written)

    @property
    def past(self) -> int:
        """The line below the last statement. What follows describes the next table."""
        return self.written[-1][1]

    @property
    def indent(self) -> str:
        return _indent(self.lines[self.written[0][0]])


def _indent(line: str) -> str:
    return line[:len(line) - len(line.lstrip())]


def _put(above: str, added: str, below: str) -> str:
    """Whole lines between two parts of the file, whose last line can be open."""
    return f"{above}{'' if not above or above.endswith('\n') else '\n'}{added}{below}"


def _rewritten(block: _Block, row: dict, changes: Values) -> str:
    lines = list(block.lines)
    for at, past, said in block.written:
        for key in said.keys() & changes.keys():
            text = splice("".join(lines[at:past]), key, said[key], changes[key])
            lines[at:past] = [text, *[""] * (past - at - 1)]
    added = "".join(f"{block.indent}{assignment(key, value)}\n" for key, value in changes.items() if key not in row)
    return _put("".join(lines[:block.past]), added, "".join(lines[block.past:])) if added else "".join(lines)


def _without(block: _Block) -> str:
    """The comments above its header and above the next one stay."""
    after = block.lines[block.past:block.end]
    kept = after if any(line.strip() for line in after) else []
    return "".join([*block.lines[:block.header], *kept, *block.lines[block.end:]])


def _with(source: str, nested: bool, channel: int, last: int | None, row: Values) -> str:
    """Another programme below the last one of its channel, or below the channel itself."""
    header = "[[channels.shows]]" if nested else "[[shows]]"
    if last is None and not nested:
        above, below, outer, inner = source, "", "", ""
    else:
        block = _Block.of(source, nested, channel, last)
        above, below = "".join(block.lines[:block.past]), "".join(block.lines[block.past:])
        outer, inner = (_indent(block.lines[block.header]), block.indent)
    lines = "".join(f"{inner}{assignment(key, value)}\n" for key, value in row.items())
    return _put(above, f"\n{outer}{header}\n{lines}", below)


def edit_programmes(data: bytes, edits: tuple[Edit, ...]) -> bytes:
    source = data.decode("utf-8")
    document = tomllib.loads(source)
    station = StationConfig._parse_station_doc(document)
    nested = "channels" in document
    tables = {channel.id: (at, table) for at, (channel, table) in enumerate(
        zip(station.channels, _tables(document), strict=True))}

    def table_of(channel: str) -> tuple[int, dict]:
        if channel not in tables:
            raise ValueError("The station has no such channel")
        return tables[channel]

    def found(edit: Change | Removal) -> tuple[int, int]:
        at, table = table_of(edit.channel)
        place = next((number for number, row in enumerate(table.get("shows", []))
                      if row["start_hour"] == edit.start_hour), None)
        if place is None:
            raise ValueError("No programme of that channel starts at this hour")
        return at, place

    # Every start_hour is the one in the file, whatever the others become.
    changed = [(found(edit), edit) for edit in edits if isinstance(edit, Change)]
    removed = sorted(((found(edit), edit) for edit in edits if isinstance(edit, Removal)),
                     key=lambda item: item[0], reverse=True)
    # A booking names the programme by its index, which defaults to the
    # position in the original file. Reserve even the numbers just removed.
    reserved = {cid: {row.get("index", n) for n, row in enumerate(table.get("shows", []))}
                for cid, (_, table) in tables.items()}
    deleting = {position for position, _ in removed}
    for (at, place), edit in changed:
        row = table_of(edit.channel)[1]["shows"][place]
        changes = {key: value for key, value in edit.values.items() if row.get(key, _nothing(key)) != value}
        if changes:
            source = _rewritten(_Block.of(source, nested, at, place), row, changes)
            row.update(changes)
    for at in sorted({at for (at, _) in deleting}):
        for place, row in enumerate(_tables(document)[at]["shows"]):
            if (at, place) not in deleting and "index" not in row:
                source = _rewritten(_Block.of(source, nested, at, place), row, {"index": place})
                row["index"] = place
    for (at, place), edit in removed:
        table = table_of(edit.channel)[1]
        source = _without(_Block.of(source, nested, at, place))
        del table["shows"][place]
        if not table["shows"]:
            del table["shows"]
    for edit in edits:
        if isinstance(edit, Addition):
            at, table = table_of(edit.channel)
            if table.get("shows") == []:
                raise ValueError(PROGRAMME_FORM)
            rows = table.setdefault("shows", [])
            # A guest is booked by this number, so it cannot be another programme's.
            used = reserved[edit.channel]
            index = next(number for number in count() if number not in used)
            used.add(index)
            row = {"index": index, **{key: value for key, value in edit.values.items() if value not in ("", [])}}
            source = _with(source, nested, at, len(rows) - 1 if rows else None, row)
            rows.append(row)
    return data if source.encode("utf-8") == data else checked(source, document, PROGRAMME_FORM)
