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
  - A suite is also selected by files it names in `(deps ...)`: every file when
    a rule runs it without an OCaml driver, the scripts when it is OCaml.
  - `(enabled_if ...)` predicates using `%{system}` are evaluated against the
    given platform so a disabled target (e.g. a macOS-only or Linux-only test)
    is never selected.
"""

from __future__ import annotations

import argparse
import fnmatch
import os
import pathlib
import re
import sys
from collections.abc import Iterator
from typing import TypeAlias

from ocaml_module_references import references_in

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
_RUNTIME_SOURCE_SUFFIXES = frozenset({".cjs", ".css", ".html", ".js", ".mjs", ".py", ".sh"})
_ROOT_VARS = ("%{project_root}/", "%{workspace_root}/")
_SANDBOX_SOURCE_MARKERS = ("live_sandbox_image_tag", "MASC_TEST_ALLOW_REAL_DOCKER")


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


def _module_name(stem: str) -> str:
    return stem[:1].upper() + stem[1:]


def driver_sources(
    repo_root: pathlib.Path, directory: pathlib.Path, form: list[Sexp], name: str
) -> tuple[pathlib.Path, ...]:
    """The driver NAME of a stanza and the stanza's modules Dune links into it.

    Dune links the modules the driver reaches, so a driver that only lists
    `Test_x_rests.suites` still runs what `test_x_rests.ml` calls. A stanza
    without `(modules ...)`, or with a set such as `:standard`, builds the
    sources of its directory.
    """
    listed = [item for field in fields(form, "modules") for item in field[1:]]
    stems = [item for item in listed if isinstance(item, str)]
    if not listed or len(stems) != len(listed) or {":standard", "\\"} & set(stems):
        stems = [path.stem for path in sorted((repo_root / directory).glob("*.ml"))]
    siblings = {
        _module_name(stem): directory / f"{stem[:1].lower()}{stem[1:]}.ml" for stem in stems
    }
    sources = [directory / f"{name}.ml"]
    for source in sources:
        if len(siblings) > 1 and (repo_root / source).is_file():
            reached = references_in(repo_root / source) & siblings.keys()
            sources.extend(
                siblings[module] for module in sorted(reached) if siblings[module] not in sources
            )
    return tuple(sources)


def _default_tests(form: list[Sexp]) -> list[str]:
    """A test belongs to runtest unless its stanza assigns a different alias."""
    aliases = fields(form, "alias")
    if aliases and not any("runtest" in atoms(field) for field in aliases):
        return []
    return stanza_test_names(form)


def _bundled_rules(forms: list[list[Sexp]], *, system: str | None) -> frozenset[str]:
    """Only named rules reached from the default bundle belong to a full run."""
    declared: set[str] = set()
    referenced: set[str] = set()
    for form in forms:
        if system is not None and not stanza_enabled(form, system=system):
            continue
        if form[0] == "rule":
            for field in fields(form, "alias"):
                declared.update(atoms(field))
        elif form[0] == "alias" and any("runtest" in atoms(n) for n in fields(form, "name")):
            for deps in fields(form, "deps"):
                for item in deps[1:]:
                    if isinstance(item, list) and len(item) == 2 and item[0] == "alias" and isinstance(item[1], str):
                        referenced.add(item[1])
    return frozenset(name.removeprefix("runtest-") for name in declared & referenced
                     if name.startswith("runtest-"))


def root_shard_targets(repo_root: pathlib.Path) -> tuple[str, ...]:
    """Split only test/dune. Dune checks platform availability before sharding."""
    forms = list(included_forms(str(repo_root / "test" / "dune")))
    tests = frozenset(name for form in forms for name in _default_tests(form))
    rules = _bundled_rules(forms, system=None)
    for form in forms:
        if form[0] == "rule" and any("runtest" in atoms(a) for a in fields(form, "alias")):
            raise StanzaError("give each test/dune runtest action a named rule in the runtest bundle")
    return tuple(f"@@test/runtest-{name}" for name in sorted(tests | rules))


def enumerate_suite_sources(
    repo_root: pathlib.Path,
    *,
    system: str,
) -> dict[str, tuple[pathlib.Path, ...]]:
    """A test owns its driver, the modules of its stanza that the driver reaches,
    and any sibling executable it explicitly runs.

    Track their direct references without adding helpers to the runnable suite
    list or following transitive library dependencies.
    """
    suites: dict[str, tuple[pathlib.Path, ...]] = {}
    for rel_dir in discover_dune_dirs(repo_root):
        dune_file = repo_root / rel_dir / "dune"
        forms = list(included_forms(str(dune_file)))
        directory = pathlib.Path(rel_dir)
        helpers = {
            f"{name}.exe": (form, name)
            for form in forms
            for name in _declared_names(form, "executable")
            if pathlib.Path(name).name == name and stanza_enabled(form, system=system)
        }
        for form in forms:
            names = _default_tests(form)
            if not names or not stanza_enabled(form, system=system):
                continue
            companions = tuple(
                source for target in stanza_targets(form, rel_dir)
                if (key := os.path.normpath(target)) in helpers
                for source in driver_sources(repo_root, directory, *helpers[key])
            ) if helpers else ()
            for nm in names:
                suite = nm if rel_dir == "test" else f"{rel_dir}/{nm}"
                suites[suite] = (
                    *driver_sources(repo_root, directory, form, nm), *companions
                )

        if rel_dir == "test":
            for stem in _bundled_rules(forms, system=system):
                suites.setdefault(stem, (directory / f"{stem}.ml",))

    return dict(sorted(suites.items()))


def _named_files(form: list[Sexp], directory: str) -> list[str]:
    """What a stanza of DIRECTORY depends on, from the checkout root.

    A file or a `glob_files` pattern is its path. A `source_tree` is its folder
    and a last `**`.
    """
    named = stanza_targets(form, directory)
    listed = [item for deps in fields(form, "deps") for item in deps[1:]]
    for item in listed:
        match item:
            case str(path) | ["glob_files", str(path)]:
                pattern = path
            case ["source_tree", str(folder)]:
                pattern = f"{folder}/**"
            case [str(name), *bound] if name.startswith(":"):
                listed.extend(bound)
                continue
            case _:
                continue
        if (target := literal_target(pattern, directory)) is not None:
            named.append(target)
    return [os.path.normpath(os.path.join(directory, target)) for target in named]


def _names(pattern: str, path: str) -> bool:
    folder, leaf = os.path.split(pattern)
    if leaf == "**":
        return path.startswith(f"{folder}/")
    return os.path.dirname(path) == folder and fnmatch.fnmatchcase(os.path.basename(path), leaf)


def suites_naming(repo_root: pathlib.Path, changed: list[str]) -> dict[str, set[str]]:
    """The suites whose stanza names a CHANGED file that is no OCaml source of theirs.

    A suite in Python, Node or a shell runs from a `runtest-<name>` rule of
    `test/dune` and has no OCaml driver, so every file the rule depends on
    counts. OCaml suites count their scripts and page sources. Shared data
    such as prompts would select hundreds of unrelated suites.

    CHANGED is compared with the names themselves, not with the files they
    match in the checkout: a suite whose file the pull request removed has to
    run, since only the run shows that it still needs the file.
    """
    # Only the changed file has a meaningful suffix for a source_tree or a
    # glob such as assets/*. Match removed inputs the same way as live ones.
    sources = [path for path in changed if os.path.splitext(path)[1] in _RUNTIME_SOURCE_SUFFIXES]
    selected: dict[str, set[str]] = {}
    for directory in discover_dune_dirs(repo_root):
        for form in included_forms(str(repo_root / directory / "dune")):
            match form[0]:
                case "test" | "tests":
                    prefix = "" if directory == "test" else f"{directory}/"
                    suites = [prefix + name for name in stanza_test_names(form)]
                    candidates = sources
                case "rule" if directory == "test":
                    suites = [
                        name[len("runtest-") :] for field in fields(form, "alias")
                        for name in atoms(field) if name.startswith("runtest-")
                    ]
                    candidates = changed
                case _:
                    continue
            if not suites or not candidates:
                continue
            patterns = _named_files(form, directory)
            files = {path for path in candidates if any(_names(pattern, path) for pattern in patterns)}
            for suite in suites if files else ():
                selected.setdefault(suite, set()).update(files)
    return selected


def declared_tests_in_dir(repo_root: pathlib.Path, rel_dir: str) -> dict[str, list[Sexp]]:
    """Return the `(test)`/`(tests)` stanza of every OCaml test in `rel_dir/dune`."""
    dune_file = repo_root / rel_dir / "dune"
    if not dune_file.is_file():
        return {}
    return {
        name: form
        for form in included_forms(str(dune_file))
        for name in stanza_test_names(form)
    }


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


def ocaml_suite_sources(
    repo_root: pathlib.Path, suite_paths: list[str]
) -> list[tuple[str, tuple[pathlib.Path, ...]]]:
    """Batch-read each `dir/name` path's sources; none when no stanza declares it."""
    declared: dict[str, dict[str, list[Sexp]]] = {}
    results: list[tuple[str, tuple[pathlib.Path, ...]]] = []
    for suite_path in suite_paths:
        rel_dir, name = os.path.split(suite_path)
        if rel_dir and rel_dir not in declared:
            declared[rel_dir] = declared_tests_in_dir(repo_root, rel_dir)
        form = declared.get(rel_dir, {}).get(name)
        sources = (
            () if form is None
            else driver_sources(repo_root, pathlib.Path(rel_dir), form, name)
        )
        results.append((suite_path, sources))
    return results


