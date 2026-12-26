#!/usr/bin/env python3
"""Find an earlier run testing the same merge commit against the same base.

stdin is GitHub's answer to "list workflow runs" for one workflow, one head and
the pull_request event. A reference to test.yml can be present when the
called job was skipped. Check the actual job before leaving the tests to it.

Prints the first run's URL when the caller can leave the tests to it: that run
has not ended, or it ended in success. Prints nothing when the caller has to
run them itself: it is the first run, or the first run ended any other way.
Only the first run counts. A later one may itself have left the tests to the
first, so its success does not say that they ran.
"""

from __future__ import annotations

import argparse
from collections.abc import Callable
import json
import subprocess
import sys
from typing import TypedDict


class Reference(TypedDict):
    path: str
    sha: str


class Run(TypedDict):
    id: int
    run_number: int
    status: str
    conclusion: str | None
    html_url: str
    referenced_workflows: list[Reference] | None


class Job(TypedDict):
    name: str
    status: str
    conclusion: str | None


def run_jobs(repo: str, run_id: int) -> list[Job]:
    endpoint = f"repos/{repo}/actions/runs/{run_id}/jobs?filter=latest&per_page=100"
    result = json.loads(subprocess.check_output(["gh", "api", endpoint], text=True))
    jobs: list[Job] = result["jobs"]
    return jobs if len(jobs) == result["total_count"] else []


def first_run_to_leave_tests_to(runs: list[Run], merge: str, run_number: int,
                                repo: str, since: str,
                                jobs: Callable[[str, int], list[Job]]) -> Run | None:
    workflow = f"{repo}/.github/workflows/test.yml@{merge}"
    earlier = [run for run in runs
               if run["run_number"] < run_number and any(
                   ref["sha"] == merge and ref["path"] == workflow
                   for ref in run.get("referenced_workflows") or [])]
    if not earlier:
        return None
    first = min(earlier, key=lambda run: run["run_number"])
    if first["status"] == "completed" and first["conclusion"] != "success":
        return None
    # A native stack can change its base without changing the merge commit.
    # The reusable job carries the actual OCaml diff base in its caller name.
    expected = f"targeted-ocaml {since} / test suite"
    matching = [job for job in jobs(repo, first["id"]) if job["name"] == expected]
    if len(matching) != 1:
        return None
    job = matching[0]
    if job["status"] == "completed":
        return first if job["conclusion"] == "success" else None
    if first["status"] != "completed" and job["status"] in ("queued", "in_progress", "waiting", "pending"):
        return first
    return None


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--merge", required=True, help="the merge commit this run checks out")
    parser.add_argument("--run-number", required=True, type=int, help="this run's number")
    parser.add_argument("--repo", required=True)
    parser.add_argument("--since", required=True, help="the base used for suite selection")
    args = parser.parse_args()
    first = first_run_to_leave_tests_to(
        json.load(sys.stdin)["workflow_runs"], args.merge, args.run_number, args.repo, args.since, run_jobs)
    if first is not None:
        print(first["html_url"])


if __name__ == "__main__":
    main()
