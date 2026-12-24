#!/usr/bin/env python3
"""Name the earlier workflow run that tests the same merge commit, if it stands.

stdin is GitHub's answer to "list workflow runs" for one workflow, one head and
the pull_request event. Two runs of one head are the same test only when they
check out the same merge commit, and a run that calls a reusable workflow of its
own repository names that commit in `referenced_workflows[].sha`.

Prints the first run's URL when the caller can leave the tests to it: that run
has not ended, or it ended in success. Prints nothing when the caller has to
run them itself: it is the first run, or the first run ended any other way.
Only the first run counts. A later one may itself have left the tests to the
first, so its success does not say that they ran.
"""

import argparse
import json
import sys


def merge_commits(run):
    return {workflow["sha"] for workflow in run.get("referenced_workflows") or []}


def first_run_to_leave_tests_to(runs, merge, run_number):
    earlier = [run for run in runs
               if run["run_number"] < run_number and merge in merge_commits(run)]
    if not earlier:
        return None
    first = min(earlier, key=lambda run: run["run_number"])
    if first["status"] != "completed" or first["conclusion"] == "success":
        return first
    return None


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--merge", required=True, help="the merge commit this run checks out")
    parser.add_argument("--run-number", required=True, type=int, help="this run's number")
    args = parser.parse_args()
    first = first_run_to_leave_tests_to(
        json.load(sys.stdin)["workflow_runs"], args.merge, args.run_number)
    if first is not None:
        print(first["html_url"])


if __name__ == "__main__":
    main()
