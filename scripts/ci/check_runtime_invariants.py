#!/usr/bin/env python3
"""Static runtime invariant guard for jeong-sik/masc.

Enforces three repository-wide rules on new/modified code:

  - MASC-FFI-001: C stubs invoking blocking syscalls must release the OCaml
    domain lock via ``caml_enter_blocking_section()`` (or
    ``caml_release_runtime_system()`` before the call) inside the function
    body. Without it the calling systhread holds the domain lock while
    blocked, stalling every fiber on that domain.
  - MASC-ENV-002: Direct ``Unix.putenv`` is forbidden outside
    ``lib/config/config_boot_overrides.ml`` (and test code). Configuration
    must flow through the typed source projection so the origin of every
    environment value is known.
  - MASC-EIO-003: A catch-all ``try ... with exn -> ...`` arm in an Eio
    context must either re-raise ``Eio.Cancel.Cancelled`` explicitly or
    sit below a ``Cancelled`` arm in the same ``with`` block. Swallowing
    cancellation breaks cooperative shutdown.

Legacy violations already present on ``main`` are recorded in
``config/runtime-invariants-baseline.json`` as per-key counts (a ratchet).
The check fails when the scan finds more violations for a key
``(rule_id, path, signature)`` than the baseline allows, so existing code
keeps building while every *new* violation — including a second
occurrence of an already-known key — is blocked. Fixing a violation
lowers its count, and ``--write-baseline`` then shrinks the baseline.

An explicit escape hatch for a deliberate, reviewed exception is a
comment marker on the violation line (or the line directly above or
below it). Two markers are honored:

- ``masc-invariant: allow`` — a deliberate exception (reviewed in the PR);
- ``cancel-guard-ok`` — the repository's established convention (dozens of
  existing uses) meaning "this handler performs no Eio operation, so
  cancellation cannot arrive here," guarded by a reason after the colon
  (e.g. ``cancel-guard-ok: Unix.close performs no Eio operation``).

This script is a heuristic lint, not a proof. It may miss bugs (for
example a blocking call inside a helper function called by a CAMLprim
entry point), so review remains required; the goal is to make the known
recurrence classes impossible to reintroduce silently.
"""

from __future__ import annotations

import argparse
import json
import pathlib
import re
import sys
from dataclasses import dataclass

RULE_FFI = "MASC-FFI-001"
RULE_ENV = "MASC-ENV-002"
RULE_EIO = "MASC-EIO-003"

ALLOW_MARKERS = ("masc-invariant: allow", "cancel-guard-ok")

BLOCKING_C_CALLS = (
    "statvfs",
    "fstatvfs",
    "stat",
    "lstat",
    "fstat",
    "open",
    "openat",
    "read",
    "write",
    "pread",
    "pwrite",
    "fsync",
    "fdatasync",
    "flock",
    "fcntl",
    "rename",
    "unlink",
    "mkdir",
    "rmdir",
    "opendir",
    "readdir",
    "realpath",
    "clonefile",
    "copy_file_range",
    "sendfile",
    "connect",
    "accept",
    "recv",
    "send",
    "poll",
    "select",
    "nanosleep",
    "sleep",
    "usleep",
    "waitpid",
    "sqlite3_step",
    "sqlite3_exec",
    "sqlite3_open",
    "sqlite3_open_v2",
    "sqlite3_prepare_v2",
)

C_FUNC_START_RE = re.compile(r"\bCAMLprim\s+value\s+([A-Za-z0-9_]+)\s*\(")
BLOCKING_CALL_RE = re.compile(
    r"\b(" + "|".join(BLOCKING_C_CALLS) + r")\s*\("
)
ENTER_BLOCKING_RE = re.compile(
    r"\b(caml_enter_blocking_section|caml_release_runtime_system)\s*\(\s*\)"
)

PUTENV_RE = re.compile(r"\bUnix\.putenv\b")
ALLOWED_PUTENV_FILES = frozenset({"lib/config/config_boot_overrides.ml"})

SKIP_DIR_NAMES = frozenset({"_build", ".git", "node_modules", ".opam", "_opam"})
SCAN_SUBDIRS = ("lib", "bin", "packages")


