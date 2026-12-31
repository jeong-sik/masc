"""Regression cases for the pull-request OCaml suite selector."""

from collections.abc import Iterator
import os
from pathlib import Path
import re
import shutil
import subprocess
import sys
import tempfile
import unittest

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
from dune_deps import Sexp, atoms, fields, included_forms
from pr_source_changes import NAMED_BUILD_INPUTS, NOT_BUILD_INPUTS, is_source
from pr_targeted_suites import WIDEST_SELECTION, select_suites
from targeted_suites import declared_runtest_aliases, literal_target, root_shard_targets, workflow_setup

# What only copies or hashes a file: no contents of the file can stop it.
COPIES = {
    "ocaml-crunch",
    "%{dep:../../scripts/install-alphatex.sh}",
    "%{dep:../../scripts/firecracker/package-workspace.py}",
}
GLOB = re.compile(r"[*?\[{]")
VARIABLE_PATH = re.compile(r"%\{[a-z-]+:([^}]+)\}")


def compiled(form: Sexp, directory: str) -> Iterator[tuple[str, list[Sexp]]]:
    """The stanzas that `dune build @check` follows, each with the folder its paths start from."""
    match form:
        case ["subdir", str(name), *stanzas]:
            for stanza in stanzas:
                yield from compiled(stanza, os.path.join(directory, name))
        case ["test" | "tests" | "dirs" | "data_only_dirs", *_]:
            pass
        case ["rule" | "alias", *_]:
            aliases = {name for head in ("alias", "aliases", "name") for field in fields(form, head) for name in atoms(field)}
            if not aliases or "check" in aliases or fields(form, "target") or fields(form, "targets"):
                yield directory, form
        case [*_]:
            yield directory, form
        case _:
            pass


def paths(form: Sexp, directory: str) -> Iterator[str]:
    """Every word of a stanza, as the path it would be from its folder. A variable can name one, too."""
    match form:
        case str(word):
            target = literal_target(word, directory)
            yield from VARIABLE_PATH.findall(word) if target is None else [target]
        case [*items]:
            for item in items:
                yield from paths(item, directory)


def commands(form: Sexp) -> Iterator[str]:
    """Every word of the commands a stanza runs."""
    match form:
        case ["run", *words]:
            yield from (word for word in words if isinstance(word, str))
        case [*items]:
            for item in items:
                yield from commands(item)
        case _:
            pass


def shares_a_skipped_folder(path: str) -> bool:
    folder = f"{path}/"
    return folder.startswith(NOT_BUILD_INPUTS) or any(skipped.startswith(folder) for skipped in NOT_BUILD_INPUTS)


def skipped_inputs(root: Path, dune: str) -> tuple[set[str], list[str]]:
    """The files of skipped folders that a Dune file names, and the folders and patterns that it does more with than copy."""
    named: set[str] = set()
    taken: list[str] = []
    for form in included_forms(str(root / dune)):
        for directory, stanza in compiled(form, os.path.dirname(dune)):
            copies = not COPIES.isdisjoint(commands(stanza))
            for word in paths(stanza, directory):
                path = os.path.normpath(os.path.join(directory, word))
                if (path.startswith(NOT_BUILD_INPUTS) or not is_source(path)) and os.path.isfile(root / path):
                    named.add(path)
                    continue
                folder = os.path.dirname(path) if GLOB.search(word) else path
                if not copies and shares_a_skipped_folder(folder) and os.path.isdir(root / folder):
                    taken.append(f"{dune}: {word}")
    return named, taken