def _path_within_root(repo_root: pathlib.Path, candidate: pathlib.Path) -> pathlib.Path | None:
    try:
        resolved = candidate.resolve()
    except OSError:
        return None
    if not resolved.is_relative_to(repo_root):
        return None
    return resolved


def suites_need_sandbox(repo_root: pathlib.Path, suites_csv: str) -> bool:
    """Return True if any requested targeted suite source requires the Keeper sandbox image.

    Resolves each comma-separated suite name the same way `scripts/ci-run-targeted-tests.sh`
    does (`test/<suite>.py`, `<suite>.py`, fileless `runtest-<suite>` aliases, then declared
    OCaml `test/<suite>.ml` / `<suite>.ml` suites) and checks whether any resolved source
    references `live_sandbox_image_tag` or `MASC_TEST_ALLOW_REAL_DOCKER`.
    """
    runtest_aliases = set(declared_runtest_aliases(repo_root))
    ocaml_candidates: list[str] = []
    source_files: list[pathlib.Path] = []

    for raw in suites_csv.split(","):
        suite = raw.replace(" ", "").strip()
        if not suite:
            continue

        py_under_test = _path_within_root(repo_root, repo_root / "test" / f"{suite}.py")
        py_from_root = _path_within_root(repo_root, repo_root / f"{suite}.py")
        if py_under_test is not None and py_under_test.is_file():
            source_files.append(py_under_test)
            continue
        if py_from_root is not None and py_from_root.is_file():
            source_files.append(py_from_root)
            continue

        if "/" not in suite and suite in runtest_aliases:
            continue

        ml_under_test = _path_within_root(repo_root, repo_root / "test" / f"{suite}.ml")
        ml_from_root = _path_within_root(repo_root, repo_root / f"{suite}.ml")
        if ml_under_test is not None and ml_under_test.is_file():
            ocaml_candidates.append(f"test/{suite}")
        elif ml_from_root is not None and ml_from_root.is_file():
            ocaml_candidates.append(suite)

    for _, sources in ocaml_suite_sources(repo_root, ocaml_candidates):
        source_files.extend(repo_root / source for source in sources)

    for source_path in source_files:
        try:
            text = source_path.read_text(encoding="utf-8", errors="replace")
        except OSError:
            continue
        if any(marker in text for marker in _SANDBOX_SOURCE_MARKERS):
            return True

    return False