@dataclass(frozen=True, slots=True)
class Violation:
    rule_id: str
    path: str
    line: int
    message: str
    signature: str

    def baseline_key(self) -> dict[str, str]:
        return {
            "rule_id": self.rule_id,
            "path": self.path,
            "signature": self.signature,
        }


def _is_allowed_line(lines: list[str], lineno: int) -> bool:
    """True when an allow marker covers this line.

    The marker may sit on the violation line itself, the line directly
    above it (a preceding comment), or the line directly below it (an arm
    body that starts on the next line).
    """
    for idx in (lineno - 1, lineno - 2, lineno):
        if 0 <= idx < len(lines) and any(
            marker in lines[idx] for marker in ALLOW_MARKERS
        ):
            return True
    return False


def strip_c_comments_and_strings(src: str) -> str:
    """Blank C comments and string contents, preserving newlines."""
    out: list[str] = []
    i, n = 0, len(src)
    while i < n:
        if src[i : i + 2] == "//":
            while i < n and src[i] != "\n":
                out.append(" ")
                i += 1
        elif src[i : i + 2] == "/*":
            out.extend([" ", " "])
            i += 2
            while i < n and src[i : i + 2] != "*/":
                out.append("\n" if src[i] == "\n" else " ")
                i += 1
            if i < n:
                out.extend([" ", " "])
                i += 2
        elif src[i] == '"':
            out.append(" ")
            i += 1
            while i < n and src[i] != '"':
                if src[i] == "\\" and i + 1 < n:
                    out.append("\n" if src[i + 1] == "\n" else " ")
                    out.append(" ")
                    i += 2
                    continue
                out.append("\n" if src[i] == "\n" else " ")
                i += 1
            if i < n:
                out.append(" ")
                i += 1
        else:
            out.append(src[i])
            i += 1
    return "".join(out)


def strip_ocaml_comments_and_strings(src: str) -> str:
    """Blank nested OCaml comments and string contents, preserving newlines.

    After this transform, ``Unix.putenv`` occurrences inside comments or
    string literals are gone, while line numbers are preserved.
    """
    out: list[str] = []
    i, n, depth = 0, len(src), 0
    while i < n:
        if src[i : i + 2] == "(*":
            depth += 1
            out.extend([" ", " "])
            i += 2
        elif depth > 0 and src[i : i + 2] == "*)":
            depth -= 1
            out.extend([" ", " "])
            i += 2
        elif depth > 0:
            out.append("\n" if src[i] == "\n" else " ")
            i += 1
        elif src[i] == '"':
            out.append(" ")
            i += 1
            while i < n and src[i] != '"':
                if src[i] == "\\" and i + 1 < n:
                    out.append("\n" if src[i + 1] == "\n" else " ")
                    out.append(" ")
                    i += 2
                    continue
                out.append("\n" if src[i] == "\n" else " ")
                i += 1
            if i < n:
                out.append(" ")
                i += 1
        else:
            out.append(src[i])
            i += 1
    return "".join(out)


def _function_body(cleaned: str, match_end: int) -> tuple[int, int]:
    """Byte range of the function body opened after ``match_end``.

    Returns ``(open, close)`` indices of the opening/closing braces, or
    ``(-1, -1)`` when no brace block follows (e.g. a declaration).
    """
    brace_open = cleaned.find("{", match_end)
    if brace_open == -1:
        return (-1, -1)
    depth = 0
    for idx in range(brace_open, len(cleaned)):
        ch = cleaned[idx]
        if ch == "{":
            depth += 1
        elif ch == "}":
            depth -= 1
            if depth == 0:
                return (brace_open, idx)
    return (brace_open, len(cleaned) - 1)


