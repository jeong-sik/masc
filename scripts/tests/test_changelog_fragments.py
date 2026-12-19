"""Tests for scripts/changelog-fragments.py, including per-PR ### Exempt fragments."""

import importlib.util
import os
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile
import types
import unittest


SCRIPTS = Path(__file__).resolve().parents[1]
SCRIPT_PATH = SCRIPTS / "changelog-fragments.py"
CHANGELOG_TEMPLATE = (
    "# Changelog\n\n"
    "## [Unreleased]\n\n"
    "## [0.1.0] - 2026-01-01\n\n"
    "### Fixed\n\n"
    "- First (#1).\n"
)


def _load_module() -> types.ModuleType:
    spec = importlib.util.spec_from_file_location("changelog_fragments", SCRIPT_PATH)
    assert spec is not None and spec.loader is not None
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


CF = _load_module()


def _run_cli(*args: str, cwd: Path) -> subprocess.CompletedProcess[str]:
    return subprocess.run(
        [sys.executable, str(SCRIPT_PATH), *args],
        cwd=cwd,
        text=True,
        capture_output=True,
    )


class ExemptFragmentParseTests(unittest.TestCase):
    def setUp(self) -> None:
        directory = tempfile.TemporaryDirectory(prefix="masc-changelog-parse-")
        self.addCleanup(directory.cleanup)
        self.root = Path(directory.name)
        self.frag_dir = self.root / "changelog.d"
        self.frag_dir.mkdir()

    def write_fragment(self, name: str, content: str) -> Path:
        path = self.frag_dir / name
        path.write_text(content, encoding="utf-8")
        return path

    def test_valid_exempt_fragment_single_and_multiline(self) -> None:
        path = self.write_fragment(
            "54014.md",
            "### Exempt\n\n"
            "- Docs only: update README exemption rules\n"
            "  without changing runtime behavior (#54014).\n",
        )
        sections = CF.parse_fragment(path)
        self.assertTrue(CF.is_exempt(sections))
        self.assertEqual(list(sections.keys()), ["Exempt"])
        self.assertEqual(len(sections["Exempt"]), 1)

        res = _run_cli("check-files", "changelog.d/54014.md", cwd=self.root)
        self.assertEqual(res.returncode, 0, res.stderr)
        self.assertIn("1 changed fragment(s) OK", res.stdout)

    def test_valid_exempt_fragment_multiple_bullets(self) -> None:
        path = self.write_fragment(
            "54023.md",
            "### Exempt\n\n"
            "- Comments only: clarify helper docstrings (#54023).\n"
            "- Tests only: add parser regression test (#54023).\n",
        )
        sections = CF.parse_fragment(path)
        self.assertTrue(CF.is_exempt(sections))
        self.assertEqual(len(sections["Exempt"]), 2)

    def test_exempt_mixed_with_release_section_rejected_both_orders(self) -> None:
        self.write_fragment(
            "54014.md",
            "### Fixed\n\n"
            "- Fix bug (#54014).\n\n"
            "### Exempt\n\n"
            "- Docs only (#54014).\n",
        )
        res = _run_cli("check-files", "changelog.d/54014.md", cwd=self.root)
        self.assertEqual(res.returncode, 1)
        self.assertIn("cannot be combined with release sections", res.stderr)
        self.assertIn("::error file=changelog.d/54014.md,line=5::", res.stdout)

        self.write_fragment(
            "54015.md",
            "### Exempt\n\n"
            "- Docs only (#54015).\n\n"
            "### Documentation\n\n"
            "- Update docs (#54015).\n",
        )
        res2 = _run_cli("check-files", "changelog.d/54015.md", cwd=self.root)
        self.assertEqual(res2.returncode, 1)
        self.assertIn("cannot be combined with release sections", res2.stderr)
        self.assertIn("::error file=changelog.d/54015.md,line=5::", res2.stdout)

    def test_valid_exempt_fragment_reason_on_continuation_line(self) -> None:
        path = self.write_fragment(
            "54024.md",
            "### Exempt\n\n"
            "- (#54024)\n"
            "  Comments only: clarify helper docstring.\n",
        )
        sections = CF.parse_fragment(path)
        self.assertTrue(CF.is_exempt(sections))
        self.assertEqual(len(sections["Exempt"]), 1)

    def test_exempt_without_reason_rejected(self) -> None:
        for body in (
            "### Exempt\n\n- (#54014).\n",
            "### Exempt\n\n- #54014\n",
            "### Exempt\n\n- --- (#54014) ...\n",
            "### Exempt\n\n- (#54014) (#54014)\n",
            "### Exempt\n\n- (#54014)\n  ---\n",
        ):
            with self.subTest(body=body):
                self.write_fragment("54014.md", body)
                res = _run_cli("check-files", "changelog.d/54014.md", cwd=self.root)
                self.assertEqual(res.returncode, 1)
                self.assertIn("exempt bullet must state a reason", res.stderr)
                self.assertIn("::error file=changelog.d/54014.md,line=3::", res.stdout)

    def test_exempt_second_bullet_without_reason_reports_second_line(self) -> None:
        self.write_fragment(
            "54025.md",
            "### Exempt\n\n"
            "- Docs only: tighten README (#54025).\n"
            "- (#54025).\n",
        )
        res = _run_cli("check-files", "changelog.d/54025.md", cwd=self.root)
        self.assertEqual(res.returncode, 1)
        self.assertIn("exempt bullet must state a reason", res.stderr)
        self.assertIn("::error file=changelog.d/54025.md,line=4::", res.stdout)

    def test_exempt_missing_pr_citation_rejected(self) -> None:
        self.write_fragment(
            "54014.md",
            "### Exempt\n\n- Docs only: clarify wording.\n",
        )
        res = _run_cli("check-files", "changelog.d/54014.md", cwd=self.root)
        self.assertEqual(res.returncode, 1)
        self.assertIn("does not cite #54014", res.stderr)

    def test_exempt_empty_section_and_duplicate_rejected(self) -> None:
        self.write_fragment("54014.md", "### Exempt\n")
        res = _run_cli("check", "--dir", str(self.frag_dir), cwd=self.root)
        self.assertEqual(res.returncode, 1)
        self.assertIn("no bullets", res.stderr)

        self.write_fragment(
            "54014.md",
            "### Exempt\n\n- Docs only (#54014).\n\n### Exempt\n\n- Tests only (#54014).\n",
        )
        res2 = _run_cli("check", "--dir", str(self.frag_dir), cwd=self.root)
        self.assertEqual(res2.returncode, 1)
        self.assertIn("section 'Exempt' appears twice", res2.stderr)


