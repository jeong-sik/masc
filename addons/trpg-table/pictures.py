"""The picture of a scene: shapes on a small grid that the screen draws.

A campaign opened with pictures asks the host for one picture of each scene
and of its epilogue, through the package's second model output, `draw`. The
model reads the scene and answers with shapes; the table never names what a
shape stands for. The grid is GRID_WIDTH by GRID_HEIGHT cells, drawn small
and scaled up pixel for pixel, so a picture sits beside the screen's letters.
A point lies on the grid's lines, from 0 to GRID_WIDTH across and 0 to
GRID_HEIGHT down: a corner on the far edge closes a shape on the last cells,
as a model writes it. A rectangle covers cells, so it starts inside the grid.

SCHEMA is the answer's schema, and schemas/draw.json the same schema written
out for the host (lane.toml): the worker refuses to start when they differ.
The host checks an answer's shape, kinds, counts and ranges against it. The
worker reads what the host cannot: a colour written #rrggbb (the host reads
no pattern), a point's y at most GRID_HEIGHT (a point is one array, so both
axes take x's range), and a rectangle that ends inside the grid."""
from __future__ import annotations

from dataclasses import dataclass
import json
from pathlib import Path
import re
from typing import Literal, TypeAlias, assert_never, cast

from records import LogError

OUTPUT = "draw"
FILE = Path(__file__).resolve().parent / "schemas" / "draw.json"
GRID_WIDTH, GRID_HEIGHT = 160, 90
# Where §6 of the RFC starts: what one answer may hold before the draw slot's output share is measured.
MOST_SHAPES = 48
MOST_POINTS = 24
COLOUR = re.compile(r"#[0-9a-fA-F]{6}")

Point: TypeAlias = tuple[int, int]


@dataclass(frozen=True, slots=True)
class Rect:
    x: int
    y: int
    w: int
    h: int
    fill: str


@dataclass(frozen=True, slots=True)
class Ellipse:
    cx: int
    cy: int
    rx: int
    ry: int
    fill: str


@dataclass(frozen=True, slots=True)
class Polygon:
    points: tuple[Point, ...]
    fill: str


@dataclass(frozen=True, slots=True)
class Polyline:
    points: tuple[Point, ...]
    stroke: str


@dataclass(frozen=True, slots=True)
class Line:
    x1: int
    y1: int
    x2: int
    y2: int
    stroke: str


Shape = Rect | Ellipse | Polygon | Polyline | Line
# The name of a kind of shape, as the model writes it in "kind".
Kind: TypeAlias = Literal["rect", "ellipse", "polygon", "polyline", "line"]


# -- the schema ------------------------------------------------------------------

def _integer(low: int, high: int, description: str) -> dict[str, object]:
    return {"type": "integer", "minimum": low, "maximum": high, "description": description}


_X = _integer(0, GRID_WIDTH, f"Across, from 0 at the left edge to {GRID_WIDTH} at the right edge")
_Y = _integer(0, GRID_HEIGHT, f"Down, from 0 at the top edge to {GRID_HEIGHT} at the bottom edge")
_COLOUR = {"type": "string", "minLength": 7, "maxLength": 7, "description": "A colour written #rrggbb, such as #3a2a1c"}
_POINT = {"type": "array", "minItems": 2, "maxItems": 2,
          "description": f"[x, y]: x from 0 to {GRID_WIDTH}, y from 0 to {GRID_HEIGHT}",
          "items": _integer(0, GRID_WIDTH, "One coordinate of the point")}


def _kind(name: str, description: str, fields: dict[str, object]) -> dict[str, object]:
    return {"type": "object", "title": name, "description": description, "additionalProperties": False,
            "required": ["kind", *fields],
            "properties": {"kind": {"type": "string", "const": name}, **fields}}


def _points(least: int) -> dict[str, object]:
    return {"type": "array", "minItems": least, "maxItems": MOST_POINTS, "items": _POINT,
            "description": f"The corners in order, {least} to {MOST_POINTS} of them"}