def check_c_ffi_stub(rel_path: str, content: str) -> list[Violation]:
    """Flag CAMLprim bodies that call blocking syscalls without releasing
    the domain lock. Each blocking call is reported separately so a new
    call is a new baseline key even inside an already-known function."""
    findings: list[Violation] = []
    cleaned = strip_c_comments_and_strings(content)
    original_lines = content.splitlines()
    for match in C_FUNC_START_RE.finditer(cleaned):
        fn_name = match.group(1)
        open_idx, close_idx = _function_body(cleaned, match.end())
        if open_idx == -1:
            continue
        body = cleaned[open_idx : close_idx + 1]
        if ENTER_BLOCKING_RE.search(body):
            continue
        body_line0 = cleaned.count("\n", 0, open_idx)
        for bm in BLOCKING_CALL_RE.finditer(body):
            lineno = body_line0 + body.count("\n", 0, bm.start()) + 1
            if _is_allowed_line(original_lines, lineno):
                continue
            call = bm.group(1)
            findings.append(
                Violation(
                    rule_id=RULE_FFI,
                    path=rel_path,
                    line=lineno,
                    message=(
                        f"C stub `{fn_name}` calls blocking syscall `{call}()` "
                        "without `caml_enter_blocking_section()`"
                    ),
                    signature=f"{fn_name}:{call}",
                )
            )
    return findings


def _is_test_path(rel_path: str) -> bool:
    parts = pathlib.PurePosixPath(rel_path).parts
    if "test" in parts:
        return True
    return pathlib.PurePosixPath(rel_path).name.startswith("test_")


def check_ocaml_putenv(rel_path: str, content: str) -> list[Violation]:
    """Flag direct ``Unix.putenv`` outside the allowed config module."""
    if rel_path in ALLOWED_PUTENV_FILES or _is_test_path(rel_path):
        return []
    cleaned = strip_ocaml_comments_and_strings(content)
    original_lines = content.splitlines()
    findings: list[Violation] = []
    for match in PUTENV_RE.finditer(cleaned):
        lineno = cleaned.count("\n", 0, match.start()) + 1
        if _is_allowed_line(original_lines, lineno):
            continue
        snippet = original_lines[lineno - 1].strip()
        msg = (
            "Direct `Unix.putenv` is forbidden outside "
            "`lib/config/config_boot_overrides.ml`; use `put_process_env`."
        )
        findings.append(
            Violation(
                rule_id=RULE_ENV,
                path=rel_path,
                line=lineno,
                message=msg,
                signature=f"line:{snippet[:120]}",
            )
        )
    return findings


TRY_RE = re.compile(r"\btry\b")
WITH_RE = re.compile(r"\bwith\b")
EXCEPTION_VAR_RE = re.compile(
    r"(?:\|\s*|with\s+)exception\s+([a-z_][A-Za-z0-9_']*|_)\s*->"
)
ARM_HEAD_RE = re.compile(r"\|\s*([A-Za-z_][A-Za-z0-9_']*)\s*->")
FIRST_ARM_RE = re.compile(
    r"^\s*(?:\|\s*)?([a-z_][A-Za-z0-9_']*|_)\s*->"
)
TRY_BLOCK_END_RE = re.compile(
    r"\n\s*(?:let\s+rec\s+|let\s+|and\s+|rec\s+|type\s+|module\s+|"
    r"include\s+|open\s+|exception\s+|val\s+)"
)
TRY_SPAN_LIMIT = 3000
RE_RAISE_RE = re.compile(r"\braise\b|raise_|reraise")
MATCH_RE = re.compile(r"\bmatch\b")


def _try_with_positions(cleaned: str) -> list[int]:
    """End offsets of ``with`` clauses that close a ``try`` (not ``match``).

    A ``try``/``with`` pair is matched in textual order, so a counting
    stack suffices: each ``try`` pushes, each ``with`` pops when a push is
    pending. Value-pattern arms of a plain ``match ... with`` (``| value
    -> value``) are not exception handlers and must not be flagged.
    """
    events: list[tuple[int, str]] = [
        (m.start(), "try") for m in TRY_RE.finditer(cleaned)
    ] + [(m.start(), "with") for m in WITH_RE.finditer(cleaned)]
    events.sort()
    pending = 0
    result: list[tuple[int, int]] = []
    for pos, kind in events:
        if kind == "try":
            pending += 1
        elif pending > 0:
            pending -= 1
            result.append((pos, pos + len("with")))
    return result


def _enclosing_with(cleaned: str, pos: int) -> int | None:
    prev = None
    for m in WITH_RE.finditer(cleaned, 0, pos):
        prev = m.start()
    return prev


