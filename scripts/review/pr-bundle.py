#!/usr/bin/env python3
"""Print everything a reviewer reads about one pull request, in one call.

usage: pr-bundle.py OWNER/REPO NUMBER   (needs a signed-in gh)"""
import json, subprocess, sys
from concurrent.futures import ThreadPoolExecutor

QUERY = """query($o:String!,$r:String!,$n:Int!){repository(owner:$o,name:$r){pullRequest(number:$n){
title state isDraft body headRefOid headRefName baseRefName baseRefOid mergeable reviewDecision additions deletions
author{login}
files(first:100){totalCount nodes{path additions deletions changeType}}
reviews(last:30){totalCount nodes{databaseId author{login} state submittedAt commit{oid} body}}
reviewThreads(first:50){totalCount nodes{isResolved isOutdated path line comments(first:10){totalCount nodes{author{login} createdAt body}}}}
comments(last:20){totalCount nodes{author{login} createdAt body}}
commits(last:1){nodes{commit{statusCheckRollup{state contexts(first:100){totalCount nodes{
... on CheckRun{name status conclusion detailsUrl} ... on StatusContext{context state targetUrl}}}}}}}}}}"""


def gh(*args):
    done = subprocess.run(["gh", *args], capture_output=True, text=True)
    if done.returncode:
        raise SystemExit(f"gh {args[0]} failed: {done.stderr.strip()}")
    return done.stdout


def main():
    repo, number = sys.argv[1], sys.argv[2]
    owner, name = repo.split("/")
    with ThreadPoolExecutor(2) as pool:
        facts = pool.submit(gh, "api", "graphql", "-f", f"query={QUERY}", "-f", f"o={owner}", "-f", f"r={name}", "-F", f"n={number}")
        diff = pool.submit(gh, "pr", "diff", number, "--repo", repo)
        pull = json.loads(facts.result())["data"]["repository"]["pullRequest"]
        pull["diff"] = diff.result()
    json.dump(pull, sys.stdout, ensure_ascii=False)


if __name__ == "__main__":
    main()
