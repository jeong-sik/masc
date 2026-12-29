#!/usr/bin/env python3
# pyright: strict
"""Decide which checks a pull request needs.

The `changes` job of .github/workflows/pr-type-check.yml runs this against a
blobless fetch of the pull request's merge commit. One diff supplies all
checks. The JSON result contains flags and the dashboard and suite bases.
The selector reads the same changed paths from a NUL-delimited file.

The answer goes to stdout and the reason to stderr. Any git failure exits
non-zero, so the job goes red instead of skipping a check.

A native stack is checked at its top pull request. On a first opening the
workflow can supply a newly registered top in place of an empty payload.

  no stack supplied         the files this pull request changes decide
  position < size           false; the top pull request checks the stack
  position == size          the files the whole stack changes decide
  stack of an unknown shape as if there were no stack

If a lookup identifies a lower layer, this selector still uses its own
diff. The workflow separately checks whether the top already covers it.
"""

from __future__ import annotations

import argparse
import importlib.util
import json
import os
import re
import subprocess
import sys
from collections.abc import Callable, Iterable, Mapping, Sequence
from dataclasses import asdict, dataclass
from functools import cache
from pathlib import Path
from types import MappingProxyType, ModuleType
from typing import Protocol, assert_never, cast

_SHA = re.compile(r"[0-9a-f]{40}")
# Default to compiling. `dune build @check` runs each rule a module depends on,
# and a rule names its inputs by path, in any directory and with any
# extension (lib/exec/parser/bash_subset.mly, config/tools/*.toml,
# scripts/embed-setup.py, masc.opam.locked). A list of source extensions
# missed those and skipped the check (#51595), so the list is of what is
# known not to be read.
#
# Some rules do take files of these folders by pattern, and use nothing but
# their bytes: lib/server/dune hashes the music programs, and ocaml-crunch
# writes the files of an add-on as escaped strings. No contents of such a file
# can stop the build. The hash also stops when one of its patterns matches
# nothing; the tests of tools/alphatex take it on every change there. Of 171
# type-check jobs sampled from 2026-12-28 to 2026-12-29T05:00Z, 29 had nothing
# else to compile. All 29 passed, after a median of 453 s.
NOT_BUILD_INPUTS = (
    "addons/design-studio/", "addons/music-studio/", "addons/radio/", "addons/tests/",
    "changelog.d/", "dashboard/", "docs/", "knowledge/", "proofs/",
    "tools/alphatex/", "tools/design/",
)
# The files in those folders that a rule names one by one. The build stops
# without them, and two are read for more than their bytes (site_routes.py
# runs, diagram-fence-tags.json is parsed). The merge worker has no Dune
# checkout, so they are listed; `type-check` compares the list with the Dune
# files before it compiles.
NAMED_BUILD_INPUTS = frozenset({
    "addons/design-studio/guide.md",
    "addons/design-studio/lane.toml",
    "addons/music-studio/lane.toml",
    "addons/radio/clock-material.toml",
    "addons/radio/site_routes.py",
    "dashboard/src/lib/artifact-foundation/components.css",
    "dashboard/src/lib/artifact-foundation/elements.css",
    "dashboard/src/lib/artifact-foundation/fonts.css",
    "dashboard/src/lib/artifact-foundation/tokens.json",
    "dashboard/src/lib/diagram-fence-tags.json",
    "dashboard/src/lib/sse-wire.mjs",
    "tools/alphatex/alphatab-studio.patch",
    "tools/alphatex/native/Info.plist",
    "tools/alphatex/package.json",
    "tools/alphatex/pnpm-lock.yaml",
    "tools/alphatex/pnpm-workspace.yaml",
})
# Dune reads these in every folder it walks.
DUNE_FILES = ("dune", "dune-project")
# The files no build rule reads. `CHANGELOG.md` is the folded changelog at the
# root of the tree, and a release refold pull request rewrites it while it
# deletes fragments, which ran `dune build @check` for 7 to 9 minutes on each
# of the three heads of #59184 (v0.83.63) while `changes` took 6 seconds.
# Checked on 2026-12-13: no dune file names the file, no `source_tree` or
# `glob_files` in a dune file reaches the root, and the `<package>.opam` file
# that `(generate_opam_files true)` writes is a `write-file` action with no
# file dependency (`dune rules` prints `(deps ())`). The compile receipt of
# main-minimal-build.yml leaves the file out for the same reason. A rule that
# starts reading the file has to take it off this list.
NOT_BUILD_INPUT_FILES = ("CHANGELOG.md",)
# A change to the shared action should exercise it on the PR checkout too.
DASHBOARD_INPUTS = ("dashboard/", ".github/actions/check-dashboard/")
DESIGN_ENGINE_DIRS = (
    "tools/design/",
    "addons/design-studio/",
    ".github/actions/check-design-engine/",
)
DESIGN_ENGINE_FILES = ("scripts/build-design-studio.sh",)
GRAPHQL_SCHEMA = "schema.graphql"
# The package files that pin the Hive CLI the schema check runs.
HIVE_CLI = "scripts/ci/hive-cli/"
# The Rocq verifier reads the proof sources and its own scripts under proofs/,
# the committed extractions under lib/ (every base in proofs/suites.tsv ends
# in `_laws`) and its tests. The workflow that defines the job and this script
# decide when it runs, so a change to either runs it once.
ROCQ_PROOFS = "proofs/"
ROCQ_TESTS = "scripts/ci/tests/test_rocq_"
ROCQ_EXTRACTIONS = ("_laws.ml", "_laws.mli")
CHECK_DEFINITIONS = (
    ".github/workflows/pr-type-check.yml", "scripts/ci/pr_source_changes.py", "scripts/ci/pr_opening_stack.py",
)
# The binary-free workflow exercises installer and CI scripts, radio fixtures,
# proof tooling, the sandbox compiler pin and generated TUI GraphQL queries.
# Its OCaml inputs are the generated queries, not every module in the tree.
BINARY_FREE_DIRS = (
    "scripts/", "test/fixtures/", "config/", "addons/", ROCQ_PROOFS,
    "sandbox-images/ocaml/", "lib/masc_tui/protocol/",
)
BINARY_FREE_FILES = (*CHECK_DEFINITIONS, ".github/workflows/pr-python-bin-free.yml", "masc.opam", "dune-project")
# Radio test registrations belong to the radio jobs. Changing the manifest
# or the shared Dune dependency parser exercises the radio jobs without
# changing the shared proof selector.
RADIO_MANIFEST = "scripts/ci/radio-pr.json"
DUNE_DEPS_SCRIPT = "scripts/ci/dune_deps.py"
RADIO_PACKAGE = "addons/radio/"
RADIO_PLAYER_TESTS = "addons/tests/radio_player/"
RADIO_IN_OCAML = re.compile(r"addons/tests/test_radio_[^/]*_in_ocaml\.py")
_RADIO_PROGRAM_ROOTS = ("bin/", "lib/", "packages/")


