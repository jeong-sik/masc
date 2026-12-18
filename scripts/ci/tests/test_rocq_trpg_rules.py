"""Compare the proved ruleset rules with the TRPG package's rules.py, line by
line, for every ruleset the package ships (RFC: a TRPG campaign picks a
ruleset and the game master draws each scene, section 4.3).

The laws in proofs/trpg_rules hold for the extracted functions. This test
builds them with the verifier's OCaml, asks them and rules.py the same
questions, and fails at the first answer that differs. The table is made
here on every run, so no stale table is ever kept. Without ocamlopt the
test fails and never skips: a skipped run would read as a comparison that
passed."""

from itertools import product
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[3]
SUITE = ROOT / "proofs/trpg_rules"
PACKAGE = ROOT / "addons/trpg-table"
# The flags the verifier compiles an extraction with (proofs/verify.sh).
FLAGS = ("-w", "+4+32+69", "-w", "+33+37", "-warn-error", "+a")
# The order kept_assumptions answers in, A1 to A6 of the RFC.
ASSUMPTIONS = 6
# What rulesets.py names when it refuses each ruleset that breaks one assumption.
REFUSED_FOR = {
    "short_table": "modifiers must hold exactly the scores",
    "falling_table": "modifiers must not fall",
    "unnamed_hp": "hp.ability must be one of the abilities",
    "low_floor": "hp.floor must be 1 at least",
    "healing_scene": "scene_hp must not reach above 0",
    "wide_deal": "deal deals",
}

sys.path[:0] = [str(PACKAGE), str(PACKAGE.parent)]
try:
    import records
    import rules
    import rulesets
finally:
    del sys.path[:2]


def numbers(ruleset):
    """The ruleset line the driver reads: each ability by its place."""
    ids = [ability.id for ability in ruleset.abilities]
    return ["R", len(ids), *range(len(ids)), ruleset.score.low, ruleset.score.high,
            ruleset.deal.count, ruleset.deal.sides, ruleset.deal.dropped,
            len(ruleset.modifiers), *ruleset.modifiers, ruleset.dice.count, ruleset.dice.sides,
            ruleset.hp.base, ids.index(ruleset.hp.ability), ruleset.hp.floor,
            ruleset.scene_hp.low, ruleset.scene_hp.high]


def line(*words):
    return " ".join(str(word) for word in words)


def maybe(value):
    return "none" if value is None else str(value)


def flag(value):
    return "true" if value else "false"


def score_maps(ruleset):
    """Scores for each ability: every score of one ability and one past each
    end, the others at the lowest; then one ability missing, and one more
    than the ruleset scores."""
    ids = [ability.id for ability in ruleset.abilities]
    low, high = ruleset.score.low, ruleset.score.high
    for place in range(len(ids)):
        for score in range(low - 1, high + 2):
            yield {i: (score if i == place else low) for i in range(len(ids))}
    for place in range(len(ids)):
        yield {i: low for i in range(len(ids)) if i != place}
    yield {**{i: low for i in range(len(ids))}, len(ids): low}


def python_scores(ruleset, scores):
    ids = [ability.id for ability in ruleset.abilities]
    return rules.Abilities.of({(ids[i] if i < len(ids) else "unscored"): s for i, s in scores.items()})


def score_words(scores):
    return [len(scores), *(word for pair in sorted(scores.items()) for word in pair)]


def questions(ruleset):
    """Every question and the answer rules.py gives it."""
    low, high = ruleset.score.low, ruleset.score.high
    for score in range(low - 1, high + 2):
        try:
            answer = rules.modifier(ruleset, score)
        except ValueError:
            answer = None
        yield line("M", score), line("M", score, maybe(answer))
    for scores in score_maps(ruleset):
        played = python_scores(ruleset, scores)
        seated = rules.abilities_problem(ruleset, played) is None
        words = score_words(scores)
        yield line("S", *words), line("S", *words, flag(seated))
        if seated:
            yield line("H", *words), line("H", *words, rules.max_hp(ruleset, played))
    sides = ruleset.dice.sides
    for dice in product(range(1, sides + 1), repeat=ruleset.dice.count):
        for score in range(low - 1, high + 2):
            for dc in range(ruleset.dc.low - 1, ruleset.dc.high + 2):
                words = ["C", len(dice), *dice, score, dc]
                try:
                    roll = rules.check(ruleset, dice, score, dc)
                except ValueError:
                    yield line(*words), line(*words, "none")
                    continue
                yield line(*words), line(*words, roll.total, flag(roll.success))
    for count in range(max(0, ruleset.dice.count - 1), ruleset.dice.count + 2):
        for dice in product(range(0, sides + 2), repeat=count):
            fits = rules.dice_problem(ruleset, rules.Check(dice, 0, 0)) is None
            yield line("F", count, *dice), line("F", count, *dice, flag(fits))
    deal = ruleset.deal
    for dice in product(range(1, deal.sides + 1), repeat=deal.count):
        yield line("K", deal.count, *dice), line("K", deal.count, *dice, rules.kept(deal, dice))
    most_of_all = max(ruleset.hp.floor, ruleset.hp.base + max(ruleset.modifiers))
    for most in range(1, most_of_all + 1):
        for hp in range(0, most + 1):
            for delta in range(ruleset.scene_hp.low - 1, ruleset.scene_hp.high + 2):
                seat = rules.Character("s", "S", False, rules.Abilities.of({}), hp, ())
                after = seat.affected(rules.Effect("s", delta, None), most).hp
                yield line("A", hp, delta, most), line("A", hp, delta, most, after)
    # rulesets.py read the ruleset, so it keeps every assumption.
    yield "L", line("L", *[flag(True)] * ASSUMPTIONS)


