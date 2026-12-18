"""The rulesets of the trpg-table package: each file under rulesets/ is read
whole as the worker starts, and a file that is not a ruleset is refused with
the field it gets wrong (addons/trpg-table/rulesets.py)."""
from __future__ import annotations

import copy
import dataclasses
import json
from pathlib import Path
import random
import sys
import tempfile
import unittest

PACKAGE = Path(__file__).resolve().parents[1] / "trpg-table"
sys.path.insert(0, str(PACKAGE))
sys.path.insert(0, str(PACKAGE.parent))

from flow import Flow, Prompts, Refused, dealt  # noqa: E402
from records import LogError  # noqa: E402
from rules import Abilities, Ability, Deal, Dice, HitPoints, Member, Said, max_hp, modifier  # noqa: E402
from rulesets import DEFAULT, DEFAULT_NAME, FOLDER, INDEX, RULESETS, read, ruleset_of, rulesets_of  # noqa: E402
import screen  # noqa: E402
from table import Log, Table  # noqa: E402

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
            (("rules",), [], "basic.rules must be one sentence at least"),
            (("rules",), ["  "], r"basic.rules\[0\] must not be blank"),
            (("abilities", 0, "id"), " ", r"basic.abilities\[0\].id must not be blank"),
            (("labels", "about", "en"), "\t", "basic.labels.about.en must not be blank"),
            (("modifiers", "-0"), 0, "basic.modifiers keys must be whole numbers, not '-0'"),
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
            for written, message in (
                (b'{"labels": ', "broken.json is not JSON in UTF-8 with each key once: Expecting value"),
                (b"\xff\xfe", "broken.json is not JSON in UTF-8 with each key once: 'utf-8' codec"),
                (json.dumps(BASIC)[:-1].encode("utf-8") + b', "dc": {"low": 6, "high": 7}}',
                 "broken.json is not JSON in UTF-8 with each key once: a key is named twice among labels, "),
            ):
                with self.subTest(written=written[:20]):
                    (folder / "broken.json").write_bytes(written)
                    with self.assertRaisesRegex(LogError, message):
                        read(folder)
            (folder / "broken.json").unlink()
            (folder / INDEX).write_text('{"default": "basic", "default": "gentle"}', encoding="utf-8")
            with self.assertRaisesRegex(LogError, "index.json is not JSON in UTF-8 with each key once"):
                read(folder)


def played() -> Table:
    """A table played by the basic ruleset: a party of one that declared once."""
    scores = Abilities.of(dict(str=15, dex=12, con=14, int=10, wis=8, cha=13))
    with tempfile.TemporaryDirectory() as state:
        flow = Flow(Log(Path(state)), Prompts("You are the game master."), lambda _request: True)
        flow.log.append(list(flow.open("request-1", "두 도적", "ko", (Member("brin", "브린", False, scores),), 1.0)))
        opening = {"narration": "감옥", "situation": "문", "dc": 12, "prompt": "무엇을", "effects": [], "ended": False}
        assert flow.deliver(str(flow.listing()[0]["request_id"]),
                            {"status": "answered", "output": opening, "slot": "local.narrator"}, 2.0)
        declared = flow.declare("brin", "문을 찬다", "str", 3.0)
        assert not isinstance(declared, Refused), declared
        flow.log.append(list(declared))
        table = flow.table()
        assert table is not None
        return table


class ByTheRuleset(unittest.TestCase):
    """Each rule is read from the table's ruleset: a ruleset with other numbers
    deals, rolls, heals and shows by those numbers, not by basic's."""

    OTHER = dataclasses.replace(
        RULESETS["basic"], name="other", deal=Deal(3, 6, 0), dice=Dice(1, 6), hp=HitPoints(20, "dex", 5),
        abilities=tuple(dataclasses.replace(ability, short=Said(ability.id.upper() + "!", ability.id + "!"))
                        for ability in RULESETS["basic"].abilities))

    def test_a_seat_is_dealt_the_ruleset_s_dice_for_each_of_its_abilities(self):
        two = dataclasses.replace(self.OTHER, abilities=(
            Ability("might", Said("Might", "완력"), Said("MIG", "완")), Ability("wits", Said("Wits", "꾀"), Said("WIT", "꾀"))),
            hp=HitPoints(20, "wits", 5))
        scores = dealt(two, 7, "brin")
        self.assertEqual(list(scores.to_json()), ["might", "wits"])
        for ability in ("might", "wits"):
            rng = random.Random(f"7:scores:brin:{ability}")
            self.assertEqual(scores.score(ability), sum(rng.randrange(1, 7) for _ in range(3)))

    def test_a_check_rolls_the_ruleset_s_die(self):
        table = played()
        member = table.member("brin")
        assert member is not None
        flow = Flow(Log(Path(tempfile.gettempdir()) / "unused"), Prompts(""), lambda _request: True)
        for seed in range(40):
            other = dataclasses.replace(table, ruleset=self.OTHER, seed=seed)
            die = random.Random(f"{seed}:{table.round_no}:brin").randrange(1, 7)
            self.assertEqual(flow.roll(other, member, "str", 10).die, die)

    def test_hit_points_and_the_screen_follow_the_ruleset(self):
        table = played()
        member = table.member("brin")
        assert member is not None
        other = dataclasses.replace(table, ruleset=self.OTHER)
        self.assertEqual(other.max_hp_of(member), max(5, 20 + modifier(self.OTHER, 12)))
        self.assertEqual(table.max_hp_of(member), 12)
        (die,) = screen.dice(other)
        self.assertEqual(die["sides"], 6)
        self.assertTrue(str(die["told"][0]["text"]).startswith("d6 "))
        party = next(str(line["text"]) for line in screen.lines(other) if "브린" in str(line["text"]))
        self.assertIn("HP ", party)
        self.assertIn("str!15 dex!12 con!14 int!10 wis!8 cha!13", party)
        self.assertIn(f"/{other.max_hp_of(member)}", party)


if __name__ == "__main__":
    unittest.main()
