"""Tests for optional changelog fragments, CI helper, and bump-version assembly."""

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
PR_CHECKER_PATH = SCRIPTS / "ci" / "pr_changelog_fragments.py"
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


class FragmentParseTests(unittest.TestCase):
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

    def test_descriptive_filename_without_pr_citation_is_valid(self) -> None:
        path = self.write_fragment(
            "fix-timeout.md",
            "### Fixed\n\n"
            "- Retry rate-limited calls using the provider Retry-After header\n"
            "  instead of dropping the candidate.\n",
        )
        sections = CF.parse_fragment(path)
        self.assertFalse(CF.is_exempt(sections))
        self.assertEqual(list(sections.keys()), ["Fixed"])
        self.assertEqual(len(sections["Fixed"]), 1)

        res = _run_cli("check-files", "changelog.d/fix-timeout.md", cwd=self.root)
        self.assertEqual(res.returncode, 0, res.stderr)
        self.assertIn("1 changed fragment(s) OK", res.stdout)

    def test_numeric_filename_works_with_or_without_citation(self) -> None:
        self.write_fragment("54014.md", "### Added\n\n- Support descriptive notes.\n")
        res = _run_cli("check-files", "changelog.d/54014.md", cwd=self.root)
        self.assertEqual(res.returncode, 0, res.stderr)

    def test_legacy_exempt_fragment_remains_accepted_for_cleanup(self) -> None:
        path = self.write_fragment(
            "54014.md",
            "### Exempt\n\n- Docs only: tighten wording (#54014).\n",
        )
        sections = CF.parse_fragment(path)
        self.assertTrue(CF.is_exempt(sections))
        res = _run_cli("check-files", "changelog.d/54014.md", cwd=self.root)
        self.assertEqual(res.returncode, 0, res.stderr)

    def test_exempt_mixed_with_release_section_rejected_both_orders(self) -> None:
        self.write_fragment(
            "mixed-a.md",
            "### Fixed\n\n- Fix bug.\n\n### Exempt\n\n- Docs only.\n",
        )
        res = _run_cli("check-files", "changelog.d/mixed-a.md", cwd=self.root)
        self.assertEqual(res.returncode, 1)
        self.assertIn("cannot be combined with release sections", res.stderr)
        self.assertIn("::error file=changelog.d/mixed-a.md,line=5::", res.stdout)

        self.write_fragment(
            "mixed-b.md",
            "### Exempt\n\n- Docs only.\n\n### Documentation\n\n- Update docs.\n",
        )
        res2 = _run_cli("check-files", "changelog.d/mixed-b.md", cwd=self.root)
        self.assertEqual(res2.returncode, 1)
        self.assertIn("cannot be combined with release sections", res2.stderr)
        self.assertIn("::error file=changelog.d/mixed-b.md,line=5::", res2.stdout)

    def test_invalid_filename_and_malformed_markdown_rejected(self) -> None:
        self.write_fragment("notes.txt", "### Fixed\n\n- Wrong extension.\n")
        res = _run_cli("check", "--dir", str(self.frag_dir), cwd=self.root)
        self.assertEqual(res.returncode, 1)
        self.assertIn("must be a .md file", res.stderr)
        (self.frag_dir / "notes.txt").unlink()

        self.write_fragment("bad-section.md", "### Unknown\n\n- Oops.\n")
        res2 = _run_cli("check-files", "changelog.d/bad-section.md", cwd=self.root)
        self.assertEqual(res2.returncode, 1)
        self.assertIn("::error file=changelog.d/bad-section.md,line=1::", res2.stdout)

        self.write_fragment("empty.md", "### Fixed\n")
        res3 = _run_cli("check-files", "changelog.d/empty.md", cwd=self.root)
        self.assertEqual(res3.returncode, 1)
        self.assertIn("no bullets", res3.stderr)

        self.write_fragment(
            "dup.md",
            "### Fixed\n\n- First.\n\n### Fixed\n\n- Second.\n",
        )
        res4 = _run_cli("check-files", "changelog.d/dup.md", cwd=self.root)
        self.assertEqual(res4.returncode, 1)
        self.assertIn("section 'Fixed' appears twice", res4.stderr)

    def test_readme_is_ignored_by_check_files(self) -> None:
        self.write_fragment("README.md", "# Readme\n")
        res = _run_cli("check-files", "changelog.d/README.md", cwd=self.root)
        self.assertEqual(res.returncode, 0, res.stderr)
        self.assertIn("no fragment to check", res.stdout)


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

    def test_assemble_folds_descriptive_and_numeric_and_drops_legacy_exempt(self) -> None:
        (self.frag_dir / "fix-race.md").write_text(
            "### Fixed\n\n- Resolve descriptive race condition.\n", encoding="utf-8"
        )
        (self.frag_dir / "100.md").write_text(
            "### Added\n\n- Add numeric entry (#100).\n", encoding="utf-8"
        )
        (self.frag_dir / "101.md").write_text(
            "### Exempt\n\n- Docs only (#101).\n", encoding="utf-8"
        )

        res = _run_cli(
            "assemble", "--dir", str(self.frag_dir),
            "--changelog", str(self.changelog), cwd=self.root,
        )
        self.assertEqual(res.returncode, 0, res.stderr)
        self.assertIn("folded 2 fragment(s)", res.stdout)
        self.assertIn("1 exempt removed", res.stdout)

        content = self.changelog.read_text(encoding="utf-8")
        self.assertIn("- Resolve descriptive race condition.\n", content)
        self.assertNotIn("#fix-race", content)
        self.assertIn("- Add numeric entry (#100).\n", content)
        self.assertNotIn("Exempt", content)
        self.assertNotIn("#101", content)
        self.assertFalse((self.frag_dir / "fix-race.md").exists())
        self.assertFalse((self.frag_dir / "100.md").exists())
        self.assertFalse((self.frag_dir / "101.md").exists())
        self.assertTrue((self.frag_dir / "README.md").exists())

    def test_assemble_exempt_only_leaves_changelog_byte_identical(self) -> None:
        (self.frag_dir / "201.md").write_text(
            "### Exempt\n\n- Comments only (#201).\n", encoding="utf-8"
        )
        before = self.changelog.read_bytes()

        res = _run_cli(
            "assemble", "--dir", str(self.frag_dir),
            "--changelog", str(self.changelog), cwd=self.root,
        )
        self.assertEqual(res.returncode, 0, res.stderr)
        self.assertIn("removed 1 exempt fragment(s)", res.stdout)
        self.assertEqual(self.changelog.read_bytes(), before)
        self.assertFalse((self.frag_dir / "201.md").exists())

    def test_assemble_exempt_only_fails_closed_on_malformed_changelog(self) -> None:
        self.changelog.write_text("# Changelog\n\n## [0.1.0] - 2026-01-01\n", encoding="utf-8")
        exempt = self.frag_dir / "204.md"
        exempt.write_text("### Exempt\n\n- Docs only (#204).\n", encoding="utf-8")

        res = _run_cli(
            "assemble", "--dir", str(self.frag_dir),
            "--changelog", str(self.changelog), cwd=self.root,
        )
        self.assertEqual(res.returncode, 1)
        self.assertIn("## [Unreleased]", res.stderr)
        self.assertTrue(exempt.exists())