def played(ruleset):
    """[ruleset], and the same ruleset with its floor raised to the base and
    the middle modifier, so the floor decides the most hit points of the
    lower scores. The package's reader reads the second as it reads a file."""
    yield ruleset
    file = rulesets.ruleset_to_json(ruleset)
    file["hp"]["floor"] = ruleset.hp.base + ruleset.modifiers[len(ruleset.modifiers) // 2]
    yield rulesets.ruleset_of(f"{ruleset.name}-floor", file)


def ruleset_file(words):
    """The ruleset file that holds the numbers of one driver line."""
    count, rest = words[0], words[1:]
    ids, rest = rest[:count], rest[count:]
    low, high, deal_count, deal_sides, dropped, modifier_count, *rest = rest
    modifiers, rest = rest[:modifier_count], rest[modifier_count:]
    dice_count, dice_sides, hp_base, hp_ability, hp_floor, scene_low, scene_high = rest
    said = {"en": "A ruleset", "ko": "규칙"}
    return {
        "labels": {"title": said, "about": said},
        "abilities": [{"id": f"a{i}", "name": said, "short": said} for i in ids],
        "score": {"low": low, "high": high},
        "deal": {"count": deal_count, "sides": deal_sides, "dropped": dropped},
        "modifiers": {str(low + index): modifier for index, modifier in enumerate(modifiers)},
        "dice": {"count": dice_count, "sides": dice_sides},
        "hp": {"base": hp_base, "ability": f"a{hp_ability}", "floor": hp_floor},
        "dc": {"low": 1, "high": 20},
        "scene_hp": {"low": scene_low, "high": scene_high},
        "rules": ["A check meets its difficulty."],
    }


class TrpgRulesComparisonTest(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        compiler = shutil.which("ocamlopt")
        if compiler is None:
            raise RuntimeError("the comparison needs ocamlopt; run it through proofs/verify.sh --with-tests")
        temp = tempfile.TemporaryDirectory()
        cls.addClassCleanup(temp.cleanup)
        build = Path(temp.name)
        for name in ("trpg_rules_laws.mli", "trpg_rules_laws.ml", "table_driver.ml"):
            shutil.copyfile(SUITE / name, build / name)
        subprocess.run([compiler, *FLAGS, "trpg_rules_laws.mli", "trpg_rules_laws.ml", "table_driver.ml",
                        "-o", "driver"], cwd=build, check=True, capture_output=True)
        cls.driver = build / "driver"

    def ask(self, lines):
        result = subprocess.run([self.driver], input="\n".join(lines) + "\n", capture_output=True,
                                text=True, check=True)
        return result.stdout.splitlines()

    def test_every_shipped_ruleset_answers_as_the_proved_rules(self):
        self.assertTrue(rulesets.RULESETS)
        for ruleset in (variant for shipped in rulesets.RULESETS.values() for variant in played(shipped)):
            with self.subTest(ruleset=ruleset.name):
                asked, expected = zip(*questions(ruleset))
                answers = self.ask([line(*numbers(ruleset)), *asked])
                self.assertEqual(len(answers), len(expected))
                for got, want in zip(answers, expected):
                    self.assertEqual(got, want)

    def test_the_reader_refuses_each_ruleset_that_breaks_one_assumption(self):
        fixtures = {}
        for answer in self.ask(["B"]):
            _, name, *words = answer.split(" ")
            fixtures[name] = [int(word) for word in words]
        self.assertEqual(set(fixtures), {"sound", *REFUSED_FOR})
        sound = rulesets.ruleset_of("sound", ruleset_file(fixtures["sound"]))
        self.assertEqual(numbers(sound)[1:], fixtures["sound"])
        for name, reason in REFUSED_FOR.items():
            with self.subTest(ruleset=name), self.assertRaisesRegex(records.LogError, reason):
                rulesets.ruleset_of(name, ruleset_file(fixtures[name]))


if __name__ == "__main__":
    unittest.main()
