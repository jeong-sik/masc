# pyright: strict
"""Only a verified browser diff can omit the standalone Swift probes."""

from collections.abc import Mapping
import os
from pathlib import Path
import subprocess
import sys


def git_output(repo: Path, command: str, *args: str) -> bytes | None:
    """A failed query gives no permission to omit a probe, even with partial output."""
    try:
        result = subprocess.run(
            ["git", command, *args], cwd=repo, stdout=subprocess.PIPE, check=False
        )
    except OSError as error:
        print(f"::warning::Cannot start git {command} ({error}). Running all tests.", file=sys.stderr)
        return None
    if result.returncode:
        print(f"::warning::git {command} failed ({result.returncode}). Running all tests.", file=sys.stderr)
        return None
    return result.stdout


def is_node_test(path: bytes) -> bool:
    """Match the files Bash expands for node --test test/*.test.mjs."""
    directory, _, name = path.rpartition(b"/")
    return (
        directory == b"tools/alphatex/test"
        and not name.startswith(b".")
        and name.endswith(b".test.mjs")
    )


def web_only(repo: Path, event: Mapping[str, str]) -> bool:
    branch = event.get("GITHUB_HEAD_REF")
    if (
        event.get("GITHUB_EVENT_NAME") != "pull_request"
        or event.get("GITHUB_BASE_REF") != "main"
        or not branch
        or branch.startswith("release/")
        or event.get("STACK_JSON") not in ("", "null")
    ):
        return False

    # For an ordinary PR the selector compared the merge with its first
    # parent. Require the same comparison here, even if main advanced.
    commit = git_output(repo, "rev-list", "-1", "--parents", "HEAD")
    expected = [event.get("GITHUB_SHA"), event.get("SINCE"), event.get("HEAD_SHA")]
    if commit is None or os.fsdecode(commit).split() != expected:
        return False

    # The native probes also import JS from the package root and test helpers.
    # Keep them for either side of a move, and for every unknown input.
    diff = git_output(repo, "diff", "--name-only", "--no-renames", "-z", "HEAD^1", "HEAD", "--")
    if diff is None:
        return False
    changed_web = False
    for path in diff.removesuffix(b"\0").split(b"\0"):
        if path.startswith(b"tools/alphatex/studio-web/") and path.endswith((b".mjs", b".css")):
            changed_web = True
        elif is_node_test(path):
            continue
        elif not path.startswith((
            b"dashboard/src/", b"dashboard/e2e/", b"docs/", b"knowledge/research/", b"changelog.d/",
        )):
            return False
    return changed_web


if __name__ == "__main__":
    print("web_only=" + ("true" if web_only(Path.cwd(), os.environ) else "false"))