class _ProgramInputs(Protocol):
    @property
    def directories(self) -> tuple[str, ...]: ...

    @property
    def files(self) -> tuple[str, ...]: ...

    @property
    def module_prefixes(self) -> tuple[str, ...]: ...

    def matches(self, path: str) -> bool: ...


class _DuneDepsModule(Protocol):
    def program_inputs_from_repo(
        self, repo_root: Path, targets: Sequence[str]
    ) -> _ProgramInputs: ...

    def program_inputs_from_git(
        self, git_dir: str, commit: str, targets: Sequence[str]
    ) -> _ProgramInputs: ...


@dataclass(frozen=True, slots=True)
class Alone:
    """No usable stack: this pull request's own changes decide."""

    reason: str


@dataclass(frozen=True, slots=True)
class Lower:
    """A layer below the top of a stack: the top pull request checks it."""

    stack: int


@dataclass(frozen=True, slots=True)
class Top:
    """The top of a stack: everything since the stack's base decides."""

    stack: int
    base_sha: str
    base_ref: str | None
    size: int


type Plan = Alone | Lower | Top


def is_source(path: str) -> bool:
    """True when a change to `path` can change the result of `dune build @check`.

    The review worker's Python modules have their own tests and no compiled
    consumer. Other scripts, including generators and embedded programs, still
    compile.
    """
    directory, _, name = path.rpartition("/")
    if path in NAMED_BUILD_INPUTS or name in DUNE_FILES:
        return True
    if directory == "scripts/review" and name.endswith(".py"):
        return False
    return not path.startswith(NOT_BUILD_INPUTS) and path not in NOT_BUILD_INPUT_FILES


