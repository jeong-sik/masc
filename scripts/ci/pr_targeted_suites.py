#!/usr/bin/env python3
"""Select runnable OCaml suites for a NUL-delimited PR path list on stdin."""

import argparse
import os
from pathlib import Path
import re
import sys

from targeted_suites import StanzaError, _skip_dir, atoms, enumerate_suite_sources, fields, included_forms


MODULE_ROOTS = {"bin", "lib", "packages", "test", "tools"}
OCAML_SUFFIXES = {".ml", ".mli"}

# Fixtures that suites share, and no test cases. The type check compiles every
# suite that uses one. A change here comes with the suites it is made for, and
# those are changed tests, so it does not select the rest: 609 suites use
# Masc_test_deps, and a changed comment ran them all (#62573).
SHARED_FIXTURES = Path("test/deps")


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


# A constructor is spelled like a module, and `Error` is both: a change to
# error.ml selected every suite that matches a result (1782 suites, #62568).
# A name is a module when a dot follows it or when it stands where OCaml takes
# only a module: after open, include, `module type of` or `(module`, on the
# right of `module X =`, or alone between the parentheses of an application.
# There the name may end a path, as in `module Log = Masc.Keeper_turn_log`.
DOT_AFTER = re.compile(r"\s*\.")
CLOSING_AFTER = re.compile(r"\s*\)")
PATH_BEFORE = re.compile(r"(?:[A-Z][\w']*\s*\.\s*)+$")
MODULE_KEYWORDS = ("open", "open!", "include", "of", "module")
KEYWORD_BEFORE = re.compile(r"(?<![\w'])(?:open!?|include|of|module)$")
BINDING_BEFORE = re.compile(r"\bmodule\s[^=]*=$")
# How far back to look for the words before a name.
WORDS_BEFORE = 200


def names_a_module(source, start, end):
    if DOT_AFTER.match(source, end):
        return True
    before = source[max(0, start - WORDS_BEFORE):start].rstrip()
    if before.endswith("."):
        before = PATH_BEFORE.sub("", before).rstrip()
    if before.endswith("("):
        before = before[:-1].rstrip()
        applied = before and (before[-1].isalnum() or before[-1] in "_')")
        if applied and CLOSING_AFTER.match(source, end):
            return True
    if before.endswith("="):
        return bool(BINDING_BEFORE.search(before))
    return before.endswith(MODULE_KEYWORDS) and bool(KEYWORD_BEFORE.search(before))


def module_references(source):
    comment_depth = 0
    for match in OCAML_TOKENS.finditer(source):
        token = match.group()
        if token == "(*":
            comment_depth += 1
        elif token == "*)" and comment_depth:
            comment_depth -= 1
        elif (comment_depth == 0 and "A" <= token[0] <= "Z"
              and names_a_module(source, match.start(), match.end())):
            yield token


def changed_module(path):
    name = path.stem
    return name[0].upper() + name[1:]


def _owning_library_wrappers(repo_root):
    wrapper_by_dune_dir = {}
    for top in sorted(MODULE_ROOTS):
        top_path = repo_root / top
        if not top_path.is_dir():
            continue
        for current, dirnames, filenames in os.walk(top_path):
            dirnames[:] = sorted(d for d in dirnames if not _skip_dir(d))
            if "dune" not in filenames:
                continue
            rel_dir = Path(current).relative_to(repo_root).as_posix()
            wrapper = None
            if rel_dir != "lib":
                try:
                    forms = list(included_forms(str(Path(current) / "dune")))
                except (StanzaError, OSError):
                    forms = []
                for form in forms:
                    if not form or form[0] != "library":
                        continue
                    unwrapped = any(atoms(wf) == ["false"] for wf in fields(form, "wrapped"))
                    if unwrapped:
                        wrapper = None
                        break
                    name_fields = fields(form, "name")
                    if name_fields:
                        lib_names = atoms(name_fields[0])
                        if lib_names:
                            wrapper = changed_module(Path(lib_names[0]))
                            break
            wrapper_by_dune_dir[rel_dir] = wrapper

    cache = {}

    def owning_dir(rel_dir):
        if rel_dir in cache:
            return cache[rel_dir]
        cur = rel_dir
        while True:
            if cur in wrapper_by_dune_dir:
                cache[rel_dir] = cur
                return cur
            parent = Path(cur).parent.as_posix()
            if parent == cur:
                cache[rel_dir] = rel_dir
                return rel_dir
            cur = parent

    return owning_dir, wrapper_by_dune_dir


