# pyright: strict
"""Only a verified browser diff can omit the standalone Swift probes."""

from collections.abc import Mapping
import os
from pathlib import Path
import subprocess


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

    # A stale event or shallow checkout cannot identify the inputs that changed.
    commit = subprocess.check_output(
        ["git", "rev-list", "-1", "--parents", "HEAD"], cwd=repo, text=True
    ).split()
    if commit != [event.get("GITHUB_SHA"), event.get("BASE_SHA"), event.get("HEAD_SHA")]:
        return False

    # The native probes also import JS from the package root and test helpers.
    # Keep them for either side of a move, and for every unknown input.
    diff = subprocess.check_output(
        ["git", "diff", "--name-only", "--no-renames", "-z", "HEAD^1", "HEAD", "--"],
        cwd=repo,
    )
    changed_web = False
    for path in diff.removesuffix(b"\0").split(b"\0"):
        if path.startswith(b"tools/alphatex/studio-web/") and path.endswith((b".mjs", b".css")):
            changed_web = True
        elif not path.startswith((
            b"dashboard/src/", b"dashboard/e2e/", b"docs/", b"knowledge/research/", b"changelog.d/",
        )):
            return False
    return changed_web


if __name__ == "__main__":
    print("web_only=" + ("true" if web_only(Path.cwd(), os.environ) else "false"))
