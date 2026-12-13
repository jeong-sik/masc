"""Faults that an assumptions line count alone cannot detect."""

import importlib.util
from pathlib import Path
from tempfile import TemporaryDirectory
import unittest


ROOT = Path(__file__).resolve().parents[3]
SPEC = importlib.util.spec_from_file_location("proof_inventory", ROOT / "proofs/proof_inventory.py")
inventory = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(inventory)


class ProofInventoryTest(unittest.TestCase):
    def setUp(self):
        temp = TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.root = Path(temp.name)
        self.stage = self.root / "proofs/example"
        self.stage.mkdir(parents=True)
        self.rows = ["proofs/example|Sample|Rules.v|example_laws|lib/example|1"]
        for name in ("Rules", "Composition", "Assumptions", "Extract"):
            (self.stage / f"{name}.v").touch()
            self.index(name, "")
        lib = self.root / "lib/example"
        lib.mkdir(parents=True)
        for ext in ("ml", "mli"):
            (lib / f"example_laws.{ext}").touch()
        self.index("Rules", "prf 8:11 <> safe\nprf 21:24 Nested safe\n")
        self.index("Composition", "prf 9:12 <> safe\n")
        self.queries("Assumptions", [("Sample.Rules", "<>", "safe")])

    def index(self, unit, records):
        (self.stage / f"{unit}.glob").write_text(f"DIGEST x\nFSample.{unit}\n{records}")

    def queries(self, unit, proofs):
        source, refs = "", ""
        for module, scope, name in proofs:
            source += "Print Assumptions "
            symbol = inventory.qualified(module, scope, name)
            refs += f"R{len(source)}:{len(source) + len(symbol) - 1} {module} {scope} {name} thm\n"
            source += symbol + ".\n"
        (self.stage / f"{unit}.v").write_text(source)
        self.index(unit, refs)

    def test_same_leaf_in_different_modules(self):
        self.assertEqual(inventory.generate(self.stage, "Sample", "Rules.v", 1), 3)
        generated = (self.stage / "AllAssumptions.v").read_text()
        self.assertIn("Print Assumptions Sample.Rules.Nested.safe.", generated)
        self.assertIn("Print Assumptions Sample.Composition.safe.", generated)
        self.queries("AllAssumptions", [
            ("Sample.Rules", "<>", "safe"),
            ("Sample.Rules", "Nested", "safe"),
            ("Sample.Composition", "<>", "safe"),
        ])
        inventory.complete(self.stage, "Sample", "Rules.v", 3)
        self.queries("AllAssumptions", [("Sample.Rules", "<>", "safe")])
        with self.assertRaises(ValueError):
            inventory.complete(self.stage, "Sample", "Rules.v", 1)

    def test_duplicates_and_foreign_proofs(self):
        for queries in [
            [("Sample.Rules", "<>", "safe")] * 2,
            [("Other.Rules", "<>", "safe")],
        ]:
            with self.subTest(queries=queries), self.assertRaises(ValueError):
                self.queries("Assumptions", queries)
                inventory.generate(self.stage, "Sample", "Rules.v", len(queries))

    def test_wrong_command_and_extra_proof(self):
        (self.stage / "Assumptions.v").write_text("Check Sample.Rules.safe.\n")
        with self.assertRaises(ValueError):
            inventory.generate(self.stage, "Sample", "Rules.v", 1)
        self.index("Assumptions", "prf 1:2 <> hidden\n")
        with self.assertRaises(ValueError):
            inventory.generate(self.stage, "Sample", "Rules.v", 1)

    def test_redirected_output_cannot_replace_a_check(self):
        path = self.stage / "Assumptions.v"
        path.write_text('Redirect "other" Print Assumptions safe.\nPrint Assumptions Nat.add.\n')
        with self.assertRaises(ValueError):
            inventory.generate(self.stage, "Sample", "Rules.v", 1)
        path.write_text("Print Assumptions (* an (* inner *) comment *) safe.\n")
        self.assertEqual(inventory.generate(self.stage, "Sample", "Rules.v", 1), 3)

    def test_comments_keep_keyword_boundaries(self):
        path = self.stage / "Rules.v"
        path.write_text("(* Axiom in a comment *) Axiom(* gap *)name : True.")
        with self.assertRaises(ValueError):
            inventory.check_source(path)
        path.write_text('Definition s := "".\n(* nested (* Axiom in a comment *) *)')
        inventory.check_source(path)

    def test_reserved_unit_never_overwrites_source(self):
        with self.assertRaisesRegex(ValueError, "invalid suite"):
            inventory.check_registry(self.root, [self.rows[0].replace("Rules.v", "Allassumptions.v")])
        path = self.stage / "AllAssumptions.v"
        path.write_text("existing")
        with self.assertRaises(FileExistsError):
            inventory.generate(self.stage, "Sample", "Rules.v", 1)
        self.assertEqual(path.read_text(), "existing")

    def test_orphans_and_missing_extraction(self):
        inventory.check_registry(self.root, self.rows)
        with self.assertRaises(ValueError):
            inventory.check_registry(self.root, self.rows * 2)
        (self.root / "lib/example/example_laws.mli").unlink()
        with self.assertRaises(ValueError):
            inventory.check_registry(self.root, self.rows)
        inventory.check_registry(self.root, self.rows, bless=True)
        (self.stage / "Uncompiled.v").touch()
        with self.assertRaises(ValueError):
            inventory.check_registry(self.root, self.rows, bless=True)

    def test_unregistered_extraction_and_invalid_path(self):
        with self.assertRaises(ValueError):
            inventory.check_registry(self.root, [self.rows[0].replace("lib/example", "lib/../example")])
        (self.root / "lib/example/unused_laws.ml").touch()
        with self.assertRaises(ValueError):
            inventory.check_registry(self.root, self.rows, bless=True)


if __name__ == "__main__":
    unittest.main()
