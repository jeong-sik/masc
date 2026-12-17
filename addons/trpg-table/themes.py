"""The themes a campaign can be played under, and the inks a line of the screen takes.

`screen/themes.json` holds the themes once: what each one looks like, and the
one of a campaign that names none. The worker reads their names here and
serves the file to the page (watch.py), which draws by it (screen/play.mjs).
A file that is not a set of themes ends the worker as it starts."""
from __future__ import annotations

from enum import StrEnum
import json
from pathlib import Path

from records import LogError
from strict import keys, obj, text

FILE = Path(__file__).resolve().parent / "screen" / "themes.json"


class Ink(StrEnum):
    """The colour of a line, by name. A theme says what each one looks like."""

    WHITE = "white"
    GREY = "grey"
    CYAN = "cyan"
    YELLOW = "yellow"
    GREEN = "green"
    RED = "red"


def themes_of(value: object) -> tuple[tuple[str, ...], str]:
    """The names of the themes in [value], and the default one. Every theme has
    a colour for each ink and for nothing else, and the default is one of
    them. Any other value is an error."""
    fields = obj(value, "themes.json")
    keys(fields, ("default", "themes"), "themes.json")
    themes = obj(fields["themes"], "themes")
    for name, theme in themes.items():
        keys(obj(obj(theme, name).get("inks"), f"{name}.inks"), tuple(ink.value for ink in Ink), f"{name}.inks")
    default = text(fields["default"], "default")
    if default not in themes:
        raise LogError(f"the default theme must be one of {', '.join(themes)}, not {default}")
    return tuple(themes), default


THEMES, DEFAULT_THEME = themes_of(json.loads(FILE.read_text(encoding="utf-8")))
