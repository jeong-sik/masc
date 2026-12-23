"""The themes a campaign can be played under (addons/trpg-table/themes.py): one
file names them, and whoever opens a campaign is offered what it names."""
from __future__ import annotations

import copy
import json
from pathlib import Path
import sys
import unittest

PACKAGE = Path(__file__).resolve().parents[1] / "trpg-table"
sys.path.insert(0, str(PACKAGE))
sys.path.insert(0, str(PACKAGE.parent))

import exports  # noqa: E402
from records import LogError  # noqa: E402
import schemas  # noqa: E402
from strict import obj, text  # noqa: E402
from themes import DEFAULT_THEME, FILE, THEMES, themes_of  # noqa: E402


def look(file: dict[str, object], name: str) -> dict[str, object]:
    """What the file says the theme [name] looks like."""
    return obj(obj(file["themes"], "themes")[name], name)


class Themes(unittest.TestCase):
    def setUp(self) -> None:
        self.file = obj(json.loads(FILE.read_text(encoding="utf-8")), FILE.name)

    def test_the_worker_names_the_themes_of_the_file_in_its_order(self):
        self.assertEqual(themes_of(self.file), (THEMES, DEFAULT_THEME))
        self.assertEqual((THEMES, DEFAULT_THEME), (tuple(obj(self.file["themes"], "themes")), self.file["default"]))

    def test_a_file_that_is_not_a_set_of_themes_is_an_error(self):
        name = THEMES[-1]
        no_default, other_default, missing, extra, no_inks, more, odd_die, wide_frame, motif = (
            copy.deepcopy(self.file) for _ in range(9))
        del no_default["default"]
        other_default["default"] = "garden"
        del obj(look(missing, name)["inks"], "inks")["red"]
        obj(look(extra, name)["inks"], "inks")["teal"] = "#008080"
        del look(no_inks, name)["inks"]
        more["names"] = []
        # The page would not say: a canvas keeps the colour it had, and two letters overlap in a cell. A
        # theme draws nothing behind the lines: a scene's picture is drawn above them.
        obj(look(odd_die, name)["die"], "die")["edge"] = "#ggg000"
        look(wide_frame, name)["frame"] = "=="
        look(motif, name)["motif"] = "stars"
        cases: tuple[tuple[object, str], ...] = (
            (no_default, "fields must be exactly"), (more, "fields must be exactly"),
            (other_default, "default theme must be one of"), (missing, f"{name}.inks"), (extra, f"{name}.inks"),
            (no_inks, f"{name} fields must be exactly"), (odd_die, f"{name}.die.edge must be a colour"),
            (wide_frame, f"{name}.frame must be one letter"), (motif, f"{name} fields must be exactly"),
            ({"default": name, "themes": {}}, "default theme must be one of"),
            ({"default": name, "themes": [name]}, "must be an object"), ([], "must be an object"))
        for value, said in cases:
            with self.subTest(said=said), self.assertRaisesRegex(LogError, said):
                themes_of(value)

    def test_the_tool_and_the_action_offer_the_same_themes(self):
        tool = next(tool for tool in exports.TOOLS if tool["name"] == exports.OPEN)
        action = schemas.ACTIONS[schemas.Action.OPEN]
        by_tool, by_action = (obj(schema["properties"], "properties")["theme"]
                              for schema in (obj(tool["inputSchema"], "inputSchema"), action))
        offered = obj(by_tool, "theme")
        # The form offers each value under a name of its own.
        self.assertEqual([choice["const"] for choice in obj(by_action, "theme")["oneOf"]], list(THEMES))
        self.assertEqual(offered["enum"], list(THEMES))
        self.assertIn(DEFAULT_THEME, text(offered["description"], "description"))


if __name__ == "__main__":
    unittest.main()
