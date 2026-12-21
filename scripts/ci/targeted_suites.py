#!/usr/bin/env python3
# pyright: strict
"""Enumerate and verify Dune test suites for scripts/ci-run-targeted-tests.sh.

Parses Dune S-expressions directly (following `(include ...)` directives,
independent of `alias_prebuild_deps.py` so stubbing the prebuild reader never
affects suite discovery or resolution) so `TARGET_SUITES` resolution and the
pull-request suite selection (`pr_targeted_suites.py`) agree with Dune's actual
declarations:
  - Only `(test (name X))` and `(tests (names ...))` stanzas are enumerated for
    OCaml suites — helper `.ml` modules (like `test_operator_control_support.ml`
    or `test_exact_output_catalog_precedence_fixture.ml`) are never emitted.
  - Subdirectory paths are preserved (`test/<dir>/<name>`,
    `packages/agent_core/test/<name>`, `lib/exec/test/<name>`,
    `tools/rtev_trace/<name>`) instead of stripping `<dir>/` or emitting bare
    directory names.
  - Only `runtest-<name>` rules referenced by `(alias (name runtest) (deps ...))`
    bundles in `test/dune` (and its includes) are enumerated, excluding
    unbundled opt-in/benchmark rules and non-suite helper `.py` files.
  - `(enabled_if ...)` predicates using `%{system}` are evaluated against the
    given platform so a disabled target (e.g. a macOS-only or Linux-only test)
    is never selected.

`needs` reads what the test workflow must prepare before the requested suites
run (see `Need`).
"""

from __future__ import annotations

import argparse
import enum
import os
import pathlib
import re
import sys
from collections.abc import Iterator
from types import MappingProxyType
from typing import TypeAlias

Sexp: TypeAlias = "str | list[Sexp]"

_SEARCH_ROOTS = ("test", "lib", "packages", "tools")
_SKIP_DIR_NAMES = frozenset(
    {
        ".git",
        ".worktrees",
        "worktrees",
        "_build",
        "vendor",
        "artifacts",
        "logs",
        "refute_tmp",
        "node_modules",
    }
)
_VAR_RE = re.compile(r"%\{")
_TARGET_VAR_RE = re.compile(r"%\{(?:exe|dep):([^}]+)\}")
_ROOT_VARS = ("%{project_root}/", "%{workspace_root}/")


class Need(enum.Enum):
    """What the test workflow prepares on the runner before a suite runs.

    The value is the step output name `.github/workflows/test.yml` reads.
    """

    SANDBOX_IMAGE = "sandbox_image"
    MEDIA_TOOLS = "media_tools"
    PRESENTATION_INPUTS = "presentation_inputs"
    PNPM = "pnpm"
    CODEX_CLI = "codex_cli"


# A suite declares a need in its Dune stanza as a dependency on the variable
# the workflow exports once that need is prepared: `(deps (env_var NAME))`.
# Dune then reruns the suite when the preparation changes. The table is
# closed: a stanza that declares a `MASC_TEST_` variable it does not name is
# an error, so a new need cannot reach a run that never prepares it.
_TEST_ENV_PREFIX = "MASC_TEST_"
_NEED_BY_ENV_VAR = MappingProxyType(
    {
        "MASC_TEST_MEDIA_TOOLS": Need.MEDIA_TOOLS,
        "MASC_TEST_PRESENTATION_INPUTS": Need.PRESENTATION_INPUTS,
        "MASC_TEST_PNPM": Need.PNPM,
        "MASC_TEST_CODEX_CLI": Need.CODEX_CLI,
    }
)
# Sandbox suites reach the Keeper image through Masc_test_deps and carry no
# stanza declaration; their source names the helper or the guard variable.
_SANDBOX_SOURCE_MARKERS = ("live_sandbox_image_tag", "MASC_TEST_ALLOW_REAL_DOCKER")
# The test workflow runs on ubuntu-24.04; `(enabled_if ...)` is read for it.
_RUNNER_SYSTEM = "linux"


class StanzaError(Exception):
    pass


class _Delimiter:
    __slots__ = ("kind",)

    def __init__(self, kind: str) -> None:
        self.kind = kind


