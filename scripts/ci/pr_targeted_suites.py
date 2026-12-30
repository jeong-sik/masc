#!/usr/bin/env python3
"""Select runnable Dune suites for a NUL-delimited PR path list on stdin."""

import argparse
import os
from pathlib import Path
import subprocess
import sys

from ocaml_module_references import module_references, references_in
from targeted_suites import (
    StanzaError, _skip_dir, atoms, enumerate_suite_sources, fields, included_forms, suites_naming,
)


MODULE_ROOTS = {"bin", "lib", "packages", "test", "tools"}
OCAML_SUFFIXES = {".ml", ".mli"}

# Fixtures that suites share, and no test cases. The type check compiles every
# suite that uses one. A change here comes with the suites it is made for, and
# those are changed tests, so it does not select the rest: 609 suites use
# Masc_test_deps, and a changed comment ran them all (#62573).
SHARED_FIXTURES = Path("test/deps")


# These tests reach the changed module through a process or a GraphQL
# request. A source reference alone cannot identify the operation tested.
INTEGRATION_DEPENDENCIES = {
    "Runtime_claude_code": ("test_verifier_official_client",),
    "Keeper_roster_row": ("test_tui_graphql_keepers_roster",),
    "Graphql_keepers": ("test_graphql_keepers", "test_tui_graphql_keepers_roster"),
}

# A selection larger than this keeps to the suites the pull request edits, the
# ones whose stanza names a file it changes, and the ones declared above for its
# modules. Every suite runs on main at set times (main-scheduled-checks.yml).
# Of 110 passing selections from 2026-12-28 to 2026-12-30, 21 were larger. The
# pull requests had edited 288 of the 5210 suites that ran, and in the 41
# failing runs of those days running those alone would have left one fault in
# product code for main to find.
WIDEST_SELECTION = 60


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


def selection_inputs(repo_root: Path, changed: set[Path]) -> dict[str, set[str]] | None:
    """None only when the declarations alone rule out every suite."""
    named = suites_naming(repo_root, [path.as_posix() for path in changed])
    if named or any(path.suffix in OCAML_SUFFIXES for path in changed):
        return named
    return None


def require_declarations(repo_root: Path) -> None:
    # A sparse checkout can omit a directory altogether. Discovery by walking
    # it would then silently miss even a rule naming a deleted input.
    listed = subprocess.check_output(
        ["git", "ls-files", "-z", "--", "dune", "*/dune"], cwd=repo_root,
    )
    paths = {Path(os.fsdecode(path)) for path in listed.split(b"\0") if path}
    if Path("test/dune") not in paths or not all((repo_root / path).is_file() for path in paths):
        raise StanzaError("incomplete Dune declarations")


def edits(changed, sources):
    return any(source in changed or source.with_suffix(".mli") in changed for source in sources)


def own_suites(repo_root, changed_paths, selected):
    """The part of a selection the change edits, that names a changed file, or that
    is declared for its modules."""
    changed = set(changed_paths)
    named = suites_naming(repo_root, [path.as_posix() for path in changed])
    declared = {
        suite
        for path in changed if path.suffix in OCAML_SUFFIXES
        for suite in INTEGRATION_DEPENDENCIES.get(changed_module(path), ())
    }
    sources = enumerate_suite_sources(repo_root, system="linux")
    return {
        suite: reasons for suite, reasons in selected.items()
        if suite in declared or suite in named or edits(changed, sources[suite])
    }


def select_suites(repo_root, changed_paths):
    changed = set(changed_paths)
    named = selection_inputs(repo_root, changed)
    if named is None:
        return {}
    module_paths = {
        path
        for path in changed
        if path.parts and path.parts[0] in MODULE_ROOTS and path.suffix in OCAML_SUFFIXES
        and SHARED_FIXTURES not in path.parents
    }
    modules = {changed_module(path) for path in module_paths}
    suite_sources = enumerate_suite_sources(repo_root, system="linux")
    declared = {}
    for module in modules:
        for suite in INTEGRATION_DEPENDENCIES.get(module, ()):
            declared.setdefault(suite, set()).add(module)
    selected_reasons = {}
    suite_dir_and_refs = {}
    covered_modules = set()
    for suite, sources in suite_sources.items():
        reasons = set(named.get(suite, ()))
        for dep_module in declared.get(suite, ()):
            reasons.add(f"{dep_module} (declared integration dependency)")
        if edits(changed, sources):
            reasons.add("changed test")
        entries = []
        for source in sources:
            absolute_source = repo_root / source
            if modules and absolute_source.is_file():
                source_refs = references_in(absolute_source)
                entries.append((source.parent.as_posix(), source_refs))
                direct = modules.intersection(source_refs)
                reasons.update(direct)
                covered_modules.update(direct)
        if modules:
            suite_dir_and_refs[suite] = entries
        if reasons:
            selected_reasons[suite] = reasons

    suite_files = {source for sources in suite_sources.values() for source in sources}
    # A named integration covers one path through a module. Keep looking
    # for tests of its callers if no test references the module directly.
    raw_uncovered = {
        (path.parent.as_posix(), changed_module(path))
        for path in module_paths
        if path not in suite_files
        and path.with_suffix(".ml") not in suite_files
        and changed_module(path) not in covered_modules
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
    parser.add_argument("--probe-empty", action="store_true",
                        help="report only selections proved empty without source files")
    parser.add_argument("--into-main", action="store_true",
                        help="the change goes to main, where every suite runs at set times: "
                             f"of more than {WIDEST_SELECTION} suites, print only the pull request's own")
    args = parser.parse_args()
    data = sys.stdin.buffer.read()
    if data and not data.endswith(b"\0"):
        parser.error("incomplete NUL-delimited Git path list")
    paths = [Path(os.fsdecode(path)) for path in data.split(b"\0") if path]
    if args.probe_empty:
        require_declarations(args.repo_root)
        if paths and selection_inputs(args.repo_root, set(paths)) is None:
            print("empty=true")
        return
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
    print(f"Selected {len(selected)} suite(s)", file=sys.stderr)
    for suite, reasons in selected.items():
        print(f"  {suite}: {', '.join(reasons)}", file=sys.stderr)
    if args.into_main and len(selected) > WIDEST_SELECTION:
        own = own_suites(args.repo_root, paths, selected)
        runs = f"runs its own {len(own)}" if own else "edits none of them and runs no OCaml suite"
        note = (f"This change reaches {len(selected)} suites. The pull request {runs}. "
                "Main runs every suite at set times (main-scheduled-checks.yml).")
        print(note, file=sys.stderr)
        if summary := os.environ.get("GITHUB_STEP_SUMMARY"):
            with open(summary, "a", encoding="utf-8") as output:
                output.write(note + "\n")
        selected = own
    print(",".join(selected))


if __name__ == "__main__":
    main()
