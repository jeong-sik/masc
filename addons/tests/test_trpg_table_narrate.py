"""The bounds of a narrated scene (addons/trpg-table/narrate.py): the schema
the host checks the model's answer against holds them, and the table and the
prompt take them from there."""
from __future__ import annotations

import copy
import dataclasses
import json
from pathlib import Path
import sys
import tempfile
import tomllib
import unittest

PACKAGE = Path(__file__).resolve().parents[1] / "trpg-table"
GOAL = "감옥에서 빠져나간다"
sys.path.insert(0, str(PACKAGE))
sys.path.insert(0, str(PACKAGE.parent))

from campaign_folders import Campaigns  # noqa: E402
from endings import Then  # noqa: E402
from flow import Flow, Prompts, Refused  # noqa: E402
from narrate import OUTPUT, Draft, draft_of, prompt_of, request, template_of  # noqa: E402
from scenes import BASE, DC, HP_DELTA, SCENE_FIELDS, SCHEMA, bounds_of, covered, schema_of  # noqa: E402
from records import LogError  # noqa: E402
from rules import Abilities, Member, Range  # noqa: E402
from rulesets import RULESETS  # noqa: E402
from strict import integer, obj  # noqa: E402

SCORES = Abilities.of(dict(str=15, dex=12, con=14, int=10, wis=8, cha=13))
BASIC = RULESETS["basic"]
SCENE: dict[str, object] = {"narration": "지하 감옥", "situation": "잠긴 문", "dc": 12, "prompt": "무엇을 합니까",
                            "effects": []}
SOURCE = (PACKAGE / "prompts" / "narrate.md").read_text(encoding="utf-8")
# Where the schema holds the two numbers of a scene.
AT_DC = ("properties", "dc")
AT_HP_DELTA = ("properties", "effects", "items", "properties", "hp_delta")


def held(value: object, *path: str) -> dict[str, object]:
    """The object [path] leads to in a JSON value."""
    for name in path:
        value = obj(value, name)[name]
    return obj(value, "/".join(path))


def limits(schema: object, path: tuple[str, ...]) -> tuple[int, int]:
    """The minimum and the maximum the schema holds at [path]."""
    number = held(schema, *path)
    return integer(number["minimum"], "minimum"), integer(number["maximum"], "maximum")


