#!/usr/bin/env python3
"""Find optional tests already running for this PR's merge commit and diff base.

The workflow lists runs of pr-type-check.yml for one PR head. A reusable
workflow reference identifies the merge commit even when its job was
skipped. The actual jobs tell us which tests the first run took on. A
later run may itself have left the tests to that first run.
"""

from __future__ import annotations

import argparse
from collections.abc import Callable
from dataclasses import asdict, dataclass
import json
import subprocess
import sys
from typing import TypedDict

ACTIVE = frozenset(("queued", "in_progress", "waiting", "pending"))


class Reference(TypedDict):
    path: str
    sha: str
    ref: str


class Run(TypedDict):
    id: int
    run_number: int
    run_attempt: int
    status: str
    conclusion: str | None
    html_url: str
    referenced_workflows: list[Reference] | None


class Job(TypedDict):
    name: str
    status: str
    conclusion: str | None
    run_attempt: int


@dataclass(frozen=True, slots=True)
class Coverage:
    ocaml: str | None = None
    dashboard: str | None = None


def run_jobs(repo: str, run_id: int) -> list[Job]:
    endpoint = f"repos/{repo}/actions/runs/{run_id}/jobs?filter=latest&per_page=100"
    result = json.loads(subprocess.check_output(["gh", "api", endpoint], text=True))
    jobs: list[Job] = result["jobs"]
    return jobs if len(jobs) == result["total_count"] else []


def covered_by(run: Run, jobs: list[Job], name: str) -> str | None:
    matching = [job for job in jobs if job["name"] == name]
    if len(matching) != 1 or matching[0].get("run_attempt") != 1:
        return None
    job = matching[0]
    if job["status"] == "completed":
        return run["html_url"] if job["conclusion"] == "success" else None
    if run["status"] in ACTIVE and job["conclusion"] is None and job["status"] in ACTIVE:
        return run["html_url"]
    return None


def first_run_coverage(runs: list[Run], merge: str, run_number: int, repo: str, ref: str,
                       since: str, jobs: Callable[[str, int], list[Job]]) -> Coverage:
    workflow = f"{repo}/.github/workflows/test.yml@{merge}"
    earlier = [run for run in runs
               if run["run_number"] < run_number and any(
                   item["sha"] == merge and item["path"] == workflow and item.get("ref") == ref
                   for item in run.get("referenced_workflows") or [])]
    if not earlier:
        return Coverage()
    first = min(earlier, key=lambda run: run["run_number"])
    if first.get("run_attempt") != 1:
        return Coverage()
    if first["status"] == "completed":
        if first["conclusion"] != "success":
            return Coverage()
    elif first["status"] not in ACTIVE or first["conclusion"] is not None:
        return Coverage()
    records = jobs(repo, first["id"])
    # A restack can change the diff base without changing the merge commit.
    # Both selectors use the same base. With no Dune suites GitHub still
    # records the caller's name, without the called workflow's suffix.
    caller = f"targeted-ocaml {since}"
    suite = f"{caller} / test suite"
    markers = [job for job in records if job["name"] in (caller, suite)]
    if len(markers) != 1 or markers[0].get("run_attempt") != 1:
        return Coverage()
    return Coverage(ocaml=covered_by(first, records, suite),
                    dashboard=covered_by(first, records, "dashboard"))


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--merge", required=True, help="the merge commit this run checks out")
    parser.add_argument("--run-number", required=True, type=int, help="this run's number")
    parser.add_argument("--repo", required=True)
    parser.add_argument("--ref", required=True, help="the PR's merge ref")
    parser.add_argument("--since", required=True, help="the base used for suite selection")
    args = parser.parse_args()
    page = json.load(sys.stdin)
    runs: list[Run] = page["workflow_runs"]
    coverage = Coverage()
    if len(runs) == page["total_count"]:
        coverage = first_run_coverage(runs, args.merge, args.run_number, args.repo, args.ref, args.since, run_jobs)
    print(json.dumps(asdict(coverage)))


if __name__ == "__main__":
    main()