class AssembleTests(unittest.TestCase):
    def setUp(self) -> None:
        directory = tempfile.TemporaryDirectory(prefix="masc-changelog-assemble-")
        self.addCleanup(directory.cleanup)
        self.root = Path(directory.name)
        self.frag_dir = self.root / "changelog.d"
        self.frag_dir.mkdir()
        (self.frag_dir / "README.md").write_text("readme\n", encoding="utf-8")
        self.changelog = self.root / "CHANGELOG.md"
        self.changelog.write_text(CHANGELOG_TEMPLATE, encoding="utf-8")

    def test_assemble_mixed_folds_only_release_and_removes_all(self) -> None:
        (self.frag_dir / "100.md").write_text(
            "### Fixed\n\n- Resolve race condition (#100).\n", encoding="utf-8"
        )
        (self.frag_dir / "101.md").write_text(
            "### Exempt\n\n- Docs only: tighten README wording (#101).\n",
            encoding="utf-8",
        )

        res = _run_cli(
            "assemble",
            "--dir",
            str(self.frag_dir),
            "--changelog",
            str(self.changelog),
            cwd=self.root,
        )
        self.assertEqual(res.returncode, 0, res.stderr)
        self.assertIn("folded 1 fragment(s)", res.stdout)
        self.assertIn("1 exempt removed", res.stdout)

        content = self.changelog.read_text(encoding="utf-8")
        self.assertIn("- Resolve race condition (#100).", content)
        self.assertNotIn("Exempt", content)
        self.assertNotIn("#101", content)
        self.assertFalse((self.frag_dir / "100.md").exists())
        self.assertFalse((self.frag_dir / "101.md").exists())
        self.assertTrue((self.frag_dir / "README.md").exists())

    def test_assemble_exempt_only_leaves_changelog_byte_identical(self) -> None:
        (self.frag_dir / "201.md").write_text(
            "### Exempt\n\n- Comments only (#201).\n", encoding="utf-8"
        )
        (self.frag_dir / "202.md").write_text(
            "### Exempt\n\n- Test fixture update (#202).\n", encoding="utf-8"
        )
        before = self.changelog.read_bytes()

        res = _run_cli(
            "assemble",
            "--dir",
            str(self.frag_dir),
            "--changelog",
            str(self.changelog),
            cwd=self.root,
        )
        self.assertEqual(res.returncode, 0, res.stderr)
        self.assertIn("removed 2 exempt fragment(s)", res.stdout)
        self.assertIn("unchanged", res.stdout)
        self.assertEqual(self.changelog.read_bytes(), before)
        self.assertFalse((self.frag_dir / "201.md").exists())
        self.assertFalse((self.frag_dir / "202.md").exists())
        self.assertTrue((self.frag_dir / "README.md").exists())

    def test_assemble_exempt_only_preserves_existing_unreleased_entries(self) -> None:
        populated = (
            "# Changelog\n\n"
            "## [Unreleased]\n\n"
            "### Fixed\n\n"
            "- Existing entry (#99).\n\n"
            "## [0.1.0] - 2026-01-01\n\n"
            "### Fixed\n\n"
            "- First (#1).\n"
        )
        self.changelog.write_text(populated, encoding="utf-8")
        (self.frag_dir / "203.md").write_text(
            "### Exempt\n\n- Docs only (#203).\n", encoding="utf-8"
        )
        before = self.changelog.read_bytes()

        res = _run_cli(
            "assemble",
            "--dir",
            str(self.frag_dir),
            "--changelog",
            str(self.changelog),
            cwd=self.root,
        )
        self.assertEqual(res.returncode, 0, res.stderr)
        self.assertEqual(self.changelog.read_bytes(), before)
        self.assertFalse((self.frag_dir / "203.md").exists())

    def test_assemble_exempt_only_fails_closed_on_malformed_changelog(self) -> None:
        self.changelog.write_text("# Changelog\n\n## [0.1.0] - 2026-01-01\n", encoding="utf-8")
        exempt = self.frag_dir / "204.md"
        exempt.write_text("### Exempt\n\n- Docs only (#204).\n", encoding="utf-8")

        res = _run_cli(
            "assemble",
            "--dir",
            str(self.frag_dir),
            "--changelog",
            str(self.changelog),
            cwd=self.root,
        )
        self.assertEqual(res.returncode, 1)
        self.assertIn("## [Unreleased]", res.stderr)
        self.assertTrue(exempt.exists())

    def test_assemble_release_only_keeps_clean_summary(self) -> None:
        (self.frag_dir / "300.md").write_text(
            "### Added\n\n- Add feature (#300).\n", encoding="utf-8"
        )
        res = _run_cli(
            "assemble",
            "--dir",
            str(self.frag_dir),
            "--changelog",
            str(self.changelog),
            cwd=self.root,
        )
        self.assertEqual(res.returncode, 0, res.stderr)
        self.assertIn("folded 1 fragment(s)", res.stdout)
        self.assertNotIn("exempt", res.stdout)
        self.assertIn("- Add feature (#300).", self.changelog.read_text(encoding="utf-8"))
        self.assertFalse((self.frag_dir / "300.md").exists())


class FoldCitationTests(unittest.TestCase):
    """A folded bullet cites its own PR once, as the terminal "(#N)"."""

    def setUp(self) -> None:
        directory = tempfile.TemporaryDirectory(prefix="masc-changelog-cite-")
        self.addCleanup(directory.cleanup)
        self.root = Path(directory.name)
        self.frag_dir = self.root / "changelog.d"
        self.frag_dir.mkdir()
        self.changelog = self.root / "CHANGELOG.md"
        self.changelog.write_text(CHANGELOG_TEMPLATE, encoding="utf-8")

    def fold(self, number: str, body: str) -> str:
        """Fold one fragment and return the resulting CHANGELOG text."""
        (self.frag_dir / f"{number}.md").write_text(body, encoding="utf-8")
        res = _run_cli(
            "assemble",
            "--dir",
            str(self.frag_dir),
            "--changelog",
            str(self.changelog),
            cwd=self.root,
        )
        self.assertEqual(res.returncode, 0, res.stderr)
        self.assertFalse((self.frag_dir / f"{number}.md").exists())
        return self.changelog.read_text(encoding="utf-8")

    def test_bare_number_ending_a_bullet_is_parenthesized_not_repeated(
        self,
    ) -> None:
        # v0.83.59 folded #58432 as "… receipts. #58432 (#58432)".
        content = self.fold(
            "58432",
            "### Added\n\n"
            "- Add a radio lane with themed wakes and durable playback receipts."
            " #58432\n",
        )
        self.assertIn(
            "- Add a radio lane with themed wakes and durable playback receipts."
            " (#58432)\n",
            content,
        )
        self.assertEqual(content.count("#58432"), 1)
        owners, _ = CF.index_entries(content.splitlines())
        self.assertIn(58432, owners)

    def test_bare_number_before_a_full_stop_also_moves_into_parentheses(
        self,
    ) -> None:
        content = self.fold(
            "301",
            "### Fixed\n\n- Keep the receipts of past moves #301.\n",
        )
        self.assertIn("- Keep the receipts of past moves (#301).\n", content)
        self.assertEqual(content.count("#301"), 1)

    def test_own_number_later_in_a_joint_list_moves_to_its_front(self) -> None:
        # Review of #58496: 348.md ending "(#347, #348)." folded as
        # "… (#347, #348). (#348)".
        content = self.fold(
            "348",
            "### Changed\n\n- Set it in runtime.toml (#347, #348).\n",
        )
        self.assertIn("- Set it in runtime.toml (#348, #347).\n", content)
        self.assertEqual(content.count("#348"), 1)
        owners, _ = CF.index_entries(content.splitlines())
        self.assertIn(348, owners)
        self.assertNotIn(347, owners)

    def test_citation_written_earlier_in_the_bullet_moves_to_its_end(self) -> None:
        # v0.83.59 folded #58413 as "… \"slack direct messages —\" (#58413). The
        # direct-messages file … a presence failure (#58413)".
        content = self.fold(
            "58413",
            "### Added\n\n"
            "- A Keeper bound only by direct messages can read the `slack` lane"
            " as \"slack direct messages —\" (#58413). A read error shows as a"
            " presence failure.\n",
        )
        self.assertIn(
            "- A Keeper bound only by direct messages can read the `slack` lane"
            " as \"slack direct messages —\". A read error shows as a presence"
            " failure. (#58413)\n",
            content,
        )
        self.assertEqual(content.count("#58413"), 1)
        owners, _ = CF.index_entries(content.splitlines())
        self.assertIn(58413, owners)

    def test_citation_glued_to_a_korean_sentence_moves_to_its_end(self) -> None:
        content = self.fold(
            "302",
            "### Upgrade notes\n\n"
            "- 슬랙 앱에 `reactions:write` 범위를 더하고 다시 설치하세요(#302)."
            " 그 전까지 슬랙은 반응을 거절합니다.\n",
        )
        self.assertIn(
            "- 슬랙 앱에 `reactions:write` 범위를 더하고 다시 설치하세요."
            " 그 전까지 슬랙은 반응을 거절합니다. (#302)\n",
            content,
        )
        self.assertEqual(content.count("#302"), 1)

    def test_leading_citation_moves_to_the_end_of_the_bullet(self) -> None:
        content = self.fold("303", "### Added\n\n- (#303) Add a lane.\n")
        self.assertIn("- Add a lane. (#303)\n", content)
        self.assertEqual(content.count("#303"), 1)

    def test_citation_earlier_and_at_the_end_leaves_only_the_last(self) -> None:
        content = self.fold("304", "### Fixed\n\n- First (#304). Second (#304)\n")
        self.assertIn("- First. Second (#304)\n", content)
        self.assertEqual(content.count("#304"), 1)

    def test_number_named_inside_a_sentence_stays_and_the_end_is_cited(
        self,
    ) -> None:
        # "a build before #N" names the build; it is not the citation.
        content = self.fold(
            "305",
            "### Upgrade notes\n\n"
            "- A build before #305 refuses these records. Clear pending turns"
            " before rolling back.\n",
        )
        self.assertIn(
            "- A build before #305 refuses these records. Clear pending turns"
            " before rolling back. (#305)\n",
            content,
        )
        self.assertEqual(content.count("#305"), 2)

    def test_another_pr_at_the_end_is_kept_and_the_owner_is_appended(self) -> None:
        content = self.fold(
            "306",
            "### Fixed\n\n- Lands the wiring of #306 after the earlier change"
            " (#400).\n",
        )
        self.assertIn(
            "- Lands the wiring of #306 after the earlier change (#400). (#306)\n",
            content,
        )
        owners, _ = CF.index_entries(content.splitlines())
        self.assertIn(306, owners)
        self.assertNotIn(400, owners)

    def test_every_bullet_of_a_fragment_ends_with_its_single_citation(
        self,
    ) -> None:
        content = self.fold(
            "307",
            "### Added\n\n- One lane (#307).\n\n### Fixed\n\n- Two lanes #307\n",
        )
        self.assertIn("- One lane (#307).\n", content)
        self.assertIn("- Two lanes (#307)\n", content)
        self.assertEqual(content.count("#307"), 2)
        owners, _ = CF.index_entries(content.splitlines())
        self.assertIn(307, owners)


