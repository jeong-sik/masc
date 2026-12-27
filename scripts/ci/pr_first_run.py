#!/usr/bin/env python3
"""Find optional tests already running for this PR's merge commit and diff base.

The workflow lists runs of pr-type-check.yml for one PR head. A reusable
workflow reference identifies the merge commit even when its job was
skipped. Run numbers give the dispatch order. The other selection may
finish first even if GitHub dispatched it second.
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


class Step(TypedDict):
    name: str
    status: str
    conclusion: str | None


class Job(Step):
    run_attempt: int
    steps: list[Step]


@dataclass(frozen=True, slots=True)
class Coverage:
    ocaml: str | None = None
    dashboard: str | None = None
    alphatex: str | None = None
    design_engine: str | None = None


def run_jobs(repo: str, run_id: int) -> list[Job]:
    endpoint = f"repos/{repo}/actions/runs/{run_id}/jobs?filter=latest&per_page=100"
    result = json.loads(subprocess.check_output(["gh", "api", endpoint], text=True))
    jobs: list[Job] = result["jobs"]
    return jobs if len(jobs) == result["total_count"] else []


def single_job(jobs: list[Job], name: str) -> Job | None:
    matching = [job for job in jobs if job["name"] == name]
    if len(matching) != 1 or matching[0].get("run_attempt") != 1:
        return None
    return matching[0]


def selected_suites(selection: Job) -> bool:
    # A checkout or selector failure still queues a job with an empty
    # suite list to report the error. Only a successful selection reaches
    # this step. Keep the called job name stable across retries.
    lookup = [step for step in selection.get("steps") or []
              if step["name"] == "Check for duplicate optional tests"]
    return len(lookup) == 1 and lookup[0]["status"] == "completed" and lookup[0]["conclusion"] == "success"


def covered_by(run: Run, jobs: list[Job], name: str) -> str | None:
    job = single_job(jobs, name)
    if job is None:
        return None
    if job["status"] == "completed":
        return run["html_url"] if job["conclusion"] == "success" else None
    if run["status"] in ACTIVE and job["conclusion"] is None and job["status"] in ("queued", "in_progress"):
        return run["html_url"]
    return None


def first_run_coverage(runs: list[Run], merge: str, run_number: int, repo: str, ref: str,
                       since: str, jobs: Callable[[str, int], list[Job]]) -> Coverage:
    workflow = f"{repo}/.github/workflows/test.yml@{merge}"
    peers = [run for run in runs
             if run["run_number"] != run_number and any(
                 item["sha"] == merge and item["path"] == workflow and item.get("ref") == ref
                 for item in run.get("referenced_workflows") or [])]
    if not peers:
        return Coverage()
    # Check one peer. With several, keep the earliest dispatch as before.
    peer = min(peers, key=lambda run: run["run_number"])
    if peer.get("run_attempt") != 1:
        return Coverage()
    if peer["status"] == "completed":
        if peer["conclusion"] != "success":
            return Coverage()
    elif peer["status"] not in ACTIVE or peer["conclusion"] is not None:
        return Coverage()
    records = jobs(repo, peer["id"])
    # A selection in progress cannot have committed to any test yet.
    # Requiring it to be finished prevents two runs relying on each other.
    selection = single_job(records, "changes")
    if selection is None or selection["status"] != "completed" or selection["conclusion"] != "success":
        return Coverage()
    # A restack can change the diff base without changing the merge commit.
    # Both selectors use the same base. With no Dune suites GitHub still
    # records the caller's name, without the called workflow's suffix.
    caller = f"targeted-ocaml {since}"
    suite = f"{caller} / test suite"
    markers = [job for job in records if job["name"] in (caller, suite)]
    if len(markers) != 1 or markers[0].get("run_attempt") != 1:
        return Coverage()
    # An ordinary PR can omit Swift probes. Only the full stack job can
    # cover another stack event, even for the very same checkout.
    return Coverage(
        ocaml=covered_by(peer, records, suite) if selected_suites(selection) else None,
        dashboard=covered_by(peer, records, "dashboard"),
        alphatex=covered_by(peer, records, "alphatex-stack / Compile and run the alphatex native harnesses"),
        design_engine=covered_by(peer, records, "design-engine"),
    )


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
