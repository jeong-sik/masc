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
from rules import (Abilities, Ability, Deal, Dice, HitPoints, Member, Range, Said, Stakes, Tracks,  # noqa: E402
                   character, max_hp, modifier)
from rulesets import (DEFAULT, DEFAULT_NAME, FOLDER, INDEX, RULESETS, Difficulty, apply_design,  # noqa: E402
                      design_problem, difficulty_of, read, ruleset_of, ruleset_to_json, rulesets_of)
import events as e  # noqa: E402
import exports  # noqa: E402
import schemas  # noqa: E402
import screen  # noqa: E402
from strict import obj, text  # noqa: E402
from table import Table  # noqa: E402
from trpg_table_scenes import written  # noqa: E402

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

    def test_a_modifier_range_requires_each_decimal_key_before_it_can_be_played(self):
        sparse = changed(("score", "high"), 8192)
        wrong = changed(("modifiers", "10"), ...)
        wrong["modifiers"]["9" * 5000] = 1
        for malformed in (sparse, wrong):
            with self.assertRaisesRegex(LogError, "basic.modifiers must hold exactly the scores"):
                ruleset_of("basic", malformed)
        # The object order on disk does not determine a modifier's score.
        reversed_keys = dict(reversed(BASIC["modifiers"].items()))
        self.assertEqual(ruleset_of("basic", changed(("modifiers",), reversed_keys)), RULESETS["basic"])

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
            (("points", "goal"), -1, "basic.points.goal must be 0 at least"),
            (("points", "survivor"), ..., r"basic.points fields must be exactly \['goal', 'success', 'survivor'\]"),
            (("points", "success"), 1.5, "basic.points.success must be an integer"),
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