SCHEMA: dict[str, object] = {
    "type": "object", "title": "Picture", "additionalProperties": False, "required": ["shapes"],
    "description": f"The scene as shapes on a grid {GRID_WIDTH} wide and {GRID_HEIGHT} high. They are drawn in "
                   "order, so a later shape covers an earlier one. A picture with no shapes draws nothing.",
    "properties": {"shapes": {
        "type": "array", "maxItems": MOST_SHAPES,
        "description": "The shapes in the order they are drawn: the back of the scene first",
        "items": {"type": "object", "oneOf": [
            _kind("rect", "A filled rectangle of w by h cells; it ends inside the grid",
                  {"x": _integer(0, GRID_WIDTH - 1, "Its left edge"),
                   "y": _integer(0, GRID_HEIGHT - 1, "Its top edge"), "w": _integer(1, GRID_WIDTH, "Its width"),
                   "h": _integer(1, GRID_HEIGHT, "Its height"), "fill": _COLOUR}),
            _kind("ellipse", "A filled ellipse around its centre",
                  {"cx": _X, "cy": _Y, "rx": _integer(1, GRID_WIDTH // 2, "Its half width"),
                   "ry": _integer(1, GRID_HEIGHT // 2, "Its half height"), "fill": _COLOUR}),
            _kind("polygon", "A filled polygon", {"points": _points(3), "fill": _COLOUR}),
            _kind("polyline", "A line through its points, one cell wide", {"points": _points(2), "stroke": _COLOUR}),
            _kind("line", "A line from one point to another, one cell wide",
                  {"x1": _X, "y1": _Y, "x2": _X, "y2": _Y, "stroke": _COLOUR})]}}}}


def written(schema: object) -> str:
    """A schema as schemas/draw.json writes it."""
    return json.dumps(schema, ensure_ascii=False, indent=2, allow_nan=False) + "\n"


def schema_file_problem() -> str | None:
    """Why schemas/draw.json is not SCHEMA written out, or None."""
    try:
        on_disk = FILE.read_text(encoding="utf-8")
    except OSError as error:
        return f"{FILE.name} cannot be read: {error}"
    return None if on_disk == written(SCHEMA) else f"{FILE.name} is not pictures.SCHEMA written out"


# -- reading a picture -----------------------------------------------------------

def _fields(value: object, names: tuple[str, ...], label: str) -> dict[str, object] | str:
    if not isinstance(value, dict):
        return f"{label} is an object"
    fields = cast(dict[str, object], value)
    if sorted(fields) != sorted(names):
        return f"{label} holds exactly {', '.join(names)}"
    return fields


def _number(value: object, low: int, high: int, label: str) -> int | str:
    if not isinstance(value, int) or isinstance(value, bool) or not low <= value <= high:
        return f"{label} is a whole number from {low} to {high}"
    return value


def _colour(value: object) -> str | None:
    """The colour as the log keeps it, #rrggbb in lower case, or None."""
    if not isinstance(value, str) or COLOUR.fullmatch(value) is None:
        return None
    return value.lower()


def _numbers(fields: dict[str, object], label: str, *ranges: tuple[str, int, int]) -> tuple[int, ...] | str:
    """The fields named in [ranges], each within its range, or what is wrong
    with the first one that is not."""
    found: list[int] = []
    for name, low, high in ranges:
        number = _number(fields[name], low, high, f"{label}.{name}")
        if isinstance(number, str):
            return number
        found.append(number)
    return tuple(found)


def _points_of(value: object, least: int, label: str) -> tuple[Point, ...] | str:
    if not isinstance(value, list) or not least <= len(cast(list[object], value)) <= MOST_POINTS:
        return f"{label} holds {least} to {MOST_POINTS} points"
    points: list[Point] = []
    for index, point in enumerate(cast(list[object], value)):
        if not isinstance(point, list) or len(cast(list[object], point)) != 2:
            return f"{label}[{index}] is [x, y]"
        x, y = cast(list[object], point)
        xy = _numbers({"x": x, "y": y}, f"{label}[{index}]", ("x", 0, GRID_WIDTH), ("y", 0, GRID_HEIGHT))
        if isinstance(xy, str):
            return xy
        points.append((xy[0], xy[1]))
    return tuple(points)


# The fields of each kind of shape, as the schema and the log name them.
FIELDS: dict[Kind, tuple[str, ...]] = {
    "rect": ("x", "y", "w", "h", "fill"), "ellipse": ("cx", "cy", "rx", "ry", "fill"),
    "polygon": ("points", "fill"), "polyline": ("points", "stroke"), "line": ("x1", "y1", "x2", "y2", "stroke")}


def _shape(value: object, label: str) -> Shape | str:
    written = cast(dict[str, object], value).get("kind") if isinstance(value, dict) else None
    kind: Kind | None = next((known for known in FIELDS if known == written), None)
    if kind is None:
        return f"{label}.kind is one of {', '.join(FIELDS)}"
    fields = _fields(value, ("kind", *FIELDS[kind]), label)
    if isinstance(fields, str):
        return fields
    paint = "stroke" if "stroke" in fields else "fill"
    colour = _colour(fields[paint])
    if colour is None:
        return f"{label}.{paint} is a colour written #rrggbb"
    match kind:
        case "rect":
            corner = _numbers(fields, label, ("x", 0, GRID_WIDTH - 1), ("y", 0, GRID_HEIGHT - 1))
            if isinstance(corner, str):
                return corner
            # The rectangle ends inside the grid: its size is bounded by where it starts.
            size = _numbers(fields, label, ("w", 1, GRID_WIDTH - corner[0]), ("h", 1, GRID_HEIGHT - corner[1]))
            return size if isinstance(size, str) else Rect(corner[0], corner[1], size[0], size[1], colour)
        case "ellipse":
            found = _numbers(fields, label, ("cx", 0, GRID_WIDTH), ("cy", 0, GRID_HEIGHT), ("rx", 1, GRID_WIDTH // 2),
                             ("ry", 1, GRID_HEIGHT // 2))
            return found if isinstance(found, str) else Ellipse(found[0], found[1], found[2], found[3], colour)
        case "polygon" | "polyline":
            points = _points_of(fields["points"], 3 if kind == "polygon" else 2, f"{label}.points")
            if isinstance(points, str):
                return points
            return Polygon(points, colour) if kind == "polygon" else Polyline(points, colour)
        case "line":
            found = _numbers(fields, label, ("x1", 0, GRID_WIDTH), ("y1", 0, GRID_HEIGHT), ("x2", 0, GRID_WIDTH),
                             ("y2", 0, GRID_HEIGHT))
            return found if isinstance(found, str) else Line(found[0], found[1], found[2], found[3], colour)


def picture_of(output: object) -> tuple[Shape, ...] | str:
    """The shapes of a picture, from the model's answer or the log's line, or
    what is wrong with it. Both are read alike: a log cannot hold a picture
    the model could not have drawn."""
    found = _fields(output, ("shapes",), "the picture")
    if isinstance(found, str):
        return found
    listed = found["shapes"]
    if not isinstance(listed, list) or len(cast(list[object], listed)) > MOST_SHAPES:
        return f"the picture's shapes are a list of at most {MOST_SHAPES}"
    shapes: list[Shape] = []
    for index, value in enumerate(cast(list[object], listed)):
        shape = _shape(value, f"shape {index}")
        if isinstance(shape, str):
            return shape
        shapes.append(shape)
    return tuple(shapes)


def shape_to_json(shape: Shape) -> dict[str, object]:
    match shape:
        case Rect(x, y, w, h, fill):
            return {"kind": "rect", "x": x, "y": y, "w": w, "h": h, "fill": fill}
        case Ellipse(cx, cy, rx, ry, fill):
            return {"kind": "ellipse", "cx": cx, "cy": cy, "rx": rx, "ry": ry, "fill": fill}
        case Polygon(points, fill):
            return {"kind": "polygon", "points": [list(point) for point in points], "fill": fill}
        case Polyline(points, stroke):
            return {"kind": "polyline", "points": [list(point) for point in points], "stroke": stroke}
        case Line(x1, y1, x2, y2, stroke):
            return {"kind": "line", "x1": x1, "y1": y1, "x2": x2, "y2": y2, "stroke": stroke}
        case _:
            assert_never(shape)


def picture_to_json(shapes: tuple[Shape, ...]) -> dict[str, object]:
    return {"shapes": [shape_to_json(shape) for shape in shapes]}


def logged_picture(value: object) -> tuple[Shape, ...]:
    """The shapes a log line holds. One the model could not have drawn is an error."""
    shapes = picture_of(value)
    if isinstance(shapes, str):
        raise LogError(f"picture: {shapes}")
    return shapes
