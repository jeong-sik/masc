"""The themes a campaign can be played under (addons/trpg-table/themes.py): one
file names them, and whoever opens a campaign is offered what it names."""
from __future__ import annotations

import copy
import json
from pathlib import Path
import sys
from typing import Any
import unittest

PACKAGE = Path(__file__).resolve().parents[1] / "trpg-table"
sys.path.insert(0, str(PACKAGE))
sys.path.insert(0, str(PACKAGE.parent))

import exports  # noqa: E402
from records import LogError  # noqa: E402
import schemas  # noqa: E402
from themes import DEFAULT_THEME, FILE, THEMES, themes_of  # noqa: E402


class Themes(unittest.TestCase):
    def setUp(self) -> None:
        self.file: dict[str, Any] = json.loads(FILE.read_text(encoding="utf-8"))

    def broken(self) -> dict[str, Any]:
        return copy.deepcopy(self.file)

    def test_the_worker_names_the_themes_of_the_file_in_its_order(self):
        self.assertEqual(themes_of(self.file), (THEMES, DEFAULT_THEME))
        self.assertEqual((THEMES, DEFAULT_THEME), (tuple(self.file["themes"]), self.file["default"]))

    def test_a_file_that_is_not_a_set_of_themes_is_an_error(self):
        name = THEMES[-1]
        no_default, other_default, missing, extra, no_inks, more = (self.broken() for _ in range(6))
        del no_default["default"]
        other_default["default"] = "garden"
        del missing["themes"][name]["inks"]["red"]
        extra["themes"][name]["inks"]["teal"] = "#008080"
        del no_inks["themes"][name]["inks"]
        more["names"] = []
        for value, said in ((no_default, "fields must be exactly"), (more, "fields must be exactly"),
                            (other_default, "default theme must be one of"), (missing, f"{name}.inks"),
                            (extra, f"{name}.inks"), (no_inks, f"{name}.inks"),
                            ({"default": name, "themes": {}}, "default theme must be one of"),
                            ({"default": name, "themes": [name]}, "must be an object"), ([], "must be an object")):
            with self.subTest(said=said), self.assertRaisesRegex(LogError, said):
                themes_of(value)

    def test_the_tool_and_the_action_offer_the_same_themes_and_name_the_default(self):
        tool: Any = next(tool for tool in exports.TOOLS if tool["name"] == exports.OPEN)
        action: Any = schemas.ACTION
        offered = tool["inputSchema"]["properties"]["theme"]
        self.assertEqual(offered, action["oneOf"][0]["properties"]["theme"])
        self.assertEqual((offered["enum"], DEFAULT_THEME in offered["description"]), (list(THEMES), True))
        self.assertIn(exports.either(THEMES), tool["description"])

    def test_names_are_offered_as_a_sentence_offers_them(self):
        self.assertEqual([exports.either(names) for names in (("a",), ("a", "b"), ("a", "b", "c"))],
                         ["a", "a or b", "a, b or c"])


if __name__ == "__main__":
    unittest.main()
