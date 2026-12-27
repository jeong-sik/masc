"""Verify cross-suite evidence against compiled, staged proof terms."""

import json
import os
import py_compile
from pathlib import Path
import shutil
import subprocess
import sys
from tempfile import TemporaryDirectory
import unittest
from unittest.mock import patch

ROOT = Path(__file__).resolve().parents[3]
sys.path.insert(0, str(ROOT / "proofs"))
try:
    import composition_report
    import proof_inventory
finally:
    sys.path.pop(0)


class CompositionReportTest(unittest.TestCase):
    @unittest.skipUnless(shutil.which("jq"), "artifact staging runs on the Actions host")
    def test_only_a_verified_run_publishes_a_receipt(self):
        receipt = {
            "schema": "masc.rocq.verification.v2", "verified_at": 1,
            "inputs_sha256": "a" * 64, "prover": "Rocq", "ocaml": "OCaml",
            "suites": [{"suite": "tools", "namespace": "Tools", "proof": "Tools.v",
                        "extraction": "tools", "closed": 4, "listed": 3}],
        }
        complete = {"schema": "masc.rocq.composition.v2", "uncovered": [], "verification": receipt}
        partial = dict(complete, uncovered=["tools"])

        def stage(mode, status, *reports):
            with TemporaryDirectory() as folder:
                out = Path(folder)
                (out / "run.tmp").write_text("".join(json.dumps(r) + "\n" for r in reports))
                run = subprocess.run(
                    ["bash", ROOT / "proofs/ci-report.sh", mode, str(status), folder],
                    text=True, capture_output=True,
                )
                artifacts = {p.name: json.loads(p.read_text()) for p in out.glob("*.json")}
                outputs = dict(line.split("=", 1) for line in run.stdout.splitlines())
                self.assertEqual(outputs.get("composition") == "true", "composition.json" in artifacts)
                return run.returncode, artifacts

        self.assertEqual(stage("--json", 0, receipt), (0, {"verified.json": receipt}))
        self.assertEqual(stage("--composition", 0, complete),
                         (0, {"verified.json": receipt, "composition.json": complete}))
        self.assertEqual(stage("--composition", 1, partial), (1, {"composition.json": partial}))
        self.assertEqual(stage("--composition", 7), (7, {}))
        self.assertEqual(stage("--json", 7, receipt), (7, {}))
        for reports in ([partial], [complete, complete], [dict(complete, verification={})],
                        [dict(complete, schema="unknown")], [dict(complete, uncovered=None)]):
            with self.subTest(reports=reports):
                code, artifacts = stage("--composition", 0, *reports)
                self.assertNotEqual(code, 0)
                self.assertEqual(artifacts, {})

    def test_only_shared_suites_connect_proofs(self):
        evidence = [{"suites": group} for group in
                    (["a", "b"], ["c", "d"], ["e", "f"], ["a", "g", "d"])]
        expected = [["a", "b", "c", "d", "g"], ["e", "f"]]
        self.assertEqual(composition_report.components(evidence), expected)
        self.assertEqual(composition_report.components(reversed(evidence)), expected)

    def test_read_only_mode_is_distinct(self):
        for option in ("--bless", "--json"):
            with self.subTest(option=option):
                result = subprocess.run(
                    ["bash", ROOT / "proofs/verify.sh", "--composition", option],
                    capture_output=True,
                )
                self.assertEqual(result.returncode, 2)
                self.assertEqual(result.stdout, b"")

    @unittest.skipUnless(shutil.which("rocq") and shutil.which("ocamlopt"),
                         "requires the verifier toolchain")
    def test_only_listed_joint_proofs_count(self):
        scratch = TemporaryDirectory()
        self.addCleanup(scratch.cleanup)
        root = Path(scratch.name)
        (root / "proofs").mkdir()
        for name in proof_inventory.CONTROL:
            shutil.copyfile(ROOT / name, root / name)

        def verify(*args, success=True, named=""):
            run = subprocess.run(
                ["bash", root / "proofs/verify.sh", *args],
                env=dict(os.environ, MASC_ROCQ_DIRECT="1"),
                capture_output=True, text=True,
            )
            self.assertEqual(run.returncode == 0, success, run.stderr)
            self.assertIn(named, run.stderr)
            return run.stdout

        registry = root / "proofs/suites.tsv"
        rows = []
        for logical in ("First", "Second", "Third"):
            suite = logical.lower()
            directory = root / "proofs" / suite
            directory.mkdir()
            (root / "lib" / suite).mkdir(parents=True)
            rows.append(f"proofs/{suite}\t{logical}\tRules.v\t{suite}_laws\tlib/{suite}\t1\n")
            (directory / "Rules.v").write_text(
                "Definition accept (b : bool) := b.\n"
                "Theorem ok : accept true = true. Proof. reflexivity. Qed.\n"
                "Theorem unrelated : True. Proof. exact I. Qed.\n")
            (directory / "Assumptions.v").write_text(
                f"From {logical} Require Import Rules.\nPrint Assumptions ok.\n")
            (directory / "Extract.v").write_text(
                "From Stdlib Require Import ExtrOcamlBasic.\n"
                f"From {logical} Require Import Rules.\n"
                f'Extraction "{suite}_laws.ml" accept.\n')
        registry.write_text("".join(rows[:-1]) + rows[-1].replace("\t1\n", "\t4\n"))
        # A composition may use one that is registered before it.
        (root / "proofs/second/Composition.v").write_text(
            "From Second Require Rules.\n"
            "Theorem earlier : Second.Rules.accept true = true. Proof. exact Second.Rules.ok. Qed.\n")
        third = root / "proofs/third"
        (third / "Composition.v").write_text(
            "From First Require Rules.\nFrom Second Require Rules.\nFrom Third Require Rules.\n"
            "From Second Require Composition.\n"
            "Theorem later : Second.Rules.accept true = true. Proof. exact Second.Composition.earlier. Qed.\n"
            "Module Alias := First.Rules.\n"
            "Theorem proof_pair : True /\\ True.\n"
            "Proof. exact (conj First.Rules.unrelated Second.Rules.unrelated). Qed.\n"
            "Lemma hidden : Alias.accept true = true. Proof. reflexivity. Qed.\n"
            "Theorem second_only : Second.Rules.accept true = true. Proof. reflexivity. Qed.\n"
            "Theorem third_only : Third.Rules.accept false = false. Proof. reflexivity. Qed.\n"
            "Theorem from_body : Second.Rules.accept true = true.\n"
            "Proof. exact (f_equal Second.Rules.accept hidden). Qed.\n"
            "Theorem from_statement {A : Type} (x : A) :\n"
            "  Third.Rules.accept (Second.Rules.accept true) = true.\n"
            "Proof. reflexivity. Qed.\n")

        def select(a, b):
            (third / "Assumptions.v").write_text(
                "From Third Require Rules.\nFrom Third Require Composition.\n"
                "Print Assumptions Third.Rules.ok.\nPrint Assumptions Composition.third_only.\n"
                f"Print Assumptions Composition.{a}.\nPrint Assumptions Composition.{b}.\n")

        select("proof_pair", "second_only")
        verify("--bless")
        # A stale timestamp cache in the checkout must not supply the
        # collector or its inventory. -B by itself only disables cache writes.
        for name in ("composition_report", "proof_inventory"):
            path = root / f"proofs/{name}.py"
            current = path.read_bytes()
            stale = b"raise AssertionError('stale verifier code')\n"
            path.write_bytes(stale.ljust(len(current)))
            stamp = path.stat().st_mtime_ns
            # Put it where the child checks, even under --with-tests.
            with patch.object(sys, "pycache_prefix", None):
                py_compile.compile(str(path), doraise=True,
                                   invalidation_mode=py_compile.PycInvalidationMode.TIMESTAMP)
            path.write_bytes(current)
            os.utime(path, ns=(stamp, stamp))

        separate = json.loads(verify("--composition", success=False))
        self.assertEqual(separate["uncovered"], ["first", "second", "third"])
        self.assertEqual(separate["cross_suite_proofs"], [])
        self.assertEqual(separate["components"], [])

        select("from_body", "second_only")
        partial = json.loads(verify("--composition", success=False))
        self.assertEqual(partial["uncovered"], ["third"])
        self.assertEqual(partial["cross_suite_proofs"], [{
            "proof": "Third.Composition.from_body",
            "suites": ["first", "second"],
            "constants": ["First.Rules.accept", "Second.Rules.accept"],
        }])

        select("from_body", "from_statement")
        result = json.loads(verify("--composition"))
        self.assertEqual(result["schema"], "masc.rocq.composition.v2")
        self.assertEqual(result["verification"]["schema"], "masc.rocq.verification.v2")
        self.assertNotEqual(result["verification"]["inputs_sha256"],
                            partial["verification"]["inputs_sha256"])
        self.assertEqual(result["listed_composition_proofs"], 3)
        self.assertEqual(result["participating"], ["first", "second", "third"])
        self.assertEqual(result["uncovered"], [])
        self.assertEqual(result["components"], [["first", "second", "third"]])
        self.assertEqual(result["cross_suite_proofs"][1]["proof"], "Third.Composition.from_statement")
        # Several suites are checked at the same time. A mistake in any of
        # them, found at any step, fails the run and names the suite.
        for suite, name in (("first", "proofs/first/Rules.v"),
                            ("second", "proofs/second/Composition.v"),
                            ("third", "lib/third/third_laws.ml")):
            with self.subTest(changed=name):
                path = root / name
                good = path.read_text()
                path.write_text(good + "Theorem wrong : true = false. Proof. reflexivity. Qed.\n")
                verify(success=False, named=f"ERROR: proofs/{suite} is not verified")
                path.write_text(good)
        # The log of a run that is stopped shows which suites it was at.
        steps = [line.split(" ", 1) for line in verify().splitlines() if line.startswith(("begin ", "end "))]
        began, ended = ([step for word, step in steps if word == which] for which in ("begin", "end"))
        self.assertEqual(sorted(began), sorted(ended))
        self.assertEqual(sorted(began), sorted(
            [f"prove_decision proofs/{suite}" for suite in ("first", "second", "third")]
            + [f"prove_composition proofs/{suite}" for suite in ("second", "third")]
            + [f"check_suite proofs/{suite}" for suite in ("first", "second", "third")]))
        (root / "lib/first/first_laws.ml").write_text("wrong extraction\n")
        self.assertEqual(verify("--composition", success=False), "")


if __name__ == "__main__":
    unittest.main()
