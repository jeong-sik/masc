"""The themes a campaign can be played under, and the inks a line of the screen takes.

`screen/themes.json` holds the themes once: what each one looks like, and the
one of a campaign that names none. The worker reads their names here and
serves the file to the page (watch.py), which draws by it (screen/play.mjs).
A file that is not a set of themes ends the worker as it starts. The page
would not tell: a canvas handed a colour it cannot read keeps the one before,
and a motif it does not draw stops the frame with only paper on it. So the
file writes every colour one way, #rrggbb, which every canvas reads."""
from __future__ import annotations

from enum import StrEnum
import json
from pathlib import Path
import re

from records import LogError
from strict import keys, named, obj, text

FILE = Path(__file__).resolve().parent / "screen" / "themes.json"


class Ink(StrEnum):
    """The colour of a line, by name. A theme says what each one looks like."""

    WHITE = "white"
    GREY = "grey"
    CYAN = "cyan"
    YELLOW = "yellow"
    GREEN = "green"
    RED = "red"


class Motif(StrEnum):
    """What a theme draws behind the lines (screen.mjs `drawMotif`)."""

    NONE = "none"
    TORCH = "torch"
    WAVES = "waves"
    STARS = "stars"


# What a theme holds, and what its dice hold (screen/play.mjs `Theme`).
FIELDS = ("paper", "inks", "bar", "frame", "motif", "die")
DIE = ("face", "facet", "edge", "numeral")
# The one way themes.json writes a colour, and one every canvas reads.
COLOUR = re.compile(r"#[0-9a-f]{6}")


def _colour(value: object, label: str) -> None:
    if not isinstance(value, str) or COLOUR.fullmatch(value) is None:
        raise LogError(f"{label} must be a colour written #rrggbb")


def _theme(value: object, name: str) -> None:
    """[value] is a theme: a colour for its paper, for each ink and for nothing
    else, for its bars and for each part of its dice; one letter its rules are
    written in, or null for a line; and one of the motifs. Anything else is an error."""
    theme = obj(value, name)
    keys(theme, FIELDS, name)
    inks = obj(theme["inks"], f"{name}.inks")
    keys(inks, tuple(ink.value for ink in Ink), f"{name}.inks")
    die = obj(theme["die"], f"{name}.die")
    keys(die, DIE, f"{name}.die")
    _colour(theme["paper"], f"{name}.paper")
    _colour(theme["bar"], f"{name}.bar")
    for part, of in (("inks", inks), ("die", die)):
        for key, painted in of.items():
            _colour(painted, f"{name}.{part}.{key}")
    frame = theme["frame"]
    if frame is not None and (not isinstance(frame, str) or len(frame) != 1):
        raise LogError(f"{name}.frame must be one letter or null")
    if named(Motif, theme["motif"]) is None:
        raise LogError(f"{name}.motif must be one of {', '.join(Motif)}")


def themes_of(value: object) -> tuple[tuple[str, ...], str]:
    """The names of the themes in [value], and the default one. Every theme is
    one (_theme), and the default is one of them. Any other value is an error."""
    fields = obj(value, "themes.json")
    keys(fields, ("default", "themes"), "themes.json")
    themes = obj(fields["themes"], "themes")
    for name, theme in themes.items():
        _theme(theme, name)
    default = text(fields["default"], "default")
    if default not in themes:
        raise LogError(f"the default theme must be one of {', '.join(themes)}, not {default}")
    return tuple(themes), default


THEMES, DEFAULT_THEME = themes_of(json.loads(FILE.read_text(encoding="utf-8")))
