#!/usr/bin/env python3
# pyright: strict
"""Name the dashboard sources that read a changed file outside dashboard/.

Vitest follows imports, so it cannot tell that a test opens, say,
config/patch-templates/ with readFileSync. This reads the relative paths
written in dashboard/src and answers with the files that name a changed path
or a folder above it.

Changed paths come NUL-delimited on stdin, relative to the repository root.
The readers go to stdout NUL-delimited, relative to dashboard/. It fails when
the sources name a file whose change would not start the dashboard job.

It reads one line at a time and takes a path that starts with `../`. A test
that finds the repository root first and joins the rest to it goes unseen;
dashboard-bundle-preload.test.ts runs lib/build_commit/probe-commit.sh that way.
So does a path from the working directory when its `resolve(` is a line above.
"""

from __future__ import annotations

import os
import posixpath
import re
import subprocess
import sys
from collections.abc import Iterable, Mapping
from pathlib import Path

ROOT = Path(__file__).resolve().parents[3]
sys.path.append(str(ROOT / "scripts/ci"))
from pr_source_changes import needs_dashboard_check  # noqa: E402

SOURCES = "dashboard/src"
# Changes here select no tests. 118 test files read the music tools, which
# have checks of their own (alphatex-native.yml). schema.graphql changed in 221
# of the 4,742 commits merged in the two weeks to 2026-12-31, and `relay:check`
# compares the dashboard's documents with it.
LEFT_OUT = ("tools/alphatex/", "schema.graphql")
# A test opens a few files under each of these. Starting the job for the whole
# folder would run it on most server changes, so they only select the test
# when the job already runs.
WHOLE_FOLDERS = frozenset({"addons", "lib", "scripts"})
_SCRIPT = re.compile(r"\.(?:ts|tsx|mts|js|mjs)$")
_COMMENT = re.compile(r"\s*(?://|/?\*)")
_RELATIVE = re.compile(r"""['"`]((?:\.\./)+[^'"`\n?$]*)(\$?)""")
# Node resolves these from the working directory, which is dashboard/ for
# Vitest. An import or `import.meta.dirname` starts from the file's own folder.
_FROM_DASHBOARD = re.compile(r"(?:process\.cwd\(\),\s*|\b(?:resolve|join|readFileSync|readdirSync)\(\s*)$")


def outside_paths(source: str, text: str) -> frozenset[str]:
    """The paths outside dashboard/ that `source` names with a leading `../`."""
    found: set[str] = set()
    for line in text.splitlines():
        if _COMMENT.match(line):
            continue
        for match in _RELATIVE.finditer(line):
            # `../fixtures/${name}.json` names a folder.
            written = posixpath.dirname(match[1]) if match[2] else match[1]
            start = "dashboard" if _FROM_DASHBOARD.search(line[:match.start()]) else posixpath.dirname(source)
            path = posixpath.normpath(posixpath.join(start, written))
            # The repository root says nothing about which file is read.
            if path != "." and not path.startswith("..") and path.split("/")[0] != "dashboard":
                found.add(path)
    return frozenset(found)


def reads(root: Path) -> Mapping[str, frozenset[str]]:
    listed = subprocess.run(
        ["git", "-C", str(root), "ls-files", "-z", "--", SOURCES], check=True, capture_output=True,
    ).stdout
    sources = [os.fsdecode(name) for name in listed.split(b"\0") if name]
    named = {
        source: outside_paths(source, (root / source).read_text(encoding="utf-8"))
        for source in sources if _SCRIPT.search(source)
    }
    return {source: paths for source, paths in named.items() if paths}


def readers(changed: Iterable[str], named: Mapping[str, frozenset[str]]) -> list[str]:
    outside = [path for path in changed if not path.startswith(("dashboard/", *LEFT_OUT))]
    return sorted(
        source for source, paths in named.items()
        if any(path == one or path.startswith(f"{one}/") for path in outside for one in paths)
    )


def unlisted(named: Mapping[str, frozenset[str]]) -> list[str]:
    """What the sources read whose change would not start the dashboard job."""
    read = {path for paths in named.values() for path in paths} - WHOLE_FOLDERS
    return sorted(
        path for path in read
        if not path.startswith(LEFT_OUT) and not needs_dashboard_check([path, f"{path}/"])
    )


def main() -> int:
    changed = [os.fsdecode(name) for name in sys.stdin.buffer.read().split(b"\0") if name]
    named = reads(ROOT)
    if missed := unlisted(named):
        print("Add these to DASHBOARD_INPUTS in scripts/ci/pr_source_changes.py, "
              f"since dashboard/src reads them: {', '.join(missed)}", file=sys.stderr)
        return 1
    for source in readers(changed, named):
        sys.stdout.buffer.write(os.fsencode(posixpath.relpath(source, "dashboard")) + b"\0")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
