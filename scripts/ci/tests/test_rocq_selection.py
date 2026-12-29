"""A change is checked with everything that can break by it, and without the rest."""

import os
from pathlib import Path
import shutil
import subprocess
import sys
from tempfile import TemporaryDirectory
import unittest

ROOT = Path(__file__).resolve().parents[3]
sys.path.insert(0, str(ROOT / "proofs"))
try:
    import changed_suites
    import proof_inventory
    import verification_report
finally:
    sys.path.pop(0)


def row(suite: str) -> str:
    return f"proofs/{suite}|{suite.capitalize()}|Rules.v|{suite}_laws|lib/{suite}|1"


class PlanTest(unittest.TestCase):
    """third's composition builds on second's, and second's on the rules of first."""

    ROWS = [row(suite) for suite in ("first", "second", "third", "fourth")]
    USES = {
        **{f"proofs/{suite}/{unit}.vo": {f"proofs/{suite}/Rules.vo"} - {f"proofs/{suite}/{unit}.vo"}
           for suite in ("first", "second", "third", "fourth")
           for unit in ("Rules", "Assumptions", "Extract")},
        "proofs/second/Composition.vo": {"proofs/first/Rules.vo", "proofs/second/Rules.vo"},
        "proofs/third/Composition.vo": {"proofs/second/Composition.vo"},
    }

    def steps(self, *changed: str) -> dict[str, list[str]]:
        steps = changed_suites.plan(self.ROWS, set(changed), self.USES)
        return {step: [line.split("|")[0].removeprefix("proofs/") for line in chosen]
                for step, chosen in steps.items()}

    def test_a_change_reaches_the_suites_that_build_on_it(self) -> None:
        self.assertEqual(self.steps("proofs/first/Rules.v"), {
            "changed": ["first"],
            "prove_decision": ["first", "second", "third"],
            "prove_composition": ["second", "third"],
            "check_suite": ["first", "second", "third"],
        })

    def test_what_the_checked_suites_load_is_proved_but_not_checked(self) -> None:
        self.assertEqual(self.steps("proofs/third/Assumptions.v"), {
            "changed": ["third"],
            "prove_decision": ["first", "second", "third"],
            "prove_composition": ["second", "third"],
            "check_suite": ["third"],
        })

    def test_nothing_loads_an_extraction_or_a_registry_row(self) -> None:
        for name in ("lib/first/first_laws.mli", "proofs/first/", "proofs/first/Extract.v"):
            with self.subTest(changed=name):
                self.assertEqual(self.steps(name, "proofs/suites.tsv")["check_suite"], ["first"])

    def test_a_removed_composition_checks_its_suite(self) -> None:
        self.assertEqual(self.steps("proofs/fourth/Composition.v")["check_suite"], ["fourth"])

    def test_a_change_of_the_verifier_checks_every_suite(self) -> None:
        for name in ("proofs/verify.sh", "proofs/proof_inventory.py", "proofs/changed_suites.py"):
            with self.subTest(changed=name):
                self.assertEqual(self.steps(name)["check_suite"], ["first", "second", "third", "fourth"])

    def test_nothing_changed(self) -> None:
        self.assertEqual(set(map(tuple, self.steps().values())), {()})

    def test_a_suite_moved_behind_one_that_loads_it(self) -> None:
        with self.assertRaisesRegex(ValueError, "registered after"):
            changed_suites.plan([self.ROWS[1], self.ROWS[0], *self.ROWS[2:]], {"proofs/suites.tsv"}, self.USES)


