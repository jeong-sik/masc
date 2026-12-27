# pyright: strict
"""Compare proof inputs for a manually dispatched type-check on a topic branch."""

from __future__ import annotations

from collections.abc import Mapping
import os
import re
import subprocess
import sys

from pr_source_changes import changed_paths, needs_rocq_check


def topic_branch(event: Mapping[str, str]) -> bool:
    ref = event.get("GITHUB_REF", "")
    return (
        event.get("GITHUB_EVENT_NAME") == "workflow_dispatch"
        and ref.startswith("refs/heads/")
        and ref != "refs/heads/main"
        and not ref.startswith("refs/heads/release/")
        and event.get("GITHUB_REF_PROTECTED") == "false"
        and event.get("FORCE_ROCQ") == "false"
        and event.get("ROCQ_COMPOSITION") == "false"
    )


def branch_base(repository: str, head: str) -> str:
    # The compare response can truncate the file list. Only use the common
    # ancestor and read both complete trees with Git, including deletions.
    return subprocess.check_output(
        ["gh", "api", f"repos/{repository}/compare/main...{head}?per_page=1",
         "--jq", ".merge_base_commit.sha"], text=True,
    ).strip()


def unchanged(repo: str, head: str, base: str) -> bool:
    if base == head or not re.fullmatch(r"[0-9a-f]{40}", base):
        return False
    actual = subprocess.check_output(
        ["git", "-C", repo, "rev-parse", "--verify", "HEAD"], text=True,
    ).strip()
    if actual != head:
        return False
    subprocess.run(
        ["git", "-C", repo, "fetch", "-q", "--no-tags", "--depth=1",
         "--filter=blob:none", "origin", base], check=True,
    )
    paths = changed_paths(repo, base, head)
    print(f"Manual type-check {base}..{head} changes {len(paths)} paths", file=sys.stderr)
    return bool(paths) and "scripts/ci/manual_rocq.py" not in paths and not needs_rocq_check(paths)


def can_skip(event: Mapping[str, str], repo: str) -> bool:
    head = event.get("GITHUB_SHA", "")
    repository = event.get("GITHUB_REPOSITORY")
    if not repository or not topic_branch(event) or not re.fullmatch(r"[0-9a-f]{40}", head):
        return False
    try:
        base = branch_base(repository, head)
        return unchanged(repo, head, base)
    except (OSError, subprocess.CalledProcessError) as error:
        print(f"::warning::Cannot compare manual proof inputs ({error}). Running Rocq.", file=sys.stderr)
        return False


if __name__ == "__main__":
    skip = can_skip(os.environ, ".")
    print("Manual run skips unchanged proofs." if skip else "Manual run keeps Rocq.", file=sys.stderr)
    print("unchanged=" + ("true" if skip else "false"))
