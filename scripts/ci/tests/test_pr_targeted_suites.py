"""Regression cases for the pull-request OCaml suite selector."""

from pathlib import Path
import subprocess
import sys
import tempfile
import unittest

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
from pr_targeted_suites import select_suites


class SelectorTests(unittest.TestCase):
    def test_selects_declared_suites_using_changed_modules(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            tests = root / "test"
            tests.mkdir()
            (tests / "dune").write_text(
                "(tests (names test_direct test_changed test_ignored "
                "test_verifier_official_client))\n",
                encoding="utf-8",
            )
            sources = {
                "test_direct": "let _ = Masc.Keeper_invocation_contract.value",
                "test_changed": "let () = ()",
                "test_ignored": '''
(* (* Keeper_invocation_contract *) *)
let _ = "Keeper_invocation_contract"
let _ = {tag|Keeper_invocation_contract|tag}
''',
                "unregistered": "let _ = Keeper_invocation_contract.value",
                "test_verifier_official_client": "let _ = Runtime.assignment",
            }
            for name, source in sources.items():
                (tests / f"{name}.ml").write_text(source, encoding="utf-8")

            selected = select_suites(root, [
                Path("lib/keeper/keeper_invocation_contract.mli"),
                Path("lib/keeper/keeper_invocation_contract.ml"),
                Path("lib/runtime/runtime_claude_code.ml"),
                Path("test/test_changed.ml"),
            ])
            self.assertEqual(selected, {
                "test_changed": ["changed test"],
                "test_direct": ["Keeper_invocation_contract"],
                "test_verifier_official_client": [
                    "Runtime_claude_code (declared integration dependency)"
                ],
            })
            self.assertEqual(select_suites(root, [Path("README.md")]), {})

    def test_selects_direct_users_of_test_support_and_bin_modules(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            tests = root / "test"
            tests.mkdir()
            (tests / "dune").write_text(
                "(tests (names test_fixture_user test_cli_user test_unrelated))\n",
                encoding="utf-8",
            )
            sources = {
                "test_fixture_user": "let _ = Fixture_support.value",
                "test_cli_user": "let _ = Cli_support.value",
                "test_unrelated": "let () = ()",
            }
            for name, source in sources.items():
                (tests / f"{name}.ml").write_text(source, encoding="utf-8")

            for path, suite, module in (
                ("test/helpers/fixture_support.ml", "test_fixture_user", "Fixture_support"),
                ("bin/cli_support.mli", "test_cli_user", "Cli_support"),
            ):
                with self.subTest(path=path):
                    self.assertEqual(select_suites(root, [Path(path)]), {suite: [module]})

    def test_suite_owns_the_executable_it_declares_as_a_dependency(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            tests = root / "test" / "group"
            tests.mkdir(parents=True)
            (tests / "dune").write_text("""
(include helpers.inc)
(test (name first) (deps ./provider.exe))
(test (name second) (action (run %{test} %{exe:other.exe})))
(test (name third) (deps data.exe))
""", encoding="utf-8")
            (tests / "helpers.inc").write_text(
                "(executables (names provider other unused))", encoding="utf-8"
            )
            for name, module in (("provider", "Process"), ("other", "Auth"),
                                 ("unused", "Process"), ("data", "Process")):
                (tests / f"{name}.ml").write_text(f"let main = {module}.run")
            self.assertEqual(
                select_suites(root, [Path("lib/process.mli"), Path("lib/auth.ml")]),
                {"test/group/first": ["Process"], "test/group/second": ["Auth"]},
            )
            self.assertEqual(
                select_suites(root, [Path("test/group/provider.ml")]),
                {"test/group/first": ["changed test"]},
            )
            self.assertEqual(select_suites(root, [Path("test/group/unused.ml")]), {})

    def test_cli_reports_sources_outside_selection_scope(self):
        with tempfile.TemporaryDirectory() as directory:
            result = subprocess.run(
                [sys.executable, "-B", str(Path(__file__).resolve().parents[1]
                                          / "pr_targeted_suites.py"),
                 "--repo-root", directory],
                input="apps/linux/chat/http_answer.ml\0proofs/trpg_rules/trpg_rules_laws.ml\0"
                      "lib/unused.ml\0README.md\0",
                capture_output=True,
                text=True,
                check=True,
            )

        self.assertEqual(result.stdout.strip(), "")
        self.assertIn("Selected 0 OCaml suite(s)", result.stderr)
        warning = next((line for line in result.stderr.splitlines()
                        if line.startswith("::warning::")), "")
        self.assertIn("apps/linux/chat/http_answer.ml", warning)
        self.assertIn("proofs/trpg_rules/trpg_rules_laws.ml", warning)
        self.assertNotIn("lib/unused.ml", warning)
        self.assertNotIn("README.md", warning)


if __name__ == "__main__":
    unittest.main()