@unittest.skipUnless(shutil.which("git"), "reads a checkout")
class ChangedSuitesTest(unittest.TestCase):
    def setUp(self) -> None:
        scratch = TemporaryDirectory()
        self.addCleanup(scratch.cleanup)
        self.root = Path(scratch.name)
        for name in (*proof_inventory.CONTROL, "proofs/changed_suites.py"):
            self.write(name, (ROOT / name).read_text(encoding="utf-8"))
        self.write("proofs/suites.tsv", "".join(
            row(suite).replace("|", "\t") + "\n" for suite in ("first", "second", "third", "fourth")))
        for suite in ("first", "second", "third", "fourth"):
            name = suite.capitalize()
            self.write(f"proofs/{suite}/Rules.v",
                       "Definition accept (b : bool) := b.\n"
                       "Theorem ok : accept true = true. Proof. reflexivity. Qed.\n"
                       "Theorem spare : True. Proof. exact I. Qed.\n")
            self.write(f"proofs/{suite}/Assumptions.v",
                       f"From {name} Require Import Rules.\nPrint Assumptions ok.\n")
            self.write(f"proofs/{suite}/Extract.v",
                       f"From Stdlib Require Import ExtrOcamlBasic.\nFrom {name} Require Import Rules.\n"
                       f'Extraction "{suite}_laws.ml" accept.\n')
            (self.root / "lib" / suite).mkdir(parents=True)
        self.write("proofs/second/Composition.v",
                   "From First Require Rules.\nTheorem borrowed : True. Proof. exact First.Rules.spare. Qed.\n")
        self.write("proofs/third/Composition.v",
                   "From Second Require Composition.\n"
                   "Theorem again : True. Proof. exact Second.Composition.borrowed. Qed.\n")
        self.git("init", "-q")

    def write(self, name: str, text: str) -> None:
        path = self.root / name
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_text(text, encoding="utf-8")

    def git(self, *args: str) -> None:
        env = dict(os.environ, GIT_CONFIG_GLOBAL=os.devnull, GIT_CONFIG_NOSYSTEM="1")
        subprocess.run(["git", "-c", "user.name=t", "-c", "user.email=t@example.com", *args],
                       cwd=self.root, env=env, check=True)

    def commit(self) -> None:
        self.git("add", ".")
        self.git("commit", "-q", "-m", "change")

    def test_every_kind_of_edit_counts_before_it_is_committed(self) -> None:
        self.write("lib/first/first_laws.ml", "code\n")
        self.write("proofs/README.md", "guide\n")
        self.commit()
        self.assertEqual(changed_suites.since(self.root, "HEAD"), set())
        self.write("proofs/README.md", "revised\n")
        self.write("lib/first/caller.ml", "let x = 1\n")
        self.write("lib/first/first_laws.ml", "edited\n")
        self.write("proofs/fourth/Composition.v", "new\n")
        (self.root / "proofs/second/Composition.v").unlink()
        registry = self.root / "proofs/suites.tsv"
        registry.write_text(registry.read_text().replace("lib/third\t1", "lib/third\t2"))
        expected = {"lib/first/first_laws.ml", "proofs/fourth/Composition.v",
                    "proofs/second/Composition.v", "proofs/suites.tsv", "proofs/third/"}
        self.assertEqual(changed_suites.since(self.root, "HEAD"), expected)
        self.commit()
        self.assertEqual(changed_suites.since(self.root, "HEAD~1"), expected)
        with self.assertRaises(subprocess.CalledProcessError):
            changed_suites.since(self.root, "unknown")

    def test_a_report_is_kept_for_as_long_as_the_run_would_read_the_same(self) -> None:
        for name in ("lib/first/first_laws.ml", "lib/first/caller.ml", "proofs/README.md",
                     "scripts/ci/tests/test_rocq_x.py"):
            self.write(name, "first\n")
        self.commit()
        states = [changed_suites.state(self.root)]
        self.write("lib/first/caller.ml", "second\n")
        self.write("proofs/README.md", "second\n")
        self.commit()
        self.assertEqual(changed_suites.state(self.root), states[0])

        def link(name: str) -> None:
            (self.root / name).unlink()
            (self.root / name).symlink_to("elsewhere")

        for change in (
            lambda: self.write("scripts/ci/tests/test_rocq_x.py", "second\n"),
            lambda: (self.root / "lib/first/first_laws.ml").rename(self.root / "lib/second/first_laws.ml"),
            # The registry check fails on a link, also where the prover reads nothing.
            lambda: link("lib/first/caller.ml"),
            lambda: link("proofs/README.md"),
        ):
            change()
            self.commit()
            states.append(changed_suites.state(self.root))
        self.assertEqual(len(set(states)), len(states), states)

    def test_every_file_a_report_binds_belongs_to_the_state(self) -> None:
        for suite in ("first", "second", "third", "fourth"):
            for extension in ("ml", "mli"):
                self.write(f"lib/{suite}/{suite}_laws.{extension}", "code\n")
        self.commit()
        rows = (self.root / "proofs/suites.tsv").read_text(encoding="utf-8").replace("\t", "|").splitlines()
        named = subprocess.run(["git", "ls-files", "--", *changed_suites.INPUTS], cwd=self.root, check=True,
                               stdout=subprocess.PIPE, text=True).stdout.splitlines()
        self.assertEqual(set(verification_report.inputs(self.root, rows)) - set(named), set())

    def test_a_moved_namespace_leads_its_users_to_other_files(self) -> None:
        self.commit()
        registry = self.root / "proofs/suites.tsv"
        registry.write_text(registry.read_text().replace("proofs/fourth\tFourth\t", "proofs/fourth\tMoved\t"))
        self.assertLessEqual({"proofs/fourth/", "proofs/fourth/Rules.v", "proofs/fourth/Composition.v"},
                             changed_suites.since(self.root, "HEAD"))

    @unittest.skipUnless(shutil.which("rocq") and shutil.which("ocamlopt"),
                         "requires the verifier toolchain")
    def test_a_suite_that_builds_on_the_change_fails_the_run(self) -> None:
        def verify(*args: str) -> tuple[int, str, dict[str, list[str]]]:
            run = subprocess.run(
                ["bash", self.root / "proofs/verify.sh", *args], capture_output=True, text=True,
                env=dict(os.environ, MASC_ROCQ_DIRECT="1"))
            steps: dict[str, list[str]] = {}
            for line in run.stdout.splitlines():
                if line.startswith("begin "):
                    _, step, suite = line.split()
                    steps.setdefault(step, []).append(suite.removeprefix("proofs/"))
            return run.returncode, run.stderr, {step: sorted(suites) for step, suites in steps.items()}

        code, errors, _ = verify("--bless")
        self.assertEqual(code, 0, errors)
        # A suite that nobody touches is not looked at, whatever state it is in.
        self.write("lib/fourth/fourth_laws.ml", "no extraction\n")
        self.commit()
        self.assertEqual(verify("--since=HEAD")[::2], (0, {}))

        rules = self.root / "proofs/first/Rules.v"
        text = rules.read_text()
        rules.write_text(text + "Theorem more : True. Proof. exact I. Qed.\n")
        code, errors, steps = verify("--since=HEAD")
        self.assertEqual((code, steps), (0, {
            "prove_decision": ["first", "second", "third"],
            "prove_composition": ["second", "third"],
            "check_suite": ["first", "second", "third"],
        }), errors)

        # first is sound by itself, but second no longer gets what it borrows.
        rules.write_text(text.replace("spare : True. Proof. exact I.",
                                      "spare : true = true. Proof. reflexivity."))
        code, errors, _ = verify("--since=HEAD")
        self.assertNotEqual(code, 0)
        self.assertIn("ERROR: proofs/second is not verified", errors)

        # A record, and an installation, are about every suite.
        for option in ("--json", "--composition", "--bless"):
            self.assertEqual(verify("--since=HEAD", option)[0], 2)


if __name__ == "__main__":
    unittest.main()