CHANGELOG_WITH_SECTION = (
    "# Changelog\n\n"
    "## [Unreleased]\n\n"
    "## [0.2.0] - 2026-02-02\n\n"
    "### Summary\n\n"
    "- Ships two fixes (#1).\n"
    "\n"
    "### Added\n\n"
    "- Existing feature (#2).\n"
    "\n"
    "### Changed\n\n"
    "- TBD\n"
    "\n"
    "### Deprecated\n\n"
    "- TBD\n"
    "\n"
    "## [0.1.0] - 2026-01-01\n\n"
    "### Fixed\n\n"
    "- First (#3).\n"
)


class FoldedTests(unittest.TestCase):
    """`folded`: a fragment already owning a CHANGELOG entry is history."""

    def setUp(self) -> None:
        directory = tempfile.TemporaryDirectory(prefix="masc-changelog-folded-")
        self.addCleanup(directory.cleanup)
        self.root = Path(directory.name)
        self.frag_dir = self.root / "changelog.d"
        self.frag_dir.mkdir()
        (self.frag_dir / "README.md").write_text("readme\n", encoding="utf-8")
        self.changelog = self.root / "CHANGELOG.md"
        self.changelog.write_text(
            "# Changelog\n\n"
            "## [Unreleased]\n\n"
            "## [0.1.0] - 2026-01-01\n\n"
            "### Fixed\n\n"
            "- Resolved the race (#10).\n"
            "- Hardened the retry path (#12, fixes #11).\n",
            encoding="utf-8",
        )
        for number in (10, 11, 12):
            (self.frag_dir / f"{number}.md").write_text(
                f"### Fixed\n\n- Fix {number} (#{number}).\n", encoding="utf-8"
            )

    def folded(self, *extra: str) -> subprocess.CompletedProcess[str]:
        return _run_cli(
            "folded", "--dir", str(self.frag_dir), "--changelog", str(self.changelog),
            *extra, cwd=self.root,
        )

    def test_owner_citation_counts_passing_mention_does_not(self) -> None:
        res = self.folded()
        self.assertEqual(res.returncode, 0, res.stderr)
        # #10 and #12 own entries; #11 is named inside #12's entry only.
        self.assertIn("changelog.d/10.md", res.stdout)
        self.assertIn("changelog.d/12.md", res.stdout)
        self.assertIn("CHANGELOG.md:9", res.stdout)
        self.assertNotIn("changelog.d/11.md", res.stdout)
        self.assertIn("2 fragment(s) already folded", res.stdout)
        self.assertIn("1 not folded", res.stdout)

    def test_old_format_requires_all_entries_in_one_release_before_delete(self) -> None:
        fragment = self.frag_dir / "42.md"
        fragment.write_text("### Fixed\n\n- Restore output (RC 17, #42).\n"
                            "### Added\n\n- For #42 expose progress.\n")
        before = ("## [0.2.0]\n\n### Fixed\n- Restore output (RC 17, #42).\n"
                  "## [0.1.0]\n\n### Added\n- For #42 expose progress.\n")
        self.changelog.write_text(before)
        partial = self.folded("--delete")
        self.assertEqual(partial.returncode, 0, partial.stderr)
        self.assertTrue(fragment.exists())

        self.changelog.write_text(before.replace("## [0.1.0]\n", ""))
        complete = self.folded("--strict")
        self.assertEqual(complete.returncode, 3, complete.stdout + complete.stderr)
        self.assertIn("42.md", complete.stdout)
        self.assertIn("## [0.2.0]", complete.stdout)
        self.assertTrue(fragment.exists())
        cleaned = self.folded("--delete")
        self.assertEqual(cleaned.returncode, 0, cleaned.stderr)
        self.assertFalse(fragment.exists())

    def test_old_fold_preserves_different_literal_text(self) -> None:
        fragment = self.frag_dir / "42.md"
        fragment.write_text("### Fixed\n\n- In #42 the output is `a  b`.\n")
        self.changelog.write_text("## [Unreleased]\n\n## [0.2.0]\n\n### Fixed\n"
                                  "- In #42 the output is `a b`.\n")
        cleaned = self.folded("--delete")
        self.assertEqual(cleaned.returncode, 0, cleaned.stderr)
        self.assertTrue(fragment.exists())
        assembled = _run_cli("assemble", "--into", "0.2.0", cwd=self.root)
        self.assertEqual(assembled.returncode, 0, assembled.stderr)
        self.assertIn("the output is `a  b`.", self.changelog.read_text())
        self.assertIn("the output is `a b`.", self.changelog.read_text())

    def test_strict_exits_3_while_any_remain_and_zero_after_delete(self) -> None:
        strict = self.folded("--strict")
        self.assertEqual(strict.returncode, 3, strict.stderr)
        deleted = self.folded("--delete")
        self.assertEqual(deleted.returncode, 0, deleted.stderr)
        self.assertIn(f"deleted {self.frag_dir / '10.md'}", deleted.stdout)
        self.assertFalse((self.frag_dir / "10.md").exists())
        self.assertFalse((self.frag_dir / "12.md").exists())
        self.assertTrue((self.frag_dir / "11.md").exists())
        again = self.folded("--strict")
        self.assertEqual(again.returncode, 0, again.stderr)
        self.assertIn("0 fragment(s) already folded", again.stdout)


