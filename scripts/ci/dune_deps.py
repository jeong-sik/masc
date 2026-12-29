#!/usr/bin/env python3
# pyright: strict
"""Parse Dune S-expressions and derive transitive local target inputs.

`targeted_suites.py` finds the test suites with it. `test_radio_source_paths.py`
compares what the radio's deciders link with the list in `radio-source-id.sh`.
"""

from __future__ import annotations

import os
import pathlib
import re
from collections.abc import Iterator, Mapping, Sequence
from dataclasses import dataclass
from typing import TypeAlias

Sexp: TypeAlias = "str | list[Sexp]"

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

DUNE_LIBRARY_ROOTS: tuple[str, ...] = ("bin", "lib", "packages")


class StanzaError(Exception):
    pass


class _Delimiter:
    __slots__ = ("kind",)

    def __init__(self, kind: str) -> None:
        self.kind = kind


_LPAREN = _Delimiter("(")
_RPAREN = _Delimiter(")")
_Token: TypeAlias = "str | _Delimiter"


def skip_dir(dirname: str) -> bool:
    return (
        dirname in _SKIP_DIR_NAMES
        or dirname.startswith(".")
        or dirname.startswith("_build")
    )


_skip_dir = skip_dir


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


def parse_forms(text: str) -> list[list[Sexp]]:
    """Parse top-level list forms from one Dune file's text."""
    return [form for form in _parse(_tokenize(text)) if isinstance(form, list) and form]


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
    forms = parse_forms(text)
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


@dataclass(frozen=True, slots=True)
class ExecutableTarget:
    """One Dune executable build target, e.g. `bin/masc_radio_recording.exe`."""

    directory: str
    name: str

    @classmethod
    def from_exe_path(cls, exe_path: str) -> ExecutableTarget:
        if not exe_path.endswith(".exe"):
            raise ValueError(f"expected a .exe target path, got {exe_path!r}")
        pure = pathlib.PurePosixPath(exe_path)
        directory = pure.parent.as_posix()
        name = pure.name[:-4]
        if not name or "/" in name or directory == ".." or directory.startswith("../"):
            raise ValueError(f"invalid executable target path: {exe_path!r}")
        return cls(directory=directory, name=name)


@dataclass(frozen=True, slots=True)
class ProgramInputs:
    """Repository paths that can affect one or more Dune executable targets."""

    directories: tuple[str, ...]
    files: tuple[str, ...]
    module_prefixes: tuple[str, ...]

    def matches(self, path: str) -> bool:
        if path in self.files or path.startswith(self.directories):
            return True
        for prefix in self.module_prefixes:
            if path.startswith(prefix) and "/" not in path[len(prefix) :]:
                return True
        return False


def _join_posix(directory: str, leaf: str) -> str:
    return leaf if directory in ("", ".") else f"{directory}/{leaf}"


def _dir_prefix(directory: str) -> str:
    return "" if directory in ("", ".") else f"{directory}/"


def _normalize_targets(targets: Sequence[ExecutableTarget | str]) -> tuple[ExecutableTarget, ...]:
    return tuple(
        target if isinstance(target, ExecutableTarget) else ExecutableTarget.from_exe_path(target)
        for target in targets
    )


def _search_roots(targets: Sequence[ExecutableTarget]) -> tuple[str, ...]:
    extra = [
        target.directory.split("/", 1)[0]
        for target in targets
        if target.directory not in ("", ".")
    ]
    return tuple(dict.fromkeys((*DUNE_LIBRARY_ROOTS, *extra)))


def _library_deps(form: list[Sexp]) -> tuple[str, ...]:
    deps: list[str] = []
    for field in fields(form, "libraries"):
        for item in field[1:]:
            if isinstance(item, str):
                deps.append(item)
            elif item:
                head = item[0]
                if head == "re_export" and len(item) == 2 and isinstance(item[1], str):
                    deps.append(item[1])
                elif head == "select" and len(item) >= 4:
                    for clause in item[3:]:
                        if not isinstance(clause, list):
                            continue
                        for token in clause:
                            if token == "->":
                                break
                            if isinstance(token, str) and not token.startswith("!"):
                                deps.append(token)
    for field in fields(form, "ppx_runtime_libraries"):
        deps.extend(atoms(field))
    for field in fields(form, "implements"):
        deps.extend(atoms(field))
    for field in fields(form, "preprocess"):
        for item in field[1:]:
            if isinstance(item, list) and item and item[0] == "pps":
                for sub in item[1:]:
                    if isinstance(sub, str) and not sub.startswith("-"):
                        deps.append(sub)
    return tuple(dict.fromkeys(deps))


def _explicit_modules(form: list[Sexp]) -> tuple[str, ...] | None:
    """Return explicit plain module stems, or None when `(modules ...)` is open/set-based."""
    listed = [item for field in fields(form, "modules") for item in field[1:]]
    if not listed:
        return None
    stems = [item for item in listed if isinstance(item, str)]
    if len(stems) != len(listed) or {":standard", "\\"} & set(stems):
        return None
    return tuple(dict.fromkeys(stems))


def _module_prefixes(directory: str, stems: Sequence[str]) -> list[str]:
    prefixes: list[str] = []
    for stem in stems:
        lowered = stem[:1].lower() + stem[1:]
        prefixes.append(_join_posix(directory, f"{lowered}."))
        if lowered != stem:
            prefixes.append(_join_posix(directory, f"{stem}."))
    return prefixes


