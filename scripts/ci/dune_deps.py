#!/usr/bin/env python3
# pyright: strict
"""Parse Dune S-expressions and derive transitive local target inputs.

Shared by `targeted_suites.py` (test suite discovery) and `pr_source_changes.py`
(CI change classification for OCaml executables). Reads Dune stanzas from either
a repository checkout on disk or a Git commit tree (including `--filter=blob:none`
promisor clones, bulk-prefetching missing `dune` blobs instead of lazy-fetching
one per file).
"""

from __future__ import annotations

import os
import pathlib
import posixpath
import re
import subprocess
from collections.abc import Iterator, Mapping, Sequence
from dataclasses import dataclass
from typing import Protocol, TypeAlias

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
_SHA = re.compile(r"[0-9a-f]{40}")
_REGULAR_MODES = (b"100644", b"100755")
_FETCH_CHUNK = 250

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


class _ByteReader(Protocol):
    def read(self, size: int = -1, /) -> bytes: ...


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


def _git_bytes(git_dir: str, *args: str) -> bytes:
    done = subprocess.run(
        ["git", "--literal-pathspecs", "-C", git_dir, *args],
        check=True,
        stdout=subprocess.PIPE,
    )
    return done.stdout


def _promisor_remote(git_dir: str) -> str | None:
    done = subprocess.run(
        ["git", "-C", git_dir, "config", "-z", "--get-regexp", r"^remote\..*\.promisor$"],
        stdout=subprocess.PIPE,
        stderr=subprocess.PIPE,
    )
    if done.returncode == 1:
        return None
    if done.returncode != 0:
        raise RuntimeError(
            f"git config --get-regexp failed with status {done.returncode}: "
            f"{done.stderr.decode('utf-8', errors='replace').strip()}"
        )
    remotes: list[str] = []
    for item in done.stdout.split(b"\0"):
        if not item:
            continue
        key_bytes, sep, val_bytes = item.partition(b"\n")
        if not sep:
            continue
        val = val_bytes.decode("utf-8", errors="replace").strip().lower()
        if val not in ("true", "1", "yes", "on"):
            continue
        key = key_bytes.decode("utf-8", errors="replace")
        if key.startswith("remote.") and key.endswith(".promisor"):
            remote_name = key[len("remote.") : -len(".promisor")]
            if remote_name:
                remotes.append(remote_name)
    if not remotes:
        return None
    return "origin" if "origin" in remotes else remotes[0]


def _missing_blobs(git_dir: str, unique_shas: Sequence[str]) -> list[str]:
    if not unique_shas:
        return []
    env = dict(os.environ)
    env["GIT_NO_LAZY_FETCH"] = "1"
    payload = "".join(f"{sha}\n" for sha in unique_shas).encode("ascii")
    done = subprocess.run(
        ["git", "-C", git_dir, "cat-file", "--batch-check=%(objectname) %(objecttype)"],
        input=payload,
        stdout=subprocess.PIPE,
        env=env,
        check=True,
    )
    lines = done.stdout.splitlines()
    if len(lines) != len(unique_shas):
        raise RuntimeError(
            f"unexpected line count from git cat-file --batch-check: "
            f"expected {len(unique_shas)}, got {len(lines)}"
        )
    missing: list[str] = []
    for expected_sha, line in zip(unique_shas, lines):
        parts = line.split(b" ")
        if len(parts) != 2 or parts[0] != expected_sha.encode("ascii"):
            raise RuntimeError(
                f"unexpected git cat-file --batch-check line for {expected_sha}: {line!r}"
            )
        if parts[1] == b"missing":
            missing.append(expected_sha)
    return missing


def _prefetch_missing_blobs(git_dir: str, shas: Sequence[str]) -> None:
    unique_shas = list(dict.fromkeys(shas))
    if not unique_shas:
        return
    remote = _promisor_remote(git_dir)
    if remote is None:
        return
    missing = _missing_blobs(git_dir, unique_shas)
    if not missing:
        return
    for start in range(0, len(missing), _FETCH_CHUNK):
        chunk = missing[start : start + _FETCH_CHUNK]
        payload = "".join(f"{sha}\n" for sha in chunk).encode("ascii")
        subprocess.run(
            [
                "git",
                "-C",
                git_dir,
                "-c",
                "fetch.negotiationAlgorithm=noop",
                "fetch",
                "-q",
                remote,
                "--no-tags",
                "--no-write-fetch-head",
                "--recurse-submodules=no",
                "--filter=blob:none",
                "--stdin",
            ],
            input=payload,
            check=True,
        )