def workflow_setup(
    repo_root: pathlib.Path, suites_csv: str, *, pull_request: bool
) -> dict[str, bool]:
    """Choose host tools for the canonical names from enumerate_suite_sources.

    Manual runs also accept arbitrary paths and aliases. Preserve their setup,
    including isolating the real Codex CLI from the full root @runtest.
    """
    suites = frozenset(name.strip() for name in suites_csv.split(",") if name.strip())
    general = not pull_request or not suites
    presentation = general or not suites.isdisjoint({
        "test_verification_presentation", "test_operator_media_inspection",
    })
    return {
        "image": not suites_csv or suites_need_sandbox(repo_root, suites_csv),
        "presentation": presentation,
        "media": presentation or not suites.isdisjoint({
            "test_verification_authority_tools", "test_verification_pdf_inspection_budgets",
            "test_attachment_store", "test_attachments_http_and_gc",
        }),
        "codex": bool(suites_csv) and (
            general or "test/codex_read_boundary/test_codex_read_boundary" in suites
        ),
        "pnpm": general or "test_run_local_script" in suites,
    }


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    sub = parser.add_subparsers(dest="cmd", required=True)

    p_aliases = sub.add_parser("list-runtest-aliases", help="list test/ runtest-* rule suffixes")
    p_aliases.add_argument("--repo-root", default=".", help="repository checkout root")

    p_shards = sub.add_parser("root-shard-targets", help="print the default test/dune targets for sharding")
    p_shards.add_argument("--repo-root", default=".", help="repository checkout root")

    p_verify = sub.add_parser(
        "verify-ocaml-suites",
        help="read dir/name lines from stdin and report OK or UNDECLARED",
    )
    p_verify.add_argument("--repo-root", default=".", help="repository checkout root")

    p_setup = sub.add_parser(
        "workflow-setup", help="emit the test workflow's image and host tool requirements",
    )
    p_setup.add_argument("--repo-root", default=".", help="repository checkout root")
    p_setup.add_argument("--event", required=True, help="event that triggered the caller")
    p_setup.add_argument(
        "--suites",
        required=True,
        help="comma-separated targeted suite names (same syntax as TARGET_SUITES)",
    )

    args = parser.parse_args(argv)
    repo_root = pathlib.Path(args.repo_root).resolve()

    try:
        if args.cmd == "list-runtest-aliases":
            for alias in declared_runtest_aliases(repo_root):
                print(alias)
            return 0

        if args.cmd == "root-shard-targets":
            for target in root_shard_targets(repo_root):
                print(target)
            return 0

        if args.cmd == "verify-ocaml-suites":
            paths = [line.strip() for line in sys.stdin.read().splitlines() if line.strip()]
            for suite_path, sources in ocaml_suite_sources(repo_root, paths):
                status = "OK" if sources else "UNDECLARED"
                print(f"{suite_path}\t{status}")
            return 0

        if args.cmd == "workflow-setup":
            setup = workflow_setup(repo_root, args.suites, pull_request=args.event == "pull_request")
            for name, needed in setup.items():
                print(f"{name}={str(needed).lower()}")
            return 0
    except StanzaError as exc:
        print(f"targeted_suites: {exc}", file=sys.stderr)
        return 1

    return 2


if __name__ == "__main__":
    raise SystemExit(main())
