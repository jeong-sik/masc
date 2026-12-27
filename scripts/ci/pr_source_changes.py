#!/usr/bin/env python3
# pyright: strict
"""Decide which checks a pull request needs.

The `changes` job of .github/workflows/pr-type-check.yml runs this against a
blobless fetch of the pull request's merge commit. One diff supplies all
checks. The JSON result contains flags and the dashboard and suite bases.
The selector reads the same changed paths from a NUL-delimited file.

The answer goes to stdout and the reason to stderr. Any git failure exits
non-zero, so the job goes red instead of skipping a check.

A native stack is checked once, at its top pull request:

  no stack in the payload   the files this pull request changes decide
  position < size           false; the top pull request checks the stack
  position == size          the files the whole stack changes decide
  stack of an unknown shape as if there were no stack

Only "position < size" checks less than a pull request on its own would.
"""

from __future__ import annotations

import argparse
import json
import os
import re
import subprocess
import sys
from dataclasses import asdict, dataclass
from pathlib import Path
from typing import Iterable, assert_never, cast

_SHA = re.compile(r"[0-9a-f]{40}")
# The directories whose files no build rule reads. Everything outside them is
# a source: `dune build @check` runs each rule a compiled module depends on,
# and a rule names its inputs by path, in any directory and with any
# extension (lib/exec/parser/bash_subset.mly, config/tools/*.toml,
# scripts/embed-setup.py, masc.opam.locked). A list of source extensions
# missed those and skipped the check (#51595), so the list is of what is
# known not to be read.
NOT_BUILD_INPUTS = ("changelog.d/", "dashboard/", "docs/", "proofs/")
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
# The dashboard check type-checks and tests what sits under this directory,
# and validates Relay queries against the root GraphQL schema.
DASHBOARD = "dashboard/"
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
CHECK_DEFINITIONS = (".github/workflows/pr-type-check.yml", "scripts/ci/pr_source_changes.py")
# The binary-free workflow exercises installer and CI scripts, radio fixtures,
# proof tooling, the sandbox compiler pin and generated TUI GraphQL queries.
# Its OCaml inputs are the generated queries, not every module in the tree.
BINARY_FREE_DIRS = (
    "scripts/", "test/fixtures/", "config/", "addons/", ROCQ_PROOFS,
    "sandbox-images/ocaml/", "lib/masc_tui/protocol/",
)
BINARY_FREE_FILES = (*CHECK_DEFINITIONS, ".github/workflows/pr-python-bin-free.yml", "masc.opam", "dune-project")
# addons/tests/test_radio_web.py imports the radio package and the shared
# protocol module, loads the installer and the operator CLI from scripts/, and
# runs the receiver's Node tests beside it (radio_player/,
# radio_report.test.cjs, radio_nacre.test.cjs, radio_replay.test.cjs).
# test_radio_receiver_version.py checks the version
# report a public receiver sends and the page a receiver follows. The Python
# packages they install come from addons/tests/radio_ci_requirements.txt. No
# other workflow runs them (#60629), so a change to any of these, or to the
# workflow or this script, runs them in `changes`.
# test_radio_recording_decider.py and test_radio_canonical_recordings.py ask
# masc-radio-recording. Each test_radio_*_in_ocaml.py asks masc-addon-worker how
# it reads a station's settings or radio-store-driver how it keeps a station's
# records. `type-check` builds all three, so the sources that answer count too.
RADIO_PACKAGE = "addons/radio/"
RADIO_PLAYER_TESTS = "addons/tests/radio_player/"
RADIO_TESTS = ("addons/tests/test_radio_web.py", "addons/tests/test_radio_receiver_version.py",
               "addons/tests/test_radio_song_notes.py", "addons/tests/test_radio_song_cards.py",
               "addons/tests/test_radio_show_songs.py",
               "addons/tests/test_radio_recording_decider.py", "addons/tests/test_radio_canonical_recordings.py")
RADIO_IN_OCAML = re.compile(r"addons/tests/test_radio_\w+_in_ocaml\.py")
RADIO_PROGRAMS = ("lib/radio_", "bin/masc_radio_recording.ml", "lib/iana_zone/", "lib/addon_database/",
                  "lib/addon_records/", "lib/otoml_strings/", "lib/sqlite_file/", "lib/result_list/",
                  "bin/masc_addon_worker.ml")
