"""A scenario designer's proposals and the game master's notes on them
(addons/trpg-table/designs.py), and the campaign that opens from one
(designer RFC §3, §4.1, §4.4, §5.1)."""
from __future__ import annotations

import dataclasses
import json
from pathlib import Path
import sys
import tempfile
import unittest

PACKAGE = Path(__file__).resolve().parents[1] / "trpg-table"
sys.path.insert(0, str(PACKAGE))
sys.path.insert(0, str(PACKAGE.parent))

import events as e  # noqa: E402
from designs import (DesignLog, Designs, NONE, Noted, ProposalId, Proposed, design_of_json,  # noqa: E402
                     design_to_json, fold, narrowed, note_problem, proposal_id_of, proposal_problem)
from endings import Then  # noqa: E402
from records import LogError  # noqa: E402
from rules import Range, Tracks  # noqa: E402
from rulesets import DEFAULT, RULESETS, apply_design, difficulty_of, difficulty_to_json  # noqa: E402
from table import fold as fold_table  # noqa: E402

SHORTER = {"tracks": {"goal": 4, "danger": 5, "idle": 1}, "dc": {"low": 10, "high": 15},
           "option": {"gain": {"low": 1, "high": 1}, "danger": {"low": 1, "high": 2}},
           "scene_hp": {"low": -4, "high": -1}}


def proposal(campaign: int, order: int, **changes: object) -> Proposed:
    made = Proposed(ProposalId(campaign, order), "trpg-designer", 1.0, "안개 낀 항구", "등대를 다시 켠다", DEFAULT.name,
                    difficulty_of(SHORTER, "difficulty"), "지난 판은 세 라운드에 끝났다")
    return dataclasses.replace(made, **changes)


class Ids(unittest.TestCase):
    def test_an_id_is_a_campaign_and_a_place_each_from_one(self):
        self.assertEqual(proposal_id_of("4-2", "design"), ProposalId(4, 2))
        self.assertEqual(str(ProposalId(4, 2)), "4-2")
        for written in ("4", "0-1", "4-0", "04-2", "4-2-1", " 4-2", "a-b", ""):
            with self.subTest(written=written), self.assertRaises(LogError):
                proposal_id_of(written, "design")


class Log(unittest.TestCase):
    def test_every_line_reads_back_as_it_was_written(self):
        for design in (proposal(4, 1), Noted(ProposalId(4, 1), "trpg-gm", 2.0, "위험 칸이 너무 짧다")):
            with self.subTest(kind=type(design).__name__):
                self.assertEqual(design_of_json(json.loads(json.dumps(design_to_json(design)))), design)

    def test_a_line_with_a_field_missing_or_unknown_is_refused(self):
        written = design_to_json(proposal(4, 1))
        for broken in ({k: v for k, v in written.items() if k != "reason"}, {**written, "score": 3},
                       {**written, "kind": "design_rejected"}, {**written, "difficulty": {**SHORTER, "extra": 1}}):
            with self.subTest(fields=sorted(broken)), self.assertRaises(LogError):
                design_of_json(broken)

    def test_a_proposal_takes_the_next_place_for_its_campaign_and_a_note_names_one_held(self):
        held = fold([proposal(4, 1), proposal(5, 1), proposal(4, 2),
                     Noted(ProposalId(4, 2), "trpg-gm", 2.0, "짚을 곳")])
        self.assertEqual([str(p.proposal) for p in held.proposed_for(4)], ["4-1", "4-2"])
        self.assertEqual(len(held.noted_for(4)), 1)
        for lines, message in (([proposal(4, 2)], "follows 0 proposals"),
                               ([proposal(4, 1), proposal(4, 1)], "follows 1 proposals"),
                               ([Noted(ProposalId(4, 1), "trpg-gm", 2.0, "짚을 곳")], "no line proposes")):
            with self.subTest(message=message), self.assertRaisesRegex(LogError, message):
                fold(lines)

    def test_the_log_keeps_each_write_on_its_own_line(self):
        with tempfile.TemporaryDirectory() as folder:
            log = DesignLog(Path(folder) / "designs")
            self.assertEqual(log.read(), NONE)
            log.append(proposal(1, 1))
            log.append(Noted(ProposalId(1, 1), "trpg-gm", 2.0, "짚을 곳"))
            self.assertEqual(len(log.path.read_text(encoding="utf-8").splitlines()), 2)
            self.assertEqual(DesignLog(Path(folder) / "designs").read(),
                             Designs((proposal(1, 1),), (Noted(ProposalId(1, 1), "trpg-gm", 2.0, "짚을 곳"),)))