class AssembleIntoTests(unittest.TestCase):
    """`assemble --into V`: fold straight into the existing [V] section."""

    def setUp(self) -> None:
        directory = tempfile.TemporaryDirectory(prefix="masc-changelog-into-")
        self.addCleanup(directory.cleanup)
        self.root = Path(directory.name)
        self.frag_dir = self.root / "changelog.d"
        self.frag_dir.mkdir()
        (self.frag_dir / "README.md").write_text("readme\n", encoding="utf-8")
        self.changelog = self.root / "CHANGELOG.md"
        self.changelog.write_text(CHANGELOG_WITH_SECTION, encoding="utf-8")

    def assemble_into(self, version: str, *extra: str) -> subprocess.CompletedProcess[str]:
        return _run_cli(
            "assemble", "--dir", str(self.frag_dir), "--changelog", str(self.changelog),
            "--into", version, *extra, cwd=self.root,
        )

    def section_body(self, heading: str) -> str:
        text = self.changelog.read_text(encoding="utf-8")
        start = text.index(f"## [{heading}]")
        end = text.find("## [", start + 1)
        return text[start:] if end == -1 else text[start:end]

    def test_appends_within_existing_sections_and_keeps_heading_order(self) -> None:
        (self.frag_dir / "5.md").write_text(
            "### Added\n\n- New feature (#5).\n\n### Fixed\n\n- Repair (#5).\n",
            encoding="utf-8",
        )
        res = self.assemble_into("0.2.0")
        self.assertEqual(res.returncode, 0, res.stderr)
        self.assertIn("folded 1 fragment(s) into ## [0.2.0]", res.stdout)
        body = self.section_body("0.2.0")
        # The hand-written summary stays first; Added appends, Fixed is new.
        self.assertLess(body.index("### Summary"), body.index("### Added"))
        self.assertLess(body.index("### Added"), body.index("### Changed"))
        self.assertLess(body.index("### Deprecated"), body.index("### Fixed"))
        self.assertIn("- Existing feature (#2).", body)
        self.assertLess(body.index("- Existing feature (#2)."), body.index("- New feature (#5)."))
        # The untouched TBD-only sections keep their placeholders.
        self.assertIn("- TBD", body)

    def test_tbd_placeholder_replaced_only_where_real_bullets_arrive(self) -> None:
        (self.frag_dir / "6.md").write_text(
            "### Changed\n\n- Real change (#6).\n", encoding="utf-8"
        )
        res = self.assemble_into("0.2.0")
        self.assertEqual(res.returncode, 0, res.stderr)
        body = self.section_body("0.2.0")
        self.assertIn("### Changed\n\n- Real change (#6).\n", body)
        self.assertNotIn("### Changed\n\n- TBD", body)
        self.assertIn("### Deprecated\n\n- TBD\n", body)

    def test_moves_unreleased_bullets_and_empties_unreleased(self) -> None:
        self.changelog.write_text(
            "# Changelog\n\n"
            "## [Unreleased]\n\n"
            "### Fixed\n\n"
            "- Waiting fix (#7).\n\n"
            "## [0.2.0] - 2026-02-02\n\n"
            "### Added\n\n"
            "- Existing feature (#2).\n",
            encoding="utf-8",
        )
        (self.frag_dir / "8.md").write_text(
            "### Fixed\n\n- Later fix (#8).\n", encoding="utf-8"
        )
        res = self.assemble_into("0.2.0")
        self.assertEqual(res.returncode, 0, res.stderr)
        self.assertIn("moved 1 [Unreleased] bullet(s)", res.stdout)
        self.assertIn("- Waiting fix (#7).", self.section_body("0.2.0"))
        self.assertIn("- Later fix (#8).", self.section_body("0.2.0"))
        self.assertLess(
            self.section_body("0.2.0").index("- Waiting fix (#7)."),
            self.section_body("0.2.0").index("- Later fix (#8)."),
        )
        text = self.changelog.read_text(encoding="utf-8")
        unreleased = text[text.index("## [Unreleased]"):text.index("## [0.2.0]")]
        self.assertNotIn("- ", unreleased)

    def test_dedupes_a_bullet_the_section_already_carries(self) -> None:
        (self.frag_dir / "2.md").write_text(
            "### Added\n\n- Existing feature (#2).\n", encoding="utf-8"
        )
        res = self.assemble_into("0.2.0")
        self.assertEqual(res.returncode, 0, res.stderr)
        self.assertEqual(self.section_body("0.2.0").count("- Existing feature (#2)."), 1)

    def test_bullet_ending_in_a_code_block_keeps_its_fence_and_owner(self) -> None:
        # The citation sits before the block, so the fold must append one; the
        # closing fence it would land on has to stay a bare fence (#60801).
        (self.frag_dir / "9.md").write_text(
            "### Fixed\n\n"
            "- Delete the stale rows with `sqlite3` (#9):\n"
            "  ```sql\n"
            "  DELETE FROM forks WHERE ticket IN unread;\n"
            "  ```\n\n"
            "- A later bullet stays outside the block (#9).\n",
            encoding="utf-8",
        )
        res = self.assemble_into("0.2.0")
        self.assertEqual(res.returncode, 0, res.stderr)
        body = self.section_body("0.2.0")
        fences = [line for line in body.splitlines() if "```" in line]
        self.assertEqual(fences, ["  ```sql", "  ```"])
        owners, _ = CF.index_entries(body.splitlines())
        self.assertIn(9, owners)
        bullet = body[body.index("- Delete the stale rows"):body.index("- A later bullet")]
        self.assertTrue(CF.OWNER_CITE.search(bullet.rstrip().splitlines()[-1]))

    def test_missing_target_section_fails_closed_and_keeps_fragments(self) -> None:
        fragment = self.frag_dir / "9.md"
        fragment.write_text("### Fixed\n\n- Repair (#9).\n", encoding="utf-8")
        before = self.changelog.read_bytes()
        res = self.assemble_into("9.9.9")
        self.assertEqual(res.returncode, 1)
        self.assertIn("no section '## [9.9.9]'", res.stderr)
        self.assertTrue(fragment.exists())
        self.assertEqual(self.changelog.read_bytes(), before)

    def test_into_unreleased_refused_and_nothing_is_touched(self) -> None:
        # The gap slice assumes the target section comes after [Unreleased];
        # --into Unreleased would silently reorder sections, so it must be
        # refused with fragments and changelog both intact.
        fragment = self.frag_dir / "21.md"
        fragment.write_text("### Fixed\n\n- Repair (#21).\n", encoding="utf-8")
        before = self.changelog.read_bytes()
        res = self.assemble_into("Unreleased")
        self.assertEqual(res.returncode, 1)
        self.assertIn("must come after '## [Unreleased]'", res.stderr)
        self.assertTrue(fragment.exists())
        self.assertEqual(self.changelog.read_bytes(), before)

    def test_assemble_replaces_changelog_atomically_and_leaves_no_temp(self) -> None:
        (self.frag_dir / "22.md").write_text(
            "### Added\n\n- Atomic fold (#22).\n", encoding="utf-8"
        )
        res = self.assemble_into("0.2.0")
        self.assertEqual(res.returncode, 0, res.stderr)
        self.assertIn("- Atomic fold (#22).", self.section_body("0.2.0"))
        # The fold went through a sibling temp file and os.replace: no
        # *.tmp litter may survive a successful run.
        self.assertFalse((self.root / "CHANGELOG.md.tmp").exists())
        self.assertEqual(list(self.root.glob("*.tmp")), [])

    def test_exempt_only_deletes_and_leaves_changelog_unchanged(self) -> None:
        (self.frag_dir / "4.md").write_text(
            "### Exempt\n\n- Docs only (#4).\n", encoding="utf-8"
        )
        before = self.changelog.read_bytes()
        res = self.assemble_into("0.2.0")
        self.assertEqual(res.returncode, 0, res.stderr)
        self.assertIn("removed 1 exempt fragment(s)", res.stdout)
        self.assertIn("unchanged", res.stdout)
        self.assertEqual(self.changelog.read_bytes(), before)
        self.assertFalse((self.frag_dir / "4.md").exists())


