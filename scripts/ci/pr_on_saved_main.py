#!/usr/bin/env python3
"""Move this checkout onto the main commit the restored Dune cache was built from.

GitHub's merge commit joins a pull request to the main of the moment it was
pushed. The restored cache was built from another main, and every module that
the commits between the two reach is compiled again. One of those commits often
reaches the whole tree: a module added to or removed from a library changes the
list of modules that each module of that library is compiled against. Of 88 type-checks on
2026-12-26, 60 pull requests changed nothing like that themselves; the check
still took almost ten minutes, because main had.

When the saved main is newer, this merges it with the checked-out commit and
checks out the result, so only the pull request's own change is compiled. It
also tests the pull request against a newer main than GitHub's merge commit
does, and one that is known to compile: a cache is saved only after a build
passed.

The checkout stays on GitHub's merge commit, and the reason is printed, when
the saved main is not newer, when the two do not merge, or when their history
is not to be had. That commit is what would be checked without this script.
"""

import argparse
import datetime
from pathlib import Path
import re
import subprocess
import sys
import tempfile

SHA = re.compile(r"[0-9a-f]{40}")
# The history to look for the shared commit in. Fetching all of it took 70 s
# where three days took 4 s, and a cache is hours old, not days.
HISTORY_DAYS = 7
# Nobody reads this commit: the job drops its checkout.
IDENTITY = ("-c", "user.name=ci", "-c", "user.email=ci@localhost")


def git(*args, cwd=None):
    return subprocess.run(["git", *args], cwd=cwd, check=True, capture_output=True, text=True).stdout.strip()


def shared_commit(url, saved, checked_out):
    """The newest commit both have, or None when the fetched history holds none.

    Fetched into a repository of its own: a checkout that turns into a partial
    clone would go to the network for each object a later command misses.
    """
    since = datetime.datetime.now(datetime.timezone.utc) - datetime.timedelta(days=HISTORY_DAYS)
    with tempfile.TemporaryDirectory() as history:
        git("init", "-q", "--bare", history)
        git("fetch", "-q", "--no-tags", "--filter=tree:0", f"--shallow-since={since.isoformat()}",
            url, saved, checked_out, cwd=history)
        found = subprocess.run(["git", "merge-base", saved, checked_out], cwd=history,
                               capture_output=True, text=True)
        if found.returncode not in (0, 1):
            raise subprocess.CalledProcessError(found.returncode, found.args, found.stdout, found.stderr)
        return found.stdout.strip() or None


def merged_tree(url, saved, checked_out, shared):
    """The tree of the two together, or None when they conflict."""
    git("fetch", "-q", "--no-tags", "--depth=1", url, saved, shared)
    merged = subprocess.run(["git", "merge-tree", "--write-tree", f"--merge-base={shared}", saved, checked_out],
                            capture_output=True, text=True)
    if merged.returncode not in (0, 1):
        raise subprocess.CalledProcessError(merged.returncode, merged.args, merged.stdout, merged.stderr)
    return merged.stdout.split("\n", 1)[0] if merged.returncode == 0 else None


def move_onto(saved, remote):
    """What was done, in a sentence for the job's log."""
    checked_out = git("rev-parse", "HEAD")
    url = git("remote", "get-url", remote)
    stays = f"checking {checked_out}, as GitHub merged it: "
    try:
        shared = shared_commit(url, saved, checked_out)
        if shared is None:
            return stays + f"it shares no commit of the last {HISTORY_DAYS} days with the saved main {saved}"
        if shared == saved:
            return stays + f"it already holds the saved main {saved}"
        tree = merged_tree(url, saved, checked_out, shared)
    except subprocess.CalledProcessError as failed:
        return stays + f"{' '.join(failed.cmd[:2])} failed: {failed.stderr.strip()}"
    if tree is None:
        return stays + f"it conflicts with the saved main {saved}"
    joined = git(*IDENTITY, "commit-tree", tree, "-p", saved, "-p", checked_out,
                 "-m", f"{checked_out} on the saved main {saved}")
    git("checkout", "-q", "--detach", joined)
    return f"checking {checked_out} on the saved main {saved}"


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--saved-key", required=True, help="key of the restored cache; it ends in the commit built")
    parser.add_argument("--remote", default="origin", help="remote both commits are fetched from")
    args = parser.parse_args()
    saved = args.saved_key.rpartition("-")[2]
    if not SHA.fullmatch(saved):
        print(f"no saved main build was restored (key: {args.saved_key!r})")
        return
    print(move_onto(saved, args.remote))


if __name__ == "__main__":
    sys.exit(main())
