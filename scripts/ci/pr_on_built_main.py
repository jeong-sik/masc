#!/usr/bin/env python3
"""Check out a pull request on the main commit whose Dune cache was restored.

GitHub merges a pull request with the newest main. Main saves its Dune cache
about every half hour, so that merge holds main changes no cache entry has, and
every pull request compiled them again. Of 461 type-checks from 2026-12-28 to
2026-12-30, those whose cache was of the very main commit took a median of 333 s
when they changed OCaml and 83 s when they did not. With a cache 6 to 9 commits
older they took 499 s and 458 s.

The result is what `git merge` of the branch into that main commit gives. A
branch that already holds newer main commits keeps them, so a branch that does
not compile by itself still fails. A pull request that disagrees with a main
commit newer than the cache is left to the main build, like one that disagrees
with a commit merged after its check.

The checkout stays on GitHub's merge commit when the two do not merge cleanly,
when main has since changed what the job itself runs, or when a commit cannot be
read.
"""

import argparse
import os
import re
import subprocess
import sys

# The steps after this one run these from the checkout, with the workflow file
# of GitHub's merge commit.
JOB_FILES = (
    ".github/actions/setup-ocaml-toolchain",
    ".github/actions/pin-ocaml-deps",
    ".github/actions/install-ocaml-deps",
    "scripts/ci/opam-cache-freshness.sh",
    "scripts/ci/opam-system-packages.sh",
    "scripts/ci/run_radio_tests.py",
    "scripts/opam-pin-external-deps.sh",
    "addons/tests/radio_ci_requirements.txt",
)
CACHE_KEY = re.compile(r"main-dune-v2-\S+-([0-9a-f]{40})")
SHA = re.compile(r"[0-9a-f]{40}")
AUTHOR = {
    "GIT_AUTHOR_NAME": "type-check", "GIT_AUTHOR_EMAIL": "type-check@localhost",
    "GIT_COMMITTER_NAME": "type-check", "GIT_COMMITTER_EMAIL": "type-check@localhost",
}


class Stay(Exception):
    """Why the checkout stays on GitHub's merge commit."""


def read(*command: str) -> str:
    result = subprocess.run(command, capture_output=True, text=True, check=False)
    if result.returncode != 0:
        raise Stay(f"`{' '.join(command[:2])}` failed: {result.stderr.strip()}")
    return result.stdout.strip()


def parents(merge: str) -> tuple[str, str]:
    """The main commit and the branch head GitHub merged. A shallow clone hides
    them from `rev-parse`, and the commit itself still names them."""
    header = read("git", "cat-file", "commit", merge).split("\n\n", 1)[0]
    found = [line.removeprefix("parent ") for line in header.splitlines() if line.startswith("parent ")]
    match found:
        case [main, head]:
            return main, head
        case _:
            raise Stay(f"{merge} has {len(found)} parents")


def fork_point(repo: str, built: str, head: str) -> str:
    # The second page leaves out the file list, which is not needed here.
    found = read("gh", "api", f"repos/{repo}/compare/{built}...{head}?per_page=1&page=2",
                 "--jq", ".merge_base_commit.sha")
    if not SHA.fullmatch(found):
        raise Stay("GitHub named no common commit")
    return found


def merged_tree(fork: str, built: str, head: str) -> str:
    result = subprocess.run(
        ["git", "merge-tree", "--write-tree", "--no-messages", f"--merge-base={fork}", built, head],
        capture_output=True, text=True, check=False,
    )
    match result.returncode:
        case 0:
            return result.stdout.strip()
        case 1:
            raise Stay(f"the branch conflicts with main at {built}")
        case _:
            raise Stay(f"`git merge-tree` failed: {result.stderr.strip()}")


def on_built_main(repo: str, merge: str, cache_key: str) -> tuple[str, str, str]:
    """The new commit, the main commit it stands on and the one GitHub merged."""
    key = CACHE_KEY.fullmatch(cache_key)
    if key is None:
        raise Stay("no Dune cache of main was restored")
    built = key.group(1)
    main, head = parents(merge)
    fork = fork_point(repo, built, head)
    read("git", "fetch", "--quiet", "--no-tags", "--depth=1", "origin", *sorted({built, main, head, fork}))
    if read("git", "diff", "--name-only", built, main, "--", *JOB_FILES):
        raise Stay(f"main changed what this job runs since {built}")
    tree = merged_tree(fork, built, head)
    commit = subprocess.run(
        ["git", "commit-tree", tree, "-p", built, "-p", head, "-m", f"{head} on main at {built}"],
        env={**os.environ, **AUTHOR}, capture_output=True, text=True, check=True,
    ).stdout.strip()
    return commit, built, main


def append(variable: str, line: str) -> None:
    if path := os.environ.get(variable):
        with open(path, "a", encoding="utf-8") as output:
            output.write(line + "\n")


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    parser.add_argument("--repo", required=True, help="owner/name on GitHub")
    parser.add_argument("--merge", required=True, help="GitHub's merge commit, now checked out")
    parser.add_argument("--cache-key", required=True, help="the key of the restored Dune cache, or nothing")
    args = parser.parse_args()
    try:
        commit, built, main_now = on_built_main(args.repo, args.merge, args.cache_key)
    except Stay as reason:
        note = f"Checked GitHub's merge commit {args.merge}: {reason}."
        commit = args.merge
    else:
        # A checkout that stops half way is not a tree to compile, so it fails.
        subprocess.run(["git", "checkout", "--quiet", "--detach", commit], check=True)
        note = (f"Checked this branch on main at {built}, the newest commit with a saved build. "
                f"Main since then: https://github.com/{args.repo}/compare/{built}...{main_now}")
    print(note, file=sys.stderr)
    append("GITHUB_STEP_SUMMARY", note)
    append("GITHUB_OUTPUT", f"commit={commit}")


if __name__ == "__main__":
    main()
