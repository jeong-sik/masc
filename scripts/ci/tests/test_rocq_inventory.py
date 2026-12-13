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
        self.assertEqual(inventory.supplement(self.stage, "Sample", "Rules.v", 1), 2)
        supplement = (self.stage / "Supplement.v").read_text()
        self.assertIn("Print Assumptions Sample.Rules.Nested.safe.", supplement)
        self.assertIn("Print Assumptions Sample.Composition.safe.", supplement)
        self.queries("Supplement", [
            ("Sample.Rules", "Nested", "safe"),
            ("Sample.Composition", "<>", "safe"),
        ])
        inventory.complete(self.stage, "Sample", "Rules.v", 1, 2)
        self.queries("Supplement", [("Sample.Rules", "<>", "safe")])
        with self.assertRaises(ValueError):
            inventory.complete(self.stage, "Sample", "Rules.v", 1, 1)

    def test_duplicates_and_foreign_proofs(self):
        for queries in [
            [("Sample.Rules", "<>", "safe")] * 2,
            [("Other.Rules", "<>", "safe")],
        ]:
            with self.subTest(queries=queries), self.assertRaises(ValueError):
                self.queries("Assumptions", queries)
                inventory.supplement(self.stage, "Sample", "Rules.v", len(queries))

    def test_wrong_command_and_extra_proof(self):
        (self.stage / "Assumptions.v").write_text("Check Sample.Rules.safe.\n")
        with self.assertRaises(ValueError):
            inventory.supplement(self.stage, "Sample", "Rules.v", 1)
        self.index("Assumptions", "prf 1:2 <> hidden\n")
        with self.assertRaises(ValueError):
            inventory.supplement(self.stage, "Sample", "Rules.v", 1)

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
