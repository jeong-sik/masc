"""Compare the proved campaign steps, next-campaign decision and points with
the TRPG package's campaigns.py (RFC: a TRPG table plays campaign after
campaign and tallies each one, section 6.4).

The laws in proofs/trpg_campaigns hold for the extracted `step`,
`next_number`, `opens_next`, `designs_next`, `state_opens_next` and `score`
(and the designer RFC, section 6.2). This test builds them with the
verifier's OCaml, asks them and campaigns.py the same questions for every
state, request, then and ending below and for tallies up to a few checks and
characters, and fails at the first answer that differs. The names an
ending and a cause take in the log are the words the driver reads, so a name
that drifts from the model fails here too. Without ocamlopt the test fails and never skips: a skipped run would
read as a comparison that passed."""

from itertools import product
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[3]
SUITE = ROOT / "proofs/trpg_campaigns"
PACKAGE = ROOT / "addons/trpg-table"
# The flags the verifier compiles an extraction with (proofs/verify.sh).
FLAGS = ("-w", "+4+32+69", "-w", "+33+37", "-warn-error", "+a")
# Campaign numbers the states are asked at: the first, and one past it.
NUMBERS = (1, 7)

sys.path[:0] = [str(PACKAGE), str(PACKAGE.parent)]
try:
    import campaigns
    import endings
    import rounds
    import rules
    import rulesets
finally:
    del sys.path[:2]

ENDINGS = (endings.GoalMet(), endings.GoalMissed(), endings.PartyDown(), endings.StoppedByOperator(),
           *(endings.Broken(cause) for cause in endings.Cause))
STATES = (campaigns.Empty(), *(campaigns.Playing(n) for n in NUMBERS),
          *(campaigns.Over(n, ending) for n in NUMBERS for ending in ENDINGS))
REQUESTS = (campaigns.Open(), campaigns.Play(), campaigns.Picture(), *(campaigns.Finish(ending) for ending in ENDINGS))
# Points tables: none worth anything, the basic ruleset's, and one where each part differs.
POINTS = (rules.Points(0, 0, 0), rules.Points(100, 5, 20), rules.Points(7, 3, 11))
# Every list of checks or characters up to this long is asked.
LONGEST = 3


def ending_words(ending):
    """An ending as the driver reads it: its name, and a broken one's cause.
    The detail is evidence for a person and no part of the model."""
    name = endings.name_of(ending).value
    return [name, ending.cause.value] if isinstance(ending, endings.Broken) else [name]


def state_words(state):
    match state:
        case campaigns.Empty():
            return ["empty"]
        case campaigns.Playing(number):
            return ["playing", str(number)]
        case campaigns.Over(number, ending):
            return ["over", str(number), *ending_words(ending)]
    raise AssertionError(state)


def request_words(request):
    match request:
        case campaigns.Open():
            return ["open"]
        case campaigns.Play():
            return ["play"]
        case campaigns.Picture():
            return ["picture"]
        case campaigns.Finish(ending):
            return ["finish", *ending_words(ending)]
    raise AssertionError(request)


def line(*words):
    return " ".join(words)


def flags(values):
    """Checks or characters as the driver reads them: 1 for a success or one up."""
    return ["1" if value else "0" for value in values]


def lists(longest):
    """Every list of flags up to [longest] long, the empty one included."""
    return [tuple(bool(bits >> place & 1) for place in range(size))
            for size in range(longest + 1) for bits in range(2 ** size)]