_LPAREN = _Delimiter("(")
_RPAREN = _Delimiter(")")
_Token: TypeAlias = "str | _Delimiter"


def _tokenize(text: str) -> list[_Token]:
    """Tokenize Dune S-expressions, skipping `;` comments and handling quoted strings.

    Structural parentheses are emitted as distinct `_LPAREN`/`_RPAREN` sentinel
    tokens so literal quoted `"("` or `")"` strings never corrupt the AST.
    """
    tokens: list[_Token] = []
    i, n = 0, len(text)
    while i < n:
        c = text[i]
        if c == ";":
            while i < n and text[i] != "\n":
                i += 1
        elif c == "(":
            tokens.append(_LPAREN)
            i += 1
        elif c == ")":
            tokens.append(_RPAREN)
            i += 1
        elif c.isspace():
            i += 1
        elif c == '"':
            i += 1
            start = i
            while i < n and text[i] != '"':
                if text[i] == "\\":
                    i += 1
                i += 1
            if i >= n:
                raise StanzaError("unterminated string in stanza")
            tokens.append(text[start:i])
            i += 1
        else:
            start = i
            while i < n and not text[i].isspace() and text[i] not in '();"':
                i += 1
            tokens.append(text[start:i])
    return tokens


def _parse(tokens: list[_Token]) -> list[Sexp]:
    pos = 0

    def walk(depth: int) -> list[Sexp]:
        nonlocal pos
        out: list[Sexp] = []
        while pos < len(tokens):
            tok = tokens[pos]
            pos += 1
            if tok is _LPAREN:
                out.append(walk(depth + 1))
            elif tok is _RPAREN:
                if depth == 0:
                    raise StanzaError("unexpected ')' in stanza")
                return out
            elif isinstance(tok, str):
                out.append(tok)
        if depth > 0:
            raise StanzaError("unclosed '(' in stanza")
        return out

    return walk(0)


def fields(form: list[Sexp], head: str) -> list[list[Sexp]]:
    return [
        field
        for field in form[1:]
        if isinstance(field, list) and field and field[0] == head
    ]


def atoms(form: list[Sexp]) -> list[str]:
    return [item for item in form[1:] if isinstance(item, str)]


def included_forms(path: str, ancestors: tuple[str, ...] = ()) -> Iterator[list[Sexp]]:
    """Yield every top-level list form of `path` and each file it literally includes."""
    real = os.path.realpath(path)
    if real in ancestors:
        raise StanzaError("include cycle: " + " -> ".join((*ancestors, real)))
    try:
        with open(real, encoding="utf-8") as handle:
            text = handle.read()
    except OSError as exc:
        raise StanzaError(f"cannot read {real}: {exc}") from exc
    forms = [form for form in _parse(_tokenize(text)) if isinstance(form, list) and form]
    yield from forms
    for form in forms:
        if form[0] != "include":
            continue
        target = form[1] if len(form) == 2 else None
        if not isinstance(target, str) or _VAR_RE.search(target):
            raise StanzaError(f"unsupported include in {real}: {form}")
        yield from included_forms(
            os.path.join(os.path.dirname(real), target), (*ancestors, real)
        )


def literal_target(path: str, suite_dir: str) -> str | None:
    """PATH as the stanza directory sees it, or None when only Dune can name it.

    A root variable becomes the way back from SUITE_DIR to the checkout root,
    because the caller prefixes every target with SUITE_DIR. Any other variable
    stays with Dune: guessing it would hand `dune build` a literal '%{...}',
    which fails the preparation build of every suite in the dispatch.
    """
    if not _VAR_RE.search(path):
        return path
    for var in _ROOT_VARS:
        rest = path[len(var):]
        if path.startswith(var) and not _VAR_RE.search(rest):
            return os.path.join(
                os.path.relpath(".", suite_dir), rest
            )
    return None


def variable_targets(form: Sexp) -> list[str]:
    """Paths named by %{exe:PATH} or %{dep:PATH} anywhere in a form."""
    if isinstance(form, str):
        return _TARGET_VAR_RE.findall(form)
    return [path for item in form for path in variable_targets(item)]


