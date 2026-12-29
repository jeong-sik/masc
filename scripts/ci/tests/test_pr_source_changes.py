#!/usr/bin/env python3
# pyright: strict
"""The `rocq-proofs`, `radio-web`, `graphql-schema` and `design-engine` answers
of scripts/ci/pr_source_changes.py.

The `rocq-proofs` job of .github/workflows/pr-type-check.yml runs only when
this answer is `true`, so a path the verifier reads that answers `false`
skips the proofs, and the skipped check still satisfies the ruleset. The
radio web tests in the `changes` job are gated the same way by `radio-web`,
the radio program tests in `type-check` by `radio-programs`, the
`graphql-schema-check` job by `graphql-schema`, and the `design-engine` job by
`design-engine`.
"""

from __future__ import annotations

import ast
import importlib.util
import json
import os
import re
import shlex
import subprocess
import sys
import tempfile
import unittest
from collections.abc import Iterable
from pathlib import Path
from types import ModuleType
from typing import cast
from unittest.mock import patch

ROOT = Path(__file__).resolve().parents[3]
SCRIPT = ROOT / "scripts" / "ci" / "pr_source_changes.py"
DUNE_DEPS = ROOT / "scripts" / "ci" / "dune_deps.py"
WORKFLOW = ROOT / ".github" / "workflows" / "pr-type-check.yml"


def load(name: str) -> ModuleType:
    spec = importlib.util.spec_from_file_location(name, SCRIPT.with_name(f"{name}.py"))
    assert spec is not None and spec.loader is not None
    module = importlib.util.module_from_spec(spec)
    sys.modules[spec.name] = module
    spec.loader.exec_module(module)
    return module


SOURCES = load("pr_source_changes")
MANUAL = load("manual_rocq")


class BuildInputs(unittest.TestCase):
    def test_files_the_build_only_copies_or_never_reads_skip_the_compile(self) -> None:
        for path in (
            "addons/design-studio/engine/worker.mjs",
            "addons/music-studio/studio/index.html",
            "addons/radio/web.py",
            "addons/radio/site/app.js",
            "addons/tests/test_radio_web.py",
            "knowledge/research/tablature.md",
            "tools/alphatex/engine.mjs",
            "tools/alphatex/native/MusicSession.swift",
            "tools/design/src/compose.ts",
        ):
            with self.subTest(path=path):
                self.assertFalse(SOURCES.needs_type_check([path]))

    def test_a_named_input_or_a_dune_file_in_those_folders_compiles(self) -> None:
        for path in (
            "addons/radio/site_routes.py",
            "addons/design-studio/lane.toml",
            "tools/alphatex/package.json",
            "tools/alphatex/native/dune",
            "docs/examples/dune",
            "addons/camera/lane.toml",
            "tools/vst/host.py",
            "scripts/install-alphatex.sh",
            ".github/workflows/pr-type-check.yml",
        ):
            with self.subTest(path=path):
                self.assertTrue(SOURCES.needs_type_check(["knowledge/research/tablature.md", path]))


class RocqInputs(unittest.TestCase):
    def test_paths_the_verifier_reads(self) -> None:
        for path in (
            "proofs/verify.sh",
            "proofs/suites.tsv",
            "proofs/turn_reader/TurnReaderLaws.v",
            "proofs/ci-report.jq",
            "proofs/proof_inventory.py",
            "proofs/verification_report.py",
            "proofs/composition_report.py",
            "proofs/new-control",
            "lib/turn_reader/turn_reader_laws.ml",
            "lib/masc_tui/store/tool_batch_laws.mli",
            "lib/unregistered_laws.ml",
            "scripts/ci/tests/test_rocq_report.py",
            ".github/workflows/pr-type-check.yml",
            "scripts/ci/pr_source_changes.py",
        ):
            with self.subTest(path=path):
                self.assertTrue(SOURCES.needs_rocq_check([path]))

    def test_paths_the_verifier_does_not_read(self) -> None:
        for path in (
            "lib/turn_reader/turn_reader.ml",
            "lib/laws.ml",
            "lib/turn_reader/turn_reader_laws.ml.bak",
            "test/test_turn_reader_laws.ml",
            "scripts/ci/tests/test_run_tests_without_skips.py",
            "scripts/ci/tests/test_rocq_report.txt",
            "scripts/ci/dune_deps.py",
            "docs/guides/ROCQ-VERIFICATION.md",
            "changelog.d/60490.md",
            ".github/workflows/test.yml",
        ):
            with self.subTest(path=path):
                self.assertFalse(SOURCES.needs_rocq_check([path]))

    def test_release_paths_alone_cannot_establish_a_regular_document_edit(self) -> None:
        self.assertTrue(SOURCES.needs_rocq_check(["docs/a.md", "proofs/README.md"]))
        self.assertFalse(SOURCES.needs_rocq_check([]))