def check_ocaml_cancelled_swallow(
    rel_path: str, content: str
) -> list[Violation]:
    """Flag catch-all exception arms that swallow ``Eio.Cancel.Cancelled``.

    Two shapes are caught:

    - ``| exception VAR ->`` under a ``match ... with`` (a bare variable
      pattern catches every exception, cancellation included);
    - catch-all arms under ``try ... with`` (``with VAR ->`` or
      ``| VAR ->`` chains).

    An arm is excused when its body itself mentions ``Cancelled`` or
    re-raises, when an earlier arm of the same ``with`` block mentions
    ``Cancelled``, or when a ``masc-invariant: allow`` marker covers it.
    Plain value patterns of a ``match`` are ignored.
    """
    if _is_test_path(rel_path):
        return []
    if "Eio" not in content and "eio" not in rel_path:
        return []
    cleaned = strip_ocaml_comments_and_strings(content)
    original_lines = content.splitlines()
    findings: list[Violation] = []

    def excused(pos: int, body: str) -> bool:
        if "Cancelled" in body:
            return True
        if RE_RAISE_RE.search(body):
            return True
        with_pos = _enclosing_with(cleaned, pos)
        if with_pos is not None and "Cancelled" in cleaned[with_pos:pos]:
            return True
        lineno = cleaned.count("\n", 0, pos) + 1
        return _is_allowed_line(original_lines, lineno)

    def add(pos: int, var: str) -> None:
        lineno = cleaned.count("\n", 0, pos) + 1
        msg = (
            "Catch-all exception handler `" + var + "` must re-raise "
            "`Eio.Cancel.Cancelled` explicitly or sit below a `Cancelled` arm."
        )
        findings.append(
            Violation(
                rule_id=RULE_EIO,
                path=rel_path,
                line=lineno,
                message=msg,
                signature=f"arm:{var}",
            )
        )

    # Pattern A: `| exception VAR ->` (match-with exception catch-all).
    for m in EXCEPTION_VAR_RE.finditer(cleaned):
        var = m.group(1)
        body = cleaned[m.end() : m.end() + 1500]
        if not excused(m.start(), body):
            add(m.start(), var)

    # Pattern B: catch-all arms under `try ... with`.
    for with_start, with_end in _try_with_positions(cleaned):
        end = min(len(cleaned), with_end + TRY_SPAN_LIMIT)
        tail = TRY_BLOCK_END_RE.search(cleaned, with_end)
        if tail is not None:
            end = min(end, tail.start())
        span = cleaned[with_end:end]
        # A `try` wrapping a `match` makes the counting stack attribute
        # the match's arms to the try span (value patterns like
        # `| opened ->` would be flagged as exception handlers). Textual
        # analysis cannot resolve the nesting, so spans containing a
        # nested `match` are skipped for Pattern B; Pattern A still
        # covers `| exception VAR ->` arms anywhere in the file.
        if MATCH_RE.search(span):
            continue
        arms = list(ARM_HEAD_RE.finditer(span))
        heads: list[tuple[int, int, str]] = []
        first = FIRST_ARM_RE.search(span)
        if first is not None:
            heads.append((with_end + first.start(), with_end + first.end(),
                          first.group(1)))
        for am in arms:
            heads.append((with_end + am.start(), with_end + am.end(),
                          am.group(1)))
        heads.sort()
        for idx, (arm_start, arm_end, var) in enumerate(heads):
            if var[:1].isupper() or var == "exception":
                continue
            body_end = heads[idx + 1][0] if idx + 1 < len(heads) else end
            body = cleaned[arm_end:body_end]
            if not excused(arm_start, body):
                add(arm_start, var)
    findings.sort(key=lambda v: (v.line, v.signature))
    return findings


def iter_repo_files(root: pathlib.Path) -> list[pathlib.Path]:
    found: list[pathlib.Path] = []
    for sub in SCAN_SUBDIRS:
        base = root / sub
        if not base.exists():
            continue
        for p in sorted(base.rglob("*")):
            if not p.is_file() or p.suffix not in {".c", ".ml"}:
                continue
            if SKIP_DIR_NAMES & set(p.parts):
                continue
            found.append(p)
    return found


def scan_repo(root: pathlib.Path) -> list[Violation]:
    found: list[Violation] = []
    for path in iter_repo_files(root):
        rel = path.relative_to(root).as_posix()
        try:
            content = path.read_text(encoding="utf-8", errors="strict")
        except (OSError, UnicodeDecodeError):
            continue
        if path.suffix == ".c":
            found.extend(check_c_ffi_stub(rel, content))
        elif path.suffix == ".ml":
            found.extend(check_ocaml_putenv(rel, content))
            found.extend(check_ocaml_cancelled_swallow(rel, content))
    return found