def stanza_targets(form: list[Sexp], suite_dir: str) -> list[str]:
    targets: list[str] = []
    for deps in fields(form, "deps"):
        for item in atoms(deps):
            target = literal_target(item, suite_dir)
            if target is not None:
                targets.append(target)
    for path in variable_targets(form):
        target = literal_target(path, suite_dir)
        if target is not None:
            targets.append(target)
    return list(dict.fromkeys(targets))


def _expand_dune_atom(atom: str, *, system: str) -> str | None:
    expanded = atom.replace("%{system}", system)
    if "%{" in expanded:
        return None
    return expanded


def _eval_enabled_if(expr: Sexp, *, system: str) -> bool | None:
    if isinstance(expr, str):
        val = _expand_dune_atom(expr, system=system)
        if val == "true":
            return True
        if val == "false":
            return False
        return None
    if not expr or not isinstance(expr[0], str):
        return None
    op = expr[0]
    if (
        op in ("=", "<>")
        and len(expr) == 3
        and isinstance(expr[1], str)
        and isinstance(expr[2], str)
    ):
        lhs = _expand_dune_atom(expr[1], system=system)
        rhs = _expand_dune_atom(expr[2], system=system)
        if lhs is None or rhs is None:
            return None
        return (lhs == rhs) if op == "=" else (lhs != rhs)
    if op == "not" and len(expr) == 2:
        inner = _eval_enabled_if(expr[1], system=system)
        return None if inner is None else (not inner)
    if op == "and":
        saw_unknown = False
        for item in expr[1:]:
            res = _eval_enabled_if(item, system=system)
            if res is False:
                return False
            if res is None:
                saw_unknown = True
        return None if saw_unknown else True
    if op == "or":
        saw_unknown = False
        for item in expr[1:]:
            res = _eval_enabled_if(item, system=system)
            if res is True:
                return True
            if res is None:
                saw_unknown = True
        return None if saw_unknown else False
    return None


def stanza_enabled(form: list[Sexp], *, system: str) -> bool:
    """Evaluate `(enabled_if ...)` fields on a stanza; unknown predicates stay enabled."""
    for ef in fields(form, "enabled_if"):
        if len(ef) != 2:
            continue
        verdict = _eval_enabled_if(ef[1], system=system)
        if verdict is False:
            return False
    return True


def _skip_dir(dirname: str) -> bool:
    return (
        dirname in _SKIP_DIR_NAMES
        or dirname.startswith(".")
        or dirname.startswith("_build")
    )


def discover_dune_dirs(repo_root: pathlib.Path) -> list[str]:
    """Return sorted POSIX-relative directories containing a `dune` file."""
    dirs: list[str] = []
    for top in _SEARCH_ROOTS:
        top_path = repo_root / top
        if not top_path.is_dir():
            continue
        for current, dirnames, filenames in os.walk(top_path):
            dirnames[:] = sorted(d for d in dirnames if not _skip_dir(d))
            if "dune" in filenames:
                rel = pathlib.Path(current).relative_to(repo_root).as_posix()
                dirs.append(rel)
    return sorted(set(dirs))


def _declared_names(form: list[Sexp], kind: str) -> list[str]:
    if not form or not isinstance(form[0], str):
        return []
    if form[0] == kind:
        return [name for field in fields(form, "name") for name in atoms(field)]
    if form[0] == kind + "s":
        return [name for field in fields(form, "names") for name in atoms(field)]
    return []


def stanza_test_names(form: list[Sexp]) -> list[str]:
    return _declared_names(form, "test")


