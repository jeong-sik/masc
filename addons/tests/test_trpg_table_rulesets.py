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
GOAL = "감옥에서 빠져나간다"
sys.path.insert(0, str(PACKAGE))
sys.path.insert(0, str(PACKAGE.parent))

from campaign_folders import Campaigns  # noqa: E402
from endings import Then  # noqa: E402
from flow import Flow, Prompts, Refused, dealt  # noqa: E402
from records import LogError  # noqa: E402
from rules import Abilities, Ability, Deal, Dice, HitPoints, Member, Said, character, max_hp, modifier  # noqa: E402
from rulesets import (DEFAULT, DEFAULT_NAME, FOLDER, INDEX, RULESETS, read, ruleset_of, ruleset_to_json,  # noqa: E402
                      rulesets_of)
import events as e  # noqa: E402
import exports  # noqa: E402
import schemas  # noqa: E402
import screen  # noqa: E402
from strict import obj, text  # noqa: E402
from table import Table  # noqa: E402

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
            (("dice", "count"), 0, "basic.dice rolls one die of 2 sides at least"),
            (("dice", "sides"), 1, "basic.dice rolls one die of 2 sides at least"),
            (("score",), {"low": 18, "high": 3}, "basic.score.low must not be above basic.score.high"),
            (("dc",), {"low": 30, "high": 5}, "basic.dc.low must not be above basic.dc.high"),
            (("scene_hp", "high"), 1, "basic.scene_hp must not reach above 0"),
            (("tracks", "goal"), 0, "basic.tracks.goal must be 1 at least: a campaign opens undecided"),
            (("tracks", "danger"), 0, "basic.tracks.danger must be 1 at least: a campaign opens undecided"),
            (("tracks", "idle"), 0, "basic.tracks.idle must be 1 at least: every round moves a track"),
            (("option", "gain", "low"), 0, "basic.option.gain.low must be 1 at least"),
            (("option", "danger", "low"), 0, "basic.option.danger.low must be 1 at least"),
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


class Written(unittest.TestCase):
    """The log holds a ruleset in the shape of its file, so a campaign reads
    back the rules it was opened with."""

    def test_every_ruleset_of_the_package_is_written_as_its_file_and_reads_back_the_same(self):
        for name, ruleset in RULESETS.items():
            with self.subTest(ruleset=name):
                written = json.loads(json.dumps(ruleset_to_json(ruleset)))
                self.assertEqual(written, json.loads((FOLDER / f"{name}.json").read_text(encoding="utf-8")))
                self.assertEqual(ruleset_of(name, written), ruleset)