class Checks(unittest.TestCase):
    def test_a_proposal_is_refused_naming_the_field(self):
        difficulty = difficulty_of(SHORTER, "difficulty")
        self.assertIsNone(proposal_problem("전제", "목표", "이유", DEFAULT.name, difficulty, RULESETS))
        longer = dataclasses.replace(difficulty, tracks=Tracks(7, 5, 1))
        for args, message in (
            (("  ", "목표", "이유", DEFAULT.name, difficulty), "premise must not be blank"),
            (("전제", "", "이유", DEFAULT.name, difficulty), "goal must not be blank"),
            (("전제", "목표\n둘째 줄", "이유", DEFAULT.name, difficulty), "goal is one line of text"),
            (("전제", "목표", " ", DEFAULT.name, difficulty), "reason must not be blank"),
            (("전제", "목표", "이유", "no-such", difficulty), "ruleset is one of"),
            (("전제", "목표", "이유", DEFAULT.name, longer), "difficulty.tracks.goal 7 is longer than basic's 6"),
        ):
            with self.subTest(message=message):
                self.assertIn(message, proposal_problem(*args, RULESETS) or "")

    def test_a_note_goes_only_to_a_held_proposal_for_the_next_campaign(self):
        held = fold([proposal(4, 1), proposal(5, 1)])
        self.assertIsNone(note_problem(held, 4, ProposalId(4, 1), "짚을 곳"))
        for args, message in (((4, ProposalId(4, 2), "짚을 곳"), "not in the design log"),
                              ((5, ProposalId(4, 1), "짚을 곳"), "notes go to proposals for campaign 5"),
                              ((4, ProposalId(4, 1), "\n"), "note must not be blank")):
            with self.subTest(message=message):
                self.assertIn(message, note_problem(held, *args) or "")

    def test_a_campaign_opens_from_a_proposal_for_its_number_within_the_package_ruleset(self):
        held = fold([proposal(4, 1), proposal(5, 1), proposal(4, 2, ruleset="gone"),
                     proposal(4, 3, difficulty=dataclasses.replace(difficulty_of(SHORTER, "d"),
                                                                   scene_hp=Range(-11, 0)))])
        found = narrowed(held, 4, ProposalId(4, 1), RULESETS)
        self.assertEqual(found, (proposal(4, 1), apply_design(proposal(4, 1).difficulty, DEFAULT)))
        for args, message in (((4, ProposalId(4, 9)), "not in the design log"),
                              ((4, ProposalId(5, 1)), "is for campaign 5, and campaign 4 opens next"),
                              ((4, ProposalId(4, 2)), "which the package no longer holds"),
                              ((4, ProposalId(4, 3)), "difficulty.scene_hp -11..0 reaches past basic's -10..0")):
            with self.subTest(message=message):
                self.assertIn(message, str(narrowed(held, *args, RULESETS)))


class Opened(unittest.TestCase):
    def opened(self) -> e.CampaignOpened:
        return e.CampaignOpened("c-1", "안개 낀 항구", "등대를 다시 켠다", Then.DESIGN, "ko", 7,
                                apply_design(proposal(4, 1).difficulty, DEFAULT), "sea", (), 1.0)

    def test_a_campaign_keeps_the_proposal_it_opened_from(self):
        table = fold_table([self.opened(), e.DesignApplied(ProposalId(4, 1)), e.NarrationRequested("n-1", 1, 2.0)])
        assert table is not None
        self.assertEqual(table.design, ProposalId(4, 1))
        self.assertEqual(table.ruleset.tracks, Tracks(4, 5, 1))
        plain = fold_table([self.opened(), e.NarrationRequested("n-1", 1, 2.0)])
        assert plain is not None
        self.assertIsNone(plain.design)

    def test_a_design_anywhere_but_right_after_the_open_is_refused(self):
        for events in ([self.opened(), e.NarrationRequested("n-1", 1, 2.0), e.DesignApplied(ProposalId(4, 1))],
                       [self.opened(), e.DesignApplied(ProposalId(4, 1)), e.DesignApplied(ProposalId(4, 1))]):
            with self.subTest(events=[type(event).__name__ for event in events]), \
                    self.assertRaisesRegex(LogError, "a design is applied once"):
                fold_table(events)
        with self.assertRaisesRegex(LogError, "does not open a campaign"):
            fold_table([e.DesignApplied(ProposalId(4, 1)), self.opened()])

    def test_the_difficulty_reads_back_as_written(self):
        difficulty = difficulty_of(SHORTER, "difficulty")
        self.assertEqual(difficulty_of(difficulty_to_json(difficulty), "difficulty"), difficulty)
        self.assertEqual(difficulty_to_json(difficulty), SHORTER)


if __name__ == "__main__":
    unittest.main()