def _read_exact(stream: _ByteReader, size: int) -> bytes:
    chunks: list[bytes] = []
    remaining = size
    while remaining > 0:
        chunk = stream.read(remaining)
        if not chunk:
            raise RuntimeError(f"unexpected EOF reading git blob ({remaining} bytes short)")
        chunks.append(chunk)
        remaining -= len(chunk)
    return b"".join(chunks)


def _read_git_blobs(git_dir: str, shas: Sequence[str]) -> dict[str, str]:
    unique_shas = list(dict.fromkeys(shas))
    if not unique_shas:
        return {}
    _prefetch_missing_blobs(git_dir, unique_shas)
    payload = "".join(f"{sha}\n" for sha in unique_shas).encode("ascii")
    proc = subprocess.Popen(
        ["git", "-C", git_dir, "cat-file", "--batch"],
        stdin=subprocess.PIPE,
        stdout=subprocess.PIPE,
    )
    assert proc.stdin is not None and proc.stdout is not None
    texts: dict[str, str] = {}
    completed = False
    try:
        proc.stdin.write(payload)
        proc.stdin.close()
        for expected_sha in unique_shas:
            header = proc.stdout.readline()
            if not header or not header.endswith(b"\n"):
                raise RuntimeError(f"unexpected git cat-file header for {expected_sha}: {header!r}")
            parts = header[:-1].split(b" ")
            if len(parts) != 3 or parts[0] != expected_sha.encode("ascii") or parts[1] != b"blob":
                raise RuntimeError(f"unexpected git cat-file header for {expected_sha}: {header!r}")
            size = int(parts[2])
            if size < 0:
                raise RuntimeError(f"negative git blob size for {expected_sha}: {size}")
            body = _read_exact(proc.stdout, size)
            trailing = _read_exact(proc.stdout, 1)
            if trailing != b"\n":
                raise RuntimeError(f"missing trailing LF after git blob {expected_sha}")
            texts[expected_sha] = body.decode("utf-8")
        if proc.stdout.read(1):
            raise RuntimeError("unexpected trailing bytes from git cat-file --batch")
        completed = True
    finally:
        for stream in (proc.stdin, proc.stdout):
            try:
                stream.close()
            except OSError:
                pass
        if not completed:
            try:
                proc.kill()
            except OSError:
                pass
        rc = proc.wait()
    if rc != 0:
        raise RuntimeError(f"git cat-file --batch exited with status {rc}")
    return texts


def _git_tree_regular_blobs(
    git_dir: str, commit: str, paths: Sequence[str]
) -> dict[str, str]:
    raw = _git_bytes(git_dir, "ls-tree", "-r", "-z", commit, "--", *paths)
    if not raw:
        return {}
    entries = raw.split(b"\0")
    if entries[-1] != b"":
        raise RuntimeError("unexpected non-NUL-terminated git ls-tree output")
    entries.pop()
    blobs: dict[str, str] = {}
    for entry in entries:
        header, sep, path_bytes = entry.partition(b"\t")
        if not sep:
            raise RuntimeError(f"unexpected git ls-tree entry: {entry!r}")
        parts = header.split(b" ")
        if len(parts) != 3:
            raise RuntimeError(f"unexpected git ls-tree header: {header!r}")
        mode, obj_type, sha_bytes = parts
        if mode not in _REGULAR_MODES or obj_type != b"blob":
            continue
        sha = sha_bytes.decode("ascii")
        if _SHA.fullmatch(sha) is None:
            raise RuntimeError(f"unexpected blob sha in ls-tree: {sha!r}")
        rel_path = os.fsdecode(path_bytes)
        if any(_skip_dir(part) for part in rel_path.split("/")[:-1]):
            continue
        blobs[rel_path] = sha
    return blobs