def needs_type_check(paths: Iterable[str]) -> bool:
    return any(is_source(path) for path in paths)


def needs_dashboard_check(paths: Iterable[str]) -> bool:
    return any(path.startswith(DASHBOARD_INPUTS) or path == GRAPHQL_SCHEMA for path in paths)


def needs_design_engine_check(paths: Iterable[str]) -> bool:
    return any(
        path.startswith(DESIGN_ENGINE_DIRS) or path in DESIGN_ENGINE_FILES
        for path in paths
    )


def is_rocq_input(path: str) -> bool:
    return (
        path.startswith(ROCQ_PROOFS)
        or (path.startswith(ROCQ_TESTS) and path.endswith(".py"))
        or (path.startswith("lib/") and path.endswith(ROCQ_EXTRACTIONS))
        or path in CHECK_DEFINITIONS
    )


def needs_rocq_check(paths: Iterable[str]) -> bool:
    """Release publication has paths alone, so it cannot prove a regular file edit."""
    return any(is_rocq_input(path) for path in paths)


@dataclass(frozen=True, slots=True)
class RadioInputs:
    """`executables` maps the name a test asks for to what Dune builds.

    `run_radio_tests.py` builds them. What they link selects the program tests,
    and is read from the Dune files rather than kept as a list of paths.
    """

    web: tuple[str, ...]
    programs: tuple[str, ...]
    inputs: tuple[str, ...]
    executables: Mapping[str, str]

    @property
    def targets(self) -> tuple[str, ...]:
        return tuple(self.executables.values())


@cache
def radio_inputs() -> RadioInputs:
    # Release and merge tools import the source filters alone. Only a PR
    # deciding whether to run radio tests needs the adjacent manifest.
    manifest = Path(__file__).with_name(Path(RADIO_MANIFEST).name)
    raw: object = json.loads(manifest.read_text(encoding="utf-8"))

    def entry(key: str, value: object) -> str:
        if not isinstance(value, str) or not value or len(value.splitlines()) != 1 or value != value.strip():
            raise ValueError(f"invalid {key} entry in {RADIO_MANIFEST}")
        return value

    def paths(key: str) -> tuple[str, ...]:
        entries = _field(raw, key)
        if not isinstance(entries, list) or not entries:
            raise ValueError(f"{RADIO_MANIFEST} needs a nonempty {key} list")
        return tuple(entry(key, path) for path in cast("list[object]", entries))

    web, programs = paths("web"), paths("programs")
    tests = web + programs
    for path in tests:
        if not re.fullmatch(r"addons/tests/test_radio_[\w-]+\.py", path) or RADIO_IN_OCAML.fullmatch(path):
            raise ValueError(f"invalid explicit radio test {path!r}")
    if len(frozenset(tests)) != len(tests):
        raise ValueError(f"duplicate radio test in {RADIO_MANIFEST}")
    built = _field(raw, "executables")
    if not isinstance(built, dict) or not built:
        raise ValueError(f"{RADIO_MANIFEST} needs the executables the program tests ask")
    executables = {entry("executables", name): entry("executables", target)
                   for name, target in cast("dict[object, object]", built).items()}
    return RadioInputs(web, programs, paths("inputs"), MappingProxyType(executables))


@cache
def _load_dune_deps() -> _DuneDepsModule:
    # `changes` runs this script under `python3 -I`, which omits the script's
    # directory from `sys.path`. Load the adjacent helper by path and register
    # it before exec so its dataclasses resolve their module namespace.
    helper = Path(__file__).with_name(Path(DUNE_DEPS_SCRIPT).name)
    if not helper.is_file():
        raise RuntimeError(f"dune dependency helper not found: {helper}")
    module_name = "_pr_source_changes_dune_deps"
    spec = importlib.util.spec_from_file_location(module_name, helper)
    if spec is None or spec.loader is None:
        raise RuntimeError(f"unable to load dune dependency helper from {helper}")
    module: ModuleType = importlib.util.module_from_spec(spec)
    sys.modules[module_name] = module
    spec.loader.exec_module(module)
    return cast(_DuneDepsModule, module)


