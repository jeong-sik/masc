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
import screen  # noqa: E402
from table import fold as fold_table  # noqa: E402
from tally import tally_of  # noqa: E402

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
        self.assertEqual(proposal_id_of("999999999-1", "design"), ProposalId(999999999, 1))
        # A number past nine digits is refused as text; one past 4300 digits would stop the worker in int().
        for written in ("4", "0-1", "4-0", "04-2", "4-2-1", " 4-2", "a-b", "1000000000-1", "1" * 4301 + "-1"):
            with self.subTest(written=written[:12]), self.assertRaisesRegex(LogError, "9 digits at most"):
                proposal_id_of(written, "design")
        with self.assertRaisesRegex(LogError, "nonempty"):
            proposal_id_of("", "design")


class Log(unittest.TestCase):
    def test_every_line_reads_back_as_it_was_written(self):
        for design in (proposal(4, 1), Noted(ProposalId(4, 1), "trpg-gm", 2.0, "위험 칸이 너무 짧다")):
            with self.subTest(kind=type(design).__name__):
                self.assertEqual(design_of_json(json.loads(json.dumps(design_to_json(design)))), design)

    def test_a_line_with_a_field_missing_or_unknown_is_refused(self):
        written = design_to_json(proposal(4, 1))
        for broken in ({k: v for k, v in written.items() if k != "reason"}, {**written, "score": 3},
                       {**written, "kind": "design_rejected"}, {**written, "difficulty": {**SHORTER, "extra": 1}},
                       {**written, "campaign": 0}, {**written, "order": -1}):
            with self.subTest(fields=sorted(broken)), self.assertRaises(LogError):
                design_of_json(broken)

    def test_a_proposal_takes_the_next_place_for_its_campaign_and_a_note_names_the_latest(self):
        held = fold([proposal(4, 1), proposal(5, 1), proposal(4, 2),
                     Noted(ProposalId(4, 2), "trpg-gm", 2.0, "짚을 곳")])
        self.assertEqual([str(p.proposal) for p in held.proposed_for(4)], ["4-1", "4-2"])
        self.assertEqual(len(held.noted_for(4)), 1)
        # A note on 4-1 after 4-2 would read the same as one before it: who spoke last could not be told.
        for lines, message in (([proposal(4, 2)], "follows 0 proposals"),
                               ([proposal(4, 1), proposal(4, 1)], "follows 1 proposals"),
                               ([Noted(ProposalId(4, 1), "trpg-gm", 2.0, "짚을 곳")], "no line proposes"),
                               ([proposal(4, 1), proposal(4, 2), Noted(ProposalId(4, 1), "trpg-gm", 2.0, "짚을 곳")],
                                "names proposal 4-1, and 4-2 was proposed after it")):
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

    def test_a_read_folds_the_lines_after_the_last_read_and_all_of_them_once_the_file_changed(self):
        with tempfile.TemporaryDirectory() as folder:
            log = DesignLog(Path(folder) / "designs")
            log.append(proposal(1, 1))
            self.assertEqual(log.read(), Designs((proposal(1, 1),), ()))
            log.append(proposal(1, 2))
            self.assertEqual(log.read(), Designs((proposal(1, 1), proposal(1, 2)), ()))
            # Another proposal 1-1 in place of the first line: the log decodes every line again, and so is folded.
            first, second = log.path.read_text(encoding="utf-8").splitlines()
            other = json.dumps({**json.loads(first), "reason": "다른 이유"}, ensure_ascii=False)
            log.path.write_text(f"{other}\n{second}\n", encoding="utf-8")
            self.assertEqual([p.reason for p in log.read().proposals], ["다른 이유", proposal(1, 2).reason])
            log.path.write_text(f"{second}\n", encoding="utf-8")
            with self.assertRaisesRegex(LogError, "follows 0 proposals"):
                log.read()

    def test_a_line_json_loads_raises_on_is_not_json(self):
        # Past 4300 digits json.loads raises a plain ValueError, and nested deeper than its stack a
        # RecursionError. Read as any other line that is not JSON, each stops only the designs, where it
        # would end the worker as it starts.
        for line, said in (('{"kind": "proposed", "campaign": ' + "1" * 4301 + "}", "Exceeds the limit"),
                           ("[" * 200_000, "decoding a JSON array")):
            with self.subTest(said=said), tempfile.TemporaryDirectory() as folder:
                log = DesignLog(Path(folder) / "designs")
                log.path.parent.mkdir(parents=True)
                log.path.write_text(line + "\n", encoding="utf-8")
                with self.assertRaisesRegex(LogError, f"line 1 of .* is not JSON: .*{said}"):
                    log.read()


