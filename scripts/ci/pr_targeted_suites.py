#!/usr/bin/env python3
"""Select runnable OCaml suites for a NUL-delimited PR path list on stdin."""

import argparse
import os
from pathlib import Path
import re
import sys

from targeted_suites import enumerate_suites


MODULE_ROOTS = {"bin", "lib", "packages", "test", "tools"}
OCAML_SUFFIXES = {".ml", ".mli"}


# This integration suite calls Runtime and uses a fake Claude Code process.
# Its assertions cover Runtime_claude_code even though the test only names
# that module in documentation.
INTEGRATION_DEPENDENCIES = {
    "Runtime_claude_code": ("test_verifier_official_client",),
}

# Retain identifiers, but consume strings, quoted strings and character
# literals whole. Track comment depth because OCaml comments can nest.
OCAML_TOKENS = re.compile(
    r'\(\*|\*\)|"(?:\\[\s\S]|[^"\\])*"|'
    r"\{([a-z_]*)\|[\s\S]*?\|\1\}|"
    r"'(?:\\(?:[0-9]{3}|x[0-9a-fA-F]{2}|o[0-7]{3}|.)|[^'\\\n])'|"
    r"[A-Za-z_][A-Za-z_0-9']*"
)


def module_references(source):
    comment_depth = 0
    for match in OCAML_TOKENS.finditer(source):
        token = match.group()
        if token == "(*":
            comment_depth += 1
        elif token == "*)" and comment_depth:
            comment_depth -= 1
        elif comment_depth == 0 and "A" <= token[0] <= "Z":
            yield token


def changed_module(path):
    name = path.stem
    return name[0].upper() + name[1:]


def select_suites(repo_root, changed_paths):
    # Match module names directly in suite sources without walking dependencies.
    changed = set(changed_paths)
    modules = {
        changed_module(path)
        for path in changed
        if path.parts[0] in MODULE_ROOTS and path.suffix in OCAML_SUFFIXES
    }
    if not modules and not any(path.suffix in OCAML_SUFFIXES for path in changed):
        return {}

    declared = {
        suite: module
        for module in modules
        for suite in INTEGRATION_DEPENDENCIES.get(module, ())
    }
    selected = {}
    for suite in enumerate_suites(repo_root, system="linux"):
        # Root test suite names are unqualified; nested ones use their path.
        source = Path(f"{suite}.ml") if "/" in suite else Path("test", f"{suite}.ml")
        reasons = set()
        if source in changed or source.with_suffix(".mli") in changed:
            reasons.add("changed test")
        if suite in declared:
            reasons.add(f"{declared[suite]} (declared integration dependency)")
        absolute_source = repo_root / source
        if modules and absolute_source.is_file():
            reasons.update(modules.intersection(module_references(
                absolute_source.read_text(encoding="utf-8")
            )))
        if reasons:
            selected[suite] = sorted(reasons)
    return selected


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--repo-root", type=Path, default=Path("."))
    args = parser.parse_args()
    paths = [Path(os.fsdecode(path)) for path in sys.stdin.buffer.read().split(b"\0") if path]
    selected = select_suites(args.repo_root, paths)
    outside_scope = sorted({
        path for path in paths
        if path.suffix in OCAML_SUFFIXES and path.parts[0] not in MODULE_ROOTS
    })
    if outside_scope:
        # Keep diff paths on one line and escape GitHub workflow command syntax.
        names = ", ".join(ascii(str(path)).replace("%", "%25") for path in outside_scope)
        print(f"::warning::OCaml paths outside targeted suite selection: {names}",
              file=sys.stderr)
    print(f"Selected {len(selected)} OCaml suite(s)", file=sys.stderr)
    for suite, reasons in selected.items():
        print(f"  {suite}: {', '.join(reasons)}", file=sys.stderr)
    print(",".join(selected))


if __name__ == "__main__":
    main()
