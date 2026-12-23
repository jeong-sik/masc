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
LAWS = ROOT / "lib/trpg_rules_laws"
PACKAGE = ROOT / "addons/trpg-table"
# The flags the verifier compiles an extraction with (proofs/verify.sh).
FLAGS = ("-w", "+4+32+69", "-w", "+33+37", "-warn-error", "+a")
# The order kept_assumptions answers in: A1 to A6 of the ruleset RFC, then A7
# to A9 of the choices RFC (a TRPG scene offers choices, section 8).
ASSUMPTIONS = 9
# A ruleset whose scores run from 0 to twice a lone die: a deal near it that
# drops every die deals 0, and one that drops -1 deals 2 to 4, both inside the
# scores. Only the reader's `dropped` check refuses them, where near sound and
# the shipped rulesets the reach check refuses them as well. Its numbers are
# the driver line: abilities, scores 0..4, a deal of 1d2 dropping none, five
# modifiers, a check of 1d4, hit points 2 + the modifier at least 1, scenes
# -2..0, tracks of 2 and 2 with an idle step of 1, and choices that gain 1..2
# and risk 1..2.
LONE_DIE = [1, 0, 0, 4, 1, 2, 0, 5, -1, 0, 0, 1, 1, 1, 4, 2, 0, 1, -2, 0, 2, 2, 1, 1, 2, 1, 2]
# What rulesets.py names when it refuses each ruleset that breaks one assumption.
REFUSED_FOR = {
    "short_table": "modifiers must hold exactly the scores",
    "falling_table": "modifiers must not fall",
    "unnamed_hp": "hp.ability must be one of the abilities",
    "low_floor": "hp.floor must be 1 at least",
    "healing_scene": "scene_hp must not reach above 0",
    "wide_deal": "deal deals",
    "free_gain": "option.gain.low must be 1 at least",
    "free_danger": "option.danger.low must be 1 at least",
    "idle_free": "tracks.idle must be 1 at least",
    "goalless": "tracks.goal must be 1 at least",
    "dangerless": "tracks.danger must be 1 at least",
}

sys.path[:0] = [str(PACKAGE), str(PACKAGE.parent)]
try:
    import endings
    import records
    import rounds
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
            ruleset.scene_hp.low, ruleset.scene_hp.high,
            ruleset.tracks.goal, ruleset.tracks.danger, ruleset.tracks.idle,
            ruleset.option.gain.low, ruleset.option.gain.high,
            ruleset.option.danger.low, ruleset.option.danger.high]


def line(*words):
    return " ".join(str(word) for word in words)


def maybe(value):
    return "none" if value is None else str(value)


def flag(value):
    return "true" if value else "false"


def score_maps(ruleset):
    """Scores for each ability: every score of one ability and one past each
    end, the others at the lowest; then one ability missing, one more than
    the ruleset scores, and as many with one named wrong."""
    ids = [ability.id for ability in ruleset.abilities]
    low, high = ruleset.score.low, ruleset.score.high
    for place in range(len(ids)):
        for score in range(low - 1, high + 2):
            yield {i: (score if i == place else low) for i in range(len(ids))}
    for place in range(len(ids)):
        yield {i: low for i in range(len(ids)) if i != place}
    yield {**{i: low for i in range(len(ids))}, len(ids): low}
    yield {**{i: low for i in range(1, len(ids))}, len(ids): low}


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
                # One step of the hit points a round's wounds take a seat through.
                after = rounds.hp_after(hp, most, (delta,))
                yield line("A", hp, delta, most), line("A", hp, delta, most, after)
    # rulesets.py read the ruleset, so it keeps every assumption.
    yield "L", line("L", *[flag(True)] * ASSUMPTIONS)


def offer_pools(ruleset):
    """Lists of one to three choices from two that keep the ruleset's ranges,
    then each fair list of two with one choice that leaves a range by one."""
    gain, danger, hp = ruleset.option.gain, ruleset.option.danger, ruleset.scene_hp
    kept = [rounds.Offer(gain.low, danger.high, hp.high), rounds.Offer(gain.high, danger.low, hp.low)]
    unfair = [rounds.Offer(gain.low - 1, danger.low, hp.high), rounds.Offer(gain.high, danger.high + 1, hp.low),
              rounds.Offer(gain.low, danger.low, hp.low - 1), rounds.Offer(gain.low, danger.low, hp.high + 1)]
    for count in range(1, 4):
        yield from (tuple(offers) for offers in product(kept, repeat=count))
    for offer in unfair:
        yield (*kept, offer)