@cache
def _radio_program_inputs_for_root(repo_root: Path) -> _ProgramInputs:
    return _load_dune_deps().program_inputs_from_repo(repo_root, radio_inputs().targets)


def radio_program_inputs(repo_root: Path | None = None) -> _ProgramInputs:
    root = Path(__file__).resolve().parents[2] if repo_root is None else repo_root.resolve()
    return _radio_program_inputs_for_root(root)


def is_radio_web_input(path: str) -> bool:
    """True for what the page, installer and command line tests read.

    They run in `changes`, where nothing compiles OCaml, so no OCaml source can
    change their result, and every other job waits for them. While the linked
    libraries of the radio programs selected them too, 47 of the 65 runs seen
    between 2026-12-28 and 2026-12-29T05:00Z changed nothing they read, and
    held the other jobs for a median of 132 s.
    """
    radio = radio_inputs()
    return (
        path == RADIO_MANIFEST
        or path.startswith((RADIO_PACKAGE, RADIO_PLAYER_TESTS))
        or path in radio.web
        or path in radio.inputs
        or path in CHECK_DEFINITIONS
    )


def _is_radio_file(path: str) -> bool:
    return (
        is_radio_web_input(path)
        or path == DUNE_DEPS_SCRIPT
        or path in radio_inputs().programs
        or RADIO_IN_OCAML.fullmatch(path) is not None
    )


def needs_radio_web_check(paths: Iterable[str]) -> bool:
    return any(is_radio_web_input(path) for path in paths)


def needs_radio_programs_check(
    paths: Iterable[str], linked: Callable[[], _ProgramInputs] = radio_program_inputs
) -> bool:
    """True for a file of the radio or of a library its OCaml programs link.

    `linked` reads the Dune files, and only when an OCaml path has to be asked.
    """
    changed = tuple(paths)
    if any(_is_radio_file(path) for path in changed):
        return True
    sources = [path for path in changed if path.startswith(_RADIO_PROGRAM_ROOTS)]
    return bool(sources) and any(map(linked().matches, sources))


def needs_alphatex_check(paths: Iterable[str]) -> bool:
    return any(
        path.startswith("tools/alphatex/")
        or path in (".github/workflows/alphatex-native.yml", "scripts/ci/alphatex_native_scope.py")
        for path in paths
    )


def needs_graphql_schema_check(paths: Iterable[str]) -> bool:
    """The Hive check sends `schema.graphql` and nothing else, so that file
    decides, and so does the CLI that sends it: a CLI bump runs the check
    once, so a renamed flag fails there and not on the next schema change.
    A change to the workflow or to this script does not run it: the check
    reads the operator's Hive target."""
    return any(path == GRAPHQL_SCHEMA or path.startswith(HIVE_CLI) for path in paths)


def _field(value: object, name: str) -> object:
    """`value[name]` when `value` is a JSON object that has it, else None."""
    if not isinstance(value, dict):
        return None
    for key, item in cast("dict[object, object]", value).items():
        if key == name:
            return item
    return None


def _count(value: object) -> int | None:
    """A JSON integer of at least 1. `True` is an int in Python; refuse it."""
    if isinstance(value, bool) or not isinstance(value, int) or value < 1:
        return None
    return value


def plan(raw_stack: str) -> Plan:
    """Read the payload's `stack` (JSON text; empty or `null` when absent)."""
    if raw_stack.strip() in ("", "null"):
        return Alone("the payload has no stack")
    try:
        stack: object = json.loads(raw_stack)
    except json.JSONDecodeError:
        return Alone("the payload stack is not JSON")
    number = _count(_field(stack, "number"))
    position = _count(_field(stack, "position"))
    size = _count(_field(stack, "size"))
    if number is None or position is None or size is None or position > size:
        return Alone("the payload stack has no usable number, position and size")
    if position < size:
        return Lower(number)
    base = _field(stack, "base")
    sha = _field(base, "sha")
    if not isinstance(sha, str) or _SHA.fullmatch(sha) is None:
        return Alone("the payload stack has no base.sha")
    ref = _field(base, "ref")
    return Top(number, sha, ref if isinstance(ref, str) else None, size)


