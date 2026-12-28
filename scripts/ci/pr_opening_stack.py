# pyright: strict
"""Share an opening check only after the top has compared these exact layers.

gh stack submit creates the PRs before registering them. The opened event
can still say 'no stack' after registration. REST identifies a candidate,
never sufficient reason on its own to drop any part of a PR's checks.
"""

from __future__ import annotations

from collections.abc import Callable, Mapping, Sequence
import hashlib
import json
import os
from pathlib import Path
import re
import subprocess
import sys
from typing import cast

type Row = dict[str, object]
type Read = Callable[[str], Row]
SHA = re.compile("[0-9a-f]{40}")
WORKFLOW = ".github/workflows/pr-type-check.yml"


def obj(item: object) -> Row:
    return cast(Row, item) if isinstance(item, dict) else {}


def rows(items: object) -> tuple[Row, ...]:
    if not isinstance(items, list):
        return ()
    return tuple(obj(item) for item in cast(list[object], items))


def natural(value: object) -> int:
    return value if type(value) is int and value > 0 else 0


def read(path: str) -> Row:
    response = subprocess.check_output(
        ["gh", "api", f"repos/{os.environ['GITHUB_REPOSITORY']}/{path}"], timeout=10
    )
    return obj(json.loads(response))


def selection_key(stack: int, heads: Sequence[str]) -> str:
    # Fixed-width Git IDs in bottom-to-top order. A reorder or a new middle
    # head changes the key even when the top branch did not move.
    return f"{stack}-" + hashlib.sha256("".join(heads).encode("ascii")).hexdigest()


def lookup(env: Mapping[str, str], read_api: Read) -> Row:
    pr = read_api(f"pulls/{int(env['PR_NUMBER'])}")
    head, base = obj(pr.get("head")), obj(pr.get("base"))
    stack = obj(pr.get("stack"))
    target = obj(stack.get("base"))
    number, position, size = (natural(stack.get(k)) for k in ("number", "position", "size"))
    if (
        pr.get("state") != "open" or natural(pr.get("number")) != int(env["PR_NUMBER"])
        or obj(head.get("repo")).get("full_name") != env["GITHUB_REPOSITORY"]
        or head.get("sha") != env["HEAD_SHA"] or head.get("ref") != env["GITHUB_HEAD_REF"]
        or base.get("ref") != env["GITHUB_BASE_REF"] or base.get("sha") != env["BASE_SHA"]
        or target.get("ref") != "main" or not SHA.fullmatch(str(target.get("sha")))
        or not number or not 1 <= position <= size
    ):
        return {}
    if position < size:
        return {"lower": number}
    return {"top": {"number": number, "position": position, "size": size,
                    "base": {"ref": "main", "sha": target["sha"]}}}


def comparison(git_dir: Path, since: str, merge: str, head: str, stack: Row) -> str | None:
    """Read second parents from the comparison the selector actually made."""
    number, size = natural(stack.get("number")), natural(stack.get("size"))
    if (not number or size < 2 or natural(stack.get("position")) != size
            or obj(stack.get("base")).get("ref") != "main"
            or not SHA.fullmatch(since) or not SHA.fullmatch(merge)):
        return None
    path = subprocess.check_output(
        ["git", "rev-list", "--first-parent", "--parents", "--reverse", f"{since}..{merge}"],
        cwd=git_dir, text=True,
    )
    previous = since
    heads: list[str] = []
    for line in path.splitlines():
        parts = line.split()
        if len(parts) != 3 or parts[1] != previous:
            return None
        previous = parts[0]
        heads.append(parts[2])
    if len(heads) != size or heads[-1] != head or previous != merge:
        return None
    return selection_key(number, heads)