class RadioInputs(unittest.TestCase):
    def test_paths_both_groups_read(self) -> None:
        for path in (
            "addons/radio/web.py",
            "addons/radio/site/app.js",
            "addons/radio/lane.toml",
            "addons/protocol.py",
            "addons/tests/test_radio_web.py",
            "addons/tests/test_radio_receiver_version.py",
            "addons/tests/test_radio_song_notes.py",
            "addons/tests/test_radio_song_cards.py",
            "addons/tests/test_radio_show_songs.py",
            "addons/tests/radio_page.py",
            "addons/tests/radio_player/fixture.cjs",
            "addons/tests/radio_player/video.test.cjs",
            "addons/tests/radio_report.test.cjs",
            "addons/tests/radio_nacre.test.cjs",
            "addons/tests/radio_replay.test.cjs",
            "addons/tests/radio_notes.test.cjs",
            "addons/tests/radio_ci_requirements.txt",
            "config/patch-templates/preset-broadcast-station/patch.toml",
            "scripts/ci/radio-pr.json",
            "scripts/ci/run-radio-tests.sh",
            "scripts/ci/run_tests_without_skips.py",
            "scripts/install-radio.py",
            "scripts/lib/stable_executable.py",
            "scripts/lib/radio-source-id.sh",
            "scripts/radio-ctl.py",
            ".github/workflows/pr-type-check.yml",
            "scripts/ci/pr_source_changes.py",
        ):
            with self.subTest(path=path):
                self.assertTrue(SOURCES.needs_radio_web_check([path]))
                self.assertTrue(SOURCES.needs_radio_programs_check([path]))

    def test_paths_only_the_program_tests_read(self) -> None:
        # `changes` compiles nothing, so none of these can fail its web tests,
        # and every other job would wait for them.
        for path in (
            "addons/tests/test_radio_source_paths.py",
            "addons/tests/test_radio_recording_decider.py",
            "addons/tests/test_radio_canonical_recordings.py",
            "addons/tests/test_radio_broadcast_station.py",
            "addons/tests/test_radio_station_in_ocaml.py",
            "addons/tests/test_radio_store_in_ocaml.py",
            "addons/tests/test_radio_catalog_in_ocaml.py",
            "lib/radio_recording/radio_recording.ml",
            "lib/radio_recording_laws/radio_recording_laws.ml",
            "lib/radio_recording_wire/radio_recording_wire.ml",
            "bin/masc_radio_recording.ml",
            "bin/masc_radio_recording.mli",
            "lib/radio_station/radio_station_config.ml",
            "lib/radio_store/schema.sql",
            "lib/radio_store/test/radio_web_requests.ml",
            "lib/radio_store/test/dune",
            "lib/radio_schedule_laws/radio_schedule_laws.ml",
            "lib/radio_catalog_laws/radio_catalog_laws.ml",
            "lib/iana_zone/iana_zone.ml",
            "lib/addon_records/addon_records_json.ml",
            "lib/addon_worker/addon_worker.ml",
            "lib/lane_worker_server/lane_worker_server.ml",
            "lib/json_encode/json_encode.ml",
            "lib/fs_compat/fs_compat.ml",
            "lib/otoml_strings/otoml_strings.ml",
            "lib/sqlite_file/sqlite_file.ml",
            "lib/result_list/masc_result_list.ml",
            "packages/agent_core/lib/digest/sha256.ml",
            "bin/masc_addon_worker.ml",
            "bin/masc_addon_worker.mli",
            "bin/dune",
            "scripts/ci/dune_deps.py",
        ):
            with self.subTest(path=path):
                self.assertTrue(SOURCES.needs_radio_programs_check([path]))
                self.assertFalse(SOURCES.needs_radio_web_check([path]))

    def test_paths_the_radio_tests_do_not_read(self) -> None:
        for path in (
            "addons/tests/radio_weather.test.cjs",
            "bin/main_eio.ml",
            "bin/masc_radio_recording_other.ml",
            "lib/radio.ml",
            "lib/turn_reader/turn_reader.ml",
            "lib/masc_tui/core/state.ml",
            "lib/keeper_contract/keeper_contract.ml",
            "docs/radio.md",
        ):
            with self.subTest(path=path):
                self.assertFalse(SOURCES.needs_radio_web_check([path]))
                self.assertFalse(SOURCES.needs_radio_programs_check([path]))

    def test_radio_program_targets_match_pr_type_check_workflow(self) -> None:
        text = WORKFLOW.read_text(encoding="utf-8")
        self.assertIn(
            'git -C "$work" show "$GITHUB_SHA:scripts/ci/dune_deps.py" > "$decider/dune_deps.py"',
            text,
        )
        step = text.split(
            "      - name: Run the radio add-on's tests with this commit's programs\n", 1
        )[1].split("\n  rocq-proofs:", 1)[0]
        match = re.search(r"dune build --root \.((?:[^\n\\]|\\[^\n]|\\\n)*)", step)
        self.assertIsNotNone(match, "expected dune build command in radio programs step")
        assert match is not None
        tokens = shlex.split(match.group(1).replace("\\\n", " "))
        targets = tuple(tok for tok in tokens if tok.endswith(".exe"))
        self.assertEqual(targets, SOURCES.RADIO_PROGRAM_TARGETS)

    def test_radio_programs_cover_full_dune_transitive_closure(self) -> None:
        dune_deps = SOURCES._load_dune_deps()
        inputs = SOURCES.radio_program_inputs(ROOT)
        self.assertNotIn("bin/", inputs.directories)
        self.assertIn("bin/dune", inputs.files)
        self.assertIn("bin/masc_radio_recording.", inputs.module_prefixes)
        self.assertIn("bin/masc_addon_worker.", inputs.module_prefixes)

        # Independently compute per-target local library closures from the repo's
        # Dune files and assert every transitively linked directory selects the program tests.
        libs: dict[str, list[tuple[str, list[str]]]] = {}
        exes: dict[tuple[str, str], list[str]] = {}
        for top in ("bin", "lib", "packages"):
            for current, dirnames, filenames in os.walk(ROOT / top):
                dirnames[:] = sorted(d for d in dirnames if not dune_deps.skip_dir(d))
                if "dune" not in filenames:
                    continue
                rel_dir = Path(current).relative_to(ROOT).as_posix()
                for form in dune_deps.included_forms(str(Path(current) / "dune")):
                    deps: list[str] = []
                    for field in dune_deps.fields(form, "libraries"):
                        for item in field[1:]:
                            if isinstance(item, str):
                                deps.append(item)
                            elif isinstance(item, list):
                                pair = cast("list[object]", item)
                                if (
                                    len(pair) == 2
                                    and pair[0] == "re_export"
                                    and isinstance(pair[1], str)
                                ):
                                    deps.append(pair[1])
                    if form[0] == "library":
                        names = set(
                            a for f in dune_deps.fields(form, "name") for a in dune_deps.atoms(f)
                        ) | set(
                            a for f in dune_deps.fields(form, "public_name") for a in dune_deps.atoms(f)
                        )
                        for name in names:
                            libs.setdefault(name, []).append((rel_dir, deps))
                    elif form[0] in ("executable", "executables"):
                        key_name = "name" if form[0] == "executable" else "names"
                        for exe_name in (
                            a for f in dune_deps.fields(form, key_name) for a in dune_deps.atoms(f)
                        ):
                            exes[(rel_dir, exe_name)] = deps

        for target in SOURCES.RADIO_PROGRAM_TARGETS:
            parsed = dune_deps.ExecutableTarget.from_exe_path(target)
            self.assertIn((parsed.directory, parsed.name), exes)
            visited: set[str] = set()
            closure_dirs: set[str] = set()
            queue = list(exes[(parsed.directory, parsed.name)])
            while queue:
                lib = queue.pop()
                if lib in visited:
                    continue
                visited.add(lib)
                for lib_dir, lib_deps in libs.get(lib, ()):
                    closure_dirs.add(lib_dir)
                    queue.extend(lib_deps)
            self.assertTrue(closure_dirs, f"expected local deps for {target}")
            for lib_dir in sorted(closure_dirs):
                with self.subTest(target=target, lib_dir=lib_dir):
                    self.assertIn(f"{lib_dir}/", inputs.directories)
                    self.assertTrue(SOURCES.needs_radio_programs_check([f"{lib_dir}/probe.ml"]))

    def test_radio_test_imports_select_the_group_that_imports_them(self) -> None:
        radio = SOURCES.radio_inputs()
        in_ocaml = sorted(
            path.relative_to(ROOT).as_posix()
            for path in (ROOT / "addons/tests").glob("test_radio_*_in_ocaml.py")
        )
        for group, tests, selects in (
            ("web", radio.web, SOURCES.needs_radio_web_check),
            ("programs", (*radio.programs, *in_ocaml), SOURCES.needs_radio_programs_check),
        ):
            imported = self.local_imports(tests)
            self.assertTrue(imported, f"expected local imports from the {group} tests")
            for path in sorted(imported):
                with self.subTest(group=group, path=path):
                    self.assertTrue(selects([path]))

    def local_imports(self, tests: Iterable[str]) -> set[str]:
        discovered: set[str] = set()
        queue = list(tests)
        visited: set[str] = set()
        while queue:
            test_rel = queue.pop(0)
            if test_rel in visited:
                continue
            visited.add(test_rel)
            tree = ast.parse((ROOT / test_rel).read_text(encoding="utf-8"), filename=test_rel)
            for node in ast.walk(tree):
                names: list[str] = []
                if isinstance(node, ast.Import):
                    names = [alias.name for alias in node.names]
                elif isinstance(node, ast.ImportFrom) and node.level == 0 and node.module:
                    names = [node.module]
                elif (
                    isinstance(node, ast.Call)
                    and isinstance(node.func, ast.Name)
                    and node.func.id == "_load_script"
                    and node.args
                    and isinstance(node.args[0], ast.Constant)
                    and isinstance(node.args[0].value, str)
                ):
                    script_rel = f"scripts/{node.args[0].value}"
                    if (ROOT / script_rel).is_file():
                        discovered.add(script_rel)
                for mod in names:
                    top = mod.split(".", 1)[0]
                    for base in ("addons/radio", "addons", "addons/tests"):
                        candidate = f"{base}/{top}.py"
                        if (ROOT / candidate).is_file():
                            discovered.add(candidate)
                            if base == "addons/tests" and candidate not in visited:
                                queue.append(candidate)
        return discovered


class GraphqlSchemaInputs(unittest.TestCase):
    def test_the_root_schema_and_the_pinned_cli_answer_true(self) -> None:
        for path in (
            "schema.graphql",
            "scripts/ci/hive-cli/package.json",
            "scripts/ci/hive-cli/package-lock.json",
        ):
            with self.subTest(path=path):
                self.assertTrue(SOURCES.needs_graphql_schema_check([path]))
        self.assertTrue(SOURCES.needs_graphql_schema_check(["lib/x.ml", "schema.graphql"]))

    def test_paths_the_hive_check_does_not_send(self) -> None:
        for path in (
            "lib/graphql_api.ml",
            "dashboard/src/__generated__/X.graphql.ts",
            "dashboard/schema.graphql",
            "docs/schema.graphql",
            ".github/workflows/pr-type-check.yml",
            "scripts/ci/pr_source_changes.py",
            "scripts/ci/hive-cli.md",
            "scripts/ci/tests/test_pr_source_changes.py",
        ):
            with self.subTest(path=path):
                self.assertFalse(SOURCES.needs_graphql_schema_check([path]))
        self.assertFalse(SOURCES.needs_graphql_schema_check([]))


