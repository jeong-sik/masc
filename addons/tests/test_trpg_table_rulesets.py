"""The rulesets of the trpg-table package: each file under rulesets/ is read
whole as the worker starts, and a file that is not a ruleset is refused with
the field it gets wrong (addons/trpg-table/rulesets.py)."""
from __future__ import annotations

import copy
import json
from pathlib import Path
import sys
import tempfile
import unittest

PACKAGE = Path(__file__).resolve().parents[1] / "trpg-table"
sys.path.insert(0, str(PACKAGE))
sys.path.insert(0, str(PACKAGE.parent))

from records import LogError  # noqa: E402
from rules import Abilities, max_hp, modifier  # noqa: E402
from rulesets import DEFAULT, DEFAULT_NAME, FOLDER, INDEX, RULESETS, read, ruleset_of, rulesets_of  # noqa: E402

BASIC = json.loads((FOLDER / "basic.json").read_text(encoding="utf-8"))


def changed(path: tuple[str | int, ...], value: object) -> dict[str, object]:
    """basic.json with the value at [path] replaced, or taken out when [value] is ..."""
    ruleset = copy.deepcopy(BASIC)
    at = ruleset
    for step in path[:-1]:
        at = at[step]
    if value is ...:
        del at[path[-1]]
    else:
        at[path[-1]] = value
    return ruleset


class Rulesets(unittest.TestCase):
    def test_the_package_ships_its_rulesets_and_names_one_of_them_the_default(self):
        self.assertEqual(read(FOLDER), (RULESETS, DEFAULT_NAME))
        self.assertIn(DEFAULT_NAME, RULESETS)
        self.assertIs(DEFAULT, RULESETS[DEFAULT_NAME])
        self.assertEqual(DEFAULT_NAME, "basic")

    def test_basic_keeps_the_rules_the_table_played_by_before_rulesets(self):
        basic = RULESETS["basic"]
        self.assertEqual([ability.id for ability in basic.abilities], ["str", "dex", "con", "int", "wis", "cha"])
        self.assertEqual([modifier(basic, score) for score in range(3, 19)], [(score - 10) // 2 for score in range(3, 19)])
        for con in range(3, 19):
            scores = Abilities.of(dict(str=10, dex=10, con=con, int=10, wis=10, cha=10))
            self.assertEqual(max_hp(basic, scores), max(1, 10 + (con - 10) // 2))
        self.assertEqual(((basic.dice.count, basic.dice.sides), (basic.deal.count, basic.deal.sides, basic.deal.dropped)),
                         ((1, 20), (4, 6, 1)))
        self.assertEqual((str(basic.score), str(basic.dc), str(basic.scene_hp)), ("3..18", "5..30", "-10..0"))

    def test_a_file_that_is_not_a_ruleset_is_refused_by_the_field_it_gets_wrong(self):
        abilities = BASIC["abilities"]
        for path, value, message in (
            (("rules",), ..., "basic fields must be exactly"),
            (("extra",), 1, "basic fields must be exactly"),
            (("labels", "title", "ko"), ..., "basic.labels.title fields must be exactly"),
            (("abilities", 0, "short", "en"), ..., r"basic.abilities\[0\].short fields must be exactly"),
            (("abilities",), [], "basic.abilities must name one ability at least"),
            (("abilities",), [*abilities, abilities[0]], "basic.abilities names an ability twice"),
            (("hp", "ability"), "luck", "basic.hp.ability must be one of the abilities"),
            (("hp", "floor"), 0, "basic.hp.floor must be 1 at least"),
            (("modifiers", "x"), 0, "basic.modifiers keys must be whole numbers, not 'x'"),
            (("modifiers", "03"), 0, "basic.modifiers keys must be whole numbers, not '03'"),
            (("modifiers", "19"), 5, r"basic.modifiers must hold exactly the scores 3..18"),
            (("modifiers", "10"), ..., r"basic.modifiers must hold exactly the scores 3..18"),
            (("modifiers", "18"), -5, "basic.modifiers must not fall as the score rises"),
            (("modifiers", "12"), 1.5, "basic.modifiers.12 must be an integer"),
            (("deal", "count"), 5, r"basic.deal deals 4..24, outside the scores 3..18"),
            (("deal", "dropped"), 4, "basic.deal.dropped must leave one die at least"),
            (("deal", "dropped"), -1, "basic.deal.dropped must leave one die at least"),
            (("deal", "sides"), 1, "basic.deal rolls one die of 2 sides at least"),
            (("dice", "count"), 0, "basic.dice.count must be 1"),
            (("dice", "sides"), 1, "basic.dice.sides must be 2 at least"),
            (("score",), {"low": 18, "high": 3}, "basic.score.low must not be above basic.score.high"),
            (("dc",), {"low": 30, "high": 5}, "basic.dc.low must not be above basic.dc.high"),
            (("scene_hp", "high"), 1, "basic.scene_hp must not reach above 0"),
            (("rules",), [], "basic.rules must be one non-blank sentence at least"),
            (("rules",), ["  "], "basic.rules must be one non-blank sentence at least"),
        ):
            with self.subTest(path=path, value=value):
                with self.assertRaisesRegex(LogError, message):
                    ruleset_of("basic", changed(path, value))

    def test_the_default_is_one_of_the_rulesets_and_there_is_one_at_least(self):
        with self.assertRaisesRegex(LogError, "the default ruleset must be one of basic, not gentle"):
            rulesets_of({"basic": BASIC}, {"default": "gentle"})
        with self.assertRaisesRegex(LogError, "index.json fields must be exactly"):
            rulesets_of({"basic": BASIC}, {"default": "basic", "other": "basic"})
        with self.assertRaisesRegex(LogError, "the package holds no ruleset"):
            rulesets_of({}, {"default": "basic"})

    def test_a_folder_reads_every_file_but_its_index_by_the_file_name(self):
        with tempfile.TemporaryDirectory() as directory:
            folder = Path(directory)
            (folder / INDEX).write_text(json.dumps({"default": "gentle"}), encoding="utf-8")
            (folder / "basic.json").write_text(json.dumps(BASIC), encoding="utf-8")
            (folder / "gentle.json").write_text(json.dumps(changed(("scene_hp", "low"), -3)), encoding="utf-8")
            rulesets, default = read(folder)
            self.assertEqual((sorted(rulesets), default), (["basic", "gentle"], "gentle"))
            self.assertEqual(str(rulesets["gentle"].scene_hp), "-3..0")
            (folder / "broken.json").write_text(json.dumps(changed(("dc", "high"), 1)), encoding="utf-8")
            with self.assertRaisesRegex(LogError, "broken.dc.low must not be above broken.dc.high"):
                read(folder)


if __name__ == "__main__":
    unittest.main()