class Checks(unittest.TestCase):
    def test_a_proposal_is_refused_naming_the_field(self):
        difficulty = difficulty_of(SHORTER, "difficulty")
        self.assertIsNone(proposal_problem("전제", "목표", "이유", DEFAULT.name, difficulty, RULESETS))
        longer = dataclasses.replace(difficulty, tracks=Tracks(11, 5, 1))
        for args, message in (
            (("  ", "목표", "이유", DEFAULT.name, difficulty), "premise must not be blank"),
            (("전제", "", "이유", DEFAULT.name, difficulty), "goal must not be blank"),
            (("전제", "목표\n둘째 줄", "이유", DEFAULT.name, difficulty), "goal is one line of text"),
            (("전제", "목표", " ", DEFAULT.name, difficulty), "reason must not be blank"),
            (("전제", "목표", "이유", "no-such", difficulty), "ruleset is one of"),
            (("전제", "목표", "이유", DEFAULT.name, longer), "difficulty.tracks.goal 11 is longer than basic's 10"),
        ):
            with self.subTest(message=message):
                self.assertIn(message, proposal_problem(*args, RULESETS) or "")

    def test_a_note_goes_only_to_the_latest_proposal_for_the_next_campaign(self):
        held = fold([proposal(4, 1), proposal(5, 1)])
        self.assertIsNone(note_problem(held, 4, ProposalId(4, 1), "짚을 곳"))
        later = fold([proposal(4, 1), proposal(4, 2)])
        for args, message in (((4, ProposalId(4, 2), "짚을 곳"), "not in the design log"),
                              ((5, ProposalId(4, 1), "짚을 곳"), "notes go to proposals for campaign 5"),
                              ((4, ProposalId(4, 1), "\n"), "note must not be blank")):
            with self.subTest(message=message):
                self.assertIn(message, note_problem(held, *args) or "")
        self.assertEqual(note_problem(later, 4, ProposalId(4, 1), "짚을 곳"),
                         "proposal 4-2 followed 4-1; a note goes to the latest proposal")
        self.assertIsNone(note_problem(later, 4, ProposalId(4, 2), "짚을 곳"))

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
        table = fold_table([(self.opened(), e.DesignApplied(ProposalId(4, 1)), e.NarrationRequested("n-1", 1, 2.0))])
        assert table is not None
        self.assertEqual(table.design, ProposalId(4, 1))
        self.assertEqual(table.ruleset.tracks, Tracks(4, 5, 1))
        plain = fold_table([(self.opened(), e.NarrationRequested("n-1", 1, 2.0))])
        assert plain is not None
        self.assertIsNone(plain.design)

    def test_the_screen_names_the_proposal_a_campaign_opened_from(self):
        table = fold_table([(self.opened(), e.DesignApplied(ProposalId(4, 1)), e.NarrationRequested("n-1", 1, 2.0))])
        plain = fold_table([(self.opened(), e.NarrationRequested("n-1", 1, 2.0))])
        assert table is not None and plain is not None
        self.assertEqual((screen.lines(table)[0]["text"], screen.lines(plain)[0]["text"]),
                         ("TRPG  ·  기본  ·  제안 4-1", "TRPG  ·  기본"))
        self.assertEqual((screen.picked(tally_of(4, table)), screen.picked(tally_of(4, plain))),
                         ("4 (제안 4-1) · 진행 중", "4 · 진행 중"))
        # Under the deck: the proposal and its reason, which is not known while the design log cannot be read.
        self.assertEqual([screen.opened_from(tally_of(4, table), "위험 칸 5"), screen.opened_from(tally_of(4, table), None),
                          screen.opened_from(tally_of(4, plain), "위험 칸 5")], ["제안 4-1 · 위험 칸 5", "제안 4-1", None])

    def test_the_page_says_the_next_campaign_s_designs_in_the_last_campaign_s_language(self):
        noted = Noted(ProposalId(4, 1), "trpg-gm", 2.0, "위험 칸이 길다")
        said = "goal 4 danger 5 · DC 10~15 · 지난 판은 세 라운드에 끝났다"
        self.assertEqual(screen.next_designs(fold([proposal(4, 1), noted, proposal(4, 2)]), 4, True, "en"),
                         ["Next campaign 4", f"proposal 4-2 · {said}", f"proposal 4-1 · {said}", "note 4-1 · 위험 칸이 길다"])
        # The game master spoke last: the table waits for the designer.
        self.assertEqual(screen.next_designs(fold([proposal(4, 1), noted]), 4, True, "ko")[0],
                         "다음 캠페인 4 · 설계를 기다리는 중")
        for designs, designs_next, language, lines in (
                (NONE, False, "ko", []),
                (NONE, True, None, ["Next campaign 4 · waiting for a design"]),
                (NONE, True, "fr", ["Next campaign 4 · waiting for a design"]),
                ("line 1: no kind", False, "ko", ["다음 캠페인 4", "line 1: no kind"]),
                ("line 1: no kind", True, "ko", ["다음 캠페인 4 · 설계를 기다리는 중", "line 1: no kind"]),
                # A proposal for campaign 5 says nothing of campaign 4.
                (fold([proposal(5, 1)]), False, "ko", [])):
            with self.subTest(designs=designs, designs_next=designs_next, language=language):
                self.assertEqual(screen.next_designs(designs, 4, designs_next, language), lines)

    def test_a_design_anywhere_but_right_after_the_open_in_its_line_is_refused(self):
        applied = e.DesignApplied(ProposalId(4, 1))
        # The worker reads a log line by line: the open's own line holds the design, or no line does.
        for lines in ([(self.opened(), e.NarrationRequested("n-1", 1, 2.0), applied)],
                      [(self.opened(), applied, applied)],
                      [(self.opened(),), (applied, e.NarrationRequested("n-1", 1, 2.0))]):
            with self.subTest(lines=[[type(event).__name__ for event in line] for line in lines]), \
                    self.assertRaisesRegex(LogError, "a design is applied once"):
                fold_table(lines)
        with self.assertRaisesRegex(LogError, "does not open a campaign"):
            fold_table([(applied, self.opened())])

    def test_the_difficulty_reads_back_as_written(self):
        difficulty = difficulty_of(SHORTER, "difficulty")
        self.assertEqual(difficulty_of(difficulty_to_json(difficulty), "difficulty"), difficulty)
        self.assertEqual(difficulty_to_json(difficulty), SHORTER)


if __name__ == "__main__":
    unittest.main()