def _git(git_dir: str, *args: str) -> str:
    done = subprocess.run(
        ["git", "-C", git_dir, *args], check=True, stdout=subprocess.PIPE
    )
    # Text mode would turn a carriage return in a Git path into a newline.
    return os.fsdecode(done.stdout)


def changed_paths(git_dir: str, old: str, new: str) -> tuple[str, ...]:
    """Paths that differ between two trees. --no-renames lists a moved file
    under both names and needs no file contents, which a blobless fetch does
    not have."""
    out = _git(git_dir, "diff", "--name-only", "--no-renames", "-z", old, new)
    return tuple(path for path in out.split("\0") if path)


def stack_base(git_dir: str, remote: str, merge: str, top: Top) -> str:
    """Identify the tree GitHub merged the bottom layer into.

    For a native stack on squash-only main, each layer adds a two-parent
    commit (previous result, layer head). The event's stack.base.sha can
    predate changes already present in that first parent. A simultaneous
    push can also leave the event's direct base.sha one revision behind
    the lower layer in this checkout. Neither SHA identifies the diff.
    """
    if top.base_ref != "main":
        _git(git_dir, "fetch", "-q", "--depth=1", "--filter=blob:none", remote, top.base_sha)
        return top.base_sha

    # Size still includes layers already squash-merged. It bounds the walk,
    # not the number of merge commits. Read one generation past that bound
    # so a shallow boundary cannot hide another layer.
    _git(git_dir, "fetch", "-q", "--no-tags", f"--depth={top.size + 2}", "--filter=blob:none", remote, merge)
    log = _git(git_dir, "rev-list", "--first-parent", "--parents", f"--max-count={top.size + 1}", merge)
    for depth, row in enumerate(log.splitlines()):
        commit, *parents = row.split()
        if depth > 0 and len(parents) == 1:
            if depth == 1 and os.environ["GITHUB_BASE_REF"] != top.base_ref:
                raise ValueError(f"stack #{top.stack}: direct feature base is missing its layer merge")
            return commit
        if len(parents) != 2 or depth == top.size:
            break
        if depth == 0 and parents[1] != os.environ["HEAD_SHA"]:
            raise ValueError(f"stack #{top.stack}: top merge does not contain the pull request head")
    raise ValueError(f"stack #{top.stack}: cannot find squash-only main within {top.size} layer merges")


@dataclass(frozen=True, slots=True)
class Scope:
    """What this pull request's checks answer for: the files that differ
    between `since` and the merge commit. A lower stack layer answers for
    nothing, so its `since` is None."""

    since: str | None
    paths: tuple[str, ...]
    reason: str


def first_parent(git_dir: str, merge: str) -> str:
    sha = _git(git_dir, "rev-parse", "--verify", f"{merge}^1^{{commit}}").strip()
    if _SHA.fullmatch(sha) is None:
        raise ValueError(f"{merge}^1 did not resolve to a commit sha: {sha!r}")
    return sha


def scope(git_dir: str, remote: str, merge: str, chosen: Plan) -> Scope:
    match chosen:
        case Alone(reason):
            since = first_parent(git_dir, merge)
            paths = changed_paths(git_dir, since, merge)
            return Scope(since, paths, f"{reason}; {len(paths)} files in this pull request")
        case Lower(stack):
            return Scope(None, (), f"stack #{stack}: the top pull request checks every layer")
        case Top():
            since = stack_base(git_dir, remote, merge, chosen)
            paths = changed_paths(git_dir, since, merge)
            return Scope(
                since, paths, f"top of stack #{chosen.stack}; {len(paths)} files since {since[:12]}"
            )
        case _:
            assert_never(chosen)


def needs_binary_free(paths: Iterable[str]) -> bool:
    return any(
        path in BINARY_FREE_FILES or path.startswith(BINARY_FREE_DIRS)
        or (path.startswith("test/") and path.endswith(".py"))
        for path in paths
    )