class MissingAndBumpIntegrationTests(unittest.TestCase):
    def setUp(self) -> None:
        directory = tempfile.TemporaryDirectory(prefix="masc-changelog-missing-")
        self.addCleanup(directory.cleanup)
        self.root = Path(directory.name)
        self.env = {
            "PATH": os.environ["PATH"],
            "HOME": str(self.root),
            "GIT_CONFIG_GLOBAL": os.devnull,
            "GIT_CONFIG_NOSYSTEM": "1",
            "GIT_AUTHOR_NAME": "changelog test",
            "GIT_AUTHOR_EMAIL": "changelog-test@example.invalid",
            "GIT_COMMITTER_NAME": "changelog test",
            "GIT_COMMITTER_EMAIL": "changelog-test@example.invalid",
        }
        self._git("init", "--quiet", "--initial-branch=main")
        (self.root / "scripts").mkdir()
        for name in ("bump-version.sh", "changelog-fragments.py"):
            shutil.copy2(SCRIPTS / name, self.root / "scripts" / name)
        self._write("scripts/changelog-fragments-exempt.txt", "# legacy\n50001  # legacy docs\n")
        self._write("CHANGELOG.md", CHANGELOG_TEMPLATE)
        self._write("changelog.d/README.md", "fragments\n")
        self._write("dune-project", "(lang dune 3.0)\n(version 0.1.0)\n")
        self.base = self._commit("chore(release): bump version to 0.1.0 (#1)")
        self._git("tag", "v0.1.0")

    def _git(self, *args: str) -> str:
        return subprocess.run(
            ["git", *args],
            cwd=self.root,
            env=self.env,
            text=True,
            capture_output=True,
            check=True,
        ).stdout.strip()

    def _write(self, rel: str, text: str) -> None:
        path = self.root / rel
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_text(text, encoding="utf-8")

    def _commit(self, subject: str) -> str:
        self._git("add", "--all")
        self._git("commit", "--quiet", "--allow-empty", "-m", subject)
        return self._git("rev-parse", "HEAD")

    def test_missing_strict_accepts_per_pr_exempt_and_legacy_and_rejects_unexempt(self) -> None:
        # PR #50001: legacy exempt file (no changelog.d/50001.md)
        self._write("docs/legacy.md", "legacy\n")
        self._commit("docs: legacy exemption (#50001)")

        # PR #54014: per-PR ### Exempt fragment
        self._write("docs/per-pr.md", "per-pr\n")
        self._write(
            "changelog.d/54014.md",
            "### Exempt\n\n- Docs only: per-PR exemption (#54014).\n",
        )
        self._commit("docs: per-PR exemption (#54014)")

        res_ok = subprocess.run(
            [
                sys.executable,
                "scripts/changelog-fragments.py",
                "missing",
                "--base",
                self.base,
                "--dir",
                "changelog.d",
                "--strict",
            ],
            cwd=self.root,
            env=self.env,
            text=True,
            capture_output=True,
        )
        self.assertEqual(res_ok.returncode, 0, res_ok.stdout + res_ok.stderr)
        self.assertIn("#50001", res_ok.stdout)
        self.assertIn("(exempt)", res_ok.stdout)
        self.assertNotIn("#54014", res_ok.stdout)

        # PR #54099: neither fragment nor legacy exemption -> exit 3
        self._write("src/untracked.txt", "oops\n")
        self._commit("feat: untracked change (#54099)")
        res_fail = subprocess.run(
            [
                sys.executable,
                "scripts/changelog-fragments.py",
                "missing",
                "--base",
                self.base,
                "--dir",
                "changelog.d",
                "--strict",
            ],
            cwd=self.root,
            env=self.env,
            text=True,
            capture_output=True,
        )
        self.assertEqual(res_fail.returncode, 3, res_fail.stdout + res_fail.stderr)
        self.assertIn("#54099", res_fail.stdout)

    def test_missing_strict_accepts_folded_owners_and_commit_exempt_but_rejects_unrecorded(
        self,
    ) -> None:
        # PR #54101: merged with fragment, then folded into CHANGELOG.md and deleted.
        self._write("src/a.txt", "a\n")
        self._write(
            "changelog.d/54101.md",
            "### Fixed\n\n- Fix parser edge case (#54101).\n",
        )
        self._commit("fix: parser edge case (#54101)")

        # PR #54102: merged with ### Exempt fragment, later deleted during fold.
        self._write("docs/note.md", "note\n")
        self._write(
            "changelog.d/54102.md",
            "### Exempt\n\n- Docs only: note update (#54102).\n",
        )
        self._commit("docs: note update (#54102)")

        # Simulate a post-cut fold PR that folds #54101 into CHANGELOG.md (with a
        # passing mention of #54103), deletes both fragments, and carries its own
        # ### Exempt fragment.
        changelog_text = (self.root / "CHANGELOG.md").read_text(encoding="utf-8")
        self._write(
            "CHANGELOG.md",
            changelog_text.replace(
                "## [Unreleased]\n",
                "## [Unreleased]\n\n### Fixed\n\n"
                "- Fix parser edge case (related to #54103) (#54101).\n",
                1,
            ),
        )
        (self.root / "changelog.d/54101.md").unlink()
        (self.root / "changelog.d/54102.md").unlink()
        self._write(
            "changelog.d/54105.md",
            "### Exempt\n\n- Fold post-cut fragments (#54105).\n",
        )
        self._commit("docs(changelog): fold post-cut fragments (#54105)")

        res_ok = subprocess.run(
            [
                sys.executable,
                "scripts/changelog-fragments.py",
                "missing",
                "--base",
                self.base,
                "--dir",
                "changelog.d",
                "--strict",
            ],
            cwd=self.root,
            env=self.env,
            text=True,
            capture_output=True,
        )
        self.assertEqual(res_ok.returncode, 0, res_ok.stdout + res_ok.stderr)
        self.assertNotIn("#54101", res_ok.stdout)
        self.assertNotIn("#54102", res_ok.stdout)
        self.assertNotIn("#54105", res_ok.stdout)

        # Counterexample 1: PR #54103 has no fragment and is only passing-mentioned
        # inside #54101's CHANGELOG entry -> must still exit 3.
        self._write("src/b.txt", "b\n")
        self._commit("fix: passing mention only (#54103)")

        # Counterexample 2: PR #54104 has no fragment and no CHANGELOG mention -> exit 3.
        self._write("src/c.txt", "c\n")
        self._commit("feat: completely unrecorded (#54104)")

        res_fail = subprocess.run(
            [
                sys.executable,
                "scripts/changelog-fragments.py",
                "missing",
                "--base",
                self.base,
                "--dir",
                "changelog.d",
                "--strict",
            ],
            cwd=self.root,
            env=self.env,
            text=True,
            capture_output=True,
        )
        self.assertEqual(res_fail.returncode, 3, res_fail.stdout + res_fail.stderr)
        self.assertIn("#54103", res_fail.stdout)
        self.assertIn("#54104", res_fail.stdout)
        self.assertNotIn("#54101", res_fail.stdout)
        self.assertNotIn("#54102", res_fail.stdout)

    def test_bump_version_end_to_end_mixed_release_and_exempt(self) -> None:
        self._write("src/fix.txt", "fix\n")
        self._write(
            "changelog.d/54010.md",
            "### Fixed\n\n- Fix timeout handling (#54010).\n",
        )
        self._commit("fix: timeout handling (#54010)")

        self._write("docs/guide.md", "guide\n")
        self._write(
            "changelog.d/54014.md",
            "### Exempt\n\n- Docs only: update guide (#54014).\n",
        )
        self._commit("docs: update guide (#54014)")

        res = subprocess.run(
            ["bash", "scripts/bump-version.sh", "0.2.0"],
            cwd=self.root,
            env=self.env,
            text=True,
            capture_output=True,
        )
        self.assertEqual(res.returncode, 0, res.stdout + res.stderr)
        changelog = (self.root / "CHANGELOG.md").read_text(encoding="utf-8")
        self.assertIn("- Fix timeout handling (#54010).", changelog)
        self.assertNotIn("Exempt", changelog)
        self.assertNotIn("#54014", changelog)
        self.assertFalse((self.root / "changelog.d" / "54010.md").exists())
        self.assertFalse((self.root / "changelog.d" / "54014.md").exists())

    def test_bump_version_end_to_end_exempt_only_and_malformed_exempt(self) -> None:
        self._write("docs/only.md", "only\n")
        self._write(
            "changelog.d/54020.md",
            "### Exempt\n\n- (#54020).\n",
        )
        self._commit("docs: bad exempt (#54020)")

        bad = subprocess.run(
            ["bash", "scripts/bump-version.sh", "0.2.0"],
            cwd=self.root,
            env=self.env,
            text=True,
            capture_output=True,
        )
        self.assertEqual(bad.returncode, 1)
        self.assertIn("exempt bullet must state a reason", bad.stderr)
        self.assertEqual(self._git("status", "--porcelain"), "")

        self._write(
            "changelog.d/54020.md",
            "### Exempt\n\n- Docs only: add doc note (#54020).\n",
        )
        self._commit("docs: fix exempt reason (#54020)")

        good = subprocess.run(
            ["bash", "scripts/bump-version.sh", "0.2.0"],
            cwd=self.root,
            env=self.env,
            text=True,
            capture_output=True,
        )
        self.assertEqual(good.returncode, 0, good.stdout + good.stderr)
        self.assertFalse((self.root / "changelog.d" / "54020.md").exists())
        changelog = (self.root / "CHANGELOG.md").read_text(encoding="utf-8")
        self.assertNotIn("Exempt", changelog)
        self.assertNotIn("#54020", changelog)


    def test_bump_folds_straight_into_the_version_section(self) -> None:
        self._write("src/fix.txt", "fix\n")
        self._write(
            "changelog.d/54011.md",
            "### Fixed\n\n- Repair the fold base scan (#54011).\n",
        )
        self._commit("fix: fold base scan (#54011)")

        res = subprocess.run(
            ["bash", "scripts/bump-version.sh", "0.2.0"],
            cwd=self.root, env=self.env, text=True, capture_output=True,
        )
        self.assertEqual(res.returncode, 0, res.stdout + res.stderr)
        changelog = (self.root / "CHANGELOG.md").read_text(encoding="utf-8")
        self.assertIn("## [0.2.0]", changelog)
        self.assertIn("- Repair the fold base scan (#54011).", changelog)
        # The entry sits in the release section, not in [Unreleased].
        section = changelog[changelog.index("## [0.2.0]"):changelog.index("## [0.1.0]")]
        self.assertIn("- Repair the fold base scan (#54011).", section)
        unreleased = changelog[: changelog.index("## [0.2.0]")]
        self.assertNotIn("- ", unreleased)
        self.assertNotIn("- TBD", changelog)
        self.assertFalse((self.root / "changelog.d" / "54011.md").exists())

    def test_bump_refuses_while_a_fragment_is_already_folded(self) -> None:
        # A release folded elsewhere left the fragment behind while its entry
        # is already in CHANGELOG.md: folding again would duplicate it.
        self._write(
            "CHANGELOG.md",
            "# Changelog\n\n## [Unreleased]\n\n## [0.1.0] - 2026-01-01\n\n"
            "### Fixed\n\n- Already shipped (#54030).\n",
        )
        self._write(
            "changelog.d/54030.md",
            "### Fixed\n\n- Already shipped (#54030).\n",
        )
        self._commit("fix: already shipped elsewhere (#54030)")

        res = subprocess.run(
            ["bash", "scripts/bump-version.sh", "0.2.0"],
            cwd=self.root, env=self.env, text=True, capture_output=True,
        )
        self.assertEqual(res.returncode, 1, res.stdout)
        self.assertIn("already folded into CHANGELOG.md", res.stderr)
        self.assertIn("changelog.d/54030.md", res.stderr)
        self.assertEqual(self._git("status", "--porcelain"), "")
        self.assertTrue((self.root / "changelog.d" / "54030.md").exists())



