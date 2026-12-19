"""The bounds of a narrator's answer (addons/trpg-table/narrate.py,
scenes.py): the schema the host checks the model's answer against holds
them, and the table and the prompt take them from there."""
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
from events import Option  # noqa: E402
from flow import Flow, Prompts, Refused  # noqa: E402
from narrate import OUTPUT, Draft, EpilogueDraft, draft_of, prompt_of, request, template_of  # noqa: E402
from scenes import BASE, BOUNDS, EPILOGUE, SCENE, SCHEMA, bounds_of, covered, schema_of  # noqa: E402
from records import LogError  # noqa: E402
from rules import Abilities, Member, Range  # noqa: E402
from rulesets import RULESETS  # noqa: E402
from strict import array, integer, obj  # noqa: E402
from table import Table  # noqa: E402
from trpg_table_scenes import DOOR, LOCK, written  # noqa: E402

SCORES = Abilities.of(dict(str=15, dex=12, con=14, int=10, wis=8, cha=13))
BASIC = RULESETS["basic"]
SOURCE = (PACKAGE / "prompts" / "narrate.md").read_text(encoding="utf-8")
# Where the file holds the two answers, and the numbers of a choice inside a scene.
SCENE_AT, EPILOGUE_AT = ("oneOf", "0"), ("oneOf", "1")
CHOICE_AT = (*SCENE_AT, "properties", "options", "items", "properties")
NUMBERS = ("dc", "gain", "hp_delta", "danger")


def held(value: object, *path: str) -> dict[str, object]:
    """The object [path] leads to in a JSON value. A number in the path
    indexes an array."""
    for name in path:
        value = array(value, name)[int(name)] if name.isdigit() else obj(value, name)[name]
    return obj(value, "/".join(path))


def limits(schema: object, path: tuple[str, ...]) -> tuple[int, int]:
    """The minimum and the maximum the schema holds at [path]."""
    number = held(schema, *path)
    return integer(number["minimum"], "minimum"), integer(number["maximum"], "maximum")


def ranges(ruleset_dc: Range, gain: Range, hp_delta: Range, danger: Range) -> tuple[tuple[int, int], ...]:
    return tuple((span.low, span.high) for span in (ruleset_dc, gain, hp_delta, danger))


def opened(state: Path) -> tuple[Flow, Table]:
    """A table of one Keeper at its first scene."""
    flow = Flow(Campaigns(state), Prompts("You are the game master.", "Draw the scene."), lambda _request: True, lambda _lines: None)
    outcome = flow.open("request-1", "두 도적", GOAL, Then.STOP, "ko", (Member("brin", "브린", False, SCORES),), 1.0)
    assert not isinstance(outcome, Refused), outcome
    flow.write(outcome)
    table = flow.table()
    assert table is not None
    return flow, table


