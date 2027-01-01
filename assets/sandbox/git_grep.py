"""Execute's commit search. This runs in the Keeper's chosen sandbox.

Git before 2.55 can contact a promisor once per missing file in git grep.
Walk just the named tree with the same pathspecs first. A missing tree, a
failed fetch or another missing object must not turn into a partial answer.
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
        return subprocess.check_output([*git, *args], env=local)

    oid = read("rev-parse", "--verify", "--end-of-options", commit + "^{commit}").strip().decode("ascii")

    def missing():
        listing = read("rev-list", "--objects", "--no-object-names", "--missing=print",
                       oid + "^{tree}", "--", *paths)
        return [line[1:] for line in listing.splitlines() if line.startswith(b"?")]

    needed = missing()
    if needed:
        if read("config", "--type=bool", "--default=false", "--get", "remote.origin.promisor").strip() != b"true":
            fail("origin is not the promisor for the missing objects")
        # No ref updates or implicit fallback to fetching the default branch.
        # --stdin keeps large sets out of argv, just as Git's promisor does.
        subprocess.run(
            [*git, "-c", "fetch.negotiationAlgorithm=noop", "fetch", "--quiet",
             "--no-tags", "--no-write-fetch-head", "--no-recurse-submodules",
             "--no-auto-maintenance", "--refmap=", "--filter=blob:none", "--stdin", "origin"],
            input=b"\n".join(needed) + b"\n", check=True,
        )
        if missing():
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