def choices_of(count):
    """What one seat may do in a round with [count] choices: nothing, hold
    back, or roll on each choice and one past them, succeeding or not."""
    yield None
    yield "held"
    for pick in range(count + 1):
        for ok in (True, False):
            yield (pick, ok)


def taken_words(seat, choice):
    if choice == "held":
        return rounds.HeldBack(str(seat)), [1, seat, 0, 0]
    pick, ok = choice
    return rounds.Rolled(str(seat), pick, ok), [0, seat, pick, int(ok)]


def round_questions(ruleset):
    """Rounds of two seats, in both orders, and a third seat that holds back,
    for two parties: one where a failure can fell a seat and one where it
    cannot."""
    parties = ([(0, 1, 10), (1, 3, 10)], [(0, 10, 10), (1, 1, 10)], [])
    for offers in offer_pools(ruleset):
        offer_words = [len(offers), *(word for offer in offers for word in (offer.gain, offer.danger, offer.hp_delta))]
        for first, second in product(choices_of(len(offers)), repeat=2):
            for order in ((0, first), (1, second)), ((1, second), (0, first)), ((0, first), (1, second), (2, "held")):
                made = [taken_words(seat, choice) for seat, choice in order if choice is not None]
                taken = tuple(one for one, _ in made)
                for party in parties:
                    standing = tuple(rounds.Standing(str(seat), hp, most) for seat, hp, most in party)
                    words = ["O", *offer_words, len(made), *(word for _, each in made for word in each),
                             len(party), *(word for character in party for word in character)]
                    wounded = [word for character in standing
                               for wounds in [rounds.wounds(offers, character.seat, taken)]
                               for word in (len(wounds), *wounds)]
                    finders = [rounds.finder(pick, taken) for pick in range(len(offers))]
                    yield line(*words), line(
                        *words, rounds.goal_rise(offers, taken), rounds.danger_rise(ruleset.tracks, offers, taken),
                        flag(rounds.fair(ruleset, offers, taken)), *wounded,
                        *(flag(stands) for stands in rounds.standing_after(offers, taken, standing)),
                        *(maybe(None if seat is None else int(seat)) for seat in finders))
    for count in range(3):
        for standing in product((False, True), repeat=count):
            for goal in (ruleset.tracks.goal - 1, ruleset.tracks.goal):
                for danger in (ruleset.tracks.danger - 1, ruleset.tracks.danger):
                    words = ["D", count, *(int(stands) for stands in standing), goal, danger]
                    decision = rounds.decided(ruleset.tracks, standing, goal, danger)
                    yield line(*words), line(*words, "none" if decision is None else endings.name_of(decision).value)