class Bounds(unittest.TestCase):
    def setUp(self) -> None:
        self.schema: object = json.loads(SCHEMA.read_text(encoding="utf-8"))

    def test_the_bounds_are_those_of_the_file_the_host_checks_the_answer_against(self):
        manifest = tomllib.loads((PACKAGE / "lane.toml").read_text(encoding="utf-8"))
        self.assertEqual(manifest["world"]["exact_outputs"][OUTPUT],
                         {"schema": SCHEMA.relative_to(PACKAGE).as_posix(), "request_schema": True})
        self.assertEqual(bounds_of(self.schema), BOUNDS)
        self.assertEqual([held(self.schema, *at)["title"] for at in (SCENE_AT, EPILOGUE_AT)], [SCENE, EPILOGUE])
        self.assertEqual((BOUNDS.scene, BOUNDS.epilogue), (("narration", "situation", "options"),
                                                            ("narration", "epilogue")))
        options = held(self.schema, *SCENE_AT, "properties", "options")
        self.assertEqual((BOUNDS.options.low, BOUNDS.options.high), (options["minItems"], options["maxItems"]))
        self.assertEqual(ranges(BOUNDS.dc, BOUNDS.gain, BOUNDS.hp_delta, BOUNDS.danger),
                         tuple(limits(self.schema, (*CHOICE_AT, name)) for name in NUMBERS))

    def test_the_table_reads_every_field_of_an_answer_and_of_a_choice(self):
        for draft, at in ((Draft, SCENE_AT), (EpilogueDraft, EPILOGUE_AT)):
            with self.subTest(draft=draft.__name__):
                self.assertEqual({field.name for field in dataclasses.fields(draft)},
                                 set(held(self.schema, *at, "properties")))
        self.assertEqual({field.name for field in dataclasses.fields(Option)}, set(held(self.schema, *CHOICE_AT)))
        self.assertEqual(set(BOUNDS.option), set(held(self.schema, *CHOICE_AT)))

    def test_a_schema_the_table_cannot_read_its_bounds_from_is_an_error(self):
        def broken(*path: str, value: object) -> object:
            schema = copy.deepcopy(self.schema)
            parent = held(schema, *path[:-1])
            parent[path[-1]] = value
            return schema

        _, hardest = limits(self.schema, (*CHOICE_AT, "dc"))
        cases: tuple[tuple[object, str], ...] = (
            ([], "narrate.json must be an object"),
            (broken("oneOf", value=[held(self.schema, *SCENE_AT)]), r"narrate.json answers \['Scene'\]"),
            (broken(*SCENE_AT, "required", value=["narration"]), "narrate.json requires"),
            (broken(*EPILOGUE_AT, "properties", "mood", value={"type": "string"}), "narrate.json requires"),
            (broken(*CHOICE_AT, "mood", value={"type": "string"}), "of a choice that holds"),
            (broken(*CHOICE_AT, "dc", value={"type": "integer"}), "dc.minimum must be an integer"),
            (broken(*CHOICE_AT, "dc", "maximum", value=str(hardest)), "dc.maximum must be an integer"),
            (broken(*CHOICE_AT, "dc", "minimum", value=hardest + 1), "dc has a minimum above"),
            (broken(*CHOICE_AT, "gain", value=None), "gain must be an object"),
            (broken(*SCENE_AT, "properties", "options", "maxItems", value=1), "options has a minItems above"))
        for schema, said in cases:
            with self.subTest(said=said), self.assertRaisesRegex(LogError, said):
                bounds_of(schema)

    def test_the_bounds_hold_every_ruleset_and_one_reaching_past_them_is_an_error(self):
        covered(RULESETS.values(), BOUNDS)
        stakes = BASIC.option
        for ruleset, message in (
            (dataclasses.replace(BASIC, dc=Range(BOUNDS.dc.low - 1, BOUNDS.dc.high)),
             "basic.dc 4..30 reaches past narrate.json's 5..30"),
            (dataclasses.replace(BASIC, scene_hp=Range(BOUNDS.hp_delta.low - 1, 0)),
             "basic.scene_hp -11..0 reaches past narrate.json's -10..0"),
            (dataclasses.replace(BASIC, option=dataclasses.replace(stakes, gain=Range(1, BOUNDS.gain.high + 1))),
             "basic.option.gain 1..4 reaches past narrate.json's 1..3"),
            (dataclasses.replace(BASIC, option=dataclasses.replace(stakes, danger=Range(0, 2))),
             "basic.option.danger 0..2 reaches past narrate.json's 1..3"),
        ):
            with self.subTest(message=message), self.assertRaisesRegex(LogError, message):
                covered((ruleset,), BOUNDS)

    def test_a_choice_goes_up_to_the_bounds_of_the_ruleset_and_no_further(self):
        with tempfile.TemporaryDirectory() as state:
            _, table = opened(Path(state))
            spans = dict(zip(NUMBERS, (table.ruleset.dc, table.ruleset.option.gain, table.ruleset.scene_hp,
                                       table.ruleset.option.danger)))
            for name, span in spans.items():
                for number, stands in ((span.low, True), (span.high, True), (span.low - 1, False),
                                       (span.high + 1, False)):
                    scene = written(options=({**DOOR, name: number}, LOCK))
                    with self.subTest(field=name, number=number):
                        self.assertEqual(isinstance(draft_of(scene, table), Draft), stands)

    def test_each_request_carries_the_schema_of_the_answer_it_asks_with_its_ruleset_s_ranges(self):
        """The host checks the answer against the request's schema as well as
        the file's, so a scene out of the campaign's ranges, or one that rolls
        an ability the ruleset does not score, never reaches the table."""
        narrow = dataclasses.replace(BASIC, name="narrow", dc=Range(8, 20), scene_hp=Range(-4, 0))
        scene = schema_of(narrow, epilogue=False)
        choice = held(scene, "properties", "options", "items", "properties")
        self.assertEqual(tuple(limits(choice, (name,)) for name in NUMBERS),
                         ((8, 20), (BASIC.option.gain.low, BASIC.option.gain.high), (-4, 0),
                          (BASIC.option.danger.low, BASIC.option.danger.high)))
        self.assertEqual(held(choice, "ability")["enum"], [ability.id for ability in BASIC.abilities])
        # Past the ranges and the abilities, the request's schema is the file's scene.
        cleared, base = json.loads(json.dumps(scene)), json.loads(json.dumps(held(BASE, *SCENE_AT)))
        for value in (cleared, base):
            numbers = held(value, "properties", "options", "items", "properties")
            for name in NUMBERS:
                held(numbers, name).update({"minimum": 0, "maximum": 0})
            held(numbers, "ability").pop("enum", None)
        self.assertEqual(cleared, base)
        # Once the end is decided, the request asks for the file's epilogue as it is.
        self.assertEqual(schema_of(narrow, epilogue=True), held(BASE, *EPILOGUE_AT))
        # The file's schema is read once and stays as it is.
        self.assertEqual(BASE, json.loads(SCHEMA.read_text(encoding="utf-8")))
        with tempfile.TemporaryDirectory() as state:
            flow, table = opened(Path(state))
            self.assertEqual(flow.listing()[0]["schema"], schema_of(BASIC, epilogue=False))
            self.assertEqual(request(dataclasses.replace(table, ruleset=narrow), "You are the game master.",
                                     lambda _request: True)["schema"], scene)