class ReleaseCoverageTests(unittest.TestCase):
    """Post-cut RC guard: every non-exempt PR merged after the version cut
    must appear in CHANGELOG.md's `## [<version>]` section."""

    def setUp(self) -> None:
        self._tmp = tempfile.TemporaryDirectory()
        self.root = Path(self._tmp.name)
        self.env = {
            **os.environ,
            "GIT_AUTHOR_NAME": "test",
            "GIT_AUTHOR_EMAIL": "test@example.com",
            "GIT_COMMITTER_NAME": "test",
            "GIT_COMMITTER_EMAIL": "test@example.com",
        }
        self._git("init", "-b", "main")
        self._write("dune-project", "(lang dune 3.16)\n(version 0.80.0)\n")
        self._write(
            "CHANGELOG.md",
            "# Changelog\n\n## [Unreleased]\n\n## [0.80.0] - 2026-11-22\n\n"
            "### Fixed\n\n- Previous release entry (#54400).\n",
        )
        self._write("changelog.d/README.md", "# Fragments\n")
        self._commit("chore(release): v0.80.0 (#54423)")
        # Cut v0.81.0 (modeled on ba8eb25b / #54443).
        self._write("dune-project", "(lang dune 3.16)\n(version 0.81.0)\n")
        self._write(
            "CHANGELOG.md",
            "# Changelog\n\n## [Unreleased]\n\n## [0.81.0] - 2026-11-23\n\n"
            "### Fixed\n\n- Initial 0.81.0 fix (#54436).\n\n"
            "## [0.80.0] - 2026-11-22\n\n"
            "### Fixed\n\n- Previous release entry (#54400).\n",
        )
        self._commit("chore(release): bump version to 0.81.0 and assemble CHANGELOG (#54443)")
        self.cut_sha = self._git("rev-parse", "HEAD").strip()

    def tearDown(self) -> None:
        self._tmp.cleanup()

    def _git(self, *args: str) -> str:
        return subprocess.run(
            ["git", *args],
            cwd=self.root,
            env=self.env,
            text=True,
            capture_output=True,
            check=True,
        ).stdout

    def _write(self, rel: str, text: str) -> None:
        path = self.root / rel
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_text(text, encoding="utf-8")

    def _commit(self, subject: str) -> str:
        self._git("add", "-A")
        self._git("commit", "-m", subject)
        return self._git("rev-parse", "HEAD").strip()

    def _run_coverage(self, *extra: str, cwd: Path | None = None) -> subprocess.CompletedProcess[str]:
        return subprocess.run(
            [
                sys.executable,
                str(SCRIPTS / "changelog-fragments.py"),
                "release-coverage",
                "--version",
                "0.81.0",
                *extra,
            ],
            cwd=cwd or self.root,
            env=self.env,
            text=True,
            capture_output=True,
        )

    def test_fragmentless_merge_before_cut_requires_a_release_entry(self) -> None:
        self._write("lib/new.ml", "let enabled = true\n")
        self._commit("fix: enable feature (#54503)")
        log = self.root / "CHANGELOG.md"
        next_release = log.read_text().replace(
            "## [0.81.0]", "## [0.82.0]\n\n### Fixed\n\n## [0.81.0]", 1)
        self._write("CHANGELOG.md", next_release)
        self._write("dune-project", "(lang dune 3.16)\n(version 0.82.0)\n")
        self._commit("chore(release): bump version to 0.82.0 (#54504)")

        missing = self._run_coverage("--version", "0.82.0")
        self.assertEqual(missing.returncode, 1, missing.stdout + missing.stderr)
        self.assertIn("between version cuts", missing.stderr)
        self.assertIn("#54503", missing.stderr)
        self.assertNotIn("#54504", missing.stderr)

        self._write("CHANGELOG.md", next_release.replace(
            "### Fixed\n\n## [0.81.0]", "### Fixed\n\n- Enable feature (#54503).\n\n## [0.81.0]", 1))
        self._commit("record the missing entry")
        covered = self._run_coverage("--version", "0.82.0")
        self.assertEqual(covered.returncode, 0, covered.stdout + covered.stderr)

    def test_passing_reference_is_not_a_release_entry_but_own_fragment_folds(self) -> None:
        self._write("lib/new.ml", "let enabled = true\n")
        self._commit("fix: enable feature (#54503)")
        log = self.root / "CHANGELOG.md"
        log.write_text(log.read_text().replace(
            "Initial 0.81.0 fix (#54436).", "Follow-up to #54503 (#54436)."))
        self._commit("clarify the older entry")
        missing = self._run_coverage()
        self.assertEqual(missing.returncode, 1, missing.stdout + missing.stderr)
        self.assertIn("#54503", missing.stderr)

        # An existing fragment may cite its owner in prose. Its filename
        # still identifies the owner when the fold writes the release entry.
        self._write("changelog.d/54503.md", "### Fixed\n\n- Change #54503 adds the feature.\n")
        folded = _run_cli("assemble", "--into", "0.81.0", cwd=self.root)
        self.assertEqual(folded.returncode, 0, folded.stderr)
        self._commit("fold the actual change")
        good = self._run_coverage()
        self.assertEqual(good.returncode, 0, good.stdout + good.stderr)
        pre_fold = _run_cli("missing", "--base", self.cut_sha, "--strict", cwd=self.root)
        self.assertEqual(pre_fold.returncode, 0, pre_fold.stdout + pre_fold.stderr)

    def test_old_fold_matches_its_original_fragment_not_another_entry(self) -> None:
        bullet = "- Fix the banner regression (RC 123, #54503)."
        self._write("changelog.d/54503.md", "### Fixed\n\n" + bullet + "\n")
        self._commit("fix: restore the banner (#54503)")
        (self.root / "changelog.d/54503.md").unlink()
        log = self.root / "CHANGELOG.md"
        log.write_text(log.read_text().replace(
            "- Initial 0.81.0 fix (#54436).", bullet + "\n- Initial 0.81.0 fix (#54436)."))
        self._commit("fold the original entry verbatim")
        good = self._run_coverage()
        self.assertEqual(good.returncode, 0, good.stdout + good.stderr)
        self._write("changelog.d/54503.md", "### Fixed\n\n" + bullet + "\n")
        folded = _run_cli("assemble", "--into", "0.81.0", cwd=self.root)
        self.assertEqual(folded.returncode, 0, folded.stderr)
        self.assertEqual(log.read_text().count(bullet), 1)
        log.write_text(log.read_text().replace(bullet, "- A different change mentions #54503."))
        self._commit("replace the original entry with an incidental citation")
        bad = self._run_coverage()
        self.assertEqual(bad.returncode, 1, bad.stdout + bad.stderr)
        self.assertIn("#54503", bad.stderr)

    def test_release_verdict_follows_the_selected_commit(self) -> None:
        self._write("lib/a.ml", "let a = 1\n")
        self._commit("fix: first change (#54530)")
        self._write("lib/b.ml", "let b = 2\n")
        self._commit("fix: second change (#54531)")
        self._write("lib/c.ml", "let c = 3\n")
        incomplete = self._commit("chore: third change (#54532)")

        log = self.root / "CHANGELOG.md"
        log.write_text(log.read_text().replace(
            "Initial 0.81.0 fix (#54436).", "Fixes (#54436) and (#54530)."))
        self._write("changelog.d/54531.md", "### Exempt\n\n- Test only (#54531).\n")
        self._write("scripts/changelog-fragments-exempt.txt", "54532\n")
        repaired = self._commit("record both changes")
        old = self._run_coverage("--head", incomplete)
        self.assertEqual(old.returncode, 1, old.stdout + old.stderr)
        self.assertIn("#54530", old.stderr)
        self.assertIn("#54531", old.stderr)
        self.assertIn("#54532", old.stderr)
        self.assertIn("no fragment", old.stderr)

        (self.root / "changelog.d/54531.md").unlink()
        preview = self._run_coverage("--head", repaired, "--dir", str(self.root / "changelog.d"))
        self.assertEqual(preview.returncode, 1, preview.stdout + preview.stderr)
        self.assertIn("release-coverage preview FAILED", preview.stderr)
        self.assertIn("#54531", preview.stderr)
        self._git("restore", "changelog.d/54531.md")

        self._git("checkout", "--detach", incomplete)
        new = self._run_coverage("--head", repaired, cwd=self.root / "lib")
        self.assertEqual(new.returncode, 0, new.stdout + new.stderr)

    def test_fails_on_unrecorded_post_cut_pr_then_passes_after_fold(self) -> None:
        # Late PR #54500 lands after cut with an unfolded fragment (not in ## [0.81.0]).
        self._write("lib/schedule.ml", "let origin = `Requester\n")
        self._write(
            "changelog.d/54500.md",
            "### Fixed\n\n- Derive schedule origin from the requester (#54500).\n",
        )
        self._commit("fix(schedule): derive origin from requester (#54500)")

        bad = self._run_coverage()
        self.assertEqual(bad.returncode, 1, bad.stdout + bad.stderr)
        self.assertIn("release-coverage FAILED", bad.stderr)
        self.assertIn("#54500", bad.stderr)
        self.assertIn("unfolded fragment", bad.stderr)

        # Fold #54500 into ## [0.81.0] via assemble --into 0.81.0 and commit as
        # an exempt fold PR (#54505), matching the real v0.81.0 RC4 flow.
        fold = subprocess.run(
            [
                sys.executable,
                str(SCRIPTS / "changelog-fragments.py"),
                "assemble",
                "--dir",
                str(self.root / "changelog.d"),
                "--changelog",
                str(self.root / "CHANGELOG.md"),
                "--into",
                "0.81.0",
            ],
            cwd=self.root,
            env=self.env,
            text=True,
            capture_output=True,
            check=True,
        )
        self.assertEqual(fold.returncode, 0, fold.stdout + fold.stderr)
        self._write(
            "changelog.d/54505.md",
            "### Exempt\n\n- Changelog-only fold of #54500 into 0.81.0 (#54505).\n",
        )
        self._commit("docs(changelog): fold #54500 into the 0.81.0 section (#54505)")

        good = self._run_coverage()
        self.assertEqual(good.returncode, 0, good.stdout + good.stderr)
        self.assertIn("release-coverage OK", good.stdout)

        # Even if a later assemble deletes exempt fragment 54505.md from disk,
        # commit history still carries its `### Exempt` declaration.
        (self.root / "changelog.d" / "54505.md").unlink()
        self._write(
            "changelog.d/54508.md",
            "### Exempt\n\n- Prune exempt fragment (#54508).\n",
        )
        self._commit("chore(changelog): prune exempt fragment (#54508)")
        still_good = self._run_coverage()
        self.assertEqual(still_good.returncode, 0, still_good.stdout + still_good.stderr)

    def _merge_before_cut(self, rel: str, text: str, subject: str) -> None:
        """Replay the cut on top of one more merged change."""
        self._git("reset", "--hard", "HEAD~1")
        self._write(rel, text)
        self._commit(subject)
        self._git("cherry-pick", self.cut_sha)
        self.cut_sha = self._git("rev-parse", "HEAD").strip()

    def test_fails_on_fragment_merged_just_before_the_cut(self) -> None:
        # v0.83.12: #55517 landed before the bump squash, so the cut tree kept
        # its fragment and the post-cut range was empty.
        self._merge_before_cut(
            "changelog.d/54440.md",
            "### Fixed\n\n- Copy every Pele module (#54440).\n",
            "fix(install): copy every module (#54440)",
        )

        bad = self._run_coverage()
        self.assertEqual(bad.returncode, 1, bad.stdout + bad.stderr)
        self.assertIn("1 unfolded file(s) remain", bad.stderr)
        self.assertIn("changelog.d/54440.md", bad.stderr)
        self.assertNotIn("post-cut pull request(s)", bad.stderr)

        # Folding it, in a fold PR that carries its own exemption, passes.
        subprocess.run(
            [
                sys.executable,
                str(SCRIPTS / "changelog-fragments.py"),
                "assemble",
                "--dir",
                str(self.root / "changelog.d"),
                "--changelog",
                str(self.root / "CHANGELOG.md"),
                "--into",
                "0.81.0",
            ],
            cwd=self.root,
            env=self.env,
            text=True,
            capture_output=True,
            check=True,
        )
        self._write(
            "changelog.d/54441.md",
            "### Exempt\n\n- Changelog-only fold of #54440 (#54441).\n",
        )
        self._commit("docs(changelog): fold #54440 into the 0.81.0 section (#54441)")

        good = self._run_coverage()
        self.assertEqual(good.returncode, 0, good.stdout + good.stderr)
        self.assertIn("release-coverage OK", good.stdout)

    def test_fails_on_leftover_file_even_when_the_section_cites_it(self) -> None:
        self._write(
            "changelog.d/54436.md",
            "### Fixed\n\n- Initial 0.81.0 fix (#54436).\n",
        )
        self._write("changelog.d/notes.md", "scratch\n")
        self._commit("chore(changelog): leave files behind (#54436)")

        res = self._run_coverage()
        self.assertEqual(res.returncode, 1, res.stdout + res.stderr)
        self.assertIn("2 unfolded file(s) remain", res.stderr)
        self.assertIn("changelog.d/54436.md", res.stderr)
        self.assertIn("changelog.d/notes.md", res.stderr)

    def test_malformed_exempt_fragment_does_not_pass(self) -> None:
        # Only a valid exemption may stay in the tagged tree: the number in the
        # file name must be cited, with a reason, and no release section mixed in.
        malformed = {
            "changelog.d/54460.md": "### Exempt\n\n- (#54460).\n",
            "changelog.d/54461.md": "### Exempt\n\n- Docs only (#54460).\n",
            "changelog.d/54462.md": (
                "### Exempt\n\n- Docs only (#54462).\n\n"
                "### Fixed\n\n- A fix (#54462).\n"
            ),
        }
        for rel, text in malformed.items():
            self._write(rel, text)
        self._commit("docs(changelog): leave malformed exemptions (#54460)")
        self._write(
            "changelog.d/54463.md",
            "### Exempt\n\n- Changelog files only (#54463).\n",
        )
        self._commit("docs(changelog): add a valid exemption (#54463)")

        res = self._run_coverage()
        self.assertEqual(res.returncode, 1, res.stdout + res.stderr)
        self.assertIn("3 unfolded file(s) remain", res.stderr)
        for rel in malformed:
            self.assertIn(rel, res.stderr)
        self.assertNotIn("changelog.d/54463.md", res.stderr)

    def test_reads_the_head_commit_tree_not_the_working_directory(self) -> None:
        self._write(
            "changelog.d/54450.md",
            "### Fixed\n\n- Not committed (#54450).\n",
        )

        res = self._run_coverage()
        self.assertEqual(res.returncode, 0, res.stdout + res.stderr)

    def test_fails_on_unfragmented_post_cut_pr(self) -> None:
        # Post-cut PR #54503 lands without any fragment and without CHANGELOG citation.
        self._write("test/test_wait.ml", "let () = ()\n")
        self._commit("fix(test): wait_until uses wall time (#54503)")

        res = self._run_coverage("--base", self.cut_sha)
        self.assertEqual(res.returncode, 1, res.stdout + res.stderr)
        self.assertIn("#54503", res.stderr)
        self.assertIn("no fragment", res.stderr)

    def test_refuses_an_explicit_cut_outside_the_selected_release(self) -> None:
        self._write("lib/missing.ml", "let missing = true\n")
        self._commit("fix: missing release entry (#54503)")
        for args, detail in (
            (("--base", "HEAD"), "version cut"),
            (("--base", "HEAD", "--head", "HEAD~1"), "ancestor"),
            (("--base", f"{self.cut_sha}^"), "version '0.80.0'"),
            (("--base", "HEAD~2", "--version", "0.80.0"), "version '0.81.0'"),
        ):
            with self.subTest(args=args):
                res = self._run_coverage(*args)
                self.assertEqual(res.returncode, 1, res.stdout + res.stderr)
                self.assertIn(detail, res.stderr)

    def test_explicit_version_cut_at_a_shallow_boundary(self) -> None:
        self._write("lib/missing.ml", "let missing = true\n")
        self._commit("fix: missing release entry (#54503)")
        with tempfile.TemporaryDirectory() as dest:
            shallow = Path(dest) / "clone"
            self._git("clone", "--quiet", "--depth", "2", self.root.as_uri(), str(shallow))
            result = self._run_coverage("--base", self.cut_sha, cwd=shallow)
            self.assertEqual(result.returncode, 1, result.stdout + result.stderr)
            self.assertIn("#54503", result.stderr)
            self.assertIn("visible range only", result.stderr)
            self.assertNotIn("REFUSED", result.stderr)

    def test_refuses_when_target_version_section_is_missing(self) -> None:
        self._write("dune-project", "(lang dune 3.16)\n(version 0.82.0)\n")
        self._commit("chore(release): bump dune-project without changelog section (#54600)")

        res = subprocess.run(
            [
                sys.executable,
                str(SCRIPTS / "changelog-fragments.py"),
                "release-coverage",
                "--version",
                "0.82.0",
                "--changelog",
                str(self.root / "CHANGELOG.md"),
                "--dir",
                str(self.root / "changelog.d"),
            ],
            cwd=self.root,
            env=self.env,
            text=True,
            capture_output=True,
        )
        self.assertEqual(res.returncode, 1, res.stdout + res.stderr)
        self.assertIn("no section '## [0.82.0]'", res.stderr)