class DesignEngineInputs(unittest.TestCase):
    def test_paths_the_design_engine_job_checks(self) -> None:
        for path in (
            "tools/design/package.json",
            "tools/design/pnpm-lock.yaml",
            "tools/design/src/compose.ts",
            "tools/design/test/walls.test.ts",
            "tools/design/scripts/bundle.ts",
            "addons/design-studio/lane.toml",
            "addons/design-studio/skills/design-studio/SKILL.md",
            "scripts/build-design-studio.sh",
            ".github/actions/check-design-engine/action.yml",
        ):
            with self.subTest(path=path):
                self.assertTrue(SOURCES.needs_design_engine_check([path]))
        self.assertTrue(SOURCES.needs_design_engine_check(["docs/guide.md", "tools/design/cli.ts"]))

    def test_paths_the_design_engine_job_does_not_check(self) -> None:
        for path in (
            "tools/design-other/file.ts",
            "addons/design-studio-other/lane.toml",
            "scripts/build-design-studio.sh.bak",
            "lib/design_studio_worker/design_studio_worker.ml",
            "dashboard/src/workspaces/design-board/design-stage.ts",
            "docs/guides/design-studio.md",
            "changelog.d/design-engine-pr-ci-gate.md",
            ".github/workflows/pr-type-check.yml",
            "scripts/ci/pr_source_changes.py",
        ):
            with self.subTest(path=path):
                self.assertFalse(SOURCES.needs_design_engine_check([path]))
        self.assertFalse(SOURCES.needs_design_engine_check([]))

    def test_workflow_wires_design_engine_flag_to_action_job(self) -> None:
        text = WORKFLOW.read_text(encoding="utf-8")
        self.assertIn('"design_engine=\\(.design_engine|flag)"', text)
        self.assertIn("design_engine: ${{ steps.filter.outputs.design_engine }}", text)
        self.assertIn("uses: ./.github/actions/check-design-engine", text)


