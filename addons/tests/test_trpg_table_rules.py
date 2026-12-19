"""The rules of the trpg-table package: abilities, hit points and a check
(addons/trpg-table/rules.py), under the basic ruleset. What a round of
choices does to a character is rounds.py's, compared with Rocq."""
from __future__ import annotations

from pathlib import Path
import sys
import unittest

PACKAGE = Path(__file__).resolve().parents[1] / "trpg-table"
sys.path.insert(0, str(PACKAGE))
sys.path.insert(0, str(PACKAGE.parent))

from rules import Abilities, abilities_problem, check, max_hp, modifier  # noqa: E402
from rulesets import RULESETS  # noqa: E402

BASIC = RULESETS["basic"]
SCORES = Abilities.of(dict(str=15, dex=12, con=14, int=10, wis=8, cha=13))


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



if __name__ == "__main__":
    unittest.main()