def enumerate_suite_sources(
    repo_root: pathlib.Path,
    *,
    system: str,
) -> dict[str, tuple[pathlib.Path, ...]]:
    """A test owns its driver and any sibling executable it explicitly runs.

    Dune may build those entry points from separate modules. Track their
    direct references without adding helpers to the runnable suite list or
    following transitive library dependencies.
    """
    suites: dict[str, tuple[pathlib.Path, ...]] = {}
    for rel_dir in discover_dune_dirs(repo_root):
        dune_file = repo_root / rel_dir / "dune"
        forms = list(included_forms(str(dune_file)))
        directory = pathlib.Path(rel_dir)
        helpers = {
            f"{name}.exe": directory / f"{name}.ml"
            for form in forms
            for name in _declared_names(form, "executable")
            if pathlib.Path(name).name == name and stanza_enabled(form, system=system)
        }
        rule_enabled: dict[str, bool] = {}
        bundle_refs: set[str] = set()

        for form in forms:
            if not form or not isinstance(form[0], str):
                continue
            head = form[0]
            if head in ("test", "tests"):
                if not stanza_enabled(form, system=system):
                    continue
                # A `(test)`/`(tests)` stanza defaults to the `runtest` alias;
                # skip stanzas explicitly moved to a custom non-`runtest` alias.
                alias_fields = fields(form, "alias")
                if alias_fields and not any(
                    "runtest" in atoms(af) for af in alias_fields
                ):
                    continue
                companions = tuple(
                    helpers[key] for target in stanza_targets(form, rel_dir)
                    if (key := os.path.normpath(target)) in helpers
                ) if helpers else ()
                for nm in stanza_test_names(form):
                    suite = nm if rel_dir == "test" else f"{rel_dir}/{nm}"
                    suites[suite] = (directory / f"{nm}.ml", *companions)
            elif rel_dir == "test" and head == "rule":
                enabled = stanza_enabled(form, system=system)
                for af in fields(form, "alias"):
                    for alias_name in atoms(af):
                        if alias_name.startswith("runtest-"):
                            stem = alias_name[len("runtest-") :]
                            rule_enabled[stem] = rule_enabled.get(stem, False) or enabled
            elif rel_dir == "test" and head == "alias":
                is_runtest = any("runtest" in atoms(nf) for nf in fields(form, "name"))
                if not is_runtest or not stanza_enabled(form, system=system):
                    continue
                for df in fields(form, "deps"):
                    for item in df[1:]:
                        if (
                            isinstance(item, list)
                            and len(item) == 2
                            and item[0] == "alias"
                            and isinstance(item[1], str)
                            and item[1].startswith("runtest-")
                        ):
                            bundle_refs.add(item[1][len("runtest-") :])

        if rel_dir == "test":
            for stem in bundle_refs:
                if rule_enabled.get(stem, False):
                    suites.setdefault(stem, (directory / f"{stem}.ml",))

    return dict(sorted(suites.items()))


def declared_test_names_in_dir(repo_root: pathlib.Path, rel_dir: str) -> set[str]:
    """Return every OCaml test name declared by `(test)`/`(tests)` in `rel_dir/dune`."""
    dune_file = repo_root / rel_dir / "dune"
    if not dune_file.is_file():
        return set()
    names: set[str] = set()
    for form in included_forms(str(dune_file)):
        names.update(stanza_test_names(form))
    return names


def declared_runtest_aliases(repo_root: pathlib.Path) -> list[str]:
    """Return sorted `runtest-<name>` suffixes declared as rules in `test/dune`."""
    dune_file = repo_root / "test" / "dune"
    if not dune_file.is_file():
        return []
    aliases: set[str] = set()
    for form in included_forms(str(dune_file)):
        if form and form[0] == "rule":
            for af in fields(form, "alias"):
                for alias_name in atoms(af):
                    if alias_name.startswith("runtest-"):
                        aliases.add(alias_name[len("runtest-") :])
    return sorted(aliases)


def verify_ocaml_suites(repo_root: pathlib.Path, suite_paths: list[str]) -> list[tuple[str, bool]]:
    """Batch-check whether each `dir/name` path is declared by a `(test)`/`(tests)` stanza."""
    cache: dict[str, set[str]] = {}
    results: list[tuple[str, bool]] = []
    for suite_path in suite_paths:
        rel_dir, name = os.path.split(suite_path)
        if not rel_dir or not name:
            results.append((suite_path, False))
            continue
        if rel_dir not in cache:
            cache[rel_dir] = declared_test_names_in_dir(repo_root, rel_dir)
        results.append((suite_path, name in cache[rel_dir]))
    return results