class SelectorTests(unittest.TestCase):
    def test_only_complete_declarations_can_rule_out_the_full_checkout(self) -> None:
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            script = Path(__file__).resolve().parents[1] / "pr_targeted_suites.py"
            tests = root / "test"
            nested = root / "packages/core/test"
            nested.mkdir(parents=True)
            tests.mkdir()
            (tests / "dune").write_text("(include rules.inc)\n", encoding="utf-8")
            (tests / "rules.inc").write_text("""
(rule (alias runtest-screen) (deps ../dashboard/removed.ts) (action (run script)))
(alias (name runtest) (deps (alias runtest-screen)))
""", encoding="utf-8")
            (nested / "dune").write_text(
                "(test (name colours) (deps (glob_files ../../../dashboard/*.css)))",
                encoding="utf-8",
            )
            subprocess.run(["git", "init", "-q"], cwd=root, check=True)
            subprocess.run(["git", "add", "test/dune", "test/rules.inc", "packages/core/test/dune"],
                           cwd=root, check=True)

            def probe(*paths: str, terminator: str = "\0") -> subprocess.CompletedProcess[str]:
                return subprocess.run(
                    [sys.executable, str(script), "--probe-empty"], cwd=root,
                    input="\0".join(paths) + terminator if paths else "",
                    text=True, capture_output=True,
                )

            unrelated = ("dashboard/src/notice.ts", "changelog.d/notice.md")
            result = probe(*unrelated)
            self.assertEqual(result.returncode, 0, result.stderr)
            self.assertEqual(result.stdout.strip(), "empty=true")
            self.assertEqual(select_suites(root, [Path(p) for p in unrelated]), {})
            self.assertEqual(probe().stdout, "")
            truncated = probe(*unrelated, "test/notice.m", terminator="")
            self.assertNotEqual(truncated.returncode, 0)
            self.assertEqual(truncated.stdout, "")
            for path in ("dashboard/removed.ts", "dashboard/dark.css", "lib/notice.mli",
                         "test/notice.ml", "dashboard/nested\nfile.ml"):
                with self.subTest(path=path):
                    result = probe(*unrelated, path)
                    self.assertEqual(result.returncode, 0, result.stderr)
                    self.assertEqual(result.stdout, "")
            self.assertIn("screen", select_suites(root, [Path("dashboard/removed.ts")]))
            self.assertIn("packages/core/test/colours", select_suites(root, [Path("dashboard/dark.css")]))
            for path in (nested / "dune", tests / "rules.inc"):
                with self.subTest(missing=path):
                    away = path.with_suffix(".away")
                    path.rename(away)
                    result = probe(*unrelated)
                    away.rename(path)
                    self.assertNotEqual(result.returncode, 0)
                    self.assertEqual(result.stdout, "")

    def test_every_file_a_generating_rule_names_still_compiles(self):
        # The merge worker checks a path without a source checkout. Compare
        # that decision with the names in the full CI checkout. `type-check`
        # runs this alone, before it compiles.
        root = Path(__file__).resolve().parents[3]
        files = subprocess.check_output(
            ["git", "ls-files", "-z", "--", "dune", "*/dune"], cwd=root)
        named: set[str] = set()
        taken: list[str] = []
        for name in filter(None, os.fsdecode(files).split("\0")):
            names, folders = skipped_inputs(root, name)
            named |= names
            taken += folders
        self.assertEqual(taken, [], "Name each file, or take its folder out of NOT_BUILD_INPUTS in pr_source_changes.py")
        self.assertSetEqual(
            named, set(NAMED_BUILD_INPUTS), "NAMED_BUILD_INPUTS in pr_source_changes.py has to list what Dune files name")

    def test_a_stanza_can_read_a_skipped_folder_in_any_of_its_fields(self):
        file, folder = "../../addons/radio/clock.ml", "../../addons/radio"
        names, takes, neither = ({"addons/radio/clock.ml"}, False), (set[str](), True), (set[str](), False)
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            for name in ("addons/radio/clock.ml", "lib/clock/dune"):
                (root / name).parent.mkdir(parents=True)
                (root / name).touch()
            for stanza, expected in (
                (f"(copy_files {file})", names),
                (f"(copy_files# (files {folder}/*.ml))", takes),
                (f"(rule (copy {file} clock.ml))", names),
                (f"(rule (with-stdout-to clock.ml (cat %{{dep:{file}}})))", names),
                (f"(rule (alias check) (action (diff {file} clock.ml)))", names),
                (f"(subdir wire (rule (copy ../{file} clock.ml)))", names),
                (f"(library (name clock) (ocamlopt_flags (:include {file})))", names),
                (f"(rule (targets clock.ml) (deps (source_tree {folder})) (action (run python3 make.py)))", takes),
                (f"(rule (targets clock.ml) (deps (source_tree {folder})) (action (run ocaml-crunch {folder})))", neither),
                (f"(rule (alias runtest) (action (diff {file} clock.ml)))", neither),
                (f"(test (name clock) (deps {file}))", neither),
            ):
                with self.subTest(stanza=stanza):
                    (root / "lib/clock/dune").write_text(stanza, encoding="utf-8")
                    named, taken = skipped_inputs(root, "lib/clock/dune")
                    self.assertEqual((named, bool(taken)), expected)

    def test_selects_declared_suites_using_changed_modules(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            tests = root / "test"
            tests.mkdir()
            (tests / "dune").write_text(
                "(tests (names test_direct test_changed test_ignored "
                "test_verifier_official_client))\n",
                encoding="utf-8",
            )
            sources = {
                "test_direct": "let _ = Masc.Keeper_invocation_contract.value",
                "test_changed": "let () = ()",
                "test_ignored": '''
(* (* Keeper_invocation_contract *) *)
let _ = "Keeper_invocation_contract"
let _ = {tag|Keeper_invocation_contract|tag}
''',
                "unregistered": "let _ = Keeper_invocation_contract.value",
                "test_verifier_official_client": "let _ = Runtime_config_projection.assignment",
            }
            for name, source in sources.items():
                (tests / f"{name}.ml").write_text(source, encoding="utf-8")

            selected = select_suites(root, [
                Path("lib/keeper/keeper_invocation_contract.mli"),
                Path("lib/keeper/keeper_invocation_contract.ml"),
                Path("lib/runtime/runtime_claude_code.ml"),
                Path("test/test_changed.ml"),
            ])
            self.assertEqual(selected, {
                "test_changed": ["changed test"],
                "test_direct": ["Keeper_invocation_contract"],
                "test_verifier_official_client": [
                    "Runtime_claude_code (declared integration dependency)"
                ],
            })
            self.assertEqual(select_suites(root, [Path("README.md")]), {})

    def test_roster_queries_add_to_the_existing_direct_and_caller_tests(self) -> None:
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            (root / "lib").mkdir()
            (root / "test").mkdir()
            sources = {
                "test_keeper_roster_wire": "let _ = Keeper_roster_row.row",
                "test_graphql_keepers": "let _ = Masc_test_graphql.handle_query",
                "test_tui_graphql_keepers_roster": "let _ = Masc_test_graphql.handle_query",
                "test_graphql_api": "let _ = Graphql_mounted_fields.query",
                "test_other_query": "let _ = Masc_test_graphql.handle_query",
            }
            (root / "test" / "dune").write_text(
                f"(tests (names {' '.join(sources)}))\n", encoding="utf-8"
            )
            for name, source in sources.items():
                (root / "test" / f"{name}.ml").write_text(source, encoding="utf-8")
            (root / "lib" / "graphql_keepers.ml").write_text(
                "let fields = ()\n", encoding="utf-8"
            )
            (root / "lib" / "graphql_mounted_fields.ml").write_text(
                "let query = Graphql_keepers.fields\n", encoding="utf-8"
            )

            roster = select_suites(root, (Path("lib/keeper_roster_row.mli"),))
            self.assertEqual(set(roster), {"test_keeper_roster_wire", "test_tui_graphql_keepers_roster"})
            query = select_suites(root, (Path("lib/graphql_keepers.ml"),))
            self.assertEqual(set(query), {
                "test_graphql_keepers", "test_tui_graphql_keepers_roster", "test_graphql_api",
            })
            self.assertEqual(query["test_graphql_api"], ["Graphql_keepers -> Graphql_mounted_fields"])

    def test_selects_direct_users_of_test_support_and_bin_modules(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            tests = root / "test"
            tests.mkdir()
            (tests / "dune").write_text(
                "(tests (names test_fixture_user test_cli_user test_unrelated))\n",
                encoding="utf-8",
            )
            sources = {
                "test_fixture_user": "let _ = Fixture_support.value",
                "test_cli_user": "let _ = Cli_support.value",
                "test_unrelated": "let () = ()",
            }
            for name, source in sources.items():
                (tests / f"{name}.ml").write_text(source, encoding="utf-8")

            for path, suite, module in (
                ("test/helpers/fixture_support.ml", "test_fixture_user", "Fixture_support"),
                ("bin/cli_support.mli", "test_cli_user", "Cli_support"),
            ):
                with self.subTest(path=path):
                    self.assertEqual(select_suites(root, [Path(path)]), {suite: [module]})

    def test_a_constructor_spelled_like_the_module_is_no_use_of_it(self):
        uses = {
            "test_dot": "let _ = Error.to_string",
            "test_open": "open Agent_core.Error",
            "test_alias": "module E = Agent_core.Error",
            "test_typed_alias": "module E : S = Error",
            "test_argument": "module T = Make (Clock) (Agent_core.Error)",
            "test_packed": "let _ = run (module Error : S)",
            "test_type_of": "module type S = module type of Error",
        }
        constructors = {
            "test_match": "let f = function Ok x -> x | Error e -> raise e",
            "test_value": "let x = Error (Failure text)",
            "test_qualified": "let x = Stdlib.Error 1",
            "test_bare": "type level = Info | Error\nlet all = [ Info; Error ]",
        }
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            tests = root / "test"
            tests.mkdir()
            names = " ".join([*uses, *constructors])
            (tests / "dune").write_text(f"(tests (names {names}))\n", encoding="utf-8")
            for name, source in (uses | constructors).items():
                (tests / f"{name}.ml").write_text(source, encoding="utf-8")
            self.assertEqual(
                select_suites(root, [Path("lib/base/error.ml")]),
                {name: ["Error"] for name in uses},
            )

    def test_a_change_to_the_shared_fixtures_selects_only_changed_tests(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            (root / "test" / "deps").mkdir(parents=True)
            (root / "test" / "deps" / "dune").write_text("(library (name shared))\n", encoding="utf-8")
            (root / "test" / "deps" / "shared.ml").write_text("let value = ()", encoding="utf-8")
            (root / "test" / "dune").write_text("(tests (names test_new test_other))\n", encoding="utf-8")
            for name in ("test_new", "test_other"):
                (root / "test" / f"{name}.ml").write_text("let _ = Shared.value", encoding="utf-8")
            self.assertEqual(
                select_suites(root, [Path("test/deps/shared.ml"), Path("test/test_new.ml")]),
                {"test_new": ["changed test"]},
            )

    def test_suite_owns_the_executable_it_declares_as_a_dependency(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            tests = root / "test" / "group"
            tests.mkdir(parents=True)
            (tests / "dune").write_text("""
(include helpers.inc)
(test (name first) (deps ./provider.exe))
(test (name second) (action (run %{test} %{exe:other.exe})))
(test (name third) (deps data.exe))
""", encoding="utf-8")
            (tests / "helpers.inc").write_text(
                "(executables (names provider other unused))", encoding="utf-8"
            )
            for name, module in (("provider", "Process"), ("other", "Auth"),
                                 ("unused", "Process"), ("data", "Process")):
                (tests / f"{name}.ml").write_text(f"let main = {module}.run")
            self.assertEqual(
                select_suites(root, [Path("lib/process.mli"), Path("lib/auth.ml")]),
                {"test/group/first": ["Process"], "test/group/second": ["Auth"]},
            )
            self.assertEqual(
                select_suites(root, [Path("test/group/provider.ml")]),
                {"test/group/first": ["changed test"]},
            )
            self.assertEqual(select_suites(root, [Path("test/group/unused.ml")]), {})

    # No named file exists in the two trees below: a removed file counts too.

    def test_a_script_suite_runs_when_a_file_its_rule_names_changes(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            (root / "test").mkdir()
            (root / "test" / "dune").write_text("""
(rule (alias runtest-page_client)
 (deps (:cases client.cjs) ../lib/page.ml ../bin/built.exe (:parts (glob_files ../assets/*.mjs)) (source_tree pages))
 (action (run node client.cjs)))
(rule (alias runtest-by_hand) (deps notes.cjs) (action (run node notes.cjs)))
(alias (name runtest) (deps (alias runtest-page_client)))
""", encoding="utf-8")
            for path in ("test/client.cjs", "assets/page.mjs", "lib/page.ml", "test/pages/deep/a.json"):
                with self.subTest(path=path):
                    self.assertEqual(select_suites(root, [Path(path)]), {"page_client": [path]})
            self.assertEqual(select_suites(root, [Path("test/notes.cjs"), Path("assets/page.css"),
                                                  Path("assets/deep/page.mjs")]), {})

    def test_an_ocaml_suite_runs_when_a_script_or_its_own_data_changes(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            (root / "test" / "group").mkdir(parents=True)
            (root / "test" / "group" / "dune").write_text("""
(test (name parent) (deps child.cjs case.json (source_tree %{workspace_root}/prompts)))
""", encoding="utf-8")
            self.assertEqual(select_suites(root, [Path("test/group/child.cjs")]),
                             {"test/group/parent": ["test/group/child.cjs"]})
            self.assertEqual(select_suites(root, [Path("test/group/case.json"), Path("prompts/judge.md")]),
                             {"test/group/parent": ["test/group/case.json"]})

    def test_an_ocaml_suite_uses_the_changed_filename_inside_a_tree_or_glob(self) -> None:
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            (root / "test").mkdir()
            (root / "test" / "dune").write_text("""
(test (name skills) (deps (source_tree fixtures/skills)))
(test (name page) (deps (glob_files ../assets/*)))
""", encoding="utf-8")
            script = Path("test/fixtures/skills/read/scripts/summarize.sh")
            (root / script).parent.mkdir(parents=True)
            (root / script).touch()
            self.assertEqual(select_suites(root, [script]), {"skills": [script.as_posix()]})
            (root / script).unlink()
            self.assertEqual(select_suites(root, [script]), {"skills": [script.as_posix()]})
            for name in ("client.mjs", "body.html", "page.css"):
                with self.subTest(name=name):
                    source = Path("assets", name)
                    self.assertEqual(select_suites(root, [source]), {"page": [source.as_posix()]})
            notes = Path("test/fixtures/skills/read/notes.md")
            self.assertEqual(select_suites(root, [notes]), {"skills": [notes.as_posix()]})
            self.assertEqual(select_suites(root, [
                Path("test/fixtures/skills-other/run.sh"),
                Path("assets/cases.json"),
                Path("assets/deep/client.mjs"),
            ]), {})

    def test_an_ocaml_suite_runs_when_the_text_of_a_skill_or_template_it_names_changes(self) -> None:
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            (root / "test").mkdir()
            (root / "test" / "dune").write_text("""
(test (name shipped) (deps (source_tree ../skills)))
(test (name addon) (deps (source_tree ../addons/msx/skills)))
(test (name templates) (deps (source_tree ../config/patch-templates)))
(test (name judge) (deps (source_tree ../prompts)))
""", encoding="utf-8")
            for path, suite in (("skills/draw/SKILL.md", "shipped"),
                                ("skills/draw/references/charts.md", "shipped"),
                                ("addons/msx/skills/play/SKILL.md", "addon"),
                                ("config/patch-templates/relay.toml", "templates"),
                                ("config/patch-templates/desk/groups/desk.toml", "templates")):
                with self.subTest(path=path):
                    self.assertEqual(select_suites(root, [Path(path)]), {suite: [path]})
            self.assertEqual(select_suites(root, [Path("prompts/judge.md"), Path("prompts/skills.md"),
                                                  Path("docs/skills/notes.md")]), {})

    def test_a_suite_owns_the_stanza_modules_its_driver_reaches(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory).resolve()
            tests = root / "test"
            tests.mkdir()
            (tests / "dune").write_text("""
(test (name whole) (modules whole whole_rests whole_fixture))
(tests (names left right) (modules left right left_topic right_topic))
(library (name shared_support) (modules shared_support))
(test (name plain) (modules plain) (libraries shared_support))
""", encoding="utf-8")
            for name, source in {
                "whole": "let () = run Whole_rests.suites",
                "whole_rests": "let suites = Whole_fixture.setup Keeper_walk_rest.start",
                "whole_fixture": "let setup = Docker_image.live_sandbox_image_tag",
                "left": "let () = run Left_topic.suites",
                "left_topic": "let suites = Lane.start",
                "right": "let () = run Right_topic.suites",
                "right_topic": "let suites = Auth.check",
                "shared_support": "let value = Lane.start",
                "plain": "let () = Shared_support.value",
            }.items():
                (tests / f"{name}.ml").write_text(source, encoding="utf-8")

            for path, selected in (
                ("lib/keeper_walk_rest.ml", {"whole": ["Keeper_walk_rest"]}),
                ("lib/docker_image.mli", {"whole": ["Docker_image"]}),
                ("lib/lane.ml", {"left": ["Lane"]}),
                ("lib/auth.ml", {"right": ["Auth"]}),
                ("test/whole_fixture.ml", {"whole": ["Whole_fixture", "changed test"]}),
            ):
                with self.subTest(path=path):
                    self.assertEqual(select_suites(root, [Path(path)]), selected)

            self.assertTrue(workflow_setup(root, "whole", pull_request=True)["image"])
            self.assertFalse(any(workflow_setup(root, "left,right,plain", pull_request=True).values()))

    def test_workflow_installs_the_union_of_selected_tools_and_preserves_dispatch(self) -> None:
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            tests = root / "test"
            boundary = tests / "codex_read_boundary"
            boundary.mkdir(parents=True)
            (tests / "dune").write_text("(tests (names test_run_local_script test_attachment_store))")
            (boundary / "dune").write_text("(test (name test_codex_read_boundary))")
            selected = select_suites(root, [
                Path("test/test_attachment_store.ml"), Path("test/test_run_local_script.ml"),
                Path("test/codex_read_boundary/test_codex_read_boundary.ml"),
            ])

            def tools(event: str, suites: str) -> set[str]:
                result = subprocess.run(
                    [sys.executable, "-B", str(Path(__file__).resolve().parents[1] / "targeted_suites.py"),
                     "workflow-setup", "--event", event, "--repo-root", directory, "--suites", suites],
                    capture_output=True, text=True, check=True,
                )
                return {line.removesuffix("=true") for line in result.stdout.splitlines()
                        if line.endswith("=true")}

            self.assertEqual(tools("pull_request", ",".join(selected)), {"media", "codex", "pnpm"})
            self.assertEqual(tools("pull_request", "test_verification_presentation"),
                             {"media", "presentation"})
            self.assertEqual(tools("workflow_dispatch", "some/alias"),
                             {"media", "presentation", "pnpm", "codex"})
            self.assertEqual(tools("workflow_dispatch", ""),
                             {"media", "presentation", "pnpm", "image"})

    def test_cli_reports_sources_outside_selection_scope(self):
        with tempfile.TemporaryDirectory() as directory:
            result = subprocess.run(
                [sys.executable, "-B", str(Path(__file__).resolve().parents[1]
                                          / "pr_targeted_suites.py"),
                 "--repo-root", directory],
                input="apps/linux/chat/http_answer.ml\0proofs/trpg_rules/trpg_rules_laws.ml\0"
                      "lib/unused.ml\0README.md\0",
                capture_output=True,
                text=True,
                check=True,
            )

        self.assertEqual(result.stdout.strip(), "")
        self.assertIn("Selected 0 suite(s)", result.stderr)
        warning = next((line for line in result.stderr.splitlines()
                        if line.startswith("::warning::")), "")
        self.assertIn("apps/linux/chat/http_answer.ml", warning)
        self.assertIn("proofs/trpg_rules/trpg_rules_laws.ml", warning)
        self.assertNotIn("lib/unused.ml", warning)
        self.assertNotIn("README.md", warning)

    def test_a_wide_change_into_main_runs_only_its_own_suites(self) -> None:
        def printed(users: int, *flags: str) -> set[str]:
            with tempfile.TemporaryDirectory() as directory:
                root = Path(directory)
                tests = root / "test"
                tests.mkdir()
                sources = {f"test_user_{n}": "let _ = Runtime_claude_code.value" for n in range(users)}
                sources |= {"test_edited": "let () = ()", "test_unrelated": "let () = ()",
                            "test_verifier_official_client": "let () = ()"}
                (tests / "dune").write_text(
                    f"(tests (names {' '.join(sources)}))\n"
                    "(test (name test_answers) (modules test_answers) (deps (glob_files fixtures/answers/*.json)))\n"
                    "(rule (alias runtest-test_page) (deps test_page.cjs ../assets/page.js)"
                    " (action (run node test_page.cjs)))\n"
                    "(alias (name runtest) (deps (alias runtest-test_page)))\n",
                    encoding="utf-8")
                for name, source in (sources | {"test_answers": "let () = ()"}).items():
                    (tests / f"{name}.ml").write_text(source, encoding="utf-8")
                (tests / "test_page.cjs").write_text("", encoding="utf-8")
                result = subprocess.run(
                    [sys.executable, "-B", str(Path(__file__).resolve().parents[1] / "pr_targeted_suites.py"),
                     "--repo-root", directory, *flags],
                    input="lib/runtime_claude_code.ml\0test/test_edited.ml\0"
                          "assets/page.js\0test/fixtures/answers/one.json\0",
                    env={**os.environ, "GITHUB_STEP_SUMMARY": ""}, capture_output=True, text=True, check=True)
                return set(result.stdout.strip().split(","))

        # The second of its own is declared for the changed module. The last two
        # name the page and the expected answers that the change edits.
        own = {"test_edited", "test_verifier_official_client", "test_page", "test_answers"}
        users = {f"test_user_{n}" for n in range(WIDEST_SELECTION)}
        self.assertEqual(printed(WIDEST_SELECTION, "--into-main"), own)
        self.assertEqual(printed(WIDEST_SELECTION), own | users)
        few = WIDEST_SELECTION - len(own)
        self.assertEqual(printed(few, "--into-main"), own | {f"test_user_{n}" for n in range(few)})

    def test_selects_one_and_two_hop_callers_for_uncovered_modules(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            (root / "lib" / "board").mkdir(parents=True)
            (root / "test").mkdir()
            (root / "test" / "dune").write_text(
                "(tests (names test_board_rest_routes test_facade test_unrelated))\n",
                encoding="utf-8",
            )
            (root / "lib" / "board" / "board_voting.ml").write_text(
                "let vote () = ()\n", encoding="utf-8"
            )
            (root / "lib" / "board" / "board_votes.ml").write_text(
                "let run () = Board_voting.vote ()\n", encoding="utf-8"
            )
            (root / "lib" / "leaf.ml").write_text("let x = 1\n", encoding="utf-8")
            (root / "lib" / "mid.ml").write_text("let y = Leaf.x\n", encoding="utf-8")
            (root / "lib" / "facade.ml").write_text("let z = Mid.y\n", encoding="utf-8")
            (root / "test" / "test_board_rest_routes.ml").write_text(
                "let _ = Board_votes.run ()\n", encoding="utf-8"
            )
            (root / "test" / "test_facade.ml").write_text(
                "let _ = Facade.z\n", encoding="utf-8"
            )
            (root / "test" / "test_unrelated.ml").write_text("let () = ()\n", encoding="utf-8")

            selected = select_suites(root, [
                Path("lib/board/board_voting.ml"),
                Path("lib/leaf.ml"),
            ])
            self.assertEqual(selected, {
                "test_board_rest_routes": ["Board_voting -> Board_votes"],
                "test_facade": ["Leaf -> Mid -> Facade"],
            })

    def test_directly_covered_module_does_not_expand_to_transitive_callers(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            (root / "lib").mkdir()
            (root / "test").mkdir()
            (root / "test" / "dune").write_text(
                "(tests (names test_direct test_caller))\n", encoding="utf-8"
            )
            (root / "lib" / "core.ml").write_text("let v = 1\n", encoding="utf-8")
            (root / "lib" / "wrapper.ml").write_text("let w = Core.v\n", encoding="utf-8")
            (root / "test" / "test_direct.ml").write_text(
                "let _ = Core.v\n", encoding="utf-8"
            )
            (root / "test" / "test_caller.ml").write_text(
                "let _ = Wrapper.w\n", encoding="utf-8"
            )

            self.assertEqual(
                select_suites(root, [Path("lib/core.ml")]),
                {"test_direct": ["Core"]},
            )

    def test_cyclic_uncovered_modules_and_comment_mentions_return_empty(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            (root / "lib").mkdir()
            (root / "test").mkdir()
            (root / "test" / "dune").write_text(
                "(tests (names test_commented))\n", encoding="utf-8"
            )
            (root / "lib" / "cycle_a.ml").write_text(
                "let f () = Cycle_b.g ()\n", encoding="utf-8"
            )
            (root / "lib" / "cycle_b.ml").write_text(
                "let g () = Cycle_a.f ()\n", encoding="utf-8"
            )
            (root / "lib" / "ignored_caller.ml").write_text(
                '(* Cycle_a *) let s = "Cycle_b"\n', encoding="utf-8"
            )
            (root / "test" / "test_commented.ml").write_text(
                "let _ = Ignored_caller.s\n", encoding="utf-8"
            )

            self.assertEqual(select_suites(root, [Path("lib/cycle_a.ml")]), {})

    def test_uncovered_module_sharing_stem_with_test_still_walks_callers(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            (root / "lib").mkdir()
            (root / "test").mkdir()
            (root / "test" / "dune").write_text(
                "(tests (names foo test_caller))\n", encoding="utf-8"
            )
            (root / "lib" / "foo.ml").write_text("let v = 1\n", encoding="utf-8")
            (root / "lib" / "wrapper.ml").write_text("let run () = Foo.v\n", encoding="utf-8")
            (root / "test" / "foo.ml").write_text("let () = ()\n", encoding="utf-8")
            (root / "test" / "test_caller.ml").write_text(
                "let _ = Wrapper.run ()\n", encoding="utf-8"
            )

            self.assertEqual(
                select_suites(root, [Path("lib/foo.ml")]),
                {"test_caller": ["Foo -> Wrapper"]},
            )

    def test_broken_symlink_does_not_abort_reverse_index(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            (root / "lib").mkdir()
            (root / "test").mkdir()
            (root / "test" / "dune").write_text(
                "(tests (names test_caller))\n", encoding="utf-8"
            )
            (root / "lib" / "dangling.ml").symlink_to("/nonexistent/target.ml")
            (root / "lib" / "leaf.ml").write_text("let x = 1\n", encoding="utf-8")
            (root / "lib" / "wrapper.ml").write_text("let y = Leaf.x\n", encoding="utf-8")
            (root / "test" / "test_caller.ml").write_text(
                "let _ = Wrapper.y\n", encoding="utf-8"
            )

            self.assertEqual(
                select_suites(root, [Path("lib/leaf.ml")]),
                {"test_caller": ["Leaf -> Wrapper"]},
            )

    def test_wrapped_duplicate_module_names_do_not_cross_libraries(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            (root / "packages" / "pkg_a").mkdir(parents=True)
            (root / "lib" / "tui").mkdir(parents=True)
            (root / "test").mkdir()
            (root / "packages" / "pkg_a" / "dune").write_text(
                "(library (name pkg_a))\n", encoding="utf-8"
            )
            (root / "lib" / "tui" / "dune").write_text(
                "(library (name tui))\n", encoding="utf-8"
            )
            (root / "test" / "dune").write_text(
                "(tests (names test_pkg_a test_tui))\n", encoding="utf-8"
            )
            (root / "packages" / "pkg_a" / "http_client_cache.ml").write_text(
                "let hit () = true\n", encoding="utf-8"
            )
            (root / "packages" / "pkg_a" / "http_client.ml").write_text(
                "let get () = Http_client_cache.hit ()\n", encoding="utf-8"
            )
            (root / "lib" / "tui" / "http_client.ml").write_text(
                "let fetch () = ()\n", encoding="utf-8"
            )
            (root / "test" / "test_pkg_a.ml").write_text(
                "let _ = Pkg_a.Http_client.get ()\n", encoding="utf-8"
            )
            (root / "test" / "test_tui.ml").write_text(
                "let _ = Tui.Http_client.fetch ()\n", encoding="utf-8"
            )

            self.assertEqual(
                select_suites(root, [Path("packages/pkg_a/http_client_cache.ml")]),
                {"test_pkg_a": ["Http_client_cache -> Http_client"]},
            )


class TargetedDriverTests(unittest.TestCase):
    def test_packaged_driver_runs_once_and_keeps_the_nested_suite_separate(self) -> None:
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            tests = root / "test"
            group = tests / "group"
            group.mkdir(parents=True)
            (tests / "dune").write_text("""
(executable (name guest) (public_name -) (package masc) (modules guest))
(rule (alias runtest-guest)
 (action (setenv EIO_BACKEND posix (run %{exe:guest.exe} %{dep:../bin/shim.exe}))))
(alias (name runtest) (deps (alias runtest-guest)))
(executable (name helper) (modules helper))
(rule (alias runtest-helper) (action (run python3 check.py %{exe:helper.exe})))
""", encoding="utf-8")
            (group / "dune").write_text("(test (name guest) (modules guest))", encoding="utf-8")
            for path in (tests / "guest.ml", group / "guest.ml", tests / "helper.ml"):
                path.write_text("let () = ()\n", encoding="utf-8")
            self.assertEqual(declared_runtest_aliases(root), ["helper"])
            self.assertEqual(root_shard_targets(root), ("@@test/runtest-guest",))
            self.assertEqual(select_suites(root, [Path("test/guest.ml")]), {"guest": ["changed test"]})

            # Capture what the real runner submits under its execution timeout.
            scripts = root / "scripts"
            scripts.mkdir()
            source = Path(__file__).resolve().parents[2]
            (scripts / "ci").symlink_to(source / "ci", target_is_directory=True)
            runner = scripts / "ci-run-targeted-tests.sh"
            shutil.copyfile(source / runner.name, runner)
            trace = root / "argv"
            command = r"""
opam() { return 0; }
timeout() { printf '%s\0' "$@" >> "$TRACE"; }
export -f opam timeout
exec bash "$1"
"""
            result = subprocess.run(
                ["bash", "-c", command, "fixture", str(runner)], cwd=root, capture_output=True,
                env={"PATH": os.environ["PATH"], "TRACE": str(trace), "TMPDIR": directory,
                     "TARGET_SUITES": "test/guest,guest,group/guest,helper"},
            )
            self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
            targets = [arg for arg in trace.read_bytes().split(b"\0") if arg.startswith(b"@")]
            self.assertCountEqual(targets, [
                b"@@test/runtest-guest", b"@@test/group/runtest-guest", b"@runtest-helper",
            ])


class ShardTests(unittest.TestCase):
    def run_shards(self, root: Path) -> tuple[int, list[str]]:
        """Capture the real shell runner's build requests in an isolated checkout."""
        source = Path(__file__).resolve().parents[2]
        scripts = root / "scripts"
        scripts.mkdir()
        (scripts / "ci").symlink_to(source / "ci", target_is_directory=True)
        runner = scripts / "ci-run-test-suite.sh"
        shutil.copyfile(source / runner.name, runner)
        trace = root / "targets"
        # The fake driver accepts the fixture aliases at the rules step. Only
        # build requests count. Shorten the runner's wait for this child.
        command = r"""
opam() {
  if [[ "$4" == build ]]; then
    shift 6
    printf '%s\n' "$@" >> "$TRACE"
  fi
}
sleep() { command sleep 0.02; }
export -f opam sleep
exec bash "$1"
"""
        result = subprocess.run(
            ["bash", "-c", command, "fixture", str(runner)], cwd=root, capture_output=True,
            env={"PATH": os.environ["PATH"], "TRACE": str(trace), "RUNNER_TEMP": str(root),
                 "SUITE_SHARD_COUNT": "8"},
        )
        return result.returncode, trace.read_text(encoding="utf-8").splitlines() if trace.exists() else []

    def test_shards_build_each_default_suite_once_and_leave_opt_in_rules_for_dispatch(self) -> None:
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            tests = root / "test"
            (tests / "group").mkdir(parents=True)
            (tests / "group" / "dune").write_text("(test (name nested))", encoding="utf-8")
            (tests / "dune").write_text("""
(test (name one))
(tests (names two three))
(include more.inc)
(rule (alias runtest-series) (deps (alias runtest-one)) (action (run extra)))
""", encoding="utf-8")
            (tests / "more.inc").write_text("""
(rule (alias runtest-server-check) (action (run check)))
(alias (name runtest) (deps (alias runtest-server-check)))
""", encoding="utf-8")
            status, targets = self.run_shards(root)
            self.assertEqual(status, 0)
            self.assertCountEqual(targets, [
                "@@test/runtest-one", "@@test/runtest-two", "@@test/runtest-three",
                "@@test/runtest-server-check", "@test/group/runtest",
            ])
            self.assertCountEqual(declared_runtest_aliases(root), ["server-check", "series"])

    def test_bad_root_rules_stop_before_running_a_partial_set(self) -> None:
        for bad in ("(include absent.inc)", "(rule (alias runtest) (action (run unnamed)))"):
            with self.subTest(bad=bad), tempfile.TemporaryDirectory() as directory:
                root = Path(directory)
                (root / "test").mkdir()
                (root / "test" / "dune").write_text("(test (name one))\n" + bad, encoding="utf-8")
                status, targets = self.run_shards(root)
                self.assertNotEqual(status, 0)
                self.assertEqual(targets, [])

    def test_workspace_keeps_owner_listener_and_wire_checks_in_the_default_bundle(self) -> None:
        root = Path(__file__).resolve().parents[3]
        targets = frozenset(root_shard_targets(root))
        for suite in ("test_model_independent_owner", "test_startup_listener_authority",
                      "lane_action_wire_contract", "account_check_contract", "test_mcp_http_wire",
                      "test_keeper_tool_read_window"):
            self.assertIn(f"@@test/runtest-{suite}", targets)
        series = "keeper_docker_read_series"
        self.assertNotIn(f"@@test/runtest-{series}", targets)
        self.assertIn(series, declared_runtest_aliases(root))
        self.assertTrue(workflow_setup(root, f"test_keeper_tool_read_window,{series}",
                                       pull_request=False)["image"])


class TargetedCacheTests(unittest.TestCase):
    def test_only_trim_the_hosted_jobs_own_cache(self) -> None:
        helper = Path(__file__).resolve().parents[1] / "test_executables.sh"
        command = r"""
set -euo pipefail
source "$1"
shard_tag=batch
opam() { printf '%s\0' "$@" > "$TRACE"; }
trim_targeted_cache
"""
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            cache = root / "masc-dune-cache"
            shared = root / "shared"
            shared.mkdir()
            hosted = {"GITHUB_ACTIONS": "true", "RUNNER_ENVIRONMENT": "github-hosted",
                      "DUNE_CACHE": "enabled", "RUNNER_TEMP": directory, "DUNE_CACHE_ROOT": str(cache)}

            def calls(name: str, env: dict[str, str]) -> list[bytes]:
                trace = root / name
                subprocess.run(["bash", "-c", command, "fixture", str(helper)], check=True,
                               env={**env, "TRACE": str(trace)}, cwd=root, capture_output=True)
                return trace.read_bytes().split(b"\0")[:-1] if trace.exists() else []

            self.assertEqual(calls("local", {"DUNE_CACHE": "enabled"}), [])
            self.assertEqual(calls("self", {**hosted, "RUNNER_ENVIRONMENT": "self-hosted"}), [])
            self.assertEqual(calls("default", {**hosted, "DUNE_CACHE_ROOT": ""}), [])
            self.assertEqual(calls("other", {**hosted, "DUNE_CACHE_ROOT": str(shared)}), [])
            self.assertEqual(calls("missing", {**hosted, "RUNNER_TEMP": ""}), [])
            self.assertEqual(calls("disabled", {**hosted, "DUNE_CACHE": "disabled"}), [])
            self.assertEqual(calls("runner", hosted), [b"exec", b"--", b"dune", b"cache", b"trim", b"--size=0B"])
            cache.symlink_to(shared, target_is_directory=True)
            self.assertEqual(calls("link", hosted), [])


if __name__ == "__main__":
    unittest.main()
