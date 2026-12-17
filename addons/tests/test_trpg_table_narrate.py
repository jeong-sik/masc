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
sys.path.insert(0, str(PACKAGE))
sys.path.insert(0, str(PACKAGE.parent))

from flow import Flow, Prompts, Refused  # noqa: E402
from narrate import DC, HP_DELTA, OUTPUT, SCENE_FIELDS, SCHEMA, Draft, bounds_of, draft_of, prompt_of  # noqa: E402
from records import LogError  # noqa: E402
from rules import Ability, Abilities, Member  # noqa: E402
from strict import integer, obj  # noqa: E402
from table import Log  # noqa: E402

SCORES = Abilities(str=15, dex=12, con=14, int=10, wis=8, cha=13)
SCENE: dict[str, object] = {"narration": "지하 감옥", "situation": "잠긴 문", "dc": 12, "prompt": "무엇을 합니까",
                            "effects": [], "ended": False}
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
                         {OUTPUT: {"schema": SCHEMA.relative_to(PACKAGE).as_posix()}})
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

    def test_a_scene_goes_up_to_the_bounds_and_no_further(self):
        with tempfile.TemporaryDirectory() as state:
            flow = Flow(Log(Path(state)), Prompts("You are the game master."), lambda _request: True)
            opened = flow.open("request-1", "두 도적", "ko", (Member("brin", "브린", False, SCORES),), 1.0)
            assert not isinstance(opened, Refused), opened
            flow.log.append(list(opened))
            assert flow.deliver(str(flow.listing()[0]["request_id"]),
                                {"status": "answered", "output": SCENE, "slot": "local.narrator"}, 2.0)
            declared = flow.declare("brin", "문을 찬다", Ability.STR, 3.0)
            assert not isinstance(declared, Refused), declared
            flow.log.append(list(declared))
            table = flow.table()
            assert table is not None
            for path in (AT_DC, AT_HP_DELTA):
                low, high = limits(self.schema, path)
                for number, stands in ((low, True), (high, True), (low - 1, False), (high + 1, False)):
                    scene = {**SCENE, "dc": number} if path == AT_DC \
                        else {**SCENE, "effects": [{"seat": "brin", "hp_delta": number}]}
                    with self.subTest(field=path[-1], number=number):
                        self.assertEqual(isinstance(draft_of(scene, table), Draft), stands)


class Prompt(unittest.TestCase):
    def test_the_prompt_tells_the_model_the_bounds_and_names_every_field(self):
        prompt = prompt_of(SOURCE)
        self.assertIn(f"from {DC.low} to {DC.high}.", prompt)
        self.assertIn(f"`hp_delta` ({HP_DELTA.high} to\n  {HP_DELTA.low})", prompt)
        for field in SCENE_FIELDS:
            self.assertIn(f"\n- `{field}`: ", prompt)

    def test_a_prompt_without_a_token_or_with_one_that_stands_for_nothing_is_an_error(self):
        with self.assertRaisesRegex(LogError, "names no {{dc_min}}"):
            prompt_of(SOURCE.replace("{{dc_min}}", str(DC.low)))
        for left in ("{{seats}}", "{{dc_min", "dc_max}}"):
            with self.subTest(left=left), self.assertRaisesRegex(LogError, "a token that stands for nothing"):
                prompt_of(SOURCE + left)


if __name__ == "__main__":
    unittest.main()