class PullRequestChecks(unittest.TestCase):
    """Select work from real commits, including changes below a stack top."""

    def setUp(self) -> None:
        self.dir = tempfile.TemporaryDirectory()
        self.git = self.dir.name
        # A developer's global hooks or signing settings must not decide
        # whether the fixture commits succeed.
        self.env = {key: value for key, value in os.environ.items()
                    if not key.startswith("GIT_") and key != "STACK_JSON"}
        self.env["GIT_CONFIG_GLOBAL"] = os.devnull
        self.env["GIT_CONFIG_NOSYSTEM"] = "1"
        self.env["GITHUB_HEAD_REF"] = "topic"
        self.env["GITHUB_BASE_REF"] = "main"
        self.run_git("init", "-q")
        self.paths = Path(self.git) / ".git" / "pr-paths"
        self.run_git("config", "user.email", "test@example.invalid")
        self.run_git("config", "user.name", "test")
        self.commit("README.md", "base\n")

    def tearDown(self) -> None:
        self.dir.cleanup()

    def run_git(self, *args: str) -> str:
        return subprocess.run(
            ["git", "-C", self.git, *args], check=True, stdout=subprocess.PIPE, text=True,
            env=self.env,
        ).stdout.strip()

    def commit(self, path: str, text: str) -> str:
        target = Path(self.git) / path
        target.parent.mkdir(parents=True, exist_ok=True)
        target.write_text(text, encoding="utf-8")
        self.run_git("add", path)
        self.run_git("commit", "-q", "-m", path)
        return self.run_git("rev-parse", "HEAD")

    def stack_merge(self, target: str, *heads: str) -> str:
        """Create GitHub's merge graph without changing the authored branches."""
        self.env["HEAD_SHA"] = heads[-1]
        self.env["BASE_SHA"] = heads[-2] if len(heads) > 1 else target
        self.env["GITHUB_BASE_REF"] = "feature/lower" if len(heads) > 1 else "main"
        result = target
        for head in heads:
            tree = self.run_git("merge-tree", "--write-tree", result, head)
            result = self.run_git("commit-tree", tree, "-p", result, "-p", head, "-m", "layer")
        self.run_git("update-ref", "refs/pull/1/merge", result)
        return result

    def shallow_fetch(self, merge: str) -> None:
        """Start the selector with only the two generations the job fetches."""
        self.run_git("config", "uploadpack.allowFilter", "true")
        origin = Path(self.git).as_uri()
        self.git = self.enterContext(tempfile.TemporaryDirectory())
        self.run_git("init", "-q")
        self.run_git("remote", "add", "origin", origin)
        self.run_git("fetch", "-q", "--depth=2", "--filter=blob:none", "origin", merge)

    def decision(self, merge: str, stack: str = "", *, script: Path = SCRIPT) -> dict[str, bool | str | None]:
        env = dict(self.env, STACK_JSON=stack)
        done = subprocess.run(
            [sys.executable, "-I", str(script), "--git-dir", self.git, "--remote", "origin",
             "--merge", merge, "--paths-out", str(self.paths)],
            check=True, stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True, env=env,
        )
        return json.loads(done.stdout)

    def manual_skip(self, base: str | OSError, head: str, **overrides: str) -> bool:
        event = {
            "GITHUB_EVENT_NAME": "workflow_dispatch", "GITHUB_REF": "refs/heads/check/radio",
            "GITHUB_SHA": head, "GITHUB_REPOSITORY": "example/project",
            "GITHUB_REF_PROTECTED": "false", "FORCE_ROCQ": "false", "ROCQ_COMPOSITION": "false",
            **overrides,
        }
        with patch.dict(os.environ, self.env, clear=True), patch.object(MANUAL, "branch_base", side_effect=[base]):
            return MANUAL.can_skip(event, self.git)

    def test_manual_topic_uses_all_commits_since_the_fork(self) -> None:
        base = self.run_git("rev-parse", "HEAD")
        self.commit("lib/radio/clock.ml", "let at = 0\n")
        head = self.commit("addons/radio/show.py", "show = 1\n")
        self.shallow_fetch(head)
        self.run_git("update-ref", "HEAD", head)
        self.assertTrue(self.manual_skip(base, head))
        for key, value in (
            ("GITHUB_REF", "refs/heads/main"), ("GITHUB_REF", "refs/heads/release/v1"),
            ("GITHUB_REF", "refs/tags/v1"), ("GITHUB_REF_PROTECTED", "true"),
            ("GITHUB_EVENT_NAME", "pull_request"), ("FORCE_ROCQ", "true"),
            ("ROCQ_COMPOSITION", "true"), ("FORCE_ROCQ", ""),
        ):
            with self.subTest(key=key, value=value):
                self.assertFalse(self.manual_skip(base, head, **{key: value}))
        self.assertFalse(self.manual_skip(head, head))
        self.assertFalse(self.manual_skip("--all", head))
        self.assertFalse(self.manual_skip(OSError("comparison unavailable"), head))
        self.assertFalse(self.manual_skip(base, "f" * 40))
        self.run_git("remote", "remove", "origin")
        self.assertFalse(self.manual_skip(base, head))

    def test_manual_keeps_proof_moved_away_in_a_lower_commit(self) -> None:
        base = self.commit("proofs/Example.v", "Check True.\n")
        self.run_git("mv", "proofs/Example.v", "notes.txt")
        self.run_git("commit", "-qm", "move proof out of the inventory")
        head = self.commit("addons/radio/show.py", "show = 1\n")
        self.shallow_fetch(head)
        self.run_git("update-ref", "HEAD", head)
        self.assertFalse(self.manual_skip(base, head))

    def test_manual_keeps_an_extraction_beneath_a_radio_edit(self) -> None:
        base = self.run_git("rev-parse", "HEAD")
        self.commit("lib/radio/clock_laws.mli", "val at : int\n")
        head = self.commit("addons/radio/show.py", "show = 1\n")
        self.shallow_fetch(head)
        self.run_git("update-ref", "HEAD", head)
        self.assertFalse(self.manual_skip(base, head))

    def selected_suites(self) -> list[str]:
        done = subprocess.run(
            [sys.executable, str(SCRIPT.with_name("pr_targeted_suites.py")), "--repo-root", self.git],
            input=self.paths.read_bytes(), check=True, capture_output=True, env=self.env,
        )
        suites = done.stdout.decode().strip()
        return suites.split(",") if suites else []

    def test_fetch_failure_does_not_skip_checks(self) -> None:
        merge = self.commit("lib/x.ml", "let x = 1\n")
        stack = json.dumps({"number": 1, "position": 2, "size": 2, "base": {"sha": "b" * 40}})
        with self.assertRaises(subprocess.CalledProcessError):
            self.decision(merge, stack)

    def test_last_layer_uses_the_merged_main_even_when_both_event_bases_are_stale(self) -> None:
        old = self.run_git("rev-parse", "HEAD")
        target = self.commit("proofs/Squashed.v", "Theorem t : True. Proof. exact I. Qed.\n")
        merge = self.stack_merge(target, self.commit("schema.graphql", "type Query { ping: String }\n"))
        self.env["BASE_SHA"] = old
        self.shallow_fetch(merge)
        for size in (1, 3):
            with self.subTest(size=size):
                stack = json.dumps({"number": 1, "position": size, "size": size,
                                    "base": {"sha": old, "ref": "main"}})
                plan = self.decision(merge, stack)
                self.assertIs(plan["graphql_schema"], True)
                self.assertIs(plan["rocq"], False)
                self.assertEqual(plan["suite_since"], target)

    def test_a_squashed_bottom_layer_still_counts_toward_the_stack_size(self) -> None:
        target = self.commit("addons/radio/web.py", "x = 1\n")
        middle = self.commit("schema.graphql", "type Query { ping: String }\n")
        head = self.commit("docs/guide.md", "guide\n")
        merge = self.stack_merge(target, middle, head)
        self.shallow_fetch(merge)
        stack = json.dumps({"number": 1, "position": 3, "size": 3, "base": {"sha": target, "ref": "main"}})
        plan = self.decision(merge, stack)
        self.assertIs(plan["graphql_schema"], True)
        self.assertIs(plan["radio_web"], False)
        self.assertEqual(plan["suite_since"], target)
        self.assertEqual(self.paths.read_bytes(), b"docs/guide.md\0schema.graphql\0")

    def test_simultaneous_push_checks_the_lower_revision_in_the_merge(self) -> None:
        target = self.commit("docs/start.md", "start\n")
        previous = self.commit("docs/lower.md", "lower\n")
        lower = self.commit("schema.graphql", "type Query { ping: String }\n")
        head = self.commit("docs/top.md", "top\n")
        merge = self.stack_merge(target, lower, head)
        self.env["BASE_SHA"] = previous
        self.shallow_fetch(merge)
        stack = json.dumps({"number": 1, "position": 2, "size": 2, "base": {"sha": target, "ref": "main"}})
        plan = self.decision(merge, stack)
        self.assertIs(plan["graphql_schema"], True)
        self.assertEqual(plan["dashboard_since"], target)
        self.assertEqual(self.paths.read_bytes(), b"docs/lower.md\0docs/top.md\0schema.graphql\0")

    def test_a_parentless_boundary_is_not_proof_of_main(self) -> None:
        boundary = self.run_git("rev-parse", "HEAD")
        head = self.commit("schema.graphql", "type Query { ping: String }\n")
        merge = self.stack_merge(boundary, head)
        self.shallow_fetch(merge)
        stack = json.dumps({"number": 1, "position": 2, "size": 2, "base": {"sha": boundary, "ref": "main"}})
        with self.assertRaises(subprocess.CalledProcessError):
            self.decision(merge, stack)
        self.assertFalse(self.paths.exists())

    def test_a_direct_feature_branch_cannot_be_mistaken_for_squash_main(self) -> None:
        target = self.run_git("rev-parse", "HEAD")
        lower = self.commit("schema.graphql", "type Query { ping: String }\n")
        merge = self.stack_merge(lower, self.commit("docs/guide.md", "guide\n"))
        self.env["GITHUB_BASE_REF"] = "feature/lower"
        self.shallow_fetch(merge)
        stack = json.dumps({"number": 1, "position": 2, "size": 2, "base": {"sha": target, "ref": "main"}})
        with self.assertRaises(subprocess.CalledProcessError):
            self.decision(merge, stack)
        self.assertFalse(self.paths.exists())

    def test_stack_uses_the_main_tree_in_the_merge_even_when_main_moves_again(self) -> None:
        old = self.run_git("rev-parse", "HEAD")
        lower = self.commit("dashboard/lower.ts", "export const lower = 1\n")
        head = self.commit("dashboard/top.ts", "export const top = 2\n")
        self.run_git("switch", "-q", "--detach", old)
        self.commit("schema.graphql", "type Query { ping: String }\n")
        target = self.commit("proofs/Laws.v", "Theorem t : True. Proof. exact I. Qed.\n")
        merge = self.stack_merge(target, lower, head)
        self.run_git("update-ref", "refs/heads/main", self.commit("lib/after.ml", "let x = 1\n"))
        self.shallow_fetch(merge)
        stack = json.dumps({"number": 1, "position": 2, "size": 2, "base": {"sha": old, "ref": "main"}})
        plan = self.decision(merge, stack)
        self.assertEqual(plan["dashboard_since"], target)
        self.assertEqual(plan["suite_since"], target)
        self.assertEqual(self.paths.read_bytes(), b"dashboard/lower.ts\0dashboard/top.ts\0")
        for check in ("graphql_schema", "rocq", "src", "binary_free", "design_engine"):
            self.assertIs(plan[check], False)

    def test_lower_proof_and_schema_revert_stay_in_scope_when_main_changes_radio(self) -> None:
        old = self.commit("schema.graphql", "type Query { ping: String }\n")
        fork = self.commit("schema.graphql", "type Query { ping: String! }\n")
        lower = self.commit("schema.graphql", "type Query { ping: String }\n")
        self.commit("proofs/sample/Rules.v", "Theorem t : True. Proof. exact I. Qed.\n")
        middle = self.commit("test/keeper.ml", "let x = 1\n")
        head = self.commit("docs/guide.md", "guide\n")
        self.run_git("switch", "-q", "--detach", fork)
        target = self.commit("addons/radio/web.py", "x = 1\n")
        merge = self.stack_merge(target, lower, middle, head)
        self.shallow_fetch(merge)
        stack = json.dumps({"number": 1, "position": 3, "size": 3, "base": {"sha": old, "ref": "main"}})
        plan = self.decision(merge, stack)
        self.assertIs(plan["graphql_schema"], True)
        self.assertIs(plan["rocq"], True)
        self.assertEqual(plan["rocq_since"], target)
        self.assertIs(plan["radio_web"], False)
        self.assertEqual(plan["dashboard_since"], target)
        self.assertEqual(plan["suite_since"], target)
        self.assertEqual(self.paths.read_bytes(),
                         b"docs/guide.md\0proofs/sample/Rules.v\0schema.graphql\0test/keeper.ml\0")

    def test_inconsistent_stack_graph_or_event_cannot_skip_a_layer(self) -> None:
        target = self.commit("docs/start.md", "start\n")
        lower = self.commit("schema.graphql", "type Query { ping: String }\n")
        middle = self.commit("docs/middle.md", "middle\n")
        head = self.commit("docs/guide.md", "guide\n")
        merge = self.stack_merge(target, lower, middle, head)
        self.shallow_fetch(merge)
        for size, pr_head in ((1, head), (2, head), (3, lower)):
            with self.subTest(size=size, head=pr_head):
                self.env["HEAD_SHA"] = pr_head
                stack = json.dumps({"number": 1, "position": size, "size": size,
                                    "base": {"sha": target, "ref": "main"}})
                with self.assertRaises(subprocess.CalledProcessError):
                    self.decision(merge, stack)
                self.assertFalse(self.paths.exists())

    def test_a_doc_change_selects_no_suites_or_python_job(self) -> None:
        merge = self.commit("docs/guide.md", "guide\n")
        plan = self.decision(merge)
        self.assertEqual(self.selected_suites(), [])
        self.assertIs(plan["binary_free"], False)

    def test_the_dashboard_action_runs_its_checks_without_selecting_proofs(self) -> None:
        base = self.run_git("rev-parse", "HEAD")
        change = self.commit(".github/actions/check-dashboard/action.yml", "name: Check dashboard\n")
        plan = self.decision(change)
        self.assertEqual(plan["dashboard_since"], base)
        self.assertIs(plan["rocq"], False)
        self.assertIs(plan["graphql_schema"], False)

    def test_dashboard_comparison_requires_the_requested_commit(self) -> None:
        path = "dashboard/view.ts"
        base = self.commit(path, "export const view = 1\n")
        self.run_git("tag", "-a", "snapshot", "-m", "annotated tag")
        tag = self.run_git("rev-parse", "refs/tags/snapshot")
        self.commit("README.md", "between revisions\n")
        head = self.commit(path, "export const view = 2\n")
        self.run_git("branch", "moving", head)
        self.shallow_fetch(head)

        def fetch(ref: str) -> subprocess.CompletedProcess[str]:
            script = ROOT / ".github/actions/check-dashboard/fetch-base.sh"
            return subprocess.run(
                ["bash", str(script), ref], cwd=self.git, env=self.env,
                capture_output=True, text=True, check=False,
            )

        result = fetch(base)
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(self.run_git("rev-parse", "FETCH_HEAD"), base)
        self.assertEqual(self.run_git("diff", "--name-only", base, head, "--", "dashboard"), path)

        # A resolvable branch still must not replace the comparison commit.
        for value in ("moving", "", base[:12], base + "\nsecond line"):
            with self.subTest(value=value):
                self.assertNotEqual(fetch(value).returncode, 0)
                self.assertEqual(self.run_git("rev-parse", "FETCH_HEAD"), base)
        # Both names look like object IDs. One identifies a tag, the other
        # is absent. Neither may reuse a previous successful fetch.
        for value in (tag, "f" * 40):
            with self.subTest(value=value):
                self.assertNotEqual(fetch(value).returncode, 0)

    def test_an_empty_diff_needs_no_selection(self) -> None:
        self.run_git("commit", "--allow-empty", "-q", "-m", "unchanged")
        plan = self.decision(self.run_git("rev-parse", "HEAD"))
        self.assertIsNone(plan["suite_since"])
        self.assertEqual(self.paths.read_bytes(), b"")

    def test_review_python_keeps_python_checks_without_compiling_ocaml(self) -> None:
        base = self.run_git("rev-parse", "HEAD")
        head = self.commit("scripts/review/stack-scope.py", "active = True\n")
        plan = self.decision(head)
        self.assertIs(plan["src"], False)
        self.assertIs(plan["binary_free"], True)
        self.assertEqual(plan["suite_since"], base)
        self.assertIsNone(plan["dashboard_since"])
        self.assertIs(plan["rocq"], False)
        self.assertIs(plan["radio_web"], False)

        for other in ("scripts/review/dune", "scripts/review/sub/tool.py",
                      "scripts/reviewer/tool.py", "scripts/embed-setup.py", "bin/main.ml"):
            with self.subTest(other=other):
                self.assertTrue(SOURCES.needs_type_check(["scripts/review/stack-scope.py", other]))

    def test_embedded_dashboard_input_keeps_both_checks_across_a_move(self) -> None:
        base = self.run_git("rev-parse", "HEAD")
        embedded = "dashboard/src/lib/artifact-foundation/elements.css"
        head = self.commit(embedded, "body {}\n")
        plan = self.decision(head)
        self.assertIs(plan["src"], True)
        self.assertEqual(plan["dashboard_since"], base)
        self.assertIs(plan["rocq"], False)
        self.run_git("mv", embedded, "dashboard/ordinary.css")
        self.run_git("commit", "-q", "-m", "move away from server input")
        moved = self.run_git("rev-parse", "HEAD")
        self.assertIs(self.decision(moved)["src"], True)
        ordinary = self.decision(self.commit("dashboard/ordinary.css", "body { margin: 0 }\n"))
        self.assertIs(ordinary["src"], False)
        self.assertEqual(ordinary["dashboard_since"], moved)

    def test_review_change_on_top_does_not_hide_a_lower_server_input(self) -> None:
        base = self.commit("docs/base.md", "main\n")
        lower = self.commit("dashboard/src/lib/diagram-fence-tags.json", "[]\n")
        top = self.commit("scripts/review/test_approval_auto_merge.py", "import unittest\n")
        merge = self.stack_merge(base, lower, top)
        self.shallow_fetch(merge)
        stack = {"number": 1, "size": 2, "base": {"sha": base, "ref": "main"}}
        plan = self.decision(merge, json.dumps({**stack, "position": 2}))
        self.assertIs(plan["src"], True)
        self.assertIs(plan["binary_free"], True)
        self.assertEqual(plan["dashboard_since"], base)
        self.assertIs(plan["rocq"], False)
        self.assertIs(self.decision(lower, json.dumps({**stack, "position": 1}))["src"], False)

    def test_only_the_stack_top_tests_alphatex_even_when_it_only_edits_docs(self) -> None:
        base = self.commit("docs/base.md", "main\n")
        lower = self.commit("tools/alphatex/native/Source.swift", "let sample = 1\n")
        top = self.commit("docs/guide.md", "guide\n")
        merge = self.stack_merge(base, lower, top)
        self.shallow_fetch(merge)
        stack = {"number": 1, "size": 2, "base": {"sha": base, "ref": "main"}}
        self.assertIs(self.decision(lower, json.dumps({**stack, "position": 1}))["alphatex"], False)
        self.assertIs(self.decision(merge)["alphatex"], False)
        plan = self.decision(merge, json.dumps({**stack, "position": 2}))
        self.assertIs(plan["alphatex"], True)
        self.assertEqual(plan["suite_since"], base)

    def test_alphatex_checks_follow_both_names_of_a_move_and_workflow_edits(self) -> None:
        source = "tools/alphatex/studio-web/editor.mjs"
        head = self.commit(source, "export const count = 0\n")
        for payload in ("", "null", "invalid"):
            self.assertIs(self.decision(head, payload)["alphatex"], True)
        self.run_git("mv", source, "editor.mjs")
        self.run_git("commit", "-qm", "move out of package")
        self.assertIs(self.decision(self.run_git("rev-parse", "HEAD"))["alphatex"], True)
        for path in (".github/workflows/alphatex-native.yml", "scripts/ci/alphatex_native_scope.py"):
            self.assertIs(self.decision(self.commit(path, "updated\n"))["alphatex"], True)
        self.assertIs(self.decision(self.commit("tools/alphatex-other/file", "text\n"))["alphatex"], False)

    def test_only_the_stack_top_tests_design_engine_even_when_it_only_edits_docs(self) -> None:
        base = self.commit("docs/base.md", "main\n")
        lower = self.commit("tools/design/src/compose.ts", "export const compose = 1\n")
        top = self.commit("docs/guide.md", "guide\n")
        merge = self.stack_merge(base, lower, top)
        self.shallow_fetch(merge)
        stack = {"number": 1, "size": 2, "base": {"sha": base, "ref": "main"}}
        self.assertIs(self.decision(lower, json.dumps({**stack, "position": 1}))["design_engine"], False)
        self.assertIs(self.decision(merge)["design_engine"], False)
        plan = self.decision(merge, json.dumps({**stack, "position": 2}))
        self.assertIs(plan["design_engine"], True)
        self.assertEqual(plan["suite_since"], base)

    def test_design_engine_checks_follow_moves_addon_script_and_action_edits(self) -> None:
        source = "tools/design/src/compose.ts"
        head = self.commit(source, "export const compose = 1\n")
        self.assertIs(self.decision(head)["design_engine"], True)
        self.run_git("mv", source, "compose.ts")
        self.run_git("commit", "-qm", "move out of design package")
        self.assertIs(self.decision(self.run_git("rev-parse", "HEAD"))["design_engine"], True)
        for path in (
            "addons/design-studio/lane.toml",
            "scripts/build-design-studio.sh",
            ".github/actions/check-design-engine/action.yml",
        ):
            with self.subTest(path=path):
                plan = self.decision(self.commit(path, "updated\n"))
                self.assertIs(plan["design_engine"], True)
                self.assertIs(plan["rocq"], False)
                self.assertIs(plan["graphql_schema"], False)
        for path in ("tools/design-other/file.ts", "docs/guides/design-studio.md", "lib/x.ml"):
            with self.subTest(path=path):
                self.assertIs(self.decision(self.commit(path, "text\n"))["design_engine"], False)

    def test_ocaml_only_change_selects_suites_from_the_parent(self) -> None:
        base = self.commit("test/dune", "(test (name keeper))\n")
        merge = self.commit("test/keeper.ml", "let x = 1\n")
        plan = self.decision(merge)
        self.assertEqual(plan["suite_since"], base)
        self.assertEqual(self.selected_suites(), ["keeper"])
        self.assertIs(plan["binary_free"], False)
        self.assertIs(plan["src"], True)

    def test_installer_change_reaches_both_selectors(self) -> None:
        base = self.run_git("rev-parse", "HEAD")
        merge = self.commit("scripts/install-runtime-setup.py", "value = 1\n")
        plan = self.decision(merge)
        self.assertIs(plan["binary_free"], True)
        self.assertEqual(plan["suite_since"], base)
        self.assertEqual(self.paths.read_bytes(), b"scripts/install-runtime-setup.py\0")

    def test_editing_or_removing_only_a_script_selects_its_dune_suite(self) -> None:
        self.commit("test/dune", """
(rule (alias runtest-page_client)
 (deps client.cjs) (action (run node client.cjs)))
(alias (name runtest) (deps (alias runtest-page_client)))
""")
        base = self.commit("test/client.cjs", "original\n")
        edited = self.commit("test/client.cjs", "edited\n")
        self.assertEqual(self.decision(edited)["suite_since"], base)
        self.assertEqual(self.selected_suites(), ["page_client"])
        self.run_git("rm", "-q", "test/client.cjs")
        self.run_git("commit", "-q", "-m", "remove client")
        deleted = self.run_git("rev-parse", "HEAD")
        self.assertEqual(self.decision(deleted)["suite_since"], edited)
        self.assertEqual(self.selected_suites(), ["page_client"])

    def test_a_doc_at_the_stack_top_selects_a_script_from_the_lower_layer(self) -> None:
        self.run_git("remote", "add", "origin", self.git)
        base = self.commit("test/dune", "(test (name page) (deps (glob_files *.mjs)))\n")
        lower = self.commit("test/render.mjs", "export const title = 'home'\n")
        top = self.commit("docs/guide.md", "example\n")
        stack = {"number": 1, "size": 2, "base": {"sha": base}}
        self.assertIsNone(self.decision(lower, json.dumps({**stack, "position": 1}))["suite_since"])
        self.assertEqual(self.decision(top, json.dumps({**stack, "position": 2}))["suite_since"], base)
        self.assertEqual(self.selected_suites(), ["page"])
        self.assertEqual(self.decision(top)["suite_since"], lower)
        self.assertEqual(self.selected_suites(), [])

    def test_a_rename_preserves_both_names_and_embedded_line_breaks(self) -> None:
        base = self.commit("before\r\n.cjs", "original\n")
        self.run_git("mv", "before\r\n.cjs", "now\n.cjs")
        self.run_git("commit", "-q", "-m", "rename client")
        plan = self.decision(self.run_git("rev-parse", "HEAD"))
        self.assertEqual(plan["suite_since"], base)
        self.assertEqual(self.paths.read_bytes(), b"before\r\n.cjs\0now\n.cjs\0")

    def test_a_stack_checks_lower_changes_only_at_the_top(self) -> None:
        self.run_git("remote", "add", "origin", self.git)
        base = self.run_git("rev-parse", "HEAD")
        lower = self.commit("lib/masc_tui/protocol/notes_graphql_query.mli", "val note : string\n")
        top = self.commit("dashboard/src/note.ts", "export const note = 1\n")
        stack = {"number": 1, "size": 2, "base": {"sha": base}}
        bottom = self.decision(lower, json.dumps({**stack, "position": 1}))
        self.assertIsNone(bottom["suite_since"])
        self.assertEqual(self.paths.read_bytes(), b"")
        self.assertIs(bottom["binary_free"], False)
        plan = self.decision(top, json.dumps({**stack, "position": 2}))
        self.assertEqual(plan["suite_since"], base)
        self.assertEqual(self.paths.read_bytes(),
                         b"dashboard/src/note.ts\0lib/masc_tui/protocol/notes_graphql_query.mli\0")
        self.assertEqual(plan["dashboard_since"], base)
        self.assertIs(plan["binary_free"], True)
        self.assertIs(plan["src"], True)
        self.assertEqual(self.decision(top)["suite_since"], lower)
        self.assertEqual(self.paths.read_bytes(), b"dashboard/src/note.ts\0")

    def test_a_malformed_stack_still_checks_the_pull_request(self) -> None:
        merge = self.commit("test/test_installer.py", "value = 2\n")
        self.assertIs(self.decision(merge, "invalid")["binary_free"], True)

    def test_a_proof_change_is_proved_against_its_base(self) -> None:
        base = self.run_git("rev-parse", "HEAD")
        merge = self.commit("proofs/x/XLaws.v", "Theorem t : True. Proof. exact I. Qed.\n")
        plan = self.decision(merge)
        self.assertIs(plan["rocq"], True)
        self.assertEqual(plan["rocq_since"], base)

    def test_a_change_to_how_proofs_are_checked_proves_every_suite(self) -> None:
        for path in (*SOURCES.CHECK_DEFINITIONS, "scripts/ci/tests/test_rocq_selection.py"):
            with self.subTest(path=path):
                plan = self.decision(self.commit(path, "changed\n"))
                self.assertIs(plan["rocq"], True)
                self.assertIsNone(plan["rocq_since"])

    def test_a_release_proves_every_suite_whatever_it_changes(self) -> None:
        version = self.commit("dune-project", "(lang dune 3.0)\n")
        proof = self.commit("proofs/x/XLaws.v", "Theorem t : True. Proof. exact I. Qed.\n")
        for head, base in (("release/v1.2.3", "main"), ("topic", "release/v1.2.3")):
            for merge in (version, proof):
                with self.subTest(head=head, base=base, merge=merge):
                    self.env["GITHUB_HEAD_REF"] = head
                    self.env["GITHUB_BASE_REF"] = base
                    plan = self.decision(merge)
                    self.assertIs(plan["rocq"], True)
                    self.assertIsNone(plan["rocq_since"])

    def test_only_the_proofs_of_main_are_taken_as_proved(self) -> None:
        merge = self.commit("proofs/x/XLaws.v", "Theorem t : True. Proof. exact I. Qed.\n")
        for head, base in (("topic", "another-topic"), ("", "main"), ("topic", "")):
            with self.subTest(head=head, base=base):
                self.env["GITHUB_HEAD_REF"] = head
                self.env["GITHUB_BASE_REF"] = base
                plan = self.decision(merge)
                self.assertIs(plan["rocq"], True)
                self.assertIsNone(plan["rocq_since"])

    def test_a_regular_proof_doc_edit_skips_only_the_prover(self) -> None:
        path = "proofs/x/README.md"
        created = self.commit(path, "original\n")
        self.assertIs(self.decision(created)["rocq"], True)
        edited = self.commit(path, "revised\n")
        plan = self.decision(edited)
        self.assertIs(plan["rocq"], False)
        self.assertIs(plan["binary_free"], True)
        self.assertEqual(plan["suite_since"], created)
        self.assertEqual(self.paths.read_bytes(), b"proofs/x/README.md\0")
        self.run_git("rm", "-q", path)
        self.run_git("commit", "-q", "-m", "remove guide")
        self.assertIs(self.decision(self.run_git("rev-parse", "HEAD"))["rocq"], True)

    def test_a_link_in_place_of_a_proof_document_still_needs_the_inventory(self) -> None:
        path = "proofs/README.md"
        self.commit(path, "original\n")
        document = Path(self.git) / path
        document.unlink()
        document.symlink_to("../README.md")
        self.run_git("add", path)
        self.run_git("commit", "-q", "-m", "link guide")
        self.assertIs(self.decision(self.run_git("rev-parse", "HEAD"))["rocq"], True)

    def test_a_document_edit_cannot_hide_a_deleted_extraction(self) -> None:
        self.commit("proofs/README.md", "original\n")
        path = "lib/demo/demo_laws.mli"
        self.commit(path, "val agree : bool\n")
        self.run_git("rm", "-q", path)
        edited = self.commit("proofs/README.md", "revised\n")
        self.assertIs(self.decision(edited)["rocq"], True)

    def test_a_doc_at_the_stack_top_keeps_a_renamed_proof_in_scope(self) -> None:
        self.run_git("remote", "add", "origin", self.git)
        self.commit("proofs/README.md", "original\n")
        base = self.commit("proofs/x/Laws.v", "Theorem t : True. Proof. exact I. Qed.\n")
        self.run_git("mv", "proofs/x/Laws.v", "proofs/x/Laws.md")
        self.run_git("commit", "-q", "-m", "move proof")
        top = self.commit("proofs/README.md", "revised\n")
        stack = json.dumps({"number": 1, "position": 2, "size": 2, "base": {"sha": base}})
        self.assertIs(self.decision(top)["rocq"], False)
        self.assertIs(self.decision(top, stack)["rocq"], True)

    def test_release_and_unknown_refs_keep_the_document_check(self) -> None:
        self.commit("proofs/COMPOSITION.md", "original\n")
        edited = self.commit("proofs/COMPOSITION.md", "revised\n")
        for head, base in (("release/v1.2.3", "main"), ("topic", "release/v1.2.3"), ("", "main")):
            with self.subTest(head=head, base=base):
                self.env["GITHUB_HEAD_REF"] = head
                self.env["GITHUB_BASE_REF"] = base
                self.assertIs(self.decision(edited)["rocq"], True)

    def test_a_doc_edit_at_the_top_uses_the_target_of_the_whole_stack(self) -> None:
        self.run_git("remote", "add", "origin", self.git)
        base = self.commit("proofs/README.md", "original\n")
        lower = self.commit("docs/summary.md", "lower layer\n")
        top = self.stack_merge(base, lower, self.commit("proofs/README.md", "revised\n"))
        for ref, expected in (("main", False), ("release/v1.2.3", True), ("", True), (None, True)):
            with self.subTest(ref=ref):
                target = {"sha": base}
                if ref is not None:
                    target["ref"] = ref
                stack = json.dumps({"number": 1, "position": 2, "size": 2, "base": target})
                self.assertIs(self.decision(top, stack)["rocq"], expected)

    def test_an_ordinary_source_change_answers_false(self) -> None:
        merge = self.commit("lib/x.ml", "let x = 1\n")
        self.assertIs(self.decision(merge)["rocq"], False)

    def test_a_lower_stack_layer_answers_false(self) -> None:
        merge = self.commit("proofs/x/XLaws.v", "Theorem t : True. Proof. exact I. Qed.\n")
        stack = json.dumps({"number": 1, "position": 1, "size": 2})
        self.assertIs(self.decision(merge, stack)["rocq"], False)

    def test_a_radio_page_change_runs_its_tests_without_compiling_the_tree(self) -> None:
        plan = self.decision(self.commit("addons/radio/web.py", "x = 1\n"))
        self.assertIs(plan["radio_web"], True)
        self.assertIs(plan["radio_programs"], True)
        self.assertIs(plan["src"], False)
        self.assertIs(plan["rocq"], False)

    def test_registering_radio_tests_selects_and_runs_them_without_the_prover(self) -> None:
        root = Path(self.git)
        script = root / "scripts/ci/pr_source_changes.py"
        script.parent.mkdir(parents=True)
        script.write_bytes(SCRIPT.read_bytes())
        (script.parent / DUNE_DEPS.name).write_bytes(DUNE_DEPS.read_bytes())
        manifest = "scripts/ci/radio-pr.json"
        web = "addons/tests/test_radio_new_page.py"
        program = "addons/tests/test_radio_new_driver.py"
        automatic = "addons/tests/test_radio_new_in_ocaml.py"
        helper = "addons/tests/new_page.py"
        base = self.commit("docs/radio.md", "radio\n")
        registration = self.commit(manifest, json.dumps({
            "web": ["addons/tests/test_radio_web.py", web], "programs": [program], "inputs": [helper],
        }))
        page, driver = self.commit(web, ""), self.commit(program, "")
        for change in (registration, page, driver, self.commit(helper, "")):
            plan = self.decision(change, script=script)
            for check in ("radio_programs", "binary_free"):
                self.assertIs(plan[check], True)
            self.assertIs(plan["radio_web"], change != driver)
            self.assertIs(plan["rocq"], False)

        # Exercise the very same commands as the two jobs, including discovery
        # and the single ffmpeg exception. Record which test bodies actually run.
        runner = SCRIPT.with_name("run-radio-tests.sh")
        assertion = SCRIPT.with_name("run_tests_without_skips.py")
        (script.parent / assertion.name).write_bytes(assertion.read_bytes())
        (root / "addons/tests/test_radio_web.py").write_text(
            "import unittest\nclass MultiChannelWebReceiverTests(unittest.TestCase):\n"
            "    def test_commercial_spot_uses_expressive_voice_jingle_and_ducked_bgm(self):\n"
            "        self.skipTest('ffmpeg')\n", encoding="utf-8",
        )
        for path in (web, program, automatic):
            (root / path).write_text(
                "import unittest\nclass Example(unittest.TestCase):\n"
                "    def test_runs(self):\n"
                "        with open('ran', 'a') as log:\n"
                f"            print({path!r}, file=log)\n", encoding="utf-8",
            )
        for group, expected in (("web", [web]), ("programs", [web, program, automatic])):
            subprocess.run(["bash", str(runner), group, sys.executable], check=True, cwd=root, env=self.env)
            self.assertEqual((root / "ran").read_text().splitlines(), expected)

        (root / web).write_text((root / "addons/tests/test_radio_web.py").read_text())
        rejected = subprocess.run(["bash", str(runner), "web", sys.executable], cwd=root, env=self.env,
                                  check=False, capture_output=True, text=True)
        self.assertNotEqual(rejected.returncode, 0)
        self.assertIn("skipped without --allow-skip", rejected.stderr)

        self.run_git("remote", "add", "origin", self.git)
        proof = self.commit("lib/demo_laws.ml", "let x = 1\n")
        stack = json.dumps({"number": 1, "position": 2, "size": 2, "base": {"sha": base, "ref": "main"}})
        combined = self.decision(self.stack_merge(base, registration, proof), stack, script=script)
        self.assertIs(combined["radio_web"], True)
        self.assertIs(combined["radio_programs"], True)
        self.assertIs(combined["rocq"], True)

    def test_an_incomplete_radio_manifest_fails_the_required_check(self) -> None:
        script = Path(self.git) / SCRIPT.name
        script.write_bytes(SCRIPT.read_bytes())
        merge = self.commit("lib/x.ml", "let x = 1\n")
        with self.assertRaises(subprocess.CalledProcessError):
            self.decision(merge, script=script)
        for bad in ([], [None], ["../outside.py"], ["addons/tests/test_radio_x_in_ocaml.py"]):
            with self.subTest(web=bad), self.assertRaises(subprocess.CalledProcessError):
                script.with_name("radio-pr.json").write_text(json.dumps({
                    "web": bad, "programs": ["addons/tests/test_radio_driver.py"], "inputs": ["driver.ml"],
                }))
                self.decision(merge, script=script)

    def test_an_ordinary_source_change_runs_no_radio_test(self) -> None:
        plan = self.decision(self.commit("lib/x.ml", "let x = 1\n"))
        self.assertIs(plan["radio_web"], False)
        self.assertIs(plan["radio_programs"], False)

    def test_a_lower_stack_layer_runs_no_radio_test(self) -> None:
        merge = self.commit("addons/radio/web.py", "x = 1\n")
        plan = self.decision(merge, json.dumps({"number": 1, "position": 1, "size": 2}))
        self.assertIs(plan["radio_web"], False)
        self.assertIs(plan["radio_programs"], False)

    def test_a_schema_change_answers_true_for_graphql_schema_only(self) -> None:
        merge = self.commit("schema.graphql", "type Query { ping: String }\n")
        self.assertIs(self.decision(merge)["graphql_schema"], True)
        self.assertIs(self.decision(merge)["rocq"], False)

    def test_an_ordinary_source_change_answers_false_for_graphql_schema(self) -> None:
        merge = self.commit("lib/graphql_api.ml", "let x = 1\n")
        self.assertIs(self.decision(merge)["graphql_schema"], False)

    def test_a_lower_stack_layer_answers_false_for_graphql_schema(self) -> None:
        merge = self.commit("schema.graphql", "type Query { ping: String }\n")
        stack = json.dumps({"number": 1, "position": 1, "size": 2})
        self.assertIs(self.decision(merge, stack)["graphql_schema"], False)

    def test_a_hive_cli_bump_answers_true_for_graphql_schema(self) -> None:
        merge = self.commit("scripts/ci/hive-cli/package.json", "{}\n")
        self.assertIs(self.decision(merge)["graphql_schema"], True)

    def test_deleting_the_schema_answers_true_for_graphql_schema(self) -> None:
        self.commit("schema.graphql", "type Query { ping: String }\n")
        self.run_git("rm", "-q", "schema.graphql")
        self.run_git("commit", "-q", "-m", "rm schema.graphql")
        merge = self.run_git("rev-parse", "HEAD")
        self.assertIs(self.decision(merge)["graphql_schema"], True)

    def test_moving_the_schema_answers_true_for_graphql_schema(self) -> None:
        # The script lists a move under both names (--no-renames).
        self.commit("schema.graphql", "type Query { ping: String }\n")
        self.run_git("mv", "schema.graphql", "api.graphql")
        self.run_git("commit", "-q", "-m", "mv schema.graphql")
        merge = self.run_git("rev-parse", "HEAD")
        self.assertIs(self.decision(merge)["graphql_schema"], True)

    def test_a_top_stack_layer_reads_the_schema_change_of_a_lower_layer(self) -> None:
        self.run_git("remote", "add", "origin", self.git)
        base = self.run_git("rev-parse", "HEAD")
        self.commit("schema.graphql", "type Query { ping: String }\n")
        merge = self.commit("lib/x.ml", "let x = 1\n")
        stack = json.dumps({"number": 1, "position": 2, "size": 2, "base": {"sha": base}})
        self.assertIs(self.decision(merge, stack)["graphql_schema"], True)
        self.assertIs(self.decision(merge)["graphql_schema"], False)

    def test_a_top_stack_layer_runs_the_radio_tests(self) -> None:
        self.run_git("remote", "add", "origin", self.git)
        base = self.run_git("rev-parse", "HEAD")
        merge = self.commit("addons/radio/web.py", "x = 1\n")
        stack = json.dumps({"number": 1, "position": 2, "size": 2, "base": {"sha": base}})
        plan = self.decision(merge, stack)
        self.assertIs(plan["radio_web"], True)
        self.assertIs(plan["radio_programs"], True)

    def _commit_synthetic_radio_dune_tree(self) -> str:
        self.commit("dune-project", "(lang dune 3.22)\n(name masc)\n")
        self.commit("bin/dune", """
(executable
 (name main_eio)
 (modules main_eio)
 (libraries masc.unrelated))
(executable
 (name masc_radio_recording)
 (modules masc_radio_recording)
 (libraries masc.rec_mid))
(include worker_exe.inc)
""")
        self.commit("bin/worker_exe.inc", """
(executable
 (name masc_addon_worker)
 (modules masc_addon_worker)
 (libraries masc.addon_worker))
""")
        self.commit("lib/rec_mid/dune", """
(library
 (name rec_mid)
 (public_name masc.rec_mid)
 (libraries (re_export masc.deep_leaf)))
""")
        self.commit("lib/deep_leaf/dune", """
(library
 (name deep_leaf)
 (public_name masc.deep_leaf))
""")
        self.commit("lib/addon_worker/dune", """
(library
 (name addon_worker)
 (public_name masc.addon_worker)
 (libraries masc.fs_compat))
""")
        self.commit("lib/fs_compat/dune", """
(library
 (name fs_compat)
 (public_name masc.fs_compat))
""")
        self.commit("packages/agent_core/lib/digest/dune", """
(library
 (name agent_core_digest)
 (public_name masc.agent_core.digest))
""")
        self.commit("lib/radio_store/test/dune", """
(executable
 (name radio_store_driver)
 (modules radio_store_driver driver_helper)
 (libraries masc.agent_core.digest))
""")
        return self.commit("lib/unrelated/dune", """
(library
 (name unrelated)
 (public_name masc.unrelated))
""")

    def test_dune_transitive_radio_dependencies_from_blobless_git_tree(self) -> None:
        self._commit_synthetic_radio_dune_tree()
        origin_repo = Path(self.git)
        dune_deps = SOURCES._load_dune_deps()
        from_repo = dune_deps.program_inputs_from_repo(origin_repo, SOURCES.RADIO_PROGRAM_TARGETS)
        from_git = dune_deps.program_inputs_from_git(str(origin_repo), "HEAD", SOURCES.RADIO_PROGRAM_TARGETS)
        self.assertEqual(from_repo, from_git)

        cases = (
            ("lib/deep_leaf/leaf.ml", "let x = 1\n", True),
            ("lib/fs_compat/compat.ml", "let x = 1\n", True),
            ("packages/agent_core/lib/digest/sha256.ml", "let x = 1\n", True),
            ("lib/radio_store/test/driver_helper.ml", "let x = 1\n", True),
            ("bin/masc_radio_recording.mli", "val run : unit -> unit\n", True),
            (
                "bin/worker_exe.inc",
                "; comment edit\n(executable (name masc_addon_worker)"
                " (modules masc_addon_worker) (libraries masc.addon_worker))\n",
                True,
            ),
            ("lib/unrelated/other.ml", "let x = 1\n", False),
            ("bin/main_eio.ml", "let () = ()\n", False),
        )
        for path, content, expected in cases:
            with self.subTest(path=path):
                self.git = str(origin_repo)
                merge = self.commit(path, content)
                self.shallow_fetch(merge)
                plan = self.decision(merge)
                self.assertIs(plan["radio_programs"], expected)
                self.assertIs(plan["radio_web"], False)

    @unittest.skipUnless(sys.platform == "linux", "Linux exposes configurable pipe sizes")
    def test_git_program_inputs_drain_replies_during_a_large_batch(self) -> None:
        # Fill both directions of cat-file's pipes before the last request.
        # Bound the child so a regression fails this case, not the whole CI job.
        for i in range(512):
            directory = Path(self.git) / "lib" / f"leaf{i}"
            directory.mkdir(parents=True)
            (directory / "dune").write_text(f"(library (name leaf{i}))\n", encoding="utf-8")
        self.run_git("add", "--", "lib")
        self.commit("bin/dune", "(executable (name radio) (libraries leaf0 leaf511))\n")
        probe = """
from functools import partial
import json
import subprocess
import sys
from unittest.mock import patch
from dune_deps import program_inputs_from_git

with patch.object(subprocess, "Popen", partial(subprocess.Popen, pipesize=4096)):
    result = program_inputs_from_git(sys.argv[1], "HEAD", ("bin/radio.exe",))
print(json.dumps([result.matches(f"lib/leaf{i}/unit.ml") for i in (0, 1, 511)]))
"""
        done = subprocess.run(
            [sys.executable, "-c", probe, self.git], cwd=DUNE_DEPS.parent, env=self.env,
            check=True, timeout=15, stdout=subprocess.PIPE, text=True,
        )
        self.assertEqual(json.loads(done.stdout), [True, False, True])

    def test_missing_radio_program_target_in_dune_tree_fails_closed(self) -> None:
        self.commit("dune-project", "(lang dune 3.22)\n(name masc)\n")
        self.commit("bin/dune", "(executable (name main_eio) (modules main_eio))\n")
        merge = self.commit("lib/x.ml", "let x = 1\n")
        with self.assertRaises(subprocess.CalledProcessError):
            self.decision(merge)


if __name__ == "__main__":
    unittest.main()