class Bounds(unittest.TestCase):
    def setUp(self) -> None:
        self.schema: object = json.loads(SCHEMA.read_text(encoding="utf-8"))

    def test_the_bounds_are_those_of_the_file_the_host_checks_the_answer_against(self):
        manifest = tomllib.loads((PACKAGE / "lane.toml").read_text(encoding="utf-8"))
        self.assertEqual(manifest["world"]["exact_outputs"],
                         {OUTPUT: {"schema": SCHEMA.relative_to(PACKAGE).as_posix(), "request_schema": True}})
        self.assertEqual((SCENE_FIELDS, DC, HP_DELTA), bounds_of(self.schema))
        self.assertEqual(((DC.low, DC.high), (HP_DELTA.low, HP_DELTA.high)),
                         (limits(self.schema, AT_DC), limits(self.schema, AT_HP_DELTA)))

    def test_the_table_reads_every_field_of_a_scene(self):
        self.assertEqual({field.name for field in dataclasses.fields(Draft)}, set(held(self.schema, "properties")))

    def test_a_schema_the_table_cannot_read_its_bounds_from_is_an_error(self):
        def broken(*path: str, value: object) -> object:
            schema = copy.deepcopy(self.schema)
            held(schema, *path[:-1])[path[-1]] = value
            return schema

        _, hardest = limits(self.schema, AT_DC)
        cases: tuple[tuple[object, str], ...] = (
            ([], "narrate.json must be an object"),
            (broken("required", value=["narration"]), "narrate.json requires"),
            (broken("required", value=None), "required must be an array"),
            (broken("properties", "mood", value={"type": "string"}), "narrate.json requires"),
            (broken(*AT_DC, value={"type": "integer"}), "dc.minimum must be an integer"),
            (broken(*AT_DC, "maximum", value=str(hardest)), "dc.maximum must be an integer"),
            (broken(*AT_DC, "minimum", value=hardest + 1), "dc has a minimum above"),
            (broken(*AT_HP_DELTA, value=None), "hp_delta must be an object"),
            (broken(*AT_HP_DELTA, "minimum", value=None), "hp_delta.minimum must be an integer"),
            (broken("properties", "effects", "items", value=None), "effects.items must be an object"))
        for schema, said in cases:
            with self.subTest(said=said), self.assertRaisesRegex(LogError, said):
                bounds_of(schema)

    def test_the_bounds_hold_every_ruleset_and_one_reaching_past_them_is_an_error(self):
        covered(RULESETS.values(), DC, HP_DELTA)
        for ruleset, message in (
            (dataclasses.replace(BASIC, dc=Range(DC.low - 1, DC.high)), "basic.dc 4..30 reaches past narrate.json's dc"),
            (dataclasses.replace(BASIC, scene_hp=Range(HP_DELTA.low - 1, 0)),
             "basic.scene_hp -11..0 reaches past narrate.json's hp_delta"),
        ):
            with self.subTest(message=message), self.assertRaisesRegex(LogError, message):
                covered((ruleset,), DC, HP_DELTA)

    def test_a_scene_goes_up_to_the_bounds_of_the_ruleset_and_no_further(self):
        with tempfile.TemporaryDirectory() as state:
            flow = Flow(Campaigns(Path(state)), Prompts("You are the game master."), lambda _request: True, lambda _lines: None)
            opened = flow.open("request-1", "두 도적", GOAL, Then.STOP, "ko", (Member("brin", "브린", False, SCORES),), 1.0)
            assert not isinstance(opened, Refused), opened
            flow.write(opened)
            assert flow.deliver(str(flow.listing()[0]["request_id"]),
                                {"status": "answered", "output": SCENE, "slot": "local.narrator"}, 2.0)
            declared = flow.declare("brin", "문을 찬다", "str", 3.0)
            assert not isinstance(declared, Refused), declared
            flow.write(declared)
            table = flow.table()
            assert table is not None
            for path, bounds in ((AT_DC, table.ruleset.dc), (AT_HP_DELTA, table.ruleset.scene_hp)):
                low, high = bounds.low, bounds.high
                for number, stands in ((low, True), (high, True), (low - 1, False), (high + 1, False)):
                    scene = {**SCENE, "dc": number} if path == AT_DC \
                        else {**SCENE, "effects": [{"seat": "brin", "hp_delta": number}]}
                    with self.subTest(field=path[-1], number=number):
                        self.assertEqual(isinstance(draft_of(scene, table), Draft), stands)


    def test_each_request_carries_the_schema_with_the_ranges_of_its_campaign_s_ruleset(self):
        """The host checks the answer against the request's schema as well as
        the file's, so a scene out of the campaign's ranges never reaches the
        table. Nothing else of the file changes."""
        narrow = dataclasses.replace(BASIC, name="narrow", dc=Range(8, 20), scene_hp=Range(-4, 0))
        schema = schema_of(narrow)
        self.assertEqual((limits(schema, AT_DC), limits(schema, AT_HP_DELTA)), ((8, 20), (-4, 0)))
        # Past the two ranges, the request's schema is the file's.
        cleared, base = json.loads(json.dumps(schema)), json.loads(json.dumps(BASE))
        for path in (AT_DC, AT_HP_DELTA):
            for value in (cleared, base):
                held(value, *path).update({"minimum": 0, "maximum": 0})
        self.assertEqual(cleared, base)
        # The file's schema is read once and stays as it is.
        self.assertEqual(BASE, json.loads(SCHEMA.read_text(encoding="utf-8")))
        with tempfile.TemporaryDirectory() as state:
            flow = Flow(Campaigns(Path(state)), Prompts("You are the game master."), lambda _request: True, lambda _lines: None)
            opened = flow.open("request-1", "두 도적", GOAL, Then.STOP, "ko", (), 1.0)
            assert not isinstance(opened, Refused), opened
            flow.write(opened)
            table = flow.table()
            assert table is not None
            self.assertEqual(flow.listing()[0]["schema"], schema_of(BASIC))
            self.assertEqual(request(dataclasses.replace(table, ruleset=narrow), "You are the game master.",
                                     lambda _request: True)["schema"], schema)


class Prompt(unittest.TestCase):
    def test_the_prompt_tells_the_model_the_rules_and_bounds_of_the_ruleset_and_names_every_field(self):
        prompt = prompt_of(template_of(SOURCE), BASIC)
        self.assertIn(f"from {BASIC.dc.low} to {BASIC.dc.high}.", prompt)
        self.assertIn(f"`hp_delta` ({BASIC.scene_hp.high} to\n  {BASIC.scene_hp.low})", prompt)
        for rule in BASIC.rules:
            self.assertIn(f"\n- {rule}\n", prompt)
        for field in SCENE_FIELDS:
            self.assertIn(f"\n- `{field}`: ", prompt)
        self.assertNotIn("{{", prompt)
        gentle = dataclasses.replace(BASIC, dc=Range(5, 15), rules=("A check that fails costs nothing.",))
        told = prompt_of(template_of(SOURCE), gentle)
        self.assertIn("from 5 to 15.", told)
        self.assertIn("\n- A check that fails costs nothing.\n", told)
        self.assertNotIn(BASIC.rules[1], told)

    def test_a_prompt_without_a_token_or_with_one_that_stands_for_nothing_is_an_error(self):
        for token in ("{{dc_min}}", "{{rules}}"):
            with self.subTest(token=token), self.assertRaisesRegex(LogError, f"names no {token}"):
                template_of(SOURCE.replace(token, ""))
        # A token hidden inside another is found too: taking the inner one out leaves the outer one whole.
        for left in ("{{seats}}", "{{dc_min", "dc_max}}", "{{dc_{{dc_min}}max}}"):
            with self.subTest(left=left), self.assertRaisesRegex(LogError, "a token that stands for nothing"):
                template_of(SOURCE + left)

    def test_a_token_in_a_rule_s_sentence_is_told_as_it_was_written(self):
        quoted = dataclasses.replace(BASIC, rules=("Never name {{dc_min}} aloud.",))
        self.assertIn("\n- Never name {{dc_min}} aloud.\n", prompt_of(template_of(SOURCE), quoted))


if __name__ == "__main__":
    unittest.main()