class Designs(unittest.TestCase):
    """A scenario designer narrows a ruleset for one campaign (RFC: the TRPG
    game master agrees each campaign with a scenario designer, §3.2)."""

    @staticmethod
    def difficulty(**changes: object) -> dict[str, object]:
        """basic's own values as a difficulty, with [changes] in place."""
        return {"tracks": dict(BASIC["tracks"]), "dc": dict(BASIC["dc"]),
                "option": copy.deepcopy(BASIC["option"]), "scene_hp": dict(BASIC["scene_hp"]), **changes}

    def test_a_difficulty_is_read_by_the_readers_of_the_same_fields_of_a_ruleset(self):
        example = {"tracks": {"goal": 4, "danger": 6, "idle": 1}, "dc": {"low": 10, "high": 15},
                   "option": {"gain": {"low": 1, "high": 1}, "danger": {"low": 1, "high": 2}},
                   "scene_hp": {"low": -6, "high": 0}}
        self.assertEqual(difficulty_of(example, "design"),
                         Difficulty(Tracks(4, 6, 1), Range(10, 15), Stakes(Range(1, 1), Range(1, 2)), Range(-6, 0)))
        for value, message in (
            ({k: v for k, v in example.items() if k != "dc"}, r"design fields must be exactly \['dc', 'option'"),
            ({**example, "points": {}}, r"design fields must be exactly \['dc', 'option'"),
            ({**example, "dc": {"low": 15, "high": 10}}, "design.dc.low must not be above design.dc.high"),
            ({**example, "tracks": {"goal": 0, "danger": 6, "idle": 1}}, "design.tracks.goal must be 1 at least"),
            ({**example, "tracks": {"goal": 4, "danger": 6, "idle": 0}}, "design.tracks.idle must be 1 at least"),
            ({**example, "option": {"gain": {"low": 0, "high": 1}, "danger": {"low": 1, "high": 2}}},
             "design.option.gain.low must be 1 at least"),
            ([], "design must be an object"),
        ):
            with self.subTest(message=message), self.assertRaisesRegex(LogError, message):
                difficulty_of(value, "design")

    def test_a_difficulty_is_taken_only_within_the_ruleset_and_the_refusal_names_the_field(self):
        self.assertIsNone(design_problem(difficulty_of(self.difficulty(), "design"), DEFAULT, "design"))
        for changes, message in (
            ({"tracks": {"goal": 11, "danger": 10, "idle": 1}}, "design.tracks.goal 11 is longer than basic's 10"),
            ({"tracks": {"goal": 6, "danger": 6, "idle": 2}}, "design.tracks.idle 2 is longer than basic's 1"),
            ({"dc": {"low": 4, "high": 20}}, "design.dc 4..20 reaches past basic's 5..30"),
            ({"dc": {"low": 5, "high": 31}}, "design.dc 5..31 reaches past basic's 5..30"),
            ({"option": {"gain": {"low": 1, "high": 3}, "danger": {"low": 1, "high": 2}}},
             "design.option.gain 1..3 reaches past basic's 1..2"),
            ({"option": {"gain": {"low": 1, "high": 2}, "danger": {"low": 2, "high": 3}}},
             "design.option.danger 2..3 reaches past basic's 1..2"),
            ({"scene_hp": {"low": -11, "high": 0}}, "design.scene_hp -11..0 reaches past basic's -10..0"),
        ):
            with self.subTest(message=message):
                self.assertEqual(design_problem(difficulty_of(self.difficulty(**changes), "design"), DEFAULT,
                                                "design"), message)

    def test_a_difficulty_made_without_the_reader_is_checked_whole(self):
        """design_problem alone is the proof's design_within: a track under
        one step or a range upside down is refused however the difficulty
        was made."""
        own = difficulty_of(self.difficulty(), "design")
        for difficulty, message in (
            (dataclasses.replace(own, tracks=Tracks(0, 6, 1)), "design.tracks.goal must be 1 at least"),
            (dataclasses.replace(own, tracks=Tracks(6, 6, 0)), "design.tracks.idle must be 1 at least"),
            (dataclasses.replace(own, scene_hp=Range(-1, -3)), "design.scene_hp.low must not be above design.scene_hp.high"),
            (dataclasses.replace(own, option=Stakes(Range(2, 1), own.option.danger)),
             "design.option.gain.low must not be above design.option.gain.high"),
        ):
            with self.subTest(message=message):
                self.assertEqual(design_problem(difficulty, DEFAULT, "design"), message)

    def test_a_narrowed_ruleset_changes_the_difficulty_only_and_reads_back_the_same(self):
        narrow = difficulty_of(self.difficulty(tracks={"goal": 3, "danger": 4, "idle": 1}, dc={"low": 8, "high": 12},
                                               scene_hp={"low": -3, "high": -1}), "design")
        narrowed = apply_design(narrow, DEFAULT)
        self.assertEqual((narrowed.tracks, narrowed.dc, narrowed.option, narrowed.scene_hp),
                         (narrow.tracks, narrow.dc, narrow.option, narrow.scene_hp))
        self.assertEqual(dataclasses.replace(narrowed, tracks=DEFAULT.tracks, dc=DEFAULT.dc, option=DEFAULT.option,
                                             scene_hp=DEFAULT.scene_hp), DEFAULT)
        # The reader takes it as it takes a file: a narrowed ruleset is a ruleset.
        self.assertEqual(ruleset_of(DEFAULT.name, ruleset_to_json(narrowed)), narrowed)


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
        flow = Flow(Campaigns(Path(state)), Prompts("You are the game master.", "Draw the scene."), lambda _request: True, lambda _lines: None)
        flow.write(flow.open("request-1", "두 도적", GOAL, Then.STOP, "ko", (Member("brin", "브린", False, scores),), 1.0))
        opening = written()
        assert flow.deliver(str(flow.listing()[0]["request_id"]),
                            {"status": "answered", "output": opening, "slot": "local.narrator"}, 2.0)
        declared = flow.declare("brin", 1, "문을 찬다", 3.0)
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
        flow = Flow(Campaigns(Path(tempfile.gettempdir()) / "unused"), Prompts("", ""), lambda _request: True, lambda _lines: None)
        three = dataclasses.replace(self.OTHER, dice=Dice(3, 6))
        for seed in range(40):
            other = dataclasses.replace(table, ruleset=three, seed=seed)
            rng = random.Random(f"{seed}:{table.round_no}:brin")
            dice = tuple(rng.randrange(1, 7) for _ in range(3))
            roll = flow.roll(other, member, 1)
            self.assertEqual((roll.dice, roll.total), (dice, sum(dice) + roll.modifier))
            # One die of the same seed lands where the first of the three does.
            self.assertEqual(flow.roll(dataclasses.replace(other, ruleset=self.OTHER), member, 1).dice,
                             dice[:1])

    def test_a_campaign_opens_by_the_ruleset_it_names_and_by_no_other(self):
        with tempfile.TemporaryDirectory() as state:
            flow = Flow(Campaigns(Path(state)), Prompts("", ""), lambda _request: True, lambda _lines: None)
            self.assertEqual(flow.open("request-1", "두 도적", GOAL, Then.STOP, "ko", (), 1.0, ruleset="garden"),
                             Refused(f"the ruleset is one of {', '.join(RULESETS)}, not garden"))
            self.assertFalse((Path(state) / "trpg-table" / "campaigns" / "1" / "log.jsonl").exists())
            opened = flow.open("request-1", "두 도적", GOAL, Then.STOP, "ko", (), 1.0, ruleset=DEFAULT_NAME)
            assert not isinstance(opened, Refused), opened
            first = opened[0]
            assert isinstance(first, e.CampaignOpened)
            self.assertEqual(first.ruleset, DEFAULT)
        # The tool and the operator's action offer the package's rulesets.
        tool = next(tool for tool in exports.TOOLS if tool["name"] == exports.OPEN)
        by_tool, by_action = (obj(schema["properties"], "properties")["ruleset"]
                              for schema in (obj(tool["inputSchema"], "inputSchema"), schemas.ACTIONS[schemas.Action.OPEN]))
        offered = obj(by_tool, "ruleset")
        self.assertEqual([choice["const"] for choice in obj(by_action, "ruleset")["oneOf"]], list(RULESETS))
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
            flow = Flow(Campaigns(Path(state)), Prompts("You are the game master.", "Draw the scene."), lambda _request: True, lambda _lines: None)
            opening = written()
            assert flow.deliver(str(flow.listing()[0]["request_id"]),
                                {"status": "answered", "output": opening, "slot": "local.narrator"}, 2.0)
            lines = flow.declare("brin", 1, "문을 찬다", 3.0)
            assert not isinstance(lines, Refused), lines
            flow.write(lines)
            table = flow.table()
        assert table is not None
        declared = lines[0]
        assert isinstance(declared, e.Declared) and isinstance(declared.taken, e.Chose), declared
        roll = declared.taken.roll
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