def program_inputs_from_git(
    git_dir: str,
    commit: str,
    targets: Sequence[ExecutableTarget | str],
) -> ProgramInputs:
    """Compute transitive Dune inputs for `targets` from a Git commit tree.

    When the commit holds neither `dune-project` nor any `dune` file under the
    library roots (e.g. a minimal non-Dune test fixture repository), returns an
    empty `ProgramInputs`. Otherwise fails closed if any target is missing or
    any `dune` file cannot be parsed.
    """
    resolved_targets = _normalize_targets(targets)
    roots = _search_roots(resolved_targets)
    query_paths: list[str] = ["dune-project", *roots]
    if any(t.directory == "." for t in resolved_targets):
        query_paths.append("dune")
    regular_blobs = _git_tree_regular_blobs(git_dir, commit, tuple(dict.fromkeys(query_paths)))

    has_dune_project = "dune-project" in regular_blobs
    dune_paths = sorted(
        path for path in regular_blobs if path == "dune" or path.endswith("/dune")
    )
    if not has_dune_project and not dune_paths:
        return ProgramInputs(directories=(), files=(), module_prefixes=())

    parsed_cache: dict[str, list[list[Sexp]]] = {}

    def ensure_parsed(paths_to_load: Sequence[str]) -> None:
        needed_paths = [p for p in dict.fromkeys(paths_to_load) if p not in parsed_cache]
        if not needed_paths:
            return
        shas = [regular_blobs[p] for p in needed_paths]
        texts = _read_git_blobs(git_dir, shas)
        for path in needed_paths:
            parsed_cache[path] = parse_forms(texts[regular_blobs[path]])

    ensure_parsed(dune_paths)

    forms_by_dir: dict[str, list[list[Sexp]]] = {}
    included_by_dir: dict[str, tuple[str, ...]] = {}

    def expand_includes(rel_path: str, ancestors: tuple[str, ...], out_forms: list[list[Sexp]], out_inc: list[str], *, is_root: bool) -> None:
        if rel_path in ancestors:
            raise StanzaError("include cycle: " + " -> ".join((*ancestors, rel_path)))
        if rel_path not in regular_blobs:
            raise StanzaError(f"cannot read {rel_path} in {commit}")
        ensure_parsed((rel_path,))
        if not is_root:
            out_inc.append(rel_path)
        forms = parsed_cache[rel_path]
        out_forms.extend(forms)
        include_targets: list[str] = []
        parent_dir = posixpath.dirname(rel_path)
        for form in forms:
            if form[0] != "include":
                continue
            target = form[1] if len(form) == 2 else None
            if not isinstance(target, str) or _VAR_RE.search(target):
                raise StanzaError(f"unsupported include in {rel_path}: {form}")
            joined = posixpath.normpath(posixpath.join(parent_dir, target)) if parent_dir else posixpath.normpath(target)
            if joined == ".." or joined.startswith("../") or joined.startswith("/"):
                raise StanzaError(f"include escapes repository root in {rel_path}: {target!r}")
            include_targets.append(joined)
        if include_targets:
            missing_in_tree = [p for p in include_targets if p not in regular_blobs]
            if missing_in_tree:
                extra = _git_tree_regular_blobs(git_dir, commit, missing_in_tree)
                regular_blobs.update(extra)
                still_missing = [p for p in missing_in_tree if p not in regular_blobs]
                if still_missing:
                    raise StanzaError(f"cannot read {still_missing[0]} in {commit}")
            ensure_parsed(include_targets)
            for inc_path in include_targets:
                expand_includes(inc_path, (*ancestors, rel_path), out_forms, out_inc, is_root=False)

    for dune_path in dune_paths:
        rel_dir = posixpath.dirname(dune_path) or "."
        collected: list[list[Sexp]] = []
        included: list[str] = []
        expand_includes(dune_path, (), collected, included, is_root=True)
        forms_by_dir[rel_dir] = collected
        if included:
            included_by_dir[rel_dir] = tuple(dict.fromkeys(included))

    return compute_program_inputs(
        forms_by_dir, resolved_targets, included_files_by_dir=included_by_dir
    )
