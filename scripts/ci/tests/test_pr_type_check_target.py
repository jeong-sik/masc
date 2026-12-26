"""Keep the required type-check tied to the workflow's source commit."""

import os
from pathlib import Path
import subprocess
import textwrap
import unittest


WORKFLOW = Path(__file__).resolve().parents[3] / ".github/workflows/pr-type-check.yml"


class TypeCheckTargetTests(unittest.TestCase):
    def test_a_restored_main_checkout_cannot_supply_a_release_only_check(self):
        step = WORKFLOW.read_text().split(
            "      - name: Type-check the tree (dune build @check)\n        run: |\n", 1
        )[1]
        command = textwrap.dedent(step.split("\n      - ", 1)[0]).rstrip()
        # Model a release merge that lacks an API available in cached main.
        # The compiler stand-in fails on release and passes on main, so
        # checking the wrong checkout would otherwise give a false green.
        runner = """
git() { printf '%s\\n' "$CHECKOUT_SHA"; }
opam() {
  echo "compiler invoked on $CHECKOUT_SHA"
  [ "$CHECKOUT_SHA" = "$CACHED_MAIN_SHA" ]
}
"""
        for checkout in ("release-merge", "cached-main"):
            with self.subTest(checkout=checkout):
                result = subprocess.run(
                    ["sh", "-c", runner + command],
                    env={**os.environ, "GITHUB_SHA": "release-merge",
                         "CHECKOUT_SHA": checkout, "CACHED_MAIN_SHA": "cached-main"},
                    capture_output=True, text=True, check=False,
                )
                self.assertNotEqual(result.returncode, 0)
                if checkout == "release-merge":
                    self.assertIn("compiler invoked on release-merge", result.stdout)
                else:
                    self.assertIn("Expected to type-check release-merge", result.stdout)
                    self.assertNotIn("compiler invoked", result.stdout)


if __name__ == "__main__":
    unittest.main()