def played() -> Table:
    """A table played by the basic ruleset: a party of one that declared once."""
    scores = Abilities.of(dict(str=15, dex=12, con=14, int=10, wis=8, cha=13))
    with tempfile.TemporaryDirectory() as state:
        flow = Flow(Campaigns(Path(state)), Prompts("You are the game master."), lambda _request: True)
        flow.write(flow.open("request-1", "두 도적", GOAL, Then.STOP, "ko", (Member("brin", "브린", False, scores),), 1.0))
        opening = {"narration": "감옥", "situation": "문", "dc": 12, "prompt": "무엇을", "effects": []}
        assert flow.deliver(str(flow.listing()[0]["request_id"]),
                            {"status": "answered", "output": opening, "slot": "local.narrator"}, 2.0)
        declared = flow.declare("brin", "문을 찬다", "str", 3.0)
        assert not isinstance(declared, Refused), declared
        flow.write(declared)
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

    def test_a_check_rolls_the_ruleset_s_dice(self):
        table = played()
        member = table.member("brin")
        assert member is not None
        flow = Flow(Campaigns(Path(tempfile.gettempdir()) / "unused"), Prompts(""), lambda _request: True)
        three = dataclasses.replace(self.OTHER, dice=Dice(3, 6))
        for seed in range(40):
            other = dataclasses.replace(table, ruleset=three, seed=seed)
            rng = random.Random(f"{seed}:{table.round_no}:brin")
            dice = tuple(rng.randrange(1, 7) for _ in range(3))
            roll = flow.roll(other, member, "str", 10)
            self.assertEqual((roll.dice, roll.total), (dice, sum(dice) + roll.modifier))
            # One die of the same seed lands where the first of the three does.
            self.assertEqual(flow.roll(dataclasses.replace(other, ruleset=self.OTHER), member, "str", 10).dice,
                             dice[:1])

    def test_a_campaign_opens_by_the_ruleset_it_names_and_by_no_other(self):
        with tempfile.TemporaryDirectory() as state:
            flow = Flow(Campaigns(Path(state)), Prompts(""), lambda _request: True)
            self.assertEqual(flow.open("request-1", "두 도적", GOAL, Then.STOP, "ko", (), 1.0, ruleset="garden"),
                             Refused(f"the ruleset is one of {', '.join(RULESETS)}, not garden"))
            self.assertFalse((Path(state) / "trpg-table" / "campaigns" / "1" / "log.jsonl").exists())
            opened = flow.open("request-1", "두 도적", GOAL, Then.STOP, "ko", (), 1.0, ruleset=DEFAULT_NAME)
            assert not isinstance(opened, Refused), opened
            first = opened[0]
            assert isinstance(first, e.CampaignOpened)
            self.assertEqual(first.ruleset, DEFAULT)
        # The tool and the operator's action offer the package's rulesets, and name the default.
        tool = next(tool for tool in exports.TOOLS if tool["name"] == exports.OPEN)
        by_tool, by_action = (obj(schema["properties"], "properties")["ruleset"]
                              for schema in (obj(tool["inputSchema"], "inputSchema"), schemas.ACTIONS[schemas.Action.OPEN]))
        self.assertEqual(by_tool, by_action)
        offered = obj(by_tool, "ruleset")
        self.assertEqual(offered["enum"], list(RULESETS))
        self.assertIn(DEFAULT_NAME, text(offered["description"], "description"))

    def test_a_restarted_table_plays_by_the_ruleset_its_log_holds_and_shows_each_die(self):
        """A campaign opened by two six-sided dice, in rules the package does
        not have: a worker started on its log rolls two dice and draws both."""
        gone = dataclasses.replace(self.OTHER, name="gone", dice=Dice(2, 6))
        scores = Abilities.of(dict(str=15, dex=12, con=14, int=10, wis=8, cha=13))
        with tempfile.TemporaryDirectory() as state:
            Campaigns(Path(state)).log(1).append([e.CampaignOpened("c-1", "두 도적", GOAL, Then.STOP, "ko", 7, gone, "dungeon",
                                                      (character(gone, "brin", "브린", False, scores),), 1.0),
                                     e.NarrationRequested("narrate-c-1-1-1", 1, 1.0)])
            flow = Flow(Campaigns(Path(state)), Prompts("You are the game master."), lambda _request: True)
            opening: dict[str, object] = {"narration": "감옥", "situation": "문", "dc": 12, "prompt": "무엇을",
                                          "effects": []}
            assert flow.deliver(str(flow.listing()[0]["request_id"]),
                                {"status": "answered", "output": opening, "slot": "local.narrator"}, 2.0)
            lines = flow.declare("brin", "문을 찬다", "str", 3.0)
            assert not isinstance(lines, Refused), lines
            flow.write(lines)
            table = flow.table()
        assert table is not None
        declared = lines[0]
        assert isinstance(declared, e.Declared) and declared.roll is not None, declared
        roll = declared.roll
        rng = random.Random("7:1:brin")
        self.assertEqual(roll.dice, (rng.randrange(1, 7), rng.randrange(1, 7)))
        self.assertEqual(table.ruleset, gone)
        first, second = roll.dice
        told = f"2d6 {first}+{second} {roll.modifier:+d} = {roll.total}"
        # Each die is drawn on its own, and the check is told once, under its last die.
        shown = screen.dice(table)
        self.assertEqual([(d["sides"], d["value"], d["index"]) for d in shown], [(6, first, 0), (6, second, 1)])
        self.assertEqual([d["told"] for d in shown], [[], [
            {"text": told, "ink": None},
            {"text": f"난이도 12 {'성공' if roll.success else '실패'}", "ink": "green" if roll.success else "red"}]])
        self.assertTrue(any(str(line["text"]).startswith(f"        2d6 {first}+{second} ") for line in screen.lines(table)))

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
        # The title names the ruleset, and a long title wraps within the screen.
        long = dataclasses.replace(self.OTHER, title=Said("Rules " * 20, "규칙 " * 30))
        shown = screen.lines(dataclasses.replace(table, ruleset=long))
        self.assertTrue(all(screen.width(str(line["text"])) <= screen.WIDTH for line in shown))
        self.assertTrue(str(shown[0]["text"]).startswith("TRPG  ·  규칙 규칙"))
        self.assertTrue(str(shown[1]["text"]).startswith("규칙"))


if __name__ == "__main__":
    unittest.main()