class FoldCitationTests(unittest.TestCase):
    """Numeric fragments still normalize their terminal `(#N)` citation on fold."""

    def setUp(self) -> None:
        directory = tempfile.TemporaryDirectory(prefix="masc-changelog-cite-")
        self.addCleanup(directory.cleanup)
        self.root = Path(directory.name)
        self.frag_dir = self.root / "changelog.d"
        self.frag_dir.mkdir()
        self.changelog = self.root / "CHANGELOG.md"
        self.changelog.write_text(CHANGELOG_TEMPLATE, encoding="utf-8")

    def fold(self, filename: str, body: str) -> str:
        (self.frag_dir / filename).write_text(body, encoding="utf-8")
        res = _run_cli(
            "assemble", "--dir", str(self.frag_dir),
            "--changelog", str(self.changelog), cwd=self.root,
        )
        self.assertEqual(res.returncode, 0, res.stderr)
        self.assertFalse((self.frag_dir / filename).exists())
        return self.changelog.read_text(encoding="utf-8")

    def test_bare_number_ending_a_bullet_is_parenthesized_not_repeated(self) -> None:
        content = self.fold(
            "58432.md",
            "### Added\n\n- Add a radio lane with durable playback receipts. #58432\n",
        )
        self.assertIn("- Add a radio lane with durable playback receipts. (#58432)\n", content)
        self.assertEqual(content.count("#58432"), 1)

    def test_numeric_fragment_without_citation_gets_terminal_citation(self) -> None:
        content = self.fold("305.md", "### Fixed\n\n- Keep retry queue intact.\n")
        self.assertIn("- Keep retry queue intact. (#305)\n", content)

    def test_descriptive_fragment_keeps_text_verbatim(self) -> None:
        content = self.fold(
            "keep-retry-queue.md",
            "### Fixed\n\n- Keep retry queue intact.\n",
        )
        self.assertIn("- Keep retry queue intact.\n", content)
        self.assertNotIn("keep-retry-queue", content)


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
    """`folded` detects both PR-numbered and descriptive already-folded fragments."""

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
            "- Hardened the retry path (#12, fixes #11).\n"
            "- Descriptive fix already shipped.\n",
            encoding="utf-8",
        )
        for number in (10, 11, 12):
            (self.frag_dir / f"{number}.md").write_text(
                f"### Fixed\n\n- Fix {number} (#{number}).\n", encoding="utf-8"
            )
        (self.frag_dir / "desc-done.md").write_text(
            "### Fixed\n\n- Descriptive fix already shipped.\n", encoding="utf-8"
        )
        (self.frag_dir / "desc-new.md").write_text(
            "### Fixed\n\n- Brand new descriptive fix.\n", encoding="utf-8"
        )

    def folded(self, *extra: str) -> subprocess.CompletedProcess[str]:
        return _run_cli(
            "folded", "--dir", str(self.frag_dir), "--changelog", str(self.changelog),
            *extra, cwd=self.root,
        )

    def test_detects_numeric_and_descriptive_already_folded_entries(self) -> None:
        res = self.folded()
        self.assertEqual(res.returncode, 0, res.stderr)
        self.assertIn("changelog.d/10.md", res.stdout)
        self.assertIn("changelog.d/12.md", res.stdout)
        self.assertIn("changelog.d/desc-done.md", res.stdout)
        self.assertNotIn("changelog.d/11.md", res.stdout)
        self.assertNotIn("changelog.d/desc-new.md", res.stdout)
        self.assertIn("3 fragment(s) already folded", res.stdout)
        self.assertIn("2 not folded", res.stdout)

    def test_strict_exits_3_while_any_remain_and_zero_after_delete(self) -> None:
        strict = self.folded("--strict")
        self.assertEqual(strict.returncode, 3, strict.stderr)
        deleted = self.folded("--delete")
        self.assertEqual(deleted.returncode, 0, deleted.stderr)
        self.assertFalse((self.frag_dir / "10.md").exists())
        self.assertFalse((self.frag_dir / "12.md").exists())
        self.assertFalse((self.frag_dir / "desc-done.md").exists())
        self.assertTrue((self.frag_dir / "11.md").exists())
        self.assertTrue((self.frag_dir / "desc-new.md").exists())
        again = self.folded("--strict")
        self.assertEqual(again.returncode, 0, again.stderr)


