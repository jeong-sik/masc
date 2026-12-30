#!/usr/bin/env python3
"""Find tests of this PR's merge commit and diff base.

The workflow lists runs of pr-type-check.yml for one PR head. A reusable
workflow reference identifies the merge commit even when its job was
skipped. Run numbers give the dispatch order. The other selection may
finish first even if GitHub dispatched it second.
"""

from __future__ import annotations

import argparse
from collections.abc import Callable
from dataclasses import asdict, dataclass
import hashlib
import json
from pathlib import Path
import subprocess
import sys
from typing import NotRequired, TypedDict

ACTIVE = frozenset(("queued", "in_progress", "waiting", "pending"))


class Reference(TypedDict):
    path: str
    sha: str
    ref: str


class Repository(TypedDict):
    full_name: str


class Run(TypedDict):
    id: int
    run_number: int
    run_attempt: int
    status: str
    conclusion: str | None
    html_url: str
    referenced_workflows: list[Reference] | None
    head_repository: NotRequired[Repository]
    head_sha: NotRequired[str]
    event: NotRequired[str]
    path: NotRequired[str]


class Step(TypedDict):
    name: str
    status: str
    conclusion: str | None


class Job(Step):
    run_attempt: int
    steps: list[Step]


@dataclass(frozen=True, slots=True)
class Comparison:
    run: Run
    records: list[Job]
    selection: Job
    suite: str


@dataclass(frozen=True, slots=True)
class Coverage:
    ocaml: str | None = None
    dashboard: str | None = None
    alphatex: str | None = None
    design_engine: str | None = None
    binary_free: str | None = None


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


def passed_step(job: Job, name: str) -> bool:
    matches = [step for step in job.get("steps") or [] if step["name"] == name]
    return len(matches) == 1 and matches[0]["status"] == "completed" and matches[0]["conclusion"] == "success"


def selected_suites(selection: Job) -> bool:
    # A checkout or selector failure still queues a job with an empty
    # suite list to report the error. Only a successful selection reaches
    # this step. Keep the called job name stable across retries.
    return passed_step(selection, "Check for duplicate optional tests")


ALPHATEX_MACOS = "alphatex-native / Compile and run the alphatex native harnesses"
ALPHATEX_LINUX = "alphatex-native / Run the alphatex harnesses on Linux"


def covered_by(run: Run, jobs: list[Job], name: str) -> str | None:
    job = single_job(jobs, name)
    if job is None:
        return None
    if job["status"] == "completed":
        return run["html_url"] if job["conclusion"] == "success" else None
    if run["status"] in ACTIVE and job["conclusion"] is None and job["status"] in ("queued", "in_progress"):
        return run["html_url"]
    return None


def alphatex_covered(run: Run, jobs: list[Job]) -> str | None:
    # Both runs compared this checkout with the same base, so they agree on
    # whether the native probes run. Without them the Linux job is skipped.
    # With them, one system does not speak for the other.
    linux = single_job(jobs, ALPHATEX_LINUX)
    if linux is None or (linux["conclusion"] != "skipped" and covered_by(run, jobs, ALPHATEX_LINUX) is None):
        return None
    return covered_by(run, jobs, ALPHATEX_MACOS)


def same_comparison(runs: list[Run], merge: str, run_number: int, repo: str, ref: str,
                    since: str, jobs: Callable[[str, int], list[Job]]) -> Comparison | None:
    workflow = f"{repo}/.github/workflows/test.yml@{merge}"
    peers = [run for run in runs
             if run["run_number"] != run_number and any(
                 item["sha"] == merge and item["path"] == workflow and item.get("ref") == ref
                 for item in run.get("referenced_workflows") or [])]
    if not peers:
        return None
    # Check one peer. With several, keep the earliest dispatch as before.
    peer = min(peers, key=lambda run: run["run_number"])
    if peer.get("run_attempt") != 1:
        return None
    if peer["status"] == "completed":
        if peer["conclusion"] != "success":
            return None
    elif peer["status"] not in ACTIVE or peer["conclusion"] is not None:
        return None
    records = jobs(repo, peer["id"])
    # A selection in progress cannot have committed to any test yet.
    # Requiring it to be finished prevents two runs relying on each other.
    selection = single_job(records, "changes")
    if selection is None or selection["status"] != "completed" or selection["conclusion"] != "success":
        return None
    # A restack can change the diff base without changing the merge commit.
    # Both selectors use the same base. With no Dune suites GitHub still
    # records the caller's name, without the called workflow's suffix.
    caller = f"targeted-ocaml {since}"
    suite = f"{caller} / test suite"
    markers = [job for job in records if job["name"] in (caller, suite)]
    if len(markers) != 1 or markers[0].get("run_attempt") != 1:
        return None
    return Comparison(peer, records, selection, suite)