def _build_reverse_caller_index(repo_root, excluded_files):
    owning_dir, wrapper_of_dir = _owning_library_wrappers(repo_root)
    discovered = []
    nodes_by_mod = {}
    for top in sorted(MODULE_ROOTS):
        top_path = repo_root / top
        if not top_path.is_dir():
            continue
        for current, dirnames, filenames in os.walk(top_path):
            dirnames[:] = sorted(d for d in dirnames if not _skip_dir(d))
            current_path = Path(current)
            for filename in sorted(filenames):
                path = current_path / filename
                if path.suffix not in OCAML_SUFFIXES or not path.is_file():
                    continue
                rel = path.relative_to(repo_root)
                if rel in excluded_files or rel.with_suffix(".ml") in excluded_files:
                    continue
                own_dir = owning_dir(rel.parent.as_posix())
                mod_name = changed_module(rel)
                discovered.append((own_dir, mod_name, path))
                nodes_by_mod.setdefault(mod_name, set()).add((own_dir, mod_name))

    known_mods = set(nodes_by_mod)
    rev = {}
    for caller_dir, caller_mod, path in discovered:
        try:
            text = path.read_text(encoding="utf-8", errors="ignore")
        except OSError:
            continue
        raw_refs = set(module_references(text))
        del text
        caller_node = (caller_dir, caller_mod)
        for ref_mod in known_mods.intersection(raw_refs):
            for target_node in nodes_by_mod[ref_mod]:
                if target_node == caller_node:
                    continue
                target_dir = target_node[0]
                wrapper = wrapper_of_dir.get(target_dir)
                if caller_dir == target_dir or wrapper is None or wrapper in raw_refs:
                    rev.setdefault(target_node, set()).add(caller_node)
    return rev, owning_dir, wrapper_of_dir


def select_suites(repo_root, changed_paths):
    changed = set(changed_paths)
    module_paths = {
        path
        for path in changed
        if path.parts and path.parts[0] in MODULE_ROOTS and path.suffix in OCAML_SUFFIXES
        and SHARED_FIXTURES not in path.parents
    }
    modules = {changed_module(path) for path in module_paths}
    if not modules and not any(path.suffix in OCAML_SUFFIXES for path in changed):
        return {}

    suite_sources = enumerate_suite_sources(repo_root, system="linux")
    declared = {}
    for module in modules:
        for suite in INTEGRATION_DEPENDENCIES.get(module, ()):
            declared.setdefault(suite, set()).add(module)
    selected_reasons = {}
    suite_dir_and_refs = {}
    covered_modules = set()
    for suite, sources in suite_sources.items():
        reasons = set()
        for dep_module in declared.get(suite, ()):
            reasons.add(f"{dep_module} (declared integration dependency)")
        entries = []
        for source in sources:
            if source in changed or source.with_suffix(".mli") in changed:
                reasons.add("changed test")
            absolute_source = repo_root / source
            if modules and absolute_source.is_file():
                source_refs = set(module_references(
                    absolute_source.read_text(encoding="utf-8")
                ))
                entries.append((source.parent.as_posix(), source_refs))
                direct = modules.intersection(source_refs)
                reasons.update(direct)
                covered_modules.update(direct)
        if modules:
            suite_dir_and_refs[suite] = entries
        if reasons:
            selected_reasons[suite] = reasons

    suite_files = {source for sources in suite_sources.values() for source in sources}
    covered_integration = {
        module
        for module, suites in INTEGRATION_DEPENDENCIES.items()
        if any(suite in suite_sources for suite in suites)
    }
    raw_uncovered = {
        (path.parent.as_posix(), changed_module(path))
        for path in module_paths
        if path not in suite_files
        and path.with_suffix(".ml") not in suite_files
        and changed_module(path) not in covered_modules
        and changed_module(path) not in covered_integration
    }
    if raw_uncovered:
        rev, owning_dir, wrapper_of_dir = _build_reverse_caller_index(repo_root, suite_files)
        uncovered_nodes = {
            (owning_dir(raw_dir), seed_mod)
            for raw_dir, seed_mod in raw_uncovered
        }
        for seed_node in sorted(uncovered_nodes):
            visited = {seed_node}
            chains = {seed_node: seed_node[1]}
            while chains:
                best_via = {}
                for node in sorted(chains):
                    for caller_node in rev.get(node, ()):
                        if caller_node in visited:
                            continue
                        candidate_chain = f"{chains[node]} -> {caller_node[1]}"
                        prev = best_via.get(caller_node)
                        if prev is None or candidate_chain < prev[1]:
                            best_via[caller_node] = (node, candidate_chain)
                if not best_via:
                    break
                next_chains = {
                    caller_node: chain
                    for caller_node, (_, chain) in best_via.items()
                }
                matched_any = False
                for suite, entries in suite_dir_and_refs.items():
                    for target_node, chain in next_chains.items():
                        target_dir, target_mod = target_node
                        wrapper = wrapper_of_dir.get(target_dir)
                        if any(
                            target_mod in s_refs
                            and (
                                owning_dir(s_dir) == target_dir
                                or wrapper is None
                                or wrapper in s_refs
                            )
                            for s_dir, s_refs in entries
                        ):
                            matched_any = True
                            selected_reasons.setdefault(suite, set()).add(chain)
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
        if path.suffix in OCAML_SUFFIXES and (not path.parts or path.parts[0] not in MODULE_ROOTS)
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
