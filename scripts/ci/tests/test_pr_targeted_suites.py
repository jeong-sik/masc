"""Regression cases for the pull-request OCaml suite selector."""

from pathlib import Path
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


if __name__ == "__main__":
    unittest.main()