def _path_within_root(repo_root: pathlib.Path, candidate: pathlib.Path) -> pathlib.Path | None:
    try:
        resolved = candidate.resolve()
    except OSError:
        return None
    if not resolved.is_relative_to(repo_root):
        return None
    return resolved


def declares(form: Sexp, name: str) -> bool:
    """Whether FORM is the stanza whose alias runs NAME."""
    if not isinstance(form, list) or not form:
        return False
    if form[0] == "rule":
        return any(f"runtest-{name}" in atoms(field) for field in fields(form, "alias"))
    return name in stanza_test_names(form)


def declared_env_vars(form: list[Sexp]) -> list[str]:
    """Names in the stanza's `(deps (env_var NAME))` entries."""
    return [
        item[1]
        for deps in fields(form, "deps")
        for item in deps[1:]
        if isinstance(item, list) and len(item) == 2 and item[0] == "env_var"
        and isinstance(item[1], str)
    ]


_DirForms: TypeAlias = "dict[str, tuple[list[Sexp], ...]]"


def _dir_forms(repo_root: pathlib.Path, rel_dir: str, cache: _DirForms) -> tuple[list[Sexp], ...]:
    """Every form of `rel_dir/dune` and its includes, parsed once per `suite_needs` call."""
    if rel_dir not in cache:
        dune_file = repo_root / rel_dir / "dune"
        cache[rel_dir] = tuple(included_forms(str(dune_file))) if dune_file.is_file() else ()
    return cache[rel_dir]


def _resolve_suite(
    repo_root: pathlib.Path, suite: str, runtest_aliases: set[str], cache: _DirForms
) -> tuple[str, str, pathlib.Path | None] | None:
    """(stanza dir, stanza name, source file) the way scripts/ci-run-targeted-tests.sh resolves SUITE.

    Order: `test/<suite>.py`, `<suite>.py`, a bare name declared as
    `(alias runtest-<suite>)` under test/, then a declared OCaml
    `test/<suite>.ml` or `<suite>.ml`. None when nothing matches; the runner
    reports that name itself.
    """
    for py in (repo_root / "test" / f"{suite}.py", repo_root / f"{suite}.py"):
        resolved = _path_within_root(repo_root, py)
        if resolved is not None and resolved.is_file():
            return ("test", pathlib.PurePosixPath(suite).name, resolved)
    if "/" not in suite and suite in runtest_aliases:
        return ("test", suite, None)
    for suite_path in (f"test/{suite}", suite):
        resolved = _path_within_root(repo_root, repo_root / f"{suite_path}.ml")
        if resolved is None or not resolved.is_file():
            continue
        rel_dir, name = os.path.split(suite_path)
        declared = bool(rel_dir) and any(
            name in stanza_test_names(form) for form in _dir_forms(repo_root, rel_dir, cache)
        )
        return (rel_dir, name, resolved) if declared else None
    return None


def declared_needs(form: list[Sexp], where: str) -> frozenset[Need]:
    """The needs FORM declares; StanzaError for a `MASC_TEST_` name outside the table."""
    needs: set[Need] = set()
    for variable in declared_env_vars(form):
        need = _NEED_BY_ENV_VAR.get(variable)
        if need is not None:
            needs.add(need)
        elif variable.startswith(_TEST_ENV_PREFIX):
            raise StanzaError(
                f"{where} declares (env_var {variable}), which no Need in"
                " scripts/ci/targeted_suites.py names: add it there and prepare it"
                " in .github/workflows/test.yml"
            )
    return frozenset(needs)


def _resolved_needs(
    repo_root: pathlib.Path,
    resolved: tuple[str, str, pathlib.Path | None],
    cache: _DirForms,
) -> frozenset[Need]:
    rel_dir, name, source = resolved
    needs: set[Need] = set()
    for form in _dir_forms(repo_root, rel_dir, cache):
        if declares(form, name):
            needs.update(declared_needs(form, f"{rel_dir}/dune ({name})"))
    if source is not None:
        try:
            text = source.read_text(encoding="utf-8", errors="replace")
        except OSError as exc:
            raise StanzaError(f"cannot read {source}: {exc}") from exc
        if any(marker in text for marker in _SANDBOX_SOURCE_MARKERS):
            needs.add(Need.SANDBOX_IMAGE)
    return frozenset(needs)


