#!/usr/bin/env python3
"""Build targets a targeted suite's Dune alias needs before its budget starts.

The targeted runner runs every suite by building its Dune alias:
`@@DIR/runtest-NAME` for a (test)/(tests) stanza, which Dune 3.20+ generates
for each named test, and `@runtest-NAME` for a script declared as
`(rule (alias runtest-NAME) ...)`. Dune evaluates the run itself: the stanza's
(setenv ...), the directory's (env ...), every dependency expression and the
working directory are the ones the root @runtest uses.

Building the alias also compiles whatever its action needs, inside the suite's
timeout. A suite that drives ../bin/main_eio.exe or a Cargo binary can spend
the whole budget compiling (run 41730441832 used 601s of 600s and printed no
"Ran N tests" line). This reader names those targets so the runner builds them
first, outside the budget.

A misread here moves compile time into or out of the budget. It cannot change
a verdict, because Dune still evaluates the action.

    alias_prebuild_deps.py DIR NAME

prints one target per line, relative to the repository root. It exits 1 when
neither a rule carrying (alias runtest-NAME) nor a (test)/(tests) stanza naming
NAME is in DIR/dune or a file it includes.

Targets are the literal paths in the stanza's (deps ...) and every path its
fields name as %{exe:PATH} or %{dep:PATH}. A dependency expression such as
(source_tree DIR) or (glob_files ...) names source files, which Dune copies
inside the action and which need no compile, so it contributes nothing.
"""

from __future__ import annotations

import os
import sys

from targeted_suites import (
    Sexp,
    StanzaError,
    atoms,
    fields,
    included_forms,
    stanza_targets,
    stanza_test_names,
)

REPO_ROOT = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))


def declares(form: Sexp, name: str) -> bool:
    """Whether FORM is the stanza whose alias runs NAME."""
    if not isinstance(form, list) or not form:
        return False
    if form[0] == "rule":
        return any(f"runtest-{name}" in atoms(field) for field in fields(form, "alias"))
    return name in stanza_test_names(form)


def prebuild_targets(suite_dir: str, name: str) -> list[str]:
    dune_file = os.path.join(REPO_ROOT, suite_dir, "dune")
    for form in included_forms(dune_file):
        if declares(form, name):
            return [
                os.path.normpath(os.path.join(suite_dir, target))
                for target in stanza_targets(form, suite_dir)
            ]
    raise StanzaError(
        f"no (rule (alias runtest-{name}) ...) and no (test)/(tests) stanza "
        f"naming {name} in {suite_dir}/dune or its includes"
    )


def main(argv: list[str]) -> int:
    if len(argv) != 3:
        print(__doc__, file=sys.stderr)
        return 2
    suite_dir, name = argv[1], argv[2]
    try:
        targets = prebuild_targets(suite_dir, name)
    except StanzaError as exc:
        print(f"{name}: {exc}", file=sys.stderr)
        return 1
    for target in targets:
        print(target)
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))