def played(ruleset):
    """[ruleset], and the same ruleset with its floor raised to the base and
    the middle modifier, so the floor decides the most hit points of the
    lower scores. The package's reader reads the second as it reads a file;
    a floor is one at least."""
    yield ruleset
    file = rulesets.ruleset_to_json(ruleset)
    file["hp"]["floor"] = max(1, ruleset.hp.base + ruleset.modifiers[len(ruleset.modifiers) // 2])
    yield rulesets.ruleset_of(f"{ruleset.name}-floor", file)


def nearby(words):
    """Every ruleset one number away from the driver line [words]: each
    number of the score range, the deal, the modifiers, the dice, the hit
    points, the scene range, the tracks and the stakes of a choice, one down
    and one up. The abilities and the
    number of modifiers stay, so each is still a ruleset file."""
    start = 1 + words[0]
    for place in (*range(start, start + 5), *range(start + 6, len(words))):
        for step in (-1, 1):
            yield [*words[:place], words[place] + step, *words[place + 1:]]


def ruleset_file(words):
    """The ruleset file that holds the numbers of one driver line."""
    count, rest = words[0], words[1:]
    ids, rest = rest[:count], rest[count:]
    low, high, deal_count, deal_sides, dropped, modifier_count, *rest = rest
    modifiers, rest = rest[:modifier_count], rest[modifier_count:]
    (dice_count, dice_sides, hp_base, hp_ability, hp_floor, scene_low, scene_high,
     goal, danger, idle, gain_low, gain_high, danger_low, danger_high) = rest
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
        "tracks": {"goal": goal, "danger": danger, "idle": idle},
        "option": {"gain": {"low": gain_low, "high": gain_high},
                   "danger": {"low": danger_low, "high": danger_high}},
        # The rules model reads no points; the campaign comparison does.
        "points": {"goal": 100, "success": 5, "survivor": 20},
        "rules": ["A check meets its difficulty."],
    }


def read(name, words):
    """The ruleset the package's reader makes of [words], or None when it refuses them."""
    try:
        return rulesets.ruleset_of(name, ruleset_file(words))
    except records.LogError:
        return None


def designs(ruleset):
    """Designs to ask of [ruleset], as the words of a driver N line: its own
    values and its tightest (each track one step, each range its low end
    alone), then each of them with one value one down or one up. That
    reaches a track of 0, a range turned upside down and each end of each
    range one step past the ruleset's."""
    gain, danger, hp = ruleset.option.gain, ruleset.option.danger, ruleset.scene_hp
    own = [ruleset.tracks.goal, ruleset.tracks.danger, ruleset.tracks.idle,
           gain.low, gain.high, danger.low, danger.high, hp.low, hp.high]
    tight = [1, 1, 1, gain.low, gain.low, danger.low, danger.low, hp.low, hp.low]
    for base in (own, tight):
        yield base
        for place in range(len(base)):
            for step in (-1, 1):
                yield [*base[:place], base[place] + step, *base[place + 1:]]


def difficulty_file(ruleset, words):
    """The difficulty a designer would send for the words of an N line. The
    difficulty class is the ruleset's: the proof has none."""
    goal, danger, idle, gain_low, gain_high, danger_low, danger_high, hp_low, hp_high = words
    return {"tracks": {"goal": goal, "danger": danger, "idle": idle},
            "dc": {"low": ruleset.dc.low, "high": ruleset.dc.high},
            "option": {"gain": {"low": gain_low, "high": gain_high},
                       "danger": {"low": danger_low, "high": danger_high}},
            "scene_hp": {"low": hp_low, "high": hp_high}}


def taken(ruleset, words):
    """Whether the package takes the design: it reads as a difficulty, and it lies within the ruleset."""
    try:
        difficulty = rulesets.difficulty_of(difficulty_file(ruleset, words), "design")
    except records.LogError:
        return False
    return rulesets.design_problem(difficulty, ruleset, "design") is None


def narrowed(ruleset, words):
    """The ruleset the package narrows [ruleset] to by the design, taken or not."""
    goal, danger, idle, gain_low, gain_high, danger_low, danger_high, hp_low, hp_high = words
    return rulesets.apply_design(rulesets.Difficulty(
        rules.Tracks(goal, danger, idle), ruleset.dc,
        rules.Stakes(rules.Range(gain_low, gain_high), rules.Range(danger_low, danger_high)),
        rules.Range(hp_low, hp_high)), ruleset)


class TrpgRulesComparisonTest(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        compiler = shutil.which("ocamlopt")
        if compiler is None:
            raise RuntimeError("the comparison needs ocamlopt; run it through proofs/verify.sh --with-tests")
        temp = tempfile.TemporaryDirectory()
        cls.addClassCleanup(temp.cleanup)
        build = Path(temp.name)
        for path in (LAWS / "trpg_rules_laws.mli", LAWS / "trpg_rules_laws.ml", SUITE / "table_driver.ml"):
            shutil.copyfile(path, build / path.name)
        subprocess.run([compiler, *FLAGS, "trpg_rules_laws.mli", "trpg_rules_laws.ml", "table_driver.ml",
                        "-o", "driver"], cwd=build, check=True, capture_output=True)
        cls.driver = build / "driver"

    def ask(self, lines):
        result = subprocess.run([self.driver], input="\n".join(lines) + "\n", capture_output=True,
                                text=True, check=True)
        return result.stdout.splitlines()

    def fixtures(self):
        """The rulesets the proof shows each assumption is needed with, by name."""
        fixtures = {}
        for answer in self.ask(["B"]):
            _, name, *words = answer.split(" ")
            fixtures[name] = [int(word) for word in words]
        return fixtures

    def compare(self, ruleset):
        asked, expected = zip(*questions(ruleset))
        answers = self.ask([line(*numbers(ruleset)), *asked])
        self.assertEqual(len(answers), len(expected))
        for got, want in zip(answers, expected):
            self.assertEqual(got, want)

    def test_every_shipped_ruleset_answers_as_the_proved_rules(self):
        self.assertTrue(rulesets.RULESETS)
        for ruleset in (variant for shipped in rulesets.RULESETS.values() for variant in played(shipped)):
            with self.subTest(ruleset=ruleset.name):
                self.compare(ruleset)

    def test_rounds_of_choices_come_to_what_the_proved_rules_say(self):
        """Each shipped ruleset and sound: how far the tracks rise, each
        seat's wounds and whether it stands, who takes each item, whether a
        round is fair, and the ending the tracks decide."""
        sound = read("sound", self.fixtures()["sound"])
        self.assertIsNotNone(sound)
        for ruleset in (*rulesets.RULESETS.values(), sound):
            with self.subTest(ruleset=ruleset.name):
                asked, expected = zip(*round_questions(ruleset))
                answers = self.ask([line(*numbers(ruleset)), *asked])
                self.assertEqual(len(answers), len(expected))
                for got, want in zip(answers, expected):
                    self.assertEqual(got, want)

    def test_sound_and_every_ruleset_near_it_answer_as_the_proved_rules(self):
        """sound drops no die of a deal, and a ruleset one number from it
        rolls a check with two dice: branches the shipped rulesets may not
        reach. Each the reader accepts is compared."""
        sound = self.fixtures()["sound"]
        compared = 0
        for words in (sound, *nearby(sound)):
            ruleset = read("near-sound", words)
            if ruleset is None:
                continue
            with self.subTest(words=words):
                self.compare(ruleset)
                compared += 1
        self.assertGreater(compared, 1)

    def test_the_reader_refuses_every_nearby_ruleset_that_breaks_an_assumption(self):
        """One number away from sound, from LONE_DIE and from each shipped
        ruleset, a ruleset that breaks an assumption is refused. The reader
        may refuse more: a die of one side breaks none of them."""
        origins = [self.fixtures()["sound"], LONE_DIE,
                   *(numbers(ruleset)[1:] for ruleset in rulesets.RULESETS.values())]
        broken = 0
        for origin in origins:
            with self.subTest(origin=origin):
                self.assertEqual(self.ask([line("R", *origin), "L"]), [line("L", *[flag(True)] * ASSUMPTIONS)])
                self.assertIsNotNone(read("origin", origin))
            for words in nearby(origin):
                kept = self.ask([line("R", *words), "L"])[0].split(" ")[1:]
                if "false" in kept:
                    broken += 1
                    with self.subTest(words=words):
                        self.assertIsNone(read("nearby", words))
        self.assertGreater(broken, 0)

    def test_the_reader_refuses_each_ruleset_that_breaks_one_assumption(self):
        fixtures = self.fixtures()
        self.assertEqual(set(fixtures), {"sound", *REFUSED_FOR})
        sound = rulesets.ruleset_of("sound", ruleset_file(fixtures["sound"]))
        self.assertEqual(numbers(sound)[1:], fixtures["sound"])
        for name, reason in REFUSED_FOR.items():
            with self.subTest(ruleset=name), self.assertRaisesRegex(records.LogError, reason):
                rulesets.ruleset_of(name, ruleset_file(fixtures[name]))


    def test_a_design_is_taken_and_narrows_a_ruleset_as_the_proved_design(self):
        """Every shipped ruleset, sound and a lopsided ruleset, by its own
        values, its tightest and one value past each: the package takes a
        design exactly when the proof's design_within does, and narrows to
        the same ruleset. A narrowed ruleset of a taken design keeps every
        assumption (D1), and the package's reader takes it. The shipped
        rulesets and sound have tracks of one length and option ranges alike
        from 1; the lopsided one tells each bound apart, so a check against
        the wrong bound fails here."""
        sound = rulesets.ruleset_of("sound", ruleset_file(self.fixtures()["sound"]))
        lopsided = rulesets.ruleset_to_json(rulesets.DEFAULT)
        lopsided["tracks"] = {"goal": 6, "danger": 4, "idle": 2}
        lopsided["option"] = {"gain": {"low": 2, "high": 3}, "danger": {"low": 1, "high": 4}}
        counted = {True: 0, False: 0}
        for ruleset in (*rulesets.RULESETS.values(), sound, rulesets.ruleset_of("lopsided", lopsided)):
            asked = list(designs(ruleset))
            answers = self.ask([line(*numbers(ruleset)), *(line("N", *words) for words in asked)])
            self.assertEqual(len(answers), len(asked))
            for words, got in zip(asked, answers):
                was = taken(ruleset, words)
                counted[was] += 1
                with self.subTest(ruleset=ruleset.name, design=words):
                    self.assertEqual(got, line("N", *words, flag(was), *numbers(narrowed(ruleset, words))[1:]))
                    if was:
                        narrow = narrowed(ruleset, words)
                        self.assertEqual(self.ask([line(*numbers(narrow)), "L"]),
                                         [line("L", *[flag(True)] * ASSUMPTIONS)])
                        self.assertEqual(rulesets.ruleset_of(ruleset.name, rulesets.ruleset_to_json(narrow)), narrow)
        self.assertGreater(min(counted.values()), 0, counted)


if __name__ == "__main__":
    unittest.main()