def suite_needs(repo_root: pathlib.Path, suites_csv: str) -> frozenset[Need]:
    """What the workflow prepares before the comma-separated suites in SUITES_CSV run.

    A need comes from the suite's stanza (`(deps (env_var NAME))`, see
    `_NEED_BY_ENV_VAR`) or, for the Keeper sandbox image, from the suite
    source naming one of `_SANDBOX_SOURCE_MARKERS`. A name that resolves to
    no suite adds nothing; the runner reports it.
    """
    runtest_aliases = set(declared_runtest_aliases(repo_root))
    cache: _DirForms = {}
    needs: set[Need] = set()
    for raw in suites_csv.split(","):
        suite = raw.replace(" ", "").strip()
        if not suite:
            continue
        resolved = _resolve_suite(repo_root, suite, runtest_aliases, cache)
        if resolved is not None:
            needs.update(_resolved_needs(repo_root, resolved, cache))
    return frozenset(needs)


def full_run_needs(repo_root: pathlib.Path) -> frozenset[Need]:
    """What the workflow prepares before the full path's root `@runtest`.

    Every suite that run includes on the runner, read the same way as a
    targeted run reads one. An enumerated suite the runner could not resolve
    is a StanzaError: its declarations would otherwise go unread.
    """
    runtest_aliases = set(declared_runtest_aliases(repo_root))
    cache: _DirForms = {}
    needs: set[Need] = set()
    for suite in enumerate_suite_sources(repo_root, system=_RUNNER_SYSTEM):
        resolved = _resolve_suite(repo_root, suite, runtest_aliases, cache)
        if resolved is None:
            raise StanzaError(f"{suite} is in the full run but does not resolve as a suite")
        needs.update(_resolved_needs(repo_root, resolved, cache))
    return frozenset(needs)


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    sub = parser.add_subparsers(dest="cmd", required=True)

    p_aliases = sub.add_parser("list-runtest-aliases", help="list test/ runtest-* rule suffixes")
    p_aliases.add_argument("--repo-root", default=".", help="repository checkout root")

    p_verify = sub.add_parser(
        "verify-ocaml-suites",
        help="read dir/name lines from stdin and report OK or UNDECLARED",
    )
    p_verify.add_argument("--repo-root", default=".", help="repository checkout root")

    p_needs = sub.add_parser(
        "needs",
        help="print NEED=true|false for each preparation the selected suites declare",
    )
    p_needs.add_argument("--repo-root", default=".", help="repository checkout root")
    scope = p_needs.add_mutually_exclusive_group(required=True)
    scope.add_argument(
        "--suites",
        help="comma-separated targeted suite names (same syntax as TARGET_SUITES)",
    )
    scope.add_argument(
        "--full-run",
        action="store_true",
        help="every suite the root @runtest runs on the Linux runner",
    )

    args = parser.parse_args(argv)
    repo_root = pathlib.Path(args.repo_root).resolve()

    try:
        if args.cmd == "list-runtest-aliases":
            for alias in declared_runtest_aliases(repo_root):
                print(alias)
            return 0

        if args.cmd == "verify-ocaml-suites":
            paths = [line.strip() for line in sys.stdin.read().splitlines() if line.strip()]
            for suite_path, declared in verify_ocaml_suites(repo_root, paths):
                status = "OK" if declared else "UNDECLARED"
                print(f"{suite_path}\t{status}")
            return 0

        if args.cmd == "needs":
            needs = (
                full_run_needs(repo_root) if args.full_run else suite_needs(repo_root, args.suites)
            )
            for need in Need:
                print(f"{need.value}={'true' if need in needs else 'false'}")
            return 0
    except StanzaError as exc:
        print(f"targeted_suites: {exc}", file=sys.stderr)
        return 1

    return 2


if __name__ == "__main__":
    raise SystemExit(main())
