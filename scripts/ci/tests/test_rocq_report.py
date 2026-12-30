"""Exercise verification receipt boundaries using a miniature suite tree."""

from importlib.util import module_from_spec, spec_from_file_location
from pathlib import Path
import json
import os
import shutil
import sys
import subprocess
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[3]
SPEC = spec_from_file_location("verification_report", ROOT / "proofs/verification_report.py")
reports = module_from_spec(SPEC)
sys.path.insert(0, str(ROOT / "proofs"))
try:
    SPEC.loader.exec_module(reports)
finally:
    sys.path.pop(0)


class VerificationReportTest(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.root = Path(temp.name) / "source"
        self.work = Path(temp.name) / "work"
        self.stage = self.work / "sample_laws"
        self.suites = ["proofs/sample|Sample|Sample.v|sample_laws|lib/demo|2"]
        for name in reports.CONTROL:
            path = self.root / name
            path.parent.mkdir(parents=True, exist_ok=True)
            path.write_text("verifier\n")
        self.registry = self.root / "proofs/suites.tsv"
        self.registry.write_text(self.suites[0].replace("|", "\t") + "\n")
        source = self.root / "proofs/sample"
        source.mkdir()
        for name in ("Sample.v", "Composition.v", "Assumptions.v", "Extract.v"):
            (source / name).write_text(name + "\n")
        (source / "Extract.v").write_text('Extraction "sample_laws.ml" sample.\n')
        shutil.copytree(source, self.stage)
        (self.stage / "checked-count").write_text("3\n")
        target = self.root / "lib/demo"
        target.mkdir(parents=True)
        for name in ("sample_laws.ml", "sample_laws.mli"):
            (target / name).write_text("code\n")
            shutil.copy2(target / name, self.stage / name)
        self.source = Path(temp.name) / "snapshot"
        self.original = reports.fingerprint(self.root, self.suites, self.source)
        refs, queries = "", ""
        for unit, names in (("Sample", ("one", "two")), ("Composition", ("three",)), ("Extract", ())):
            index = f"DIGEST x\nFSample.{unit}\n"
            for name in names:
                index += f"prf 1:2 <> {name}\n"
                refs += f"R1:2 Sample.{unit} <> {name} thm\n"
                queries += f"Print Assumptions Sample.{unit}.{name}.\n"
            (self.stage / f"{unit}.glob").write_text(index)
        (self.stage / "AllAssumptions.glob").write_text("DIGEST x\nFSample.AllAssumptions\n" + refs)
        (self.stage / "AllAssumptions.v").write_text(queries)
        (self.stage / "assumptions.txt").write_text("Closed under the global context\n" * 3)

    def receipt(self):
        return reports.report(self.source, self.work, self.suites, self.original,
                              prover="Rocq", ocaml="OCaml", now=10)

    def assert_report(self, result, *, verified_at, prover, ocaml, closed):
        self.assertEqual(result, {
            "schema": "masc.rocq.verification.v2",
            "verified_at": verified_at,
            "inputs_sha256": reports.fingerprint(self.root, self.suites),
            "prover": prover,
            "ocaml": ocaml,
            "suites": [{
                "suite": "sample",
                "namespace": "Sample",
                "proof": "proofs/sample/Sample.v",
                "extraction": "lib/demo/sample_laws",
                "listed": 2,
                "closed": closed,
            }],
        })

    def test_report_is_bound_to_the_verified_snapshot(self):
        result = self.receipt()
        self.assert_report(result, verified_at=10, prover="Rocq", ocaml="OCaml", closed=3)
        for name in ("proofs/sample/Composition.v", "proofs/proof_inventory.py", "lib/demo/sample_laws.mli"):
            with self.subTest(name=name):
                path = self.root / name
                initial = path.read_bytes()
                path.write_bytes(initial + b"change")
                self.assertNotEqual(result["inputs_sha256"], reports.fingerprint(self.root, self.suites))
                self.assertEqual(self.receipt(), result)
                path.write_bytes(initial)

    def test_changed_stage_or_incomplete_result(self):
        for name in ("Sample.v", "Composition.v", "sample_laws.ml", "sample_laws.mli", "checked-count"):
            with self.subTest(name=name):
                path = self.stage / name
                initial = path.read_bytes()
                path.write_bytes(b"1\n")
                with self.assertRaises(ValueError):
                    self.receipt()
                path.write_bytes(initial)

    def test_report_counts_outputs_across_all_stages(self):
        (self.work / "unused.ml").write_text("let x = 1")
        with self.assertRaisesRegex(ValueError, "extraction set"):
            self.receipt()

    def test_registry_must_match_verifier_order(self):
        self.registry.write_text("")
        with self.assertRaisesRegex(ValueError, "registry"):
            reports.fingerprint(self.root, self.suites, self.work / "other")

    def test_fingerprint_rejects_undeclared_inputs(self):
        for name in ("proofs/sample/Extra.v", "lib/demo/unlisted_laws.ml"):
            path = self.root / name
            path.touch()
            with self.assertRaisesRegex(ValueError, "unregistered"):
                reports.fingerprint(self.root, self.suites)
            path.unlink()

    def test_control_and_stage_cannot_change_together(self):
        for name in ("proofs/proof_inventory.py", "proofs/sample/Sample.v"):
            path = self.source / name
            initial = path.read_bytes()
            path.write_bytes(b"changed")
            if path.name == "Sample.v":
                shutil.copyfile(path, self.stage / path.name)
            with self.assertRaisesRegex(ValueError, "inputs changed"):
                self.receipt()
            path.write_bytes(initial)

    def test_report_checks_declarations_and_output_again(self):
        for name, text in (("checked-count", "2\n"), ("checked-count", "999\n"),
                           ("assumptions.txt", "Closed under the global context\n" * 2),
                           ("assumptions.txt", "Closed under the global context\n" * 3 + "Axioms:\n"),
                           ("Composition.glob", "DIGEST x\nFSample.Composition\n")):
            path = self.stage / name
            initial = path.read_bytes()
            path.write_text(text)
            with self.assertRaisesRegex(ValueError, "incomplete"):
                self.receipt()
            path.write_bytes(initial)

    def test_pipe_delimiters_are_invalid_in_all_modes(self):
        for name in reports.CONTROL[1:]:
            shutil.copyfile(ROOT / name, self.root / name)
        self.registry.write_text(self.suites[0] + "\n")
        for args in ([], ["--json"], ["--bless"]):
            result = subprocess.run(
                ["bash", self.root / "proofs/verify.sh", *args],
                env=dict(os.environ, MASC_ROCQ_DIRECT="1"), capture_output=True,
            )
            self.assertNotEqual(result.returncode, 0)
            self.assertIn(b"tab-separated", result.stderr)
            self.assertEqual(result.stdout, b"")

    def test_registry_bytes_must_survive_shell_parsing(self):
        for name in reports.CONTROL[1:]:
            shutil.copyfile(ROOT / name, self.root / name)
        self.registry.write_bytes(self.registry.read_bytes().replace(b"2\n", b"2\0\n"))
        for args in ([], ["--json"], ["--bless"]):
            result = subprocess.run(
                ["bash", self.root / "proofs/verify.sh", *args],
                env=dict(os.environ, MASC_ROCQ_DIRECT="1"), capture_output=True,
            )
            self.assertNotEqual(result.returncode, 0)
            self.assertIn(b"registry", result.stderr)
            self.assertEqual(result.stdout, b"")

    def test_loaded_inventory_must_match_the_snapshot(self):
        with self.assertRaisesRegex(ValueError, "inventory changed"):
            reports.run(self.root, self.suites, composition=True)

    def test_an_old_verifier_cannot_emit_an_empty_or_unrelated_receipt(self):
        shutil.copyfile(ROOT / "proofs/proof_inventory.py", self.root / "proofs/proof_inventory.py")
        for script in ("exit 0", "echo ok", "echo '{}'",
                       """echo '{"schema":"masc.rocq.verification.v2","suites":[null]}'"""):
            (self.root / "proofs/verify.sh").write_text(script + "\n")
            with self.assertRaises(ValueError):
                reports.run(self.root, self.suites)

    @unittest.skipUnless(shutil.which("rocq") and shutil.which("ocamlopt"),
                         "requires the verifier toolchain")
    def test_each_mode_through_real_extraction(self):
        for name in reports.CONTROL[1:]:
            shutil.copyfile(ROOT / name, self.root / name)
        directory = self.root / "proofs/sample"
        (directory / "Sample.v").write_text(
            "Definition marker : bool := true.\n"
            "Definition accept (n : bool) := if marker then n else false.\n"
            "Example ordinary : True := I.\n"
            "Class Label (A : Type) := name : A.\n"
            "#[global] Instance enabled : Label bool := true.\n"
            "Theorem ok : accept true = true. Proof. reflexivity. Qed.\n")
        (directory / "Composition.v").write_text(
            "From Sample Require Import Sample.\n"
            "Theorem other : accept false = false. Proof. reflexivity. Qed.\n")
        (directory / "Assumptions.v").write_text(
            "From Sample Require Import Sample.\nFrom Sample Require Import Composition.\n"
            "Print Assumptions ok.\nPrint Assumptions other.\n")
        (directory / "Extract.v").write_text(
            "From Stdlib Require Import ExtrOcamlBasic.\nFrom Sample Require Import Sample.\n"
            'Extract Inlined Constant marker => "(String.length {|(**|} = 3)".\n'
            'Extraction "sample_laws.ml" accept.\n')

        def verify(*args, success=True):
            result = subprocess.run(
                ["bash", self.root / "proofs/verify.sh", *args],
                env=dict(os.environ, MASC_ROCQ_DIRECT="1", MASC_ROCQ_CAPTURE_ROOT=str(self.root)),
                capture_output=True, text=True,
            )
            self.assertEqual(result.returncode == 0, success, result.stderr)
            return result.stdout

        target = self.root / "lib/demo/sample_laws.ml"
        other = target.with_suffix(".mli")
        target.unlink()
        target.mkdir()
        self.assertNotIn("Blessed", verify("--bless", success=False))
        self.assertEqual(list(target.iterdir()), [])
        self.assertEqual(other.read_bytes(), b"code\n")
        target.rmdir()
        (directory / "Unused.v").mkdir()
        prior = directory / "Sample.v"
        source_bytes = prior.read_bytes()
        os.link(prior, target)
        verify("--bless")
        self.assertEqual(prior.read_bytes(), source_bytes)
        self.assertFalse(prior.samefile(target))
        target.unlink()
        verify("--bless")
        self.assertIn("OK: proofs/sample", verify())
        self.assertFalse((self.root / ".rocq-stage").exists())
        receipt = json.loads(verify("--json"))
        self.assertIs(type(receipt["verified_at"]), int)
        self.assertGreater(receipt["verified_at"], 0)
        self.assert_report(
            receipt, verified_at=receipt["verified_at"], closed=5,
            prover=subprocess.check_output(["rocq", "--version"], text=True).splitlines()[0],
            ocaml=subprocess.check_output(["ocamlopt", "-version"], text=True).splitlines()[0],
        )
        good = target.read_bytes()
        # The same code, folded elsewhere and with another comment.
        rewrapped = good.replace(b"let ", b"let\n    ").replace(b"(** val", b"(** the  val")
        target.write_bytes(rewrapped + b"\n(**)\n")
        self.assertNotEqual(target.read_bytes(), good)
        verify()
        self.assertEqual(json.loads(verify("--json"))["suites"], receipt["suites"])
        self.assertIn(b"{|(**|}", good)
        target.write_bytes(good.replace(b"{|(**|}", b"{|(*|}"))
        verify(success=False)
        target.write_bytes(b"let let\n")
        verify(success=False)
        target.write_bytes(good + b"x")
        verify(success=False)
        self.assertEqual(verify("--json", success=False), "")
        verify("--bless")
        self.assertEqual(target.read_bytes(), good)
        (directory / "Sample.v").write_text("Theorem impossible : False. Proof. reflexivity. Qed.\n")
        verify("--bless", success=False)
        self.assertEqual(target.read_bytes(), good)

    def test_cannot_publish_while_overwriting_extractions(self):
        result = subprocess.run(
            ["bash", ROOT / "proofs/verify.sh", "--bless", "--json"], capture_output=True,
        )
        self.assertNotEqual(result.returncode, 0)
        self.assertEqual(result.stdout, b"")


if __name__ == "__main__":
    unittest.main()
