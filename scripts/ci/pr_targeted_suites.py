#!/usr/bin/env python3
"""Select runnable OCaml suites for a NUL-delimited PR path list on stdin."""

import argparse
import os
from pathlib import Path
import re
import sys

from targeted_suites import _skip_dir, enumerate_suite_sources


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


def _load_non_test_sources(repo_root, excluded_files):
    sources = []
    for top in sorted(MODULE_ROOTS):
        top_path = repo_root / top
        if not top_path.is_dir():
            continue
        for current, dirnames, filenames in os.walk(top_path):
            dirnames[:] = sorted(d for d in dirnames if not _skip_dir(d))
            current_path = Path(current)
            for filename in sorted(filenames):
                path = current_path / filename
                if path.suffix not in OCAML_SUFFIXES:
                    continue
                rel = path.relative_to(repo_root)
                if rel in excluded_files or rel.with_suffix(".ml") in excluded_files:
                    continue
                sources.append((changed_module(rel), path.read_text(encoding="utf-8", errors="ignore")))
    return sources


def select_suites(repo_root, changed_paths):
    changed = set(changed_paths)
    modules = {
        changed_module(path)
        for path in changed
        if path.parts[0] in MODULE_ROOTS and path.suffix in OCAML_SUFFIXES
    }
    if not modules and not any(path.suffix in OCAML_SUFFIXES for path in changed):
        return {}

    suite_sources = enumerate_suite_sources(repo_root, system="linux")
    declared = {
        suite: module
        for module in modules
        for suite in INTEGRATION_DEPENDENCIES.get(module, ())
    }
    selected_reasons = {}
    suite_ref_index = {}
    covered_modules = set()
    for suite, sources in suite_sources.items():
        reasons = set()
        if suite in declared:
            reasons.add(f"{declared[suite]} (declared integration dependency)")
        refs = set()
        for source in sources:
            if source in changed or source.with_suffix(".mli") in changed:
                reasons.add("changed test")
            absolute_source = repo_root / source
            if modules and absolute_source.is_file():
                source_refs = set(module_references(
                    absolute_source.read_text(encoding="utf-8")
                ))
                refs.update(source_refs)
                direct = modules.intersection(source_refs)
                reasons.update(direct)
                covered_modules.update(direct)
        if modules:
            suite_ref_index[suite] = refs
        if reasons:
            selected_reasons[suite] = reasons

    suite_files = {source for sources in suite_sources.values() for source in sources}
    suite_module_names = {changed_module(source) for source in suite_files}
    uncovered = modules - covered_modules - set(INTEGRATION_DEPENDENCIES) - suite_module_names
    if uncovered:
        non_test_sources = _load_non_test_sources(repo_root, suite_files)
        for seed in sorted(uncovered):
            visited = {seed}
            chains = {seed: seed}
            while chains:
                frontier = set(chains)
                best_via = {}
                for caller_mod, text in non_test_sources:
                    if caller_mod in visited:
                        continue
                    if not any(target in text for target in frontier):
                        continue
                    refs = frontier.intersection(module_references(text))
                    if refs:
                        via = min(refs)
                        prev = best_via.get(caller_mod)
                        if prev is None or via < prev:
                            best_via[caller_mod] = via
                if not best_via:
                    break
                next_chains = {
                    caller_mod: f"{chains[via]} -> {caller_mod}"
                    for caller_mod, via in best_via.items()
                }
                matched_any = False
                for suite, s_refs in suite_ref_index.items():
                    hits = s_refs.intersection(next_chains)
                    if hits:
                        matched_any = True
                        reasons = selected_reasons.setdefault(suite, set())
                        for hit in hits:
                            reasons.add(next_chains[hit])
                if matched_any:
                    break
                visited.update(next_chains)
                chains = next_chains

    return {
        suite: sorted(selected_reasons[suite])
        for suite in suite_sources
        if suite in selected_reasons
    }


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
