"""The rules of the trpg-table package: abilities, a check, and what a scene
does to a character (addons/trpg-table/rules.py), under the basic ruleset."""
from __future__ import annotations

from pathlib import Path
import sys
import unittest

PACKAGE = Path(__file__).resolve().parents[1] / "trpg-table"
sys.path.insert(0, str(PACKAGE))
sys.path.insert(0, str(PACKAGE.parent))

from rules import (Abilities, Effect, Range, abilities_problem, character, check, effects_problem,  # noqa: E402
                   max_hp, modifier)
from rulesets import RULESETS  # noqa: E402

BASIC = RULESETS["basic"]
SCORES = Abilities.of(dict(str=15, dex=12, con=14, int=10, wis=8, cha=13))
LOSS = Range(-10, 0)


class Rules(unittest.TestCase):
    def test_modifier_follows_the_ability_score(self):
        self.assertEqual([modifier(BASIC, score) for score in (3, 7, 8, 9, 10, 11, 12, 13, 14, 18)],
                         [-4, -2, -1, -1, 0, 0, 1, 1, 2, 4])
        # A score outside the range has no modifier: the table would read one from the other end.
        for score in (2, 19):
            with self.subTest(score=score), self.assertRaisesRegex(ValueError, f"{score} is outside basic's scores"):
                modifier(BASIC, score)

    def test_hit_points_follow_constitution(self):
        self.assertEqual(max_hp(BASIC, SCORES), 12)
        self.assertEqual(max_hp(BASIC, Abilities.of(dict(str=3, dex=3, con=3, int=3, wis=3, cha=3))), 6)
        self.assertEqual(max_hp(BASIC, Abilities.of(dict(str=3, dex=3, con=18, int=3, wis=3, cha=3))), 14)

    def test_a_check_succeeds_at_or_above_its_difficulty(self):
        self.assertTrue(check(BASIC, (10,), 14, 12).success)
        self.assertEqual((check(BASIC, (10,), 14, 12).modifier, check(BASIC, (10,), 14, 12).total), (2, 12))
        self.assertFalse(check(BASIC, (9,), 14, 12).success)
        # Every die counts towards the total.
        self.assertEqual(check(BASIC, (3, 4, 2), 14, 12).total, 11)

    def test_an_effect_costs_hit_points_and_gives_an_item(self):
        brin = character(BASIC, "brin", "Brin", False, SCORES)
        most = max_hp(BASIC, SCORES)
        hurt = brin.affected(Effect("brin", -4, "rope"), most)
        self.assertEqual((hurt.hp, hurt.items, brin.hp), (8, ("rope",), 12))
        self.assertFalse(brin.affected(Effect("brin", 0, None), most).down)
        downed = brin.affected(Effect("brin", -40, None), most)
        self.assertEqual((downed.hp, downed.down), (0, True))
        self.assertEqual(brin.affected(Effect("brin", 3, None), most).hp, 12)

    def test_every_ability_has_its_score_and_its_json_name(self):
        self.assertEqual([SCORES.score(ability.id) for ability in BASIC.abilities], [15, 12, 14, 10, 8, 13])
        self.assertEqual(SCORES.to_json(), {"str": 15, "dex": 12, "con": 14, "int": 10, "wis": 8, "cha": 13})

    def test_scores_the_ruleset_cannot_play_are_named(self):
        self.assertIsNone(abilities_problem(BASIC, SCORES))
        low = Abilities.of(dict(str=2, dex=12, con=14, int=10, wis=8, cha=13))
        self.assertEqual(abilities_problem(BASIC, low), "str is outside basic's scores 3..18")
        short = Abilities.of(dict(str=15, dex=12, con=14, int=10, wis=8))
        self.assertEqual(abilities_problem(BASIC, short),
                         "the scores name con, dex, int, str, wis; basic scores str, dex, con, int, wis, cha")
        other = Abilities.of(dict(str=15, dex=12, con=14, int=10, wis=8, luck=13))
        self.assertEqual(abilities_problem(BASIC, other),
                         "the scores name con, dex, int, luck, str, wis; basic scores str, dex, con, int, wis, cha")

    def test_effects_that_cannot_be_applied_say_why(self):
        at_the_table = (character(BASIC, "brin", "Brin", False, SCORES),
                        character(BASIC, "kiri", "Kiri", False, SCORES))
        self.assertIsNone(effects_problem((Effect("brin", -2, "rope"), Effect("kiri", 0, None)), at_the_table, LOSS,
                                          opening=False))
        self.assertEqual(effects_problem((Effect("no-one", -2, None),), at_the_table, LOSS, opening=False),
                         "effect names no-one, which is not at the table")
        self.assertEqual(effects_problem((Effect("brin", -1, None), Effect("brin", -1, None)), at_the_table, LOSS,
                                         opening=False), "two effects name brin")
        self.assertEqual(effects_problem((Effect("brin", -11, None),), at_the_table, LOSS, opening=False),
                         "brin loses -11, outside -10..0")
        self.assertEqual(effects_problem((Effect("brin", 0, "  "),), at_the_table, LOSS, opening=False),
                         "brin gains a blank item")
        self.assertEqual(effects_problem((Effect("brin", -1, None),), at_the_table, LOSS, opening=True),
                         "an opening scene has no effects: nobody has acted yet")
        self.assertIsNone(effects_problem((), at_the_table, LOSS, opening=True))


if __name__ == "__main__":
    unittest.main()
