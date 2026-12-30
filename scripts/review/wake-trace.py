#!/usr/bin/env python3
"""Trace GitHub pull_request webhook deliveries for one PR. Read only."""
from __future__ import annotations

import argparse
from collections import defaultdict
import json
from pathlib import Path
import sqlite3
import sys

sys.path.insert(0, str(Path(__file__).resolve().parent))
from review_common import gh, sibling
from wake_records import EvidenceError, PullIdentity, read_local, require

reviews = sibling("github-reviews")


def review_records(repo, pr):
    endpoint = f"repos/{repo}/pulls/{pr}"

    def identity():
        pull = gh(["api", endpoint])
        number, author, head = reviews.pr_identity(pull)
        require(number == pr and pull["base"]["repo"]["full_name"] == repo, "wrong PR")
        target = PullIdentity(repo, reviews.positive_id(pull["base"]["repo"]["id"], "repository ID"),
                              number, reviews.positive_id(pull["id"], "PR ID"))
        return target, head, author, pull["base"]["sha"], pull["state"], pull["updated_at"]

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
    return before[0], before[1], result


def intervals(requests, turns):
    observed = {}
    for request in requests:
        receipt = request["receipt"]
        if receipt is None:
            continue
        at = receipt["observed_at"]
        observed[request["delivery_id"]] = at
        for passage in receipt["passages"]:
            passage["receipt_to_passage_ms"] = round((passage["at"] - at) * 1000, 3)
    for turn in turns:
        turn["receipt_to_open_s"] = {
            delivery: round(turn["opened_at"] - observed[delivery], 3)
            for delivery in turn["delivery_ids"]
        }


def trace(args):
    repo, pr = args.repo, reviews.positive_id(args.pr, "PR number")
    require(reviews.REPO.fullmatch(repo) and not {".", ".."}.intersection(repo.split("/")),
            "invalid repository")
    require(len(set(args.delivery)) == len(args.delivery), "supply each delivery ID only once")
    require(all(value and all("!" <= char <= "~" for char in value) for value in args.delivery),
            "invalid delivery ID")
    require(args.installation.strip() and args.binding.strip(), "missing webhook scope")
    requests = [{"delivery_id": value} for value in args.delivery]
    target, current, decisions = review_records(repo, pr)
    # All remote reads end before any private input is opened.
    turns = read_local(args.base_path / ".masc", args.installation, args.binding, target, requests)
    intervals(requests, turns)

    # A review appears once per GitHub ID, even across several wakes and
    # receiving attempts. A commit link does not identify the posting turn.
    by_head = defaultdict(list)
    for request in requests:
        receipt = request["receipt"]
        if receipt is not None:
            head = reviews.sha(receipt["head"], "received PR head")
            by_head[head].append(request)
    heads = []
    for head, group in by_head.items():
        formal = [r for r in decisions if r["head"] == head]
        heads.append({"head": head, "delivery_ids": [r["delivery_id"] for r in group], "reviews": formal})
        for request in group:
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
    parser.add_argument("--delivery", action="extend", nargs="+", required=True,
                        help="X-GitHub-Delivery values from the repository webhook")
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