RADIO_TEST_FIXTURES = (
    "addons/tests/radio_page.py",
    "addons/tests/radio_report.test.cjs",
    "addons/tests/radio_nacre.test.cjs",
    "addons/tests/radio_replay.test.cjs",
    "addons/tests/radio_notes.test.cjs",
    "addons/tests/radio_ci_requirements.txt",
)
RADIO_READ = ("addons/protocol.py", "addons/tests/radio_fixture.py",
              "addons/tests/radio_script_desk_case.py", "addons/tests/stdio_fixture.py",
              "addons/tests/test_radio_reserve.py",
              "scripts/install-radio.py", "scripts/lib/stable_executable.py", "scripts/radio-ctl.py",
              "scripts/ci/run_tests_without_skips.py")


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


type Plan = Alone | Lower | Top


def is_source(path: str) -> bool:
    """True when a change to `path` can change what `dune build @check` reads.

    The root `dune` file builds every tracked directory (#48323), so a path is
    a source unless it sits in a directory no build rule reads or is a file
    no rule reads. The workflow, this script and the reusable actions are
    sources by the same rule, so a change to any of them starts the job that
    runs them.
    """
    return not path.startswith(NOT_BUILD_INPUTS) and path not in NOT_BUILD_INPUT_FILES


def needs_type_check(paths: Iterable[str]) -> bool:
    return any(is_source(path) for path in paths)


def needs_dashboard_check(paths: Iterable[str]) -> bool:
    return any(path.startswith(DASHBOARD) or path == GRAPHQL_SCHEMA for path in paths)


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


def is_radio_web_input(path: str) -> bool:
    return (
        path.startswith(RADIO_PACKAGE)
        or path.startswith(RADIO_PLAYER_TESTS)
        or path.startswith(RADIO_PROGRAMS)
        or path in RADIO_TESTS
        or RADIO_IN_OCAML.fullmatch(path) is not None
        or path in RADIO_TEST_FIXTURES
        or path in RADIO_READ
        or path in CHECK_DEFINITIONS
    )


def needs_radio_web_check(paths: Iterable[str]) -> bool:
    return any(is_radio_web_input(path) for path in paths)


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
    return Top(number, sha, ref if isinstance(ref, str) else None)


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


def fetch_commit(git_dir: str, remote: str, sha: str) -> None:
    _git(git_dir, "fetch", "-q", "--depth=1", "--filter=blob:none", remote, sha)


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
        case Top(stack, base_sha):
            fetch_commit(git_dir, remote, base_sha)
            paths = changed_paths(git_dir, base_sha, merge)
            return Scope(
                base_sha, paths, f"top of stack #{stack}; {len(paths)} files since {base_sha[:12]}"
            )
        case _:
            assert_never(chosen)


def needs_binary_free(paths: Iterable[str]) -> bool:
    return any(
        path in BINARY_FREE_FILES or path.startswith(BINARY_FREE_DIRS)
        or (path.startswith("test/") and path.endswith(".py"))
        for path in paths
    )


def needs_pr_rocq_check(found: Scope, git_dir: str, merge: str, refs: tuple[str | None, ...]) -> bool:
    """Only ordinary PRs can omit edits to existing proof documentation."""
    if found.since is None or any(not ref or ref.startswith("release/") for ref in refs):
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
    graphql_schema: bool
    binary_free: bool
    dashboard_since: str | None
    suite_since: str | None


def checks(found: Scope, *, rocq: bool) -> Checks:
    paths = found.paths
    return Checks(
        src=needs_type_check(paths),
        rocq=rocq,
        radio_web=needs_radio_web_check(paths),
        graphql_schema=needs_graphql_schema_check(paths),
        binary_free=needs_binary_free(paths),
        dashboard_since=found.since if needs_dashboard_check(paths) else None,
        # Dune rules can name inputs with any extension, including removed files.
        suite_since=found.since if paths else None,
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
    print(json.dumps(asdict(checks(found, rocq=rocq))))
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
