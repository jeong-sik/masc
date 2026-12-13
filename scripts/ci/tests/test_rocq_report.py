"""Exercise verification receipt boundaries using a miniature suite tree."""

from importlib.util import module_from_spec, spec_from_file_location
from pathlib import Path
import shutil
import subprocess
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[3]
SPEC = spec_from_file_location("verification_report", ROOT / "proofs/verification_report.py")
reports = module_from_spec(SPEC)
SPEC.loader.exec_module(reports)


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
        shutil.copytree(source, self.stage)
        (self.stage / "checked-count").write_text("3\n")
        target = self.root / "lib/demo"
        target.mkdir(parents=True)
        for name in ("sample_laws.ml", "sample_laws.mli"):
            (target / name).write_text("code\n")
            shutil.copy2(target / name, self.stage / name)
        reports.snapshot(self.root, self.work, self.suites)

    def receipt(self):
        return reports.report(self.work, self.suites, coqc="Coq", ocaml="OCaml", now=10)

    def test_report_is_bound_to_the_verified_snapshot(self):
        result = self.receipt()
        self.assertEqual(result["inputs_sha256"], reports.fingerprint(self.root, self.suites))
        self.assertEqual(result["suites"][0]["listed"], 2)
        self.assertEqual(result["suites"][0]["closed"], 3)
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

    def test_registry_must_match_verifier_order(self):
        self.registry.write_text("")
        with self.assertRaisesRegex(ValueError, "registry"):
            reports.snapshot(self.root, self.work / "other", self.suites)

    def test_cannot_publish_while_overwriting_extractions(self):
        result = subprocess.run(
            ["bash", ROOT / "proofs/verify.sh", "--bless", "--json"], capture_output=True,
        )
        self.assertNotEqual(result.returncode, 0)
        self.assertEqual(result.stdout, b"")


if __name__ == "__main__":
    unittest.main()
