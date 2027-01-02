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
import json
import os
import re
import subprocess
import sys
from collections.abc import Iterable, Mapping
from dataclasses import asdict, dataclass
from functools import cache
from pathlib import Path
from types import MappingProxyType
from typing import assert_never, cast

_SHA = re.compile(r"[0-9a-f]{40}")
# Default to compiling. `dune build @check` runs each rule a module depends on,
# and a rule names its inputs by path, in any directory and with any
# extension (lib/exec/parser/bash_subset.mly, config/tools/*.toml,
# scripts/embed-setup.py, masc.opam.locked). A list of source extensions
# missed those and skipped the check (#51595), so the list is of what is
# known not to be read.
#
# Some rules do take files of these folders by pattern, and use nothing but
# their bytes: lib/server/dune hashes the music programs, ocaml-crunch writes
# the files of an add-on or a Skill as escaped strings, and
# lib/embedded_config/dune zips the Firecracker worker. No contents of such a
# file can stop the build. The hash also stops when one of its patterns matches
# nothing, and the zip when a worker module is gone; the tests of
# tools/alphatex and scripts/tests/test_firecracker_compute.py take them on
# every change there. Of the 461 type-checks that passed from 2026-12-28 to
# 2026-12-30, 57 had nothing else to compile and took a median of 407 s. Of the
# 62 that failed, none did.
NOT_BUILD_INPUTS = (
    ".agents/", ".github/", "addons/", "changelog.d/", "dashboard/", "docs/", "knowledge/",
    "proofs/", "scripts/", "skills/", "tools/alphatex/", "tools/browser/", "tools/design/",
    "tools/firecracker/", "tools/mac-apps/",
)
# What the `type-check` job itself runs. No rule reads these, and only a run of
# the job shows that a change to them works.
TYPE_CHECK_STEPS = (
    ".github/workflows/pr-type-check.yml", ".github/actions/", "scripts/ci/", "scripts/opam-",
)
# The files in those folders that a rule names one by one. The build stops
# without them, and it runs or parses some (site-routes.toml, embed-setup.py,
# diagram-fence-tags.json). The merge worker has no Dune
# checkout, so they are listed; `type-check` compares the list with the Dune
# files before it compiles.
NAMED_BUILD_INPUTS = frozenset({
    "addons/camera/lane.toml",
    "addons/candle-appraiser/lane.toml",
    "addons/design-studio/guide.md",
    "addons/design-studio/lane.toml",
    "addons/dos-machine/lane.host.toml",
    "addons/mac-apps/lane.toml",
    "addons/madeof/lane.toml",
    "addons/madeof/preset.json",
    "addons/msx-machine/lane.host.toml",
    "addons/music-studio/lane.toml",
    "addons/operator-quiz/lane.toml",
    "addons/radio/catalogue-search.toml",
    "addons/radio/clock-material.toml",
    "addons/radio/media-assets.sql",
    "addons/radio/playlist.sql",
    "addons/radio/playout-tail.sql",
    "addons/radio/public-search.toml",
    "addons/radio/queue-order.sql",
    "addons/radio/queue-songs.sql",
    "addons/radio/recording-approval.sql",
    "addons/radio/site-routes.toml",
    "addons/radio/stage-cues.sql",
    "addons/radio/station-constraints.sql",
    "addons/radio/station-schema.sql",
    "addons/radio/news-sources.toml",
    "addons/radio/traffic-bulletin.toml",
    "addons/radio/weather-bulletin.toml",
    "addons/radio/weather-points.toml",
    "addons/signal-triggers/lane.toml",
    "addons/theme-studio/bases.json",
    "addons/theme-studio/lane.toml",
    "addons/theme-studio/prompts/palette.md",
    "addons/theme-studio/schemas/palette.json",
    "addons/trpg-table/lane.toml",
    "addons/trpg-table/schemas/declare.json",
    "addons/trpg-table/schemas/narrate.json",
    "addons/trpg-table/schemas/next.json",
    "addons/trpg-table/screen/themes.json",
    "addons/vst-phrase/lane.toml",
    "addons/webhook/lane.toml",
    "dashboard/src/lib/artifact-foundation/components.css",
    "dashboard/src/lib/artifact-foundation/elements.css",
    "dashboard/src/lib/artifact-foundation/fonts.css",
    "dashboard/src/lib/artifact-foundation/kinds.css",
    "dashboard/src/lib/artifact-foundation/tokens.json",
    "dashboard/src/lib/artifact-masc-charts.ts",
    "dashboard/src/lib/diagram-fence-tags.json",
    "dashboard/src/lib/play-room-receipt.mjs",
    "dashboard/src/lib/sse-wire.mjs",
    "scripts/account-login-transport.py",
    "scripts/check-runtime-deployment-preflight.sh",
    "scripts/diagram-fence-tags-ml.py",
    "scripts/embed-setup.py",
    "scripts/firecracker/build-rootfs.sh",
    "scripts/firecracker/masc-init",
    "scripts/firecracker/package-workspace.py",
    "scripts/firecracker/workspace-host.py",
    "scripts/firecracker/workspace-image.py",
    "scripts/firecracker/workspace-linux.py",
    "scripts/firecracker/workspace-usage.py",
    "scripts/firecracker/workspace_monitor.py",
    "scripts/gen-sandbox-opam-lock-sha256-ml.sh",
    "scripts/gen_tui_graphql_query.py",
    "scripts/install-alphatex.sh",
    "scripts/install-runtime-setup.py",
    "scripts/lib/radio-source-id.sh",
    "tools/alphatex/alphatab-studio.patch",
    "tools/alphatex/native/ICU-LICENSE.txt",
    "tools/alphatex/native/Info.plist",
    "tools/alphatex/native/alsa/alsa.h",
    "tools/alphatex/native/alsa/module.modulemap",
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
# starts reading the file has to take it off this list, and `type-check` finds
# a file here that a Dune file names.
NOT_BUILD_INPUT_FILES = ("CHANGELOG.md", "README.ko.md", "README.md", "pyrightconfig.json")
# A change to the shared action should exercise it on the PR checkout too. The
# rest are the files dashboard tests read outside dashboard/. #65694 changed a
# patch template and broke two of those tests on main. The action finds the
# tests, and fails when they read a file that is not here.
# The dashboard's lock file holds the hash of alphatab-studio.patch, and
# `pnpm install` stops when the two differ.
DASHBOARD_DIRS = (
    "dashboard/", ".github/actions/check-dashboard/", "addons/theme-studio/",
    "config/identity/", "config/patch-templates/", "docs/examples/patches/",
)
DASHBOARD_FILES = (
    "apps/fixtures/keeper_chat/agui_frames.json", "lib/build_commit/probe-commit.sh",
    "lib/sse_event/sse_event.atd", "scripts/harness_dashboard_tool_series_e2e.sh",
    "test/fixtures/attachment-mime-names.json", "test/fixtures/connector-input-formats.json",
    "test/fixtures/dashboard-links.json", "test/fixtures/operator_quiz/grading/observation.json",
    "test/fixtures/patchbay-walks-written.toml", "test/fixtures/secret-display.json",
    "tools/alphatex/alphatab-studio.patch", "tools/design/src/carry/tar.ts", "tools/design/src/frames.ts",
    "tools/music-rules/music-rules.mjs",
)
DESIGN_ENGINE_DIRS = (
    "tools/design/",
    "addons/design-studio/",
    ".github/actions/check-design-engine/",
)
DESIGN_ENGINE_FILES = ("scripts/build-design-studio.sh",)
GRAPHQL_SCHEMA = "schema.graphql"
# The Swift and ALSA programs, what compiles them and the helpers their probes
# share. The probes also import modules from the package root. In 87 runs over
# 38 hours whose pull request changed no native program, no probe failed,
# so main tries those modules once a day (main-scheduled-checks.yml).
ALPHATEX_NATIVE_DIRS = (
    "tools/alphatex/native/", "tools/alphatex/native-", "tools/alphatex/test/helpers/",
)
ALPHATEX_NATIVE_FILES = (".github/workflows/alphatex-native.yml", "scripts/build-alphatex-linux.sh")
# Both sides of a Firecracker guest: the launcher and its image, the server
# modules that start it and speak to it, and the shim and proxy inside. No
# compiler compares the names and arguments they pass one another.
FIRECRACKER_PREFIXES = (
    "tools/firecracker/", "scripts/firecracker/", "scripts/tests/test_firecracker", "test/firecracker/",
    "lib/exec_shim", "lib/exec_ssh_protocol/", "bin/masc_exec_shim", "lib/egress_proxy",
    "lib/keeper/keeper_egress_lane", "lib/keeper/keeper_firecracker_", "lib/keeper/keeper_guest_socket",
    "lib/keeper/keeper_microvm_", "lib/keeper/keeper_sandbox_microvm", "lib/keeper/keeper_sandbox_remote",
    "lib/keeper/keeper_turn_sandbox_runtime", "lib/server/server_workspace_pool",
    "lib/server/server_workspace_requests", "lib/server/server_workspace_terminal",
    "lib/runtime/exec_ssh_endpoint", ".github/workflows/firecracker.yml",
)
# The Rocq verifier reads the proof sources and its own scripts under proofs/,
# the committed extractions under lib/ (every base in proofs/suites.tsv ends
# in `_laws`) and its tests. The workflow that defines the job and this script
# decide when it runs, so a change to either runs the job once, with the
# verifier's tests and the suites the pull request can affect.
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
    "sandbox-images/ocaml/", "lib/masc_tui/protocol/", "tools/firecracker/",
    ".github/actions/check-dashboard/",
)
BINARY_FREE_FILES = (*CHECK_DEFINITIONS, ".github/workflows/pr-python-bin-free.yml", "masc.opam", "dune-project")
# Radio test registrations belong to the radio jobs. Changing the manifest
# exercises them without changing the shared proof selector.
RADIO_MANIFEST = "scripts/ci/radio-pr.json"
RADIO_PACKAGE = "addons/radio/"
RADIO_PLAYER_TESTS = "addons/tests/radio_player/"
RADIO_IN_OCAML = re.compile(r"addons/tests/test_radio_[^/]*_in_ocaml\.py")
RADIO_OCAML = ("lib/radio_", "bin/masc_radio_")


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
    """True when a change to `path` can change the result of the `type-check` job."""
    name = path.rpartition("/")[2]
    if path in NAMED_BUILD_INPUTS or name in DUNE_FILES or path.startswith(TYPE_CHECK_STEPS):
        return True
    return not path.startswith(NOT_BUILD_INPUTS) and path not in NOT_BUILD_INPUT_FILES


def needs_type_check(paths: Iterable[str]) -> bool:
    return any(is_source(path) for path in paths)


def needs_dashboard_check(paths: Iterable[str]) -> bool:
    return any(
        path.startswith(DASHBOARD_DIRS) or path in DASHBOARD_FILES or path == GRAPHQL_SCHEMA
        for path in paths
    )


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
    """`executables` maps the name a test asks for to what Dune builds, for `run_radio_tests.py`."""

    web: tuple[str, ...]
    programs: tuple[str, ...]
    web_inputs: tuple[str, ...]
    inputs: tuple[str, ...]
    executables: Mapping[str, str]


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
    return RadioInputs(web, programs, paths("web_inputs"), paths("inputs"), MappingProxyType(executables))


def is_radio_shared_input(path: str) -> bool:
    """Inputs to both groups, including the add-on and its installer."""
    radio = radio_inputs()
    return (
        path == RADIO_MANIFEST
        or path.startswith((RADIO_PACKAGE, RADIO_PLAYER_TESTS))
        or path in radio.web
        or path in radio.inputs
    )


def is_radio_web_input(path: str) -> bool:
    # The Studio tests execute these Python scripts directly. A change
    # to one does not require building the OCaml radio programs.
    return is_radio_shared_input(path) or path in radio_inputs().web_inputs


def is_radio_program_input(path: str) -> bool:
    """True for a file of the radio, its OCaml included.

    A library its OCaml links from the rest of the tree does not count. Those
    libraries selected the program tests for 92 of the 743 changes merged from
    2026-12-27T10:42Z to 2026-12-29T13:00Z, and none of the 92 failed one.
    """
    return (
        is_radio_shared_input(path)
        or path.startswith(RADIO_OCAML)
        or path in radio_inputs().programs
        or RADIO_IN_OCAML.fullmatch(path) is not None
    )


def needs_radio_web_check(paths: Iterable[str]) -> bool:
    return any(is_radio_web_input(path) for path in paths)


def needs_radio_programs_check(paths: Iterable[str]) -> bool:
    return any(is_radio_program_input(path) for path in paths)


def needs_alphatex_native_check(paths: Iterable[str]) -> bool:
    return any(path.startswith(ALPHATEX_NATIVE_DIRS) or path in ALPHATEX_NATIVE_FILES for path in paths)


def needs_alphatex_check(paths: Iterable[str]) -> bool:
    return any(path.startswith("tools/alphatex/") or path in ALPHATEX_NATIVE_FILES for path in paths)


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


def needs_firecracker_check(paths: Iterable[str]) -> bool:
    return any(path.startswith(FIRECRACKER_PREFIXES) for path in paths)


def needs_binary_free(paths: Iterable[str]) -> bool:
    return any(
        path in BINARY_FREE_FILES or path.startswith(BINARY_FREE_DIRS)
        or (path.startswith("test/") and path.endswith(".py"))
        for path in paths
    )


def of_a_release(refs: tuple[str | None, ...]) -> bool:
    return any(ref is not None and ref.startswith("release/") for ref in refs)


def proofs_since(found: Scope, refs: tuple[str | None, ...]) -> str | None:
    """The commit on main whose proofs an ordinary PR builds on, the target being the last ref.

    Without one the PR proves every suite: nothing vouches for the proofs of
    another branch, and a release answers for all of them.
    """
    if refs[-1] != "main" or any(not ref or ref.startswith("release/") for ref in refs):
        return None
    return found.since


def needs_pr_rocq_check(found: Scope, git_dir: str, merge: str, refs: tuple[str | None, ...]) -> bool:
    """A release proves every suite. Only ordinary PRs can omit edits to existing proof documentation."""
    if found.since is None:
        return needs_rocq_check(found.paths)
    if of_a_release(refs):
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
    alphatex_native: bool
    design_engine: bool
    firecracker: bool
    binary_free: bool
    dashboard_since: str | None
    suite_since: str | None
    rocq_since: str | None


def checks(found: Scope, *, rocq: bool, rocq_since: str | None, release: bool) -> Checks:
    paths = found.paths
    alphatex = needs_alphatex_check(paths)
    return Checks(
        src=needs_type_check(paths),
        rocq=rocq,
        radio_web=needs_radio_web_check(paths),
        radio_programs=needs_radio_programs_check(paths),
        alphatex=alphatex,
        # The daily run on main says nothing about a release branch.
        alphatex_native=alphatex and (release or needs_alphatex_native_check(paths)),
        design_engine=needs_design_engine_check(paths),
        firecracker=needs_firecracker_check(paths),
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
    needed = checks(found, rocq=rocq, rocq_since=proofs_since(found, refs), release=of_a_release(refs))
    print(json.dumps(asdict(needed)))
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