class TrpgCampaignsComparisonTest(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        compiler = shutil.which("ocamlopt")
        if compiler is None:
            raise RuntimeError("the comparison needs ocamlopt; run it through proofs/verify.sh --with-tests")
        temp = tempfile.TemporaryDirectory()
        cls.addClassCleanup(temp.cleanup)
        build = Path(temp.name)
        sources = []
        for laws in ("trpg_rules_laws", "trpg_campaigns_laws"):
            for suffix in ("mli", "ml"):
                name = f"{laws}.{suffix}"
                shutil.copyfile(ROOT / "lib" / laws / name, build / name)
                sources.append(name)
        shutil.copyfile(SUITE / "campaigns_driver.ml", build / "campaigns_driver.ml")
        subprocess.run([compiler, *FLAGS, *sources, "campaigns_driver.ml", "-o", "driver"],
                       cwd=build, check=True, capture_output=True)
        cls.driver = build / "driver"

    def ask(self, questions):
        result = subprocess.run([self.driver], input="\n".join(questions) + "\n", capture_output=True,
                                text=True, check=True)
        return result.stdout.splitlines()

    def test_every_step_answers_as_the_proved_step(self):
        asked, expected = [], []
        for state in STATES:
            for request in REQUESTS:
                question = line("S", *state_words(state), ";", *request_words(request))
                after = campaigns.transition(state, request)
                asked.append(question)
                expected.append(line(question, "->", *(["none"] if after is None else state_words(after))))
        self.assertEqual(self.ask(asked), expected)

    def test_every_state_names_the_number_the_proved_model_does(self):
        asked = [line("N", *state_words(state)) for state in STATES]
        self.assertEqual(self.ask(asked),
                         [line(question, "->", str(campaigns.number(state)))
                          for question, state in zip(asked, STATES)])

    def test_every_state_names_the_next_number_the_proved_model_does(self):
        """The number a design is proposed for and the folder the next open
        writes to (campaign_folders.Current.opens reads it here)."""
        asked = [line("X", *state_words(state)) for state in STATES]
        self.assertEqual(self.ask(asked),
                         [line(question, "->", str(campaigns.next_number(state)))
                          for question, state in zip(asked, STATES)])

    def test_the_next_campaign_opens_as_the_proved_decision_says(self):
        asked, expected = [], []
        for then in endings.Then:
            for ending in ENDINGS:
                question = line("O", then.value, ";", *ending_words(ending))
                asked.append(question)
                expected.append(line(question, "->", str(campaigns.opens_next(then, ending)).lower()))
                question = line("D", then.value, ";", *ending_words(ending))
                asked.append(question)
                expected.append(line(question, "->", str(campaigns.designs_next(then, ending)).lower()))
            for state in STATES:
                question = line("T", then.value, ";", *state_words(state))
                asked.append(question)
                expected.append(line(question, "->", str(campaigns.state_opens_next(then, state)).lower()))
        answers = self.ask(asked)
        self.assertEqual(answers, expected)
        self.assertEqual({answer.rsplit(" ", 1)[1] for answer in answers}, {"true", "false"})

    def test_closed_round_selects_the_same_ending_and_points(self):
        asked, expected = [], []
        reached = set()
        # Exercise distinct track lengths even when the shipped table
        # crosses both at the same value. A swapped limit must be visible.
        lopsided = rulesets.ruleset_to_json(rulesets.DEFAULT)
        lopsided["tracks"] = {"goal": 6, "danger": 4, "idle": 2}
        for rs in (*rulesets.RULESETS.values(), rulesets.ruleset_of("lopsided", lopsided)):
            tracks, points = rs.tracks, rs.points
            for n, standing, rolls, goal, danger in product(
                    NUMBERS, lists(2), lists(2),
                    (tracks.goal - 1, tracks.goal, tracks.goal + 1),
                    (tracks.danger - 1, tracks.danger, tracks.danger + 1)):
                question = line("R", str(n), str(tracks.goal), str(tracks.danger), str(goal), str(danger),
                                ";", str(points.goal), str(points.success), str(points.survivor),
                                ";", *flags(rolls), ";", *flags(standing))
                ending = rounds.decided(tracks, standing, goal, danger)
                reached.add(ending)
                for candidate in ENDINGS:
                    allowed = candidate == ending if ending is not None else not isinstance(candidate, endings.RoundEnding)
                    self.assertEqual(endings.ending_problem(ending, candidate) is None, allowed)
                request = campaigns.Finish(ending) if ending is not None else campaigns.Play()
                after = campaigns.transition(campaigns.Playing(n), request)
                answer = state_words(after)
                if isinstance(after, campaigns.Over):
                    answer.append(str(campaigns.score(points, rolls, standing, after.ending)))
                asked.append(question)
                expected.append(line(question, "->", *answer))
        self.assertEqual(reached, {None, endings.GoalMet(), endings.GoalMissed(), endings.PartyDown()})
        self.assertEqual(self.ask(asked), expected)

    def test_every_tally_scores_as_the_proved_points(self):
        asked, expected = [], []
        for points in POINTS:
            for rolls in lists(LONGEST):
                for standing in lists(LONGEST):
                    for ending in ENDINGS:
                        question = line("P", str(points.goal), str(points.success), str(points.survivor), ";",
                                        *flags(rolls), ";", *flags(standing), ";", *ending_words(ending))
                        asked.append(question)
                        expected.append(line(question, "->", str(campaigns.score(points, rolls, standing, ending))))
        self.assertEqual(self.ask(asked), expected)

    def test_the_questions_reach_every_answer(self):
        """A step that is taken, one that is refused, a new campaign and an
        end: a comparison that never reached one of them would pass on a
        model that lost it."""
        reached = {type(campaigns.transition(state, request)) for state in STATES for request in REQUESTS}
        self.assertEqual(reached, {type(None), campaigns.Playing, campaigns.Over})


if __name__ == "__main__":
    unittest.main()