def compute_program_inputs(
    forms_by_dir: Mapping[str, Sequence[list[Sexp]]],
    targets: Sequence[ExecutableTarget | str],
    *,
    included_files_by_dir: Mapping[str, Sequence[str]] | None = None,
) -> ProgramInputs:
    """Resolve the transitive local Dune inputs for `targets`."""
    resolved_targets = _normalize_targets(targets)
    libs_by_name: dict[str, list[tuple[str, tuple[str, ...]]]] = {}
    exes: dict[tuple[str, str], tuple[tuple[str, ...], tuple[str, ...] | None]] = {}

    for rel_dir, forms in forms_by_dir.items():
        for form in forms:
            head = form[0]
            if head == "library":
                names = list(
                    dict.fromkeys(
                        [
                            *(a for f in fields(form, "name") for a in atoms(f)),
                            *(a for f in fields(form, "public_name") for a in atoms(f)),
                        ]
                    )
                )
                deps = _library_deps(form)
                entry = (rel_dir, deps)
                for lib_name in names:
                    libs_by_name.setdefault(lib_name, []).append(entry)
            elif head in ("executable", "executables"):
                name_field = "name" if head == "executable" else "names"
                exe_names = [a for f in fields(form, name_field) for a in atoms(f)]
                deps = _library_deps(form)
                modules = _explicit_modules(form)
                for exe_name in exe_names:
                    exes[(rel_dir, exe_name)] = (deps, modules)

    directories: set[str] = set()
    files: set[str] = set()
    module_prefixes: set[str] = set()
    queue: list[str] = []

    for target in resolved_targets:
        key = (target.directory, target.name)
        if key not in exes:
            raise StanzaError(
                f"executable target {target.directory}/{target.name}.exe "
                f"is not declared in {_join_posix(target.directory, 'dune')}"
            )
        deps, modules = exes[key]
        files.add(_join_posix(target.directory, "dune"))
        if included_files_by_dir is not None:
            files.update(included_files_by_dir.get(target.directory, ()))
        if modules is None:
            if target.directory not in ("", "."):
                directories.add(_dir_prefix(target.directory))
        else:
            module_prefixes.update(_module_prefixes(target.directory, modules))
        queue.extend(deps)

    visited_libs: set[str] = set()
    while queue:
        lib_name = queue.pop()
        if lib_name in visited_libs:
            continue
        visited_libs.add(lib_name)
        for lib_dir, lib_deps in libs_by_name.get(lib_name, ()):
            if lib_dir not in ("", "."):
                directories.add(_dir_prefix(lib_dir))
            for dep in lib_deps:
                if dep not in visited_libs:
                    queue.append(dep)

    return ProgramInputs(
        directories=tuple(sorted(directories)),
        files=tuple(sorted(files)),
        module_prefixes=tuple(sorted(module_prefixes)),
    )


def _read_repo_forms_with_includes(
    repo_root: pathlib.Path,
    dune_path: pathlib.Path,
) -> tuple[list[list[Sexp]], tuple[str, ...]]:
    root_real = repo_root.resolve()
    forms_out: list[list[Sexp]] = []
    included: list[str] = []

    def visit(path: pathlib.Path, ancestors: tuple[str, ...], *, is_root: bool) -> None:
        real = os.path.realpath(path)
        if real in ancestors:
            raise StanzaError("include cycle: " + " -> ".join((*ancestors, real)))
        try:
            text = pathlib.Path(real).read_text(encoding="utf-8")
        except OSError as exc:
            raise StanzaError(f"cannot read {real}: {exc}") from exc
        if not is_root:
            try:
                included.append(pathlib.Path(real).relative_to(root_real).as_posix())
            except ValueError as exc:
                raise StanzaError(f"include escapes repository root: {real}") from exc
        forms = parse_forms(text)
        forms_out.extend(forms)
        for form in forms:
            if form[0] != "include":
                continue
            target = form[1] if len(form) == 2 else None
            if not isinstance(target, str) or _VAR_RE.search(target):
                raise StanzaError(f"unsupported include in {real}: {form}")
            visit(pathlib.Path(os.path.dirname(real)) / target, (*ancestors, real), is_root=False)

    visit(dune_path, (), is_root=True)
    return forms_out, tuple(dict.fromkeys(included))


def program_inputs_from_repo(
    repo_root: pathlib.Path,
    targets: Sequence[ExecutableTarget | str],
) -> ProgramInputs:
    """Compute transitive Dune inputs for `targets` from a checked-out repo."""
    resolved_targets = _normalize_targets(targets)
    forms_by_dir: dict[str, list[list[Sexp]]] = {}
    included_by_dir: dict[str, tuple[str, ...]] = {}

    if any(t.directory == "." for t in resolved_targets) and (repo_root / "dune").is_file():
        forms, included = _read_repo_forms_with_includes(repo_root, repo_root / "dune")
        forms_by_dir["."] = forms
        if included:
            included_by_dir["."] = included

    for top in _search_roots(resolved_targets):
        top_path = repo_root / top
        if not top_path.is_dir():
            continue
        for current, dirnames, filenames in os.walk(top_path):
            dirnames[:] = sorted(d for d in dirnames if not _skip_dir(d))
            if "dune" not in filenames:
                continue
            rel_dir = pathlib.Path(current).relative_to(repo_root).as_posix()
            forms, included = _read_repo_forms_with_includes(repo_root, pathlib.Path(current) / "dune")
            forms_by_dir[rel_dir] = forms
            if included:
                included_by_dir[rel_dir] = included

    return compute_program_inputs(
        forms_by_dir, resolved_targets, included_files_by_dir=included_by_dir
    )