class AssembleIntoTests(unittest.TestCase):
    """`assemble --into V`: fold fragments and [Unreleased] straight into [V]."""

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
        (self.frag_dir / "new-feature.md").write_text(
            "### Added\n\n- New feature.\n\n### Fixed\n\n- Repair.\n",
            encoding="utf-8",
        )
        res = self.assemble_into("0.2.0")
        self.assertEqual(res.returncode, 0, res.stderr)
        body = self.section_body("0.2.0")
        self.assertLess(body.index("### Summary"), body.index("### Added"))
        self.assertLess(body.index("### Added"), body.index("### Changed"))
        self.assertLess(body.index("### Deprecated"), body.index("### Fixed"))
        self.assertIn("- New feature.", body)
        self.assertIn("- TBD", body)

    def test_moves_unreleased_bullets_even_when_no_fragments_exist(self) -> None:
        self.changelog.write_text(
            "# Changelog\n\n"
            "## [Unreleased]\n\n"
            "### Fixed\n\n"
            "- Hand-written fix.\n\n"
            "## [0.2.0] - 2026-02-02\n\n"
            "### Added\n\n"
            "- Existing feature (#2).\n",
            encoding="utf-8",
        )
        res = self.assemble_into("0.2.0")
        self.assertEqual(res.returncode, 0, res.stderr)
        self.assertIn("moved 1 [Unreleased] bullet(s)", res.stdout)
        self.assertIn("- Hand-written fix.", self.section_body("0.2.0"))
        text = self.changelog.read_text(encoding="utf-8")
        unreleased = text[text.index("## [Unreleased]"):text.index("## [0.2.0]")]
        self.assertNotIn("- ", unreleased)

    def test_bullet_ending_in_code_block_keeps_fence_and_owner(self) -> None:
        (self.frag_dir / "9.md").write_text(
            "### Fixed\n\n"
            "- Delete stale rows (#9):\n"
            "  ```sql\n"
            "  DELETE FROM forks;\n"
            "  ```\n\n"
            "- Later bullet (#9).\n",
            encoding="utf-8",
        )
        res = self.assemble_into("0.2.0")
        self.assertEqual(res.returncode, 0, res.stderr)
        body = self.section_body("0.2.0")
        fences = [line for line in body.splitlines() if "```" in line]
        self.assertEqual(fences, ["  ```sql", "  ```"])
        owners, _ = CF.index_entries(body.splitlines())
        self.assertIn(9, owners)

    def test_missing_target_and_into_unreleased_fail_closed(self) -> None:
        fragment = self.frag_dir / "repair.md"
        fragment.write_text("### Fixed\n\n- Repair.\n", encoding="utf-8")
        before = self.changelog.read_bytes()

        res = self.assemble_into("9.9.9")
        self.assertEqual(res.returncode, 1)
        self.assertTrue(fragment.exists())
        self.assertEqual(self.changelog.read_bytes(), before)

        res2 = self.assemble_into("Unreleased")
        self.assertEqual(res2.returncode, 1)
        self.assertIn("must come after '## [Unreleased]'", res2.stderr)
        self.assertTrue(fragment.exists())
        self.assertEqual(self.changelog.read_bytes(), before)

    def test_assemble_replaces_changelog_atomically_and_leaves_no_temp(self) -> None:
        (self.frag_dir / "atomic.md").write_text(
            "### Added\n\n- Atomic fold.\n", encoding="utf-8"
        )
        res = self.assemble_into("0.2.0")
        self.assertEqual(res.returncode, 0, res.stderr)
        self.assertFalse((self.root / "CHANGELOG.md.tmp").exists())
        self.assertEqual(list(self.root.glob("*.tmp")), [])