def load_baseline(path: pathlib.Path) -> dict[tuple[str, str, str], int]:
    """Per-key allowed violation counts from the ratchet baseline."""
    if not path.exists():
        print(f"warning: baseline {path} not found; treating as empty",
              file=sys.stderr)
        return {}
    data = json.loads(path.read_text(encoding="utf-8"))
    counts: dict[tuple[str, str, str], int] = {}
    for entry in data.get("violations", []):
        key = (entry["rule_id"], entry["path"], entry["signature"])
        counts[key] = counts.get(key, 0) + int(entry.get("count", 1))
    return counts


def write_baseline(path: pathlib.Path, violations: list[Violation]) -> None:
    counts: dict[tuple[str, str, str], int] = {}
    for v in violations:
        key = (v.rule_id, v.path, v.signature)
        counts[key] = counts.get(key, 0) + 1
    payload = {
        "version": 2,
        "note": (
            "Ratchet for scripts/ci/check_runtime_invariants.py. Counts are "
            "legacy violations on main; the check fails when the scan finds "
            "more violations for a key than the count allows, so adding an "
            "occurrence of an already-known violation is blocked too. "
            "Regenerate with --write-baseline after a fix."
        ),
        "violations": [
            {"rule_id": r, "path": p, "signature": s, "count": c}
            for (r, p, s), c in sorted(counts.items())
        ],
    }
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_text(
        json.dumps(payload, indent=2, ensure_ascii=False) + "\n",
        encoding="utf-8",
    )


def main() -> int:
    parser = argparse.ArgumentParser(
        description="Fail on new runtime-invariant violations."
    )
    parser.add_argument("--root", default=".", help="Repository root")
    parser.add_argument(
        "--baseline",
        default="config/runtime-invariants-baseline.json",
        help="Ratchet baseline JSON (relative to --root unless absolute)",
    )
    parser.add_argument(
        "--write-baseline",
        action="store_true",
        help="Regenerate the baseline from the current scan and exit 0",
    )
    args = parser.parse_args()
    root = pathlib.Path(args.root).resolve()
    baseline_path = pathlib.Path(args.baseline)
    if not baseline_path.is_absolute():
        baseline_path = root / args.baseline
    violations = scan_repo(root)
    if args.write_baseline:
        write_baseline(baseline_path, violations)
        counts: dict[str, int] = {}
        for v in violations:
            counts[v.rule_id] = counts.get(v.rule_id, 0) + 1
        detail = ", ".join(
            f"{k}={counts[k]}" for k in sorted(counts)
        ) or "none"
        print(f"baseline written to {baseline_path} ({detail})")
        return 0
    allowed = load_baseline(baseline_path)
    found: dict[tuple[str, str, str], int] = {}
    for v in violations:
        key = (v.rule_id, v.path, v.signature)
        found[key] = found.get(key, 0) + 1
    over = {
        key: (found.get(key, 0), count)
        for key, count in allowed.items()
        if found.get(key, 0) > count
    }
    over.update(
        {key: (n, 0) for key, n in found.items() if key not in allowed}
    )
    if over:
        print(
            "runtime invariants: NEW violations beyond the baseline:",
            file=sys.stderr,
        )
        for key in sorted(over):
            rule_id, path, signature = key
            actual, limit = over[key]
            print(
                f"  [{rule_id}] {path} ({signature}): "
                f"found {actual}, baseline allows {limit}",
                file=sys.stderr,
            )
            for v in violations:
                if (v.rule_id, v.path, v.signature) == key:
                    print(f"    {v.path}:{v.line}: {v.message}",
                          file=sys.stderr)
        print(
            "Fix them, or mark a deliberate exception with "
            "`masc-invariant: allow`, or regenerate the baseline.",
            file=sys.stderr,
        )
        return 1
    print(
        f"runtime invariants: ok ({len(violations)} legacy violations "
        "ratcheted in baseline)"
    )
    return 0


if __name__ == "__main__":
    sys.exit(main())
