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
        for control in inventory.CONTROL:
            (self.root / control).touch()
        (self.root / "proofs/suites.tsv").write_text(self.rows[0].replace("|", "\t"))
        (self.stage / "Extract.v").write_text('Extraction "example_laws.ml" sample.\n')
        lib = self.root / "lib/example"
        lib.mkdir(parents=True)
        for ext in ("ml", "mli"):
            (lib / f"example_laws.{ext}").touch()
        (self.stage / "example_laws.ml").touch()
        (self.stage / "example_laws.mli").touch()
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

    def test_every_loaded_module_is_one_that_rocq_dep_lists(self):
        source = self.stage / "Composition.v"
        for text in ("From Other Require Rules.\nTheorem safe : True.\n",
                     "(* note *) Require Other.Rules.\n",
                     "Inductive call :=\n  | Load (name : nat)\n  | Save.\nDefinition first := Load 1.\n"):
            with self.subTest(accepted=text):
                source.write_text(text)
                inventory.check_source(source)
        for text in ("Instructions From Other Require Rules.\n", "Goal True.\n- From Other Require Rules.\n",
                     "Load Rules.\n", 'Time Timeout 5 Load "Rules".\n'):
            with self.subTest(refused=text), self.assertRaisesRegex(ValueError, "plain Require"):
                source.write_text(text)
                inventory.check_source(source)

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
        inventory.complete(self.stage, "Sample", "Rules.v", 3, "example_laws")
        self.queries("AllAssumptions", [("Sample.Rules", "<>", "safe")])
        with self.assertRaises(ValueError):
            inventory.complete(self.stage, "Sample", "Rules.v", 1, "example_laws")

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
        self.queries("Assumptions", [("Sample.Rules", "<>", "safe")])
        with (self.stage / "Assumptions.glob").open("a") as out:
            out.write("prf 1:2 <> hidden\n")
        with self.assertRaisesRegex(ValueError, "outside the decision"):
            inventory.generate(self.stage, "Sample", "Rules.v", 1)

    def test_hidden_proof_and_unregistered_generated_code(self):
        self.queries("AllAssumptions", [
            ("Sample.Rules", "<>", "safe"),
            ("Sample.Rules", "Nested", "safe"),
            ("Sample.Composition", "<>", "safe"),
        ])
        self.index("Extract", "prf 1:2 <> hidden\n")
        with self.assertRaisesRegex(ValueError, "extraction directive"):
            inventory.complete(self.stage, "Sample", "Rules.v", 3, "example_laws")
        self.index("Extract", "")
        output = self.stage / "example_laws.mli"
        output.unlink()
        with self.assertRaisesRegex(ValueError, "extracted pair"):
            inventory.complete(self.stage, "Sample", "Rules.v", 3, "example_laws")
        output.symlink_to(self.stage / "example_laws.ml")
        with self.assertRaisesRegex(ValueError, "extracted pair"):
            inventory.complete(self.stage, "Sample", "Rules.v", 3, "example_laws")
        output.unlink()
        output.touch()
        (self.stage / "sub").mkdir()
        (self.stage / "sub/other.ml").touch()
        with self.assertRaisesRegex(ValueError, "extracted pair"):
            inventory.complete(self.stage, "Sample", "Rules.v", 3, "example_laws")

    def test_redirected_output_cannot_replace_a_check(self):
        path = self.stage / "Assumptions.v"
        path.write_text('Redirect "other" Print Assumptions safe.\n')
        with self.assertRaises(ValueError):
            inventory.generate(self.stage, "Sample", "Rules.v", 1)
        path.write_text("Print Assumptions (* an (* inner *) comment *) safe(* tail *).\n")
        self.assertEqual(inventory.generate(self.stage, "Sample", "Rules.v", 1), 3)

    def test_comments_keep_keyword_boundaries(self):
        path = self.stage / "Rules.v"
        path.write_text("(* Axiom in a comment *) Axiom(* gap *)name : True.")
        with self.assertRaises(ValueError):
            inventory.check_source(path)
        path.write_text('Definition s := "".\n(* nested (* Axiom in a comment *) *)')
        inventory.check_source(path)

    def test_strings_inside_and_outside_comments(self):
        path = self.stage / "Rules.v"
        path.write_text('Definition s := "(* Axiom "" Parameter *)".\n'
                        '(* "(*" nested (* "*)" *) admit *) Definition admit\' := 1.')
        inventory.check_source(path)
        for source in ('"(*" Axiom foo : True.', '(* "*)" *) Admitted.', '"unterminated', '(* missing'):
            with self.subTest(source=source), self.assertRaises(ValueError):
                path.write_text(source)
                inventory.check_source(path)

    def test_reserved_unit_never_overwrites_source(self):
        with self.assertRaisesRegex(ValueError, "invalid suite"):
            inventory.check_registry(self.root, [self.rows[0].replace("Rules.v", "Allassumptions.v")])
        path = self.stage / "AllAssumptions.v"
        path.write_text("existing")
        with self.assertRaises(FileExistsError):
            inventory.generate(self.stage, "Sample", "Rules.v", 1)
        self.assertEqual(path.read_text(), "existing")

    def test_all_listed_still_runs_an_independent_audit(self):
        self.queries("Assumptions", [
            ("Sample.Rules", "<>", "safe"),
            ("Sample.Rules", "Nested", "safe"),
            ("Sample.Composition", "<>", "safe"),
        ])
        self.assertEqual(inventory.generate(self.stage, "Sample", "Rules.v", 3), 3)
        self.assertEqual((self.stage / "AllAssumptions.v").read_text().count("Print Assumptions"), 3)

    def test_registry_checks_the_declared_output_name(self):
        source = self.stage / "Extract.v"
        source.write_text('(* generated *) Extraction "example_laws.ml" demo.\n')
        inventory.check_registry(self.root, self.rows)
        source.write_text('Extraction "different_laws.ml" demo.\n')
        for bless in (False, True):
            with self.assertRaisesRegex(ValueError, "example_laws"):
                inventory.check_registry(self.root, self.rows, bless=bless)

    def test_only_regular_files_and_directories_belong_in_the_inventory(self):
        original = self.root / "proofs/suites.tsv"
        original.unlink()
        original.symlink_to(self.stage / "Rules.v")
        with self.assertRaisesRegex(ValueError, "regular file"):
            inventory.check_registry(self.root, self.rows, bless=True)
        original.unlink()
        original.write_text(self.rows[0].replace("|", "\t"))
        (self.root / "lib/alias").symlink_to(self.root / "lib/example", target_is_directory=True)
        with self.assertRaisesRegex(ValueError, "linked directory"):
            inventory.check_registry(self.root, self.rows)

    def test_bless_cannot_copy_into_an_output_directory(self):
        output = self.root / "lib/example/example_laws.ml"
        output.unlink()
        output.mkdir()
        with self.assertRaisesRegex(ValueError, "invalid extraction destination"):
            inventory.check_registry(self.root, self.rows, bless=True)
        output.rmdir()
        output.with_suffix(".mli").unlink()
        output.parent.rmdir()
        with self.assertRaisesRegex(ValueError, "invalid extraction destination"):
            inventory.check_registry(self.root, self.rows, bless=True)

    def test_incomplete_pair_does_not_modify_the_destination(self):
        folder = self.root / "lib/example"
        before = set(folder.iterdir())
        (self.stage / "example_laws.mli").write_bytes(b"new")
        (self.stage / "example_laws.ml").unlink()
        with self.assertRaises(FileNotFoundError):
            inventory.install_pair(self.stage, folder, "example_laws")
        self.assertEqual(set(folder.iterdir()), before)
        self.assertEqual((folder / "example_laws.mli").read_bytes(), b"")

    def test_inventory_uses_regular_files_and_exact_suffixes(self):
        for name in ("unused_laws.ml.bak.ml", "other_laws.mli.old.mli"):
            (self.root / "lib" / name).touch()
        (self.root / "lib/unused_laws.ml").mkdir()
        (self.stage / "Unused.v").mkdir()
        inventory.check_registry(self.root, self.rows)
        (self.stage / ".v").touch()
        with self.assertRaisesRegex(ValueError, "proof source"):
            inventory.check_registry(self.root, self.rows)

    def test_unproved_declarations_in_a_compiler_index_are_rejected(self):
        self.index("Rules", "ax 1:2 <> unfinished\n")
        with self.assertRaisesRegex(ValueError, "unproved"):
            inventory.declarations(self.stage, "Sample", "Rules.v")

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

    def test_a_suite_may_keep_its_extraction_beside_its_proof(self):
        for ext in ("ml", "mli"):
            (self.root / f"lib/example/example_laws.{ext}").unlink()
        beside = [self.rows[0].replace("lib/example", "proofs/example")]
        (self.root / "proofs/suites.tsv").write_text(beside[0].replace("|", "\t"))
        inventory.check_registry(self.root, beside)
        (self.root / "proofs/example/stale_laws.ml").touch()
        with self.assertRaisesRegex(ValueError, "unregistered or missing extraction"):
            inventory.check_registry(self.root, beside)
        (self.root / "proofs/example/stale_laws.ml").unlink()
        (self.root / "proofs/other").mkdir()
        elsewhere = [self.rows[0].replace("lib/example", "proofs/other")]
        (self.root / "proofs/suites.tsv").write_text(elsewhere[0].replace("|", "\t"))
        with self.assertRaisesRegex(ValueError, "invalid suite"):
            inventory.check_registry(self.root, elsewhere)


if __name__ == "__main__":
    unittest.main()