def proofs_since(found: Scope, refs: tuple[str | None, ...]) -> str | None:
    """The commit on main whose proofs an ordinary PR builds on, the target being the last ref.

    Without one the PR proves every suite: nothing vouches for the proofs of
    another branch, and a release answers for all of them. `verify.sh --since`
    compares the proofs and their extractions, so a change to how they are
    checked would leave it no suite to check.
    """
    if refs[-1] != "main" or any(not ref or ref.startswith("release/") for ref in refs):
        return None
    if any(is_rocq_input(path) and not path.startswith((ROCQ_PROOFS, "lib/")) for path in found.paths):
        return None
    return found.since


def needs_pr_rocq_check(found: Scope, git_dir: str, merge: str, refs: tuple[str | None, ...]) -> bool:
    """A release proves every suite. Only ordinary PRs can omit edits to existing proof documentation."""
    if found.since is None:
        return needs_rocq_check(found.paths)
    if any(ref is not None and ref.startswith("release/") for ref in refs):
        return True
    if not all(refs):
        return needs_rocq_check(found.paths)
    inputs = tuple(path for path in found.paths if is_rocq_input(path))
    if not inputs:
        return False
    if any(not path.startswith(ROCQ_PROOFS) or not path.endswith(".md") for path in inputs):
        return True
    # proof_inventory.files_below rejects symlinks even for files the prover
    # never opens. Both trees must have ordinary documents at the same paths.
    # ls-tree needs no blobs, and a literal path cannot select other files.
    for tree in (found.since, merge):
        modes = _git(git_dir, "--literal-pathspecs", "ls-tree", "--format=%(objectmode)",
                     tree, "--", *inputs).splitlines()
        if len(modes) != len(inputs) or any(mode != "100644" for mode in modes):
            return True
    return False


@dataclass(frozen=True, slots=True)
class Checks:
    src: bool
    rocq: bool
    radio_web: bool
    radio_programs: bool
    alphatex: bool
    design_engine: bool
    graphql_schema: bool
    binary_free: bool
    dashboard_since: str | None
    suite_since: str | None
    rocq_since: str | None


def checks(found: Scope, *, rocq: bool, rocq_since: str | None, radio_programs: bool) -> Checks:
    paths = found.paths
    return Checks(
        src=needs_type_check(paths),
        rocq=rocq,
        radio_web=needs_radio_web_check(paths),
        radio_programs=radio_programs,
        alphatex=needs_alphatex_check(paths),
        design_engine=needs_design_engine_check(paths),
        graphql_schema=needs_graphql_schema_check(paths),
        binary_free=needs_binary_free(paths),
        dashboard_since=found.since if needs_dashboard_check(paths) else None,
        # Dune rules can name inputs with any extension, including removed files.
        suite_since=found.since if paths else None,
        rocq_since=rocq_since if rocq else None,
    )


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--git-dir", required=True, help="repository holding the merge commit")
    parser.add_argument("--remote", required=True, help="remote to fetch the stack base from")
    parser.add_argument("--merge", required=True, help="the pull request's merge commit")
    parser.add_argument("--paths-out", type=Path, required=True, help="write NUL-delimited Git paths")
    args = parser.parse_args()
    git_dir: str = args.git_dir
    remote: str = args.remote
    merge: str = args.merge
    paths_out: Path = args.paths_out
    if _SHA.fullmatch(merge) is None:
        parser.error("--merge must be a full commit sha")
    chosen = plan(os.environ.get("STACK_JSON", ""))
    found = scope(git_dir, remote, merge, chosen)
    with paths_out.open("wb") as output:
        for path in found.paths:
            output.write(os.fsencode(path) + b"\0")
    print(found.reason, file=sys.stderr)
    # GITHUB_BASE_REF at the top names the layer below it. The whole stack
    # may target a release even when both feature branches have ordinary names.
    refs: tuple[str | None, ...] = (os.environ.get("GITHUB_HEAD_REF"), os.environ.get("GITHUB_BASE_REF"))
    if isinstance(chosen, Top):
        refs = (*refs, chosen.base_ref)
    rocq = needs_pr_rocq_check(found, git_dir, merge, refs)
    radio_programs = needs_radio_programs_check(
        found.paths,
        lambda: _load_dune_deps().program_inputs_from_git(git_dir, merge, radio_inputs().targets),
    )
    needed = checks(found, rocq=rocq, rocq_since=proofs_since(found, refs), radio_programs=radio_programs)
    print(json.dumps(asdict(needed)))
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
