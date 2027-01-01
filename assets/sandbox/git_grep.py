"""Execute's commit search. This runs in the Keeper's chosen sandbox.

Git before 2.55 can contact a promisor once per missing file in git grep.
Select paths on the named tree before fetching. A missing tree, a failed
fetch or another missing object must not turn into a partial answer.
"""

import json
import os
import subprocess
import sys


def fail(message):
    print("git_grep:", message, file=sys.stderr)
    raise SystemExit(2)


def search(query):
    if not isinstance(query, dict) or set(query) != {"commit", "pattern", "paths"}:
        fail("expected commit, pattern and paths")
    commit, pattern, paths = query["commit"], query["pattern"], query["paths"]
    if not isinstance(paths, list) or not paths:
        fail("choose at least one path")
    if not all(isinstance(s, str) and s and "\0" not in s for s in [commit, pattern, *paths]):
        fail("commit, pattern and each path must be nonempty strings without NUL")

    git = ["git", "--no-pager", "--no-replace-objects"]
    # Git 2.43 does not know GIT_NO_LAZY_FETCH. Deny protocols as well,
    # including during the final grep, even if the checkout changes.
    local = dict(os.environ, GIT_NO_LAZY_FETCH="1", GIT_ALLOW_PROTOCOL="")

    def read(*args):
        return subprocess.check_output([*git, *args], input=b"", env=local)

    oid = read("rev-parse", "--verify", "--end-of-options", commit + "^{commit}").strip().decode("ascii")
    tree = oid + "^{tree}"

    def absent_objects():
        listing = read("rev-list", "--objects", "--no-object-names", "--missing=print", tree)
        return {line[1:] for line in listing.splitlines() if line.startswith(b"?")}

    # rev-list prunes a directory that does not itself match a glob. Unlike
    # grep, it misses d/sub/b.css for d/*.css. Diff against the empty tree
    # for recursive path selection, without reading the file contents.
    def selected_files():
        empty = read("hash-object", "-t", "tree", "--stdin").strip().decode("ascii")
        raw = read("diff-tree", "-r", "--no-abbrev", "--no-renames", "--raw", "-z",
                   "--no-commit-id", empty, tree, "--", *paths)
        fields = raw.split(b"\0")
        if fields.pop() or len(fields) % 2:
            fail("incomplete tree listing")
        for record in fields[::2]:
            _, mode, _, blob, status = record.split()
            if status != b"A":
                fail("unexpected change in empty-tree comparison")
            if mode in {b"100644", b"100755"}:
                yield blob

    absent = absent_objects()
    needed = absent.intersection(selected_files()) if absent else set()
    if needed:
        if read("config", "--type=bool", "--default=false", "--get", "remote.origin.promisor").strip() != b"true":
            fail("origin is not the promisor for the missing objects")
        # No ref updates or implicit fallback to fetching the default branch.
        # --stdin keeps large sets out of argv, just as Git's promisor does.
        subprocess.run(
            [*git, "-c", "fetch.negotiationAlgorithm=noop", "fetch", "--quiet",
             "--no-tags", "--no-write-fetch-head", "--no-recurse-submodules",
             "--no-auto-maintenance", "--refmap=", "--filter=blob:none", "--stdin", "origin"],
            input=b"\n".join(sorted(needed)) + b"\n", check=True,
        )
        if needed & absent_objects():
            fail("the requested tree is still incomplete after one fetch")

    args = [*git, "grep", "--no-textconv", "--no-color", "-n", "-I", "-E", "-e", pattern, oid, "--", *paths]
    os.execvpe("git", args, local)


if __name__ == "__main__":
    try:
        search(json.loads(sys.argv[1]))
    except subprocess.CalledProcessError as error:
        fail(f"could not prepare the requested tree (Git exit {error.returncode})")
    except (OSError, ValueError) as error:
        fail(str(error))