def coverage(env: Mapping[str, str], number: int, read_api: Read) -> int | None:
    """Find the top's successful comparison step. No waiting or polling."""
    stack = read_api(f"stacks/{number}")
    layers = rows(stack.get("pull_requests"))
    if (stack.get("open") is not True or natural(stack.get("number")) != number
            or obj(stack.get("base")).get("ref") != "main" or len(layers) < 2):
        return None
    tips: list[str] = []
    branch = "main"
    member = False
    for layer in layers:
        head, base = obj(layer.get("head")), obj(layer.get("base"))
        ref, sha = head.get("ref"), head.get("sha")
        if (layer.get("state") != "open" or base.get("ref") != branch
                or natural(obj(head.get("repo")).get("id")) != int(env["GITHUB_REPOSITORY_ID"])
                or not isinstance(ref, str) or not ref or ref.startswith("release/")
                or not isinstance(sha, str) or not SHA.fullmatch(sha)):
            return None
        if natural(layer.get("number")) == int(env["PR_NUMBER"]):
            member = (sha == env["HEAD_SHA"] and ref == env["GITHUB_HEAD_REF"]
                      and branch == env["GITHUB_BASE_REF"] and bool(tips)
                      and tips[-1] == env["BASE_SHA"])
        branch = ref
        tips.append(sha)
    if not member or tips[-1] == env["HEAD_SHA"] or len(set(tips)) != len(tips):
        return None
    page = read_api(f"actions/workflows/pr-type-check.yml/runs?event=pull_request&head_sha={tips[-1]}&per_page=100")
    runs = rows(page.get("workflow_runs"))
    if not runs or len(runs) != natural(page.get("total_count")):
        return None
    top = natural(layers[-1].get("number"))
    matches = [r for r in runs if r.get("head_branch") == branch and r.get("head_sha") == tips[-1]
               and r.get("event") == "pull_request" and r.get("path") == WORKFLOW
               and obj(r.get("head_repository")).get("full_name") == env["GITHUB_REPOSITORY"]
               and [natural(p.get("number")) for p in rows(r.get("pull_requests"))] == [top]]
    if not top or len(matches) != 1:
        return None
    run = matches[0]
    run_id = natural(run.get("id"))
    if (not run_id or natural(run.get("run_attempt")) != 1
            or (run.get("status"), run.get("conclusion")) not in
            (("in_progress", None), ("completed", "success"))):
        return None
    listing = read_api(f"actions/runs/{run_id}/attempts/1/jobs?per_page=100")
    jobs = rows(listing.get("jobs"))
    selected = [j for j in jobs if j.get("name") == "changes"]
    if len(jobs) != natural(listing.get("total_count")) or len(selected) != 1:
        return None
    job = selected[0]
    if (job.get("status"), job.get("conclusion")) not in (("in_progress", None), ("completed", "success")):
        return None
    name = f"Compared stack {selection_key(number, tips)}"
    if any(step.get("name") == name and step.get("status") == "completed"
           and step.get("conclusion") == "success" for step in rows(job.get("steps"))):
        return run_id
    return None


def main(command: str, env: Mapping[str, str]) -> None:
    if command == "lookup":
        print(json.dumps(lookup(env, read), separators=(",", ":")))
    elif command == "comparison":
        key = comparison(Path(env["RUNNER_TEMP"]) / "pr-changes", env["SINCE"], env["GITHUB_SHA"],
                         env["HEAD_SHA"], obj(json.loads(env["STACK_JSON"])))
        if key:
            print(f"comparison={key}")
    elif command == "coverage":
        run_id = coverage(env, int(env["LOWER_STACK"]), read)
        if run_id is not None:
            print(f"run={run_id}")
    else:
        raise ValueError("unknown opening stack operation")


if __name__ == "__main__":
    try:
        main(sys.argv[1], os.environ)
    except (OSError, subprocess.SubprocessError, json.JSONDecodeError) as error:
        print(f"::warning::Cannot verify the opening stack ({type(error).__name__}). Checking this PR.",
              file=sys.stderr)
        sys.exit(1)