class ReleaseCoverageShallowTests(unittest.TestCase):
    """release-coverage must refuse a shallow clone whose boundary truncates the range.

    2026-11-25 reproduction: a shallow release lane (`git rev-list --count HEAD`
    = 5) ran `release-coverage --base 97f7b5e4` and reported "3 post-cut pull
    request(s) merged ... are missing" where main carried 11 — a silently
    truncated count that reads as three quick folds.
    """

    def setUp(self) -> None:
        tmp = tempfile.TemporaryDirectory(prefix="masc-changelog-shallow-")
        self.addCleanup(tmp.cleanup)
        self.base = Path(tmp.name)
        self.root = self.base / "full"
        self.root.mkdir()
        self.env = dict(os.environ)
        self.env.update(
            {
                "GIT_AUTHOR_NAME": "test",
                "GIT_AUTHOR_EMAIL": "test@example.com",
                "GIT_COMMITTER_NAME": "test",
                "GIT_COMMITTER_EMAIL": "test@example.com",
            }
        )
        self._git(self.root, "init", "-b", "main")
        self._write(self.root, "dune-project", "(lang dune 3.16)\n(version 0.81.0)\n")
        self._write(
            self.root,
            "CHANGELOG.md",
            "# Changelog\n\n## [Unreleased]\n\n## [0.81.0] - 2026-11-24\n\n"
            "### Fixed\n\n- Initial 0.81.0 fix (#1).\n",
        )
        self._write(self.root, "changelog.d/README.md", "# Fragments\n")
        self._commit(self.root, "chore(release): bump version to 0.81.0 (#1)")
        self.cut_sha = self._git(self.root, "rev-parse", "HEAD").strip()
        self._write(self.root, "lib/a.ml", "let a = 1\n")
        self._commit(self.root, "fix(a): first post-cut fix (#2)")
        self._write(self.root, "lib/b.ml", "let b = 2\n")
        self._commit(self.root, "fix(b): second post-cut fix (#3)")

    def _git(self, root: Path, *args: str) -> str:
        return subprocess.run(
            ["git", *args],
            cwd=root,
            env=self.env,
            text=True,
            capture_output=True,
            check=True,
        ).stdout

    def _write(self, root: Path, rel: str, text: str) -> None:
        path = root / rel
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_text(text, encoding="utf-8")

    def _commit(self, root: Path, subject: str) -> str:
        self._git(root, "add", "-A")
        self._git(root, "commit", "-m", subject)
        return self._git(root, "rev-parse", "HEAD").strip()

    def _shallow_clone(self, depth: int) -> Path:
        dest = self.base / f"shallow{depth}"
        self._git(
            self.root,
            "clone",
            "--quiet",
            "--depth",
            str(depth),
            f"file://{self.root}",
            str(dest),
        )
        return dest

    def _run_coverage(self, cwd: Path, *extra: str) -> subprocess.CompletedProcess[str]:
        return subprocess.run(
            [
                sys.executable,
                str(SCRIPTS / "changelog-fragments.py"),
                "release-coverage",
                "--version",
                "0.81.0",
                "--changelog",
                str(cwd / "CHANGELOG.md"),
                "--dir",
                str(cwd / "changelog.d"),
                *extra,
            ],
            cwd=cwd,
            env=self.env,
            text=True,
            capture_output=True,
        )

    def test_refuses_when_boundary_truncates_range(self) -> None:
        shallow = self._shallow_clone(depth=1)
        res = self._run_coverage(shallow, "--base", self.cut_sha)
        self.assertNotEqual(res.returncode, 0, res.stdout + res.stderr)
        self.assertIn("release-coverage REFUSED", res.stderr)
        self.assertIn("shallow boundary", res.stderr)
        # No partial count may be reported as a fact.
        self.assertNotIn("post-cut pull request(s)", res.stderr)

    def test_shallow_tip_is_not_evidence_of_a_version_change(self) -> None:
        shallow = self._shallow_clone(depth=1)
        for args in ((), ("--base", "HEAD")):
            with self.subTest(args=args):
                res = self._run_coverage(shallow, *args)
                self.assertEqual(res.returncode, 1, res.stdout + res.stderr)
                self.assertIn("shallow boundary", res.stderr)
                self.assertIn("REFUSED", res.stderr)
                self.assertIn("complete clone", res.stderr)

    def test_unresolvable_ancestor_probe_returns_none_not_false(self) -> None:
        # A 40-hex SHA git does not know must surface as cannot-answer (None),
        # never as a plain False — verify_range_history refuses on None
        # from either side of the probe.
        self.assertIsNone(
            CF._git_is_ancestor("0123456789abcdef0123456789abcdef01234567", "HEAD")
        )

    def test_boundary_at_cut_still_counts_normally(self) -> None:
        # A boundary sitting at the cut commit itself leaves the walk complete.
        shallow = self._shallow_clone(depth=3)
        res = self._run_coverage(shallow, "--base", self.cut_sha)
        self.assertEqual(res.returncode, 1, res.stdout + res.stderr)
        self.assertNotIn("REFUSED", res.stderr)
        # Both post-cut squashes are counted — nothing was truncated.
        self.assertIn("2 post-cut pull request(s)", res.stderr)
        self.assertIn("#2", res.stderr)
        self.assertIn("#3", res.stderr)
        # The commit object records no parents: even without an explicit
        # cutoff, this shallow boundary proves the actual start of history.
        auto = self._run_coverage(shallow)
        self.assertEqual(auto.returncode, 1, auto.stdout + auto.stderr)
        self.assertIn("2 post-cut pull request(s)", auto.stderr)
        root_only = self._run_coverage(shallow, "--head", self.cut_sha, "--base", self.cut_sha)
        self.assertEqual(root_only.returncode, 0, root_only.stdout + root_only.stderr)


if __name__ == "__main__":
    unittest.main()