def first_run_coverage(runs: list[Run], merge: str, run_number: int, repo: str, ref: str,
                       since: str, jobs: Callable[[str, int], list[Job]]) -> Coverage:
    comparison = same_comparison(runs, merge, run_number, repo, ref, since, jobs)
    if comparison is None:
        return Coverage()
    peer, records = comparison.run, comparison.records
    return Coverage(
        ocaml=covered_by(peer, records, comparison.suite) if selected_suites(comparison.selection) else None,
        dashboard=covered_by(peer, records, "dashboard"),
        alphatex=alphatex_covered(peer, records),
        design_engine=covered_by(peer, records, "design-engine"),
        # A skipped workflow call has only the caller name, "binary-free".
        binary_free=covered_by(peer, records, "binary-free / python assertions without a built binary"),
    )


class Artifact(TypedDict):
    name: str
    expired: bool
    digest: str


def compiled_run(runs: list[Run], merge: str, run_number: int, repo: str, ref: str,
                 since: str, head: str, inputs: Path, *, radio_programs: bool) -> int | None:
    """Require a completed compilation and every program test the second job needs."""
    if (len(runs) != 2 or len({r["id"] for r in runs}) != 2
            or sum(r["run_number"] == run_number for r in runs) != 1):
        return None
    for run in runs:
        source = run.get("head_repository")
        if (run.get("event") != "pull_request" or run.get("head_sha") != head
                or run.get("path") != ".github/workflows/pr-type-check.yml"
                or not source or source["full_name"] != repo or run["run_attempt"] != 1):
            return None
    comparison = same_comparison(runs, merge, run_number, repo, ref, since, run_jobs)
    if comparison is None:
        return None
    build = single_job(comparison.records, "type-check")
    if (not build or build["status"] != "completed" or build["conclusion"] != "success"
            or not passed_step(build, "Type-check the tree (dune build @check)")
            or not passed_step(build, "Publish the stack type-check inputs")):
        return None
    if radio_programs and not passed_step(build, "Run the radio add-on's tests with this commit's programs"):
        return None

    # GitHub hashes the unarchived file. Never download or execute the peer's files.
    run_id = comparison.run["id"]
    endpoint = f"repos/{repo}/actions/runs/{run_id}/artifacts?per_page=100"
    page = json.loads(subprocess.check_output(["gh", "api", endpoint], text=True))
    artifacts: list[Artifact] = page["artifacts"]
    if len(artifacts) != page["total_count"]:
        return None
    matches = [a for a in artifacts if a["name"] == inputs.name]
    if len(matches) != 1 or matches[0]["expired"] is not False:
        return None
    digest = "sha256:" + hashlib.sha256(inputs.read_bytes()).hexdigest()
    return run_id if matches[0]["digest"] == digest else None


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--merge", required=True, help="the merge commit this run checks out")
    parser.add_argument("--run-number", required=True, type=int, help="this run's number")
    parser.add_argument("--repo", required=True)
    parser.add_argument("--ref", required=True, help="the PR's merge ref")
    parser.add_argument("--since", required=True, help="the base used for suite selection")
    parser.add_argument("--compiled", type=Path, help="compare a completed type-check with this input file")
    parser.add_argument("--head", help="the PR head for --compiled")
    parser.add_argument("--radio-programs", choices=("true", "false"),
                        help="whether --compiled must also verify the radio program tests")
    args = parser.parse_args()
    page = json.load(sys.stdin)
    runs: list[Run] = page["workflow_runs"]
    if args.compiled is not None:
        if not args.head or args.radio_programs is None:
            parser.error("--compiled needs --head and --radio-programs")
        if len(runs) == page["total_count"]:
            run_id = compiled_run(runs, args.merge, args.run_number, args.repo, args.ref,
                                  args.since, args.head, args.compiled,
                                  radio_programs=args.radio_programs == "true")
            if run_id is not None:
                print(run_id)
        return
    coverage = Coverage()
    if len(runs) == page["total_count"]:
        coverage = first_run_coverage(runs, args.merge, args.run_number, args.repo, args.ref, args.since, run_jobs)
    print(json.dumps(asdict(coverage)))


if __name__ == "__main__":
    main()
