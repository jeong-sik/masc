#!/usr/bin/env python3
"""Trace explicit Keeper review wake request runs for one PR. Read only."""
from __future__ import annotations

import argparse
from collections import defaultdict
import json
from pathlib import Path
import sqlite3
import sys

sys.path.insert(0, str(Path(__file__).resolve().parent))
from review_common import gh, sibling
from wake_records import EvidenceError, read_local, require

reviews = sibling("github-reviews")
REQUEST = ".github/workflows/keeper-review-wake-request.yml"


def request_run(repo, pr, run_id):
    run = gh(["api", f"repos/{repo}/actions/runs/{run_id}"])
    require(reviews.positive_id(run["id"], "run ID") == run_id
            and run["path"] == REQUEST and run["event"] == "pull_request"
            and run["repository"]["full_name"] == repo
            and run["head_repository"]["full_name"] == repo,
            "wrong workflow, run or repository")
    # GitHub may no longer list a closed PR. A branch or a common SHA is
    # insufficient to associate an unretained delivery with the requested PR.
    listed = [reviews.positive_id(p["number"], "PR number") for p in run["pull_requests"]]
    return {"repo": repo, "pr": pr, "run_id": run_id,
            "delivery_id": f"github-actions-{run_id}-{pr}",
            "head": reviews.sha(run["head_sha"], "request head"),
            "pr_listed_by_github": pr in listed, "conclusion": run["conclusion"],
            "attempt": reviews.positive_id(run["run_attempt"], "attempt"),
            "created_at": reviews.submitted_at(run["created_at"]).timestamp()}


def review_records(repo, pr):
    endpoint = f"repos/{repo}/pulls/{pr}"

    def identity():
        pull = gh(["api", endpoint])
        number, author, head = reviews.pr_identity(pull)
        require(number == pr and pull["base"]["repo"]["full_name"] == repo, "wrong PR")
        return author, head, pull["base"]["sha"], pull["state"], pull["updated_at"]

    before = identity()
    pages = gh(["api", "--paginate", "--slurp", f"{endpoint}/reviews"])
    require(isinstance(pages, list) and pages and all(isinstance(p, list) for p in pages),
            "invalid review pages")
    require(before == identity(), "PR changed during collection")
    seen = set()
    result = []
    for page in pages:
        for review in page:
            rid = reviews.positive_id(review["id"], "review ID")
            require(rid not in seen and review["state"] in reviews.STATES,
                    "duplicate or unrecognized review")
            seen.add(rid)
            if review["state"] in reviews.FORMAL:
                result.append({
                    "id": rid, "state": review["state"],
                    "account_id": reviews.positive_id(review["user"]["id"], "review author"),
                    "head": reviews.sha(review["commit_id"], "review commit"),
                    "submitted_at": reviews.submitted_at(review["submitted_at"]).timestamp(),
                })
    return before[1], result


def intervals(requests, turns):
    observed = {}
    for request in requests:
        receipt = request["receipt"]
        if receipt is None:
            continue
        at = receipt["observed_at"]
        observed[request["run_id"]] = at
        request["request_to_receipt_s"] = round(at - request["created_at"], 3)
        for passage in receipt["passages"]:
            passage["receipt_to_passage_ms"] = round((passage["at"] - at) * 1000, 3)
    for turn in turns:
        turn["receipt_to_open_s"] = {
            str(run): round(turn["opened_at"] - observed[run], 3) for run in turn["run_ids"]
        }


def trace(args):
    repo, pr = args.repo, reviews.positive_id(args.pr, "PR number")
    require(reviews.REPO.fullmatch(repo) and not {".", ".."}.intersection(repo.split("/")),
            "invalid repository")
    require(len(set(args.run)) == len(args.run), "supply each request ID only once")
    require(args.installation.strip() and args.binding.strip(), "missing webhook scope")
    requests = [request_run(repo, pr, reviews.positive_id(run, "run ID")) for run in args.run]
    current, decisions = review_records(repo, pr)
    # All remote reads end before any private input is opened.
    turns = read_local(args.base_path / ".masc", args.installation, args.binding, requests)
    intervals(requests, turns)

    # A review appears once per GitHub ID, even across several wakes and
    # receiving attempts. A commit link does not identify the posting turn.
    by_head = defaultdict(list)
    for request in requests:
        if request["receipt"] or request["pr_listed_by_github"]:
            by_head[request["head"]].append(request)
    heads = []
    for head, group in by_head.items():
        formal = [r for r in decisions if r["head"] == head]
        heads.append({"head": head, "run_ids": [r["run_id"] for r in group], "reviews": formal})
        for request in group:
            if request["receipt"] is not None:
                # GitHub timestamps have second precision. Preserve ties.
                second = int(request["receipt"]["observed_at"])
                request["reviews_before_receipt"] = [
                    r["id"] for r in formal if int(r["submitted_at"]) < second]
                request["reviews_in_receipt_second"] = [
                    r["id"] for r in formal if int(r["submitted_at"]) == second]
    return {"repo": repo, "pr": pr, "current_head": current,
            "installation": args.installation, "binding": args.binding, "requests": requests,
            "receiving_turns": turns, "by_commit": heads,
            "review_provenance": "github_commit_id_only"}


def main(argv=None):
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("repo", help="OWNER/REPO")
    parser.add_argument("pr", type=int)
    parser.add_argument("--run", action="extend", type=int, nargs="+", required=True,
                        help="IDs from Keeper review wake request, not the sender workflow")
    parser.add_argument("--base-path", type=Path, required=True, help="parent of .masc")
    parser.add_argument("--installation", required=True)
    parser.add_argument("--binding", required=True)
    args = parser.parse_args(argv)
    try:
        result = trace(args)
    except EvidenceError as error:
        print(f"Cannot verify wake records ({error}).", file=sys.stderr)
        return 1
    except (ValueError, OSError, KeyError, TypeError, OverflowError, sqlite3.Error) as error:
        # Keep gh errors, raw JSON and private paths out of terminal output.
        print(f"Cannot verify wake records ({type(error).__name__}). "
              "Check GitHub identities, webhook scope and retained logs.", file=sys.stderr)
        return 1
    print(json.dumps(result, indent=2, allow_nan=False))
    return 0


if __name__ == "__main__":
    sys.exit(main())
