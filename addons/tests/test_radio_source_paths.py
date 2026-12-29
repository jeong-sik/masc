"""scripts/lib/radio-source-id.sh names what the station's OCaml programs are built from.

This reads the Dune files, so an OCaml change can fail it. It runs beside the
tests that ask those programs, and not with the page tests.
"""
from __future__ import annotations

import importlib.util
import json
from pathlib import Path
import posixpath
import re
import subprocess
import sys
import unittest

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / "addons/radio"))
from build_version import OBJECT_ID  # noqa: E402

DECIDER_TARGETS = ("bin/masc_radio_decide.exe", "bin/masc_radio_recording.exe")


def _load_dune_deps():
    helper = ROOT / "scripts/ci/dune_deps.py"
    module_name = "_test_radio_source_paths_dune_deps"
    spec = importlib.util.spec_from_file_location(module_name, helper)
    assert spec is not None and spec.loader is not None
    module = importlib.util.module_from_spec(spec)
    sys.modules[module_name] = module
    spec.loader.exec_module(module)
    return module


class SourceIdDuneClosureTests(unittest.TestCase):
    """Keep scripts/lib/radio-source-id.sh aligned with Dune's decider dependency closure."""

    @staticmethod
    def _rule_external_file_deps(
        dune_deps,
        base_dir: str,
        forms: list,
        *,
        covered_dirs: set[str],
    ) -> set[str]:
        """Collect external repository file inputs declared by `(rule ...)` stanzas."""
        # lib/radio_source/dune invokes radio-source-id.sh itself to emit the
        # stamp; scripts/install-radio.py verifies the script separately.
        self_script = "scripts/lib/radio-source-id.sh"
        found: set[str] = set()

        def record(raw: str) -> None:
            if not raw or raw.startswith(":") or "%{" in raw:
                return
            resolved = posixpath.normpath(posixpath.join(base_dir, raw))
            if resolved == self_script or resolved == ".." or resolved.startswith("../"):
                return
            if any(resolved == d or resolved.startswith(f"{d}/") for d in covered_dirs):
                return
            found.add(resolved)

        def walk_for_dep_vars(node) -> None:
            if isinstance(node, str):
                for match in re.finditer(r"%\{dep:([^}]+)\}", node):
                    record(match[1])
            elif isinstance(node, list):
                for item in node:
                    walk_for_dep_vars(item)

        for form in forms:
            if not form or form[0] != "rule":
                continue
            for dep_field in dune_deps.fields(form, "deps"):
                for item in dep_field[1:]:
                    if isinstance(item, str):
                        record(item)
                    elif isinstance(item, list) and len(item) == 2 and item[0] in ("file", "source_tree"):
                        if isinstance(item[1], str):
                            record(item[1])
            walk_for_dep_vars(form)
        return found

    def test_tracked_paths_match_bundled_ocaml_decider_dune_dependencies(self):
        dune_deps = _load_dune_deps()
        script = ROOT / "scripts/lib/radio-source-id.sh"
        watched = subprocess.check_output(["sh", str(script), "--paths"], cwd=ROOT, text=True).splitlines()
        self.assertEqual(len(watched), len(set(watched)), f"duplicate paths in {script}: {watched}")

        inputs = dune_deps.program_inputs_from_repo(ROOT, DECIDER_TARGETS)
        expected_libs = {directory.rstrip("/") for directory in inputs.directories}
        expected_files = set(inputs.files)
        expected_bins = {
            f"{prefix}{ext}"
            for prefix in inputs.module_prefixes
            for ext in ("ml", "mli")
        }
        covered_dirs = {"addons/radio", *expected_libs}
        expected_rule_deps: set[str] = set()
        # radio-source-id.sh excludes lib/*/test/**; verify every watched library
        # declares `(include_subdirs no)` so test subtrees are never compiled in,
        # and gather any external build-rule inputs (such as code generators).
        for lib_dir in sorted(expected_libs):
            with self.subTest(lib_dir=lib_dir):
                forms = list(dune_deps.included_forms(str(ROOT / lib_dir / "dune")))
                self.assertIn(["include_subdirs", "no"], forms, f"{lib_dir}/dune must keep (include_subdirs no)")
                expected_rule_deps.update(
                    self._rule_external_file_deps(dune_deps, lib_dir, forms, covered_dirs=covered_dirs)
                )
        for dune_file in sorted(expected_files):
            forms = list(dune_deps.included_forms(str(ROOT / dune_file)))
            base_dir = posixpath.dirname(dune_file) or "."
            expected_rule_deps.update(
                self._rule_external_file_deps(dune_deps, base_dir, forms, covered_dirs=covered_dirs)
            )
        self.assertIn("bin/dune", expected_files)
        self.assertIn("scripts/embed-setup.py", expected_rule_deps)
        expected = {
            "addons/radio",
            "addons/protocol.py",
            *expected_libs,
            *expected_files,
            *expected_bins,
            *expected_rule_deps,
        }
        self.assertEqual(set(watched), expected)

    def test_real_checkout_emits_valid_json_and_ocaml_stamp(self):
        script = ROOT / "scripts/lib/radio-source-id.sh"
        record = json.loads(subprocess.check_output(["sh", str(script), str(ROOT)], text=True))
        self.assertRegex(record["source"], rf"\A(?:{OBJECT_ID.pattern})\Z")
        stamp = subprocess.check_output(["sh", str(script), "--ocaml"], cwd=ROOT, text=True)
        watched = subprocess.check_output(["sh", str(script), "--paths"], cwd=ROOT, text=True).splitlines()
        pathspecs = [
            *watched,
            ":(exclude,glob)addons/radio/*.md",
            ":(exclude,glob)lib/*/test/**",
        ]
        dirty_worktree = subprocess.run(
            ["git", "--no-replace-objects", "--no-optional-locks", "-C", str(ROOT),
             "diff", "--quiet", "--no-ext-diff", "--no-textconv", "HEAD", "--", *pathspecs],
        ).returncode != 0
        dirty_index = subprocess.run(
            ["git", "--no-replace-objects", "--no-optional-locks", "-C", str(ROOT),
             "diff", "--cached", "--quiet", "--no-ext-diff", "--no-textconv", "HEAD", "--", *pathspecs],
        ).returncode != 0
        untracked = subprocess.check_output(
            ["git", "--no-replace-objects", "--no-optional-locks", "-C", str(ROOT),
             "ls-files", "--others", "--exclude-standard", "--", *pathspecs],
            text=True,
        ).strip()
        if dirty_worktree or dirty_index or untracked:
            self.assertEqual(stamp, "let stamp : string option = None\n")
        else:
            expected_at = "unknown" if record["changed_at"] is None else str(record["changed_at"])
            self.assertEqual(stamp, f'let stamp : string option = Some "{record["source"]}@{expected_at}"\n')


if __name__ == "__main__":
    unittest.main()