class Prompt(unittest.TestCase):
    def test_the_prompt_tells_the_model_the_rules_and_bounds_of_the_ruleset_and_names_every_field(self):
        prompt = prompt_of(template_of(SOURCE), BASIC)
        stakes = BASIC.option
        for told in (f"`dc`: how hard it is, from {BASIC.dc.low} to {BASIC.dc.high}.",
                     f"from {stakes.gain.low} to {stakes.gain.high}.",
                     f"from {BASIC.scene_hp.high} to {BASIC.scene_hp.low}.",
                     f"from {stakes.danger.low} to {stakes.danger.high}.",
                     f"`options`: {BOUNDS.options.low} to {BOUNDS.options.high} choices"):
            self.assertIn(told, prompt)
        for rule in BASIC.rules:
            self.assertIn(f"\n- {rule}\n", prompt)
        for field in (*BOUNDS.scene, *BOUNDS.epilogue):
            self.assertIn(f"\n- `{field}`: ", prompt)
        for field in BOUNDS.option:
            self.assertIn(f"\n  - `{field}`: ", prompt)
        self.assertNotIn("{{", prompt)
        gentle = dataclasses.replace(BASIC, dc=Range(5, 15), rules=("A check that fails costs nothing.",))
        told = prompt_of(template_of(SOURCE), gentle)
        self.assertIn("from 5 to 15.", told)
        self.assertIn("\n- A check that fails costs nothing.\n", told)
        self.assertNotIn(BASIC.rules[1], told)

    def test_a_prompt_without_a_token_or_with_one_that_stands_for_nothing_is_an_error(self):
        for token in ("{{dc_min}}", "{{gain_max}}", "{{options_min}}", "{{rules}}"):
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