class BumpAndPrCheckerIntegrationTests(unittest.TestCase):
    """End-to-end checks for bump-version.sh and scripts/ci/pr_changelog_fragments.py."""

    def setUp(self) -> None:
        directory = tempfile.TemporaryDirectory(prefix="masc-changelog-bump-")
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
        (self.root / "scripts" / "ci").mkdir(parents=True)
        for name in ("bump-version.sh", "changelog-fragments.py"):
            shutil.copy2(SCRIPTS / name, self.root / "scripts" / name)
        shutil.copy2(PR_CHECKER_PATH, self.root / "scripts" / "ci" / "pr_changelog_fragments.py")
        self._write("CHANGELOG.md", CHANGELOG_TEMPLATE)
        self._write("changelog.d/README.md", "fragments\n")
        self._write("dune-project", "(lang dune 3.0)\n(version 0.1.0)\n")
        self._commit("chore(release): bump version to 0.1.0 (#1)")
        self._git("tag", "v0.1.0")

    def _git(self, *args: str) -> str:
        return subprocess.run(
            ["git", *args], cwd=self.root, env=self.env,
            text=True, capture_output=True, check=True,
        ).stdout.strip()

    def _write(self, rel: str, text: str) -> None:
        path = self.root / rel
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_text(text, encoding="utf-8")

    def _commit(self, subject: str) -> str:
        self._git("add", "--all")
        self._git("commit", "--quiet", "--allow-empty", "-m", subject)
        return self._git("rev-parse", "HEAD")

    def test_bump_succeeds_when_merged_prs_omit_changelog_fragments(self) -> None:
        self._write("docs/guide.md", "updated docs\n")
        self._commit("docs: update guide without fragment (#200)")
        self._write("lib/refactor.ml", "let x = 1\n")
        self._commit("refactor: internal cleanup without fragment (#201)")

        res = subprocess.run(
            ["bash", "scripts/bump-version.sh", "0.2.0"],
            cwd=self.root, env=self.env, text=True, capture_output=True,
        )
        self.assertEqual(res.returncode, 0, res.stdout + res.stderr)
        self.assertIn("(version 0.2.0)", (self.root / "dune-project").read_text(encoding="utf-8"))
        self.assertIn("## [0.2.0]", (self.root / "CHANGELOG.md").read_text(encoding="utf-8"))

    def test_bump_folds_descriptive_and_numeric_and_cleans_legacy_exempt(self) -> None:
        self._write("src/fix.txt", "fix\n")
        self._write(
            "changelog.d/fix-timeout.md",
            "### Fixed\n\n- Fix timeout handling.\n",
        )
        self._commit("fix: timeout handling (#54010)")

        self._write(
            "changelog.d/54014.md",
            "### Exempt\n\n- Docs only (#54014).\n",
        )
        self._commit("docs: legacy exempt (#54014)")

        res = subprocess.run(
            ["bash", "scripts/bump-version.sh", "0.2.0"],
            cwd=self.root, env=self.env, text=True, capture_output=True,
        )
        self.assertEqual(res.returncode, 0, res.stdout + res.stderr)
        changelog = (self.root / "CHANGELOG.md").read_text(encoding="utf-8")
        section = changelog[changelog.index("## [0.2.0]"):changelog.index("## [0.1.0]")]
        self.assertIn("- Fix timeout handling.", section)
        self.assertNotIn("Exempt", changelog)
        self.assertFalse((self.root / "changelog.d" / "fix-timeout.md").exists())
        self.assertFalse((self.root / "changelog.d" / "54014.md").exists())

    def test_fragment_merged_after_the_bump_is_refused_until_folded(self) -> None:
        self._write("changelog.d/before.md", "### Fixed\n\n- Fixed before the bump.\n")
        self._commit("fix: before the bump")
        subprocess.run(
            ["bash", "scripts/bump-version.sh", "0.2.0"],
            cwd=self.root, env=self.env, text=True, capture_output=True, check=True,
        )
        self.assertEqual(_run_cli("unfolded", cwd=self.root).returncode, 0)

        self._write("changelog.d/after.md", "### Fixed\n\n- Fixed after the bump.\n")
        self._write("changelog.d/54014.md", "### Exempt\n\n- Docs only (#54014).\n")
        late = _run_cli("unfolded", cwd=self.root)
        self.assertEqual(late.returncode, 3, late.stderr)
        self.assertIn("changelog.d/after.md", late.stdout)
        self.assertNotIn("54014", late.stdout)

        folded = _run_cli("assemble", "--into", "0.2.0", cwd=self.root)
        self.assertEqual(folded.returncode, 0, folded.stderr)
        self.assertEqual(_run_cli("unfolded", cwd=self.root).returncode, 0)

    def test_bump_refuses_already_folded_fragment(self) -> None:
        self._write(
            "CHANGELOG.md",
            "# Changelog\n\n## [Unreleased]\n\n## [0.1.0] - 2026-01-01\n\n"
            "### Fixed\n\n- Already shipped.\n",
        )
        self._write("changelog.d/already-shipped.md", "### Fixed\n\n- Already shipped.\n")
        self._commit("fix: already shipped elsewhere")

        res = subprocess.run(
            ["bash", "scripts/bump-version.sh", "0.2.0"],
            cwd=self.root, env=self.env, text=True, capture_output=True,
        )
        self.assertEqual(res.returncode, 1, res.stdout)
        self.assertIn("already folded into CHANGELOG.md", res.stderr)
        self.assertEqual(self._git("status", "--porcelain"), "")

    def test_pr_changelog_fragments_checker_handles_optional_and_descriptive(self) -> None:
        # PR without any fragment passes immediately.
        self._write("src/code.ml", "let ok = true\n")
        no_frag = self._commit("feat: change without fragment")
        res0 = subprocess.run(
            [sys.executable, "-I", str(PR_CHECKER_PATH),
             "--git-dir", str(self.root), "--merge", no_frag],
            cwd=self.root, env=self.env, text=True, capture_output=True,
        )
        self.assertEqual(res0.returncode, 0, res0.stdout + res0.stderr)
        self.assertIn("changes no changelog fragment", res0.stdout)

        # PR with a valid descriptive fragment passes.
        self._write("changelog.d/add-feature.md", "### Added\n\n- Add optional notes.\n")
        good_frag = self._commit("feat: add descriptive fragment")
        res1 = subprocess.run(
            [sys.executable, "-I", str(PR_CHECKER_PATH),
             "--git-dir", str(self.root), "--merge", good_frag],
            cwd=self.root, env=self.env, text=True, capture_output=True,
        )
        self.assertEqual(res1.returncode, 0, res1.stdout + res1.stderr)
        self.assertIn("1 changed fragment(s) OK", res1.stdout)

        # PR with a malformed fragment fails.
        self._write("changelog.d/bad.md", "### NotASection\n\n- Invalid.\n")
        bad_frag = self._commit("chore: bad fragment")
        res2 = subprocess.run(
            [sys.executable, "-I", str(PR_CHECKER_PATH),
             "--git-dir", str(self.root), "--merge", bad_frag],
            cwd=self.root, env=self.env, text=True, capture_output=True,
        )
        self.assertEqual(res2.returncode, 1, res2.stdout + res2.stderr)


if __name__ == "__main__":
    unittest.main()
