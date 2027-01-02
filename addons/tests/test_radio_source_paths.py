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
import tomllib
import unittest

ROOT = Path(__file__).resolve().parents[2]
sys.path[:0] = [str(ROOT / "addons/radio"), str(ROOT / "addons/tests")]
import clock_decider  # noqa: E402
import recording_decider  # noqa: E402
from test_radio_build_version import MASC_SOURCE, RECORD, PublishedRecordFixture, readings  # noqa: E402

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
        # stamp. The radio publisher verifies the script separately.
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
        self.assertIn("lib/radio_data", expected_libs)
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
        self.assertRegex(record["source"], r"\A(?:[0-9a-f]{40}|[0-9a-f]{64})\Z")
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


class PublishedSourcePathTests(PublishedRecordFixture):
    def test_ocaml_decider_changes_update_the_source_id_and_non_shipped_files_do_not(self):
        package, record = self.first_publication()
        initial_ts = record["changed_at"]
        self.assertIsNotNone(initial_ts)

        # Top-level Markdown docs, library unit tests and unrelated OCaml files
        # leave the radio source ID and timestamp untouched.
        for ignored in (
            "addons/radio/README.md",
            "lib/radio_recording/test/test_radio_recording.ml",
            "lib/radio_recording_wire/test/test_radio_recording_wire.ml",
            "bin/masc_radio_heard.ml",
            "lib/radio_web/radio_web.ml",
            "elsewhere.txt",
        ):
            with self.subTest(ignored=ignored):
                self.commit(ignored, f"Change non-shipped {ignored}")
                self.assert_unchanged_publication(package, record)
                self.assertEqual(self.stamp(), f"{record['source']}@{record['changed_at']}")

        # Any bundled OCaml decider source or transitive library edit changes
        # the source ID so a previously published package reads as "older".
        decider_paths = (
            "bin/masc_radio_decide.ml",
            "bin/masc_radio_decide.mli",
            "bin/masc_radio_recording.ml",
            "bin/masc_radio_recording.mli",
            "lib/radio_clock_laws/radio_clock_laws.ml",
            "lib/radio_clock_report/radio_clock_report.ml",
            "lib/radio_clock_wire/radio_clock_wire.ml",
            "lib/radio_recording/radio_recording.ml",
            "lib/radio_recording_laws/radio_recording_laws.ml",
            "lib/radio_recording_wire/radio_recording_wire.ml",
            "lib/radio_source/dune",
            "lib/json_encode/json_encode.ml",
            "bin/dune",
            "lib/radio_data/embed.ml",
            "lib/radio_data/dune",
        )
        step_ts = initial_ts
        for path in decider_paths:
            with self.subTest(path=path):
                prior_package, before = package, record
                step_ts += 1
                self.env = {**self.env, "GIT_COMMITTER_DATE": f"@{step_ts} +0000"}
                changed = self.commit(path, f"Change {path}")
                new_stamp = self.stamp()
                self.assertEqual(readings(prior_package, {MASC_SOURCE: new_stamp})["radio_version"], "older")
                package, record = self.publish_preview()
                self.assertNotEqual(record["source"], before["source"])
                self.assertEqual((record["source"], record["commit"]), (self.name(), changed))
                self.assertEqual(new_stamp, f"{record['source']}@{record['changed_at']}")
                self.assertEqual(readings(package, {MASC_SOURCE: new_stamp})["radio_version"], "same")

    def test_non_ascii_excluded_and_tracked_paths_preserve_or_update_source_id(self):
        self.commit("lib/radio_recording/radio_recording.ml", "Seed radio_recording library")
        self.git("fetch", "-q", "origin")

        decide = self.program("masc-radio-decide-unicode", clock_decider.names_line())
        recording = self.program("masc-radio-recording-unicode", recording_decider.names_line())
        initial = self.install("--decide", decide, "--recording", recording)
        live_package = Path(initial["manifest_path"]).parent
        record = json.loads((live_package / RECORD).read_text(encoding="utf-8"))
        initial_stamp = self.stamp()
        self.assertEqual(initial_stamp, f"{record['source']}@{record['changed_at']}")
        self.assertEqual(readings(live_package, {MASC_SOURCE: initial_stamp})["radio_version"], "same")

        step_ts = record["changed_at"]
        # Non-ASCII (and git-quoted) excluded test files and top-level Markdown docs
        # must leave source ID, changed_at, --ocaml cleanliness, and decider
        # publication/upgrade compatibility untouched.
        for excluded in (
            "lib/radio_recording/test/자료.ml",
            "lib/radio_recording/test/하위/자료.ml",
            "addons/radio/안내.md",
            'addons/radio/quote"doc.md',
        ):
            with self.subTest(excluded=excluded):
                target = self.repo / excluded
                target.parent.mkdir(parents=True, exist_ok=True)
                target.write_text("# non-ascii excluded\n", encoding="utf-8")
                self.assertEqual(self.stamp(), initial_stamp)
                self.git("add", excluded)
                self.assertEqual(self.stamp(), initial_stamp)
                step_ts += 1
                self.env = {**self.env, "GIT_COMMITTER_DATE": f"@{step_ts} +0000"}
                self.git("commit", "-qm", f"Add excluded {excluded}")
                self.git("push", "-q", "origin", "main")
                self.git("fetch", "-q", "origin")

                after_record = json.loads(
                    subprocess.check_output(
                        ["sh", "scripts/lib/radio-source-id.sh", "."],
                        cwd=self.repo, env=self.env, text=True,
                    )
                )
                self.assertEqual(after_record, record)
                self.assertEqual(self.stamp(), initial_stamp)
                # Existing decider binaries still satisfy both publish and upgrade.
                self.assertFalse(self.install("--dry-run", "--decide", decide, "--recording", recording)["changed"])
                self.assertIn("already", self.upgrade("--decide", decide, "--recording", recording))

        # Editing a committed non-ASCII test file also keeps source ID and changed_at intact,
        # and an active publish with the existing decider binaries still succeeds.
        test_doc = self.repo / "lib/radio_recording/test/자료.ml"
        test_doc.write_text("# edited non-ascii test\n", encoding="utf-8")
        self.assertEqual(self.stamp(), initial_stamp)
        step_ts += 1
        self.env = {**self.env, "GIT_COMMITTER_DATE": f"@{step_ts} +0000"}
        self.git("add", "lib/radio_recording/test/자료.ml")
        self.git("commit", "-qm", "Edit non-ascii test")
        self.git("push", "-q", "origin", "main")
        self.git("fetch", "-q", "origin")
        self.assertEqual(self.stamp(), initial_stamp)
        republish_flags = ("--web-port", "19424", "--decide", decide, "--recording", recording)
        plan = self.install(*republish_flags, "--dry-run")
        self.assertTrue(plan["changed"])
        republished = self.install(*republish_flags, "--publish", plan["publish_id"])
        live_package = Path(republished["manifest_path"]).parent
        self.assertEqual(json.loads((live_package / RECORD).read_text(encoding="utf-8")), record)
        self.assertFalse((live_package / "안내.md").exists())
        self.assertEqual(readings(live_package, {MASC_SOURCE: initial_stamp})["radio_version"], "same")

        # Adding or modifying a tracked non-ASCII source file MUST change source ID,
        # fail closed to None while uncommitted, reject stale deciders, and publish
        # cleanly once deciders are rebuilt for HEAD.
        for tracked, package_rel in (
            ("addons/radio/sub/자료.txt", "sub/자료.txt"),
            ("addons/radio/sub/안내.md", "sub/안내.md"),
            ("lib/radio_recording/자료.ml", None),
        ):
            for phase, body in (("add", "v1\n"), ("modify", "v2\n")):
                with self.subTest(tracked=tracked, phase=phase):
                    before_record = record
                    target = self.repo / tracked
                    target.parent.mkdir(parents=True, exist_ok=True)
                    target.write_text(body, encoding="utf-8")
                    self.assertEqual(self.raw_ocaml(), "let stamp : string option = None\n")
                    self.git("add", tracked)
                    self.assertEqual(self.raw_ocaml(), "let stamp : string option = None\n")
                    step_ts += 1
                    self.env = {**self.env, "GIT_COMMITTER_DATE": f"@{step_ts} +0000"}
                    self.git("commit", "-qm", f"{phase} tracked {tracked}")
                    self.git("push", "-q", "origin", "main")
                    self.git("fetch", "-q", "origin")
                    changed = self.git("rev-parse", "HEAD")

                    new_record = json.loads(
                        subprocess.check_output(
                            ["sh", "scripts/lib/radio-source-id.sh", "."],
                            cwd=self.repo, env=self.env, text=True,
                        )
                    )
                    self.assertNotEqual(new_record["source"], before_record["source"])
                    self.assertEqual(new_record["commit"], changed)
                    self.assertEqual(new_record["changed_at"], step_ts)
                    new_stamp = self.stamp()
                    self.assertEqual(new_stamp, f"{new_record['source']}@{step_ts}")
                    installed = self.installed_state()
                    refusal = self.upgrade("--decide", decide, "--recording", recording, refused=True)
                    self.assert_source_conflict(refusal, before_record["source"], new_record["source"])
                    self.assertEqual(self.installed_state(), installed)

                    decide = self.program(f"masc-radio-decide-{step_ts}", clock_decider.names_line())
                    recording = self.program(f"masc-radio-recording-{step_ts}", recording_decider.names_line())
                    self.assertIn("Published", self.upgrade("--decide", decide, "--recording", recording))
                    live_package = Path(tomllib.loads(self.declaration.read_text(encoding="utf-8"))["manifest_path"]).parent
                    record = json.loads((live_package / RECORD).read_text(encoding="utf-8"))
                    self.assertEqual(record, new_record)
                    if package_rel is not None:
                        self.assertEqual((live_package / package_rel).read_text(encoding="utf-8"), body)
                    self.assertEqual(readings(live_package, {MASC_SOURCE: new_stamp})["radio_version"], "same")

        # Toggling core.quotePath must never change the canonical source ID for non-ASCII tracked files.
        expected_source = record["source"]
        for quote_path in ("false", "true"):
            self.git("config", "core.quotePath", quote_path)
            self.assertEqual(self.name(), expected_source)

        # Global git pathspec env vars must not break --literal-pathspecs staging checks
        # or radio-source-id.sh's exclude pathspecs.
        for pathspec_var in (
            "GIT_GLOB_PATHSPECS",
            "GIT_NOGLOB_PATHSPECS",
            "GIT_ICASE_PATHSPECS",
            "GIT_LITERAL_PATHSPECS",
        ):
            with self.subTest(pathspec_var=pathspec_var):
                saved_env = self.env
                self.env = {**saved_env, pathspec_var: "1"}
                try:
                    self.assertEqual(self.name(), expected_source)
                    self.assertFalse(
                        self.install(
                            "--web-port", "19424", "--decide", decide, "--recording", recording, "--dry-run"
                        )["changed"]
                    )
                finally:
                    self.env = saved_env


if __name__ == "__main__":
    unittest.main()
