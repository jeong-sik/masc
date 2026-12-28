#!/usr/bin/env python3
"""Print everything a reviewer reads about one pull request, in one call.

usage: pr-bundle.py OWNER/REPO NUMBER   (needs a signed-in gh)"""
import json
import subprocess
import sys

DETAILS = """
number url title state isDraft body createdAt lastEditedAt author{login} editor{login}
headRefName baseRefName mergeable reviewDecision additions deletions
files(first:100){totalCount nodes{path additions deletions changeType}}
reviewThreads(first:50){totalCount nodes{isResolved isOutdated path line comments(first:10){
  totalCount nodes{url author{login} editor{login} createdAt lastEditedAt body}}}}
commits(last:1){nodes{commit{statusCheckRollup{state contexts(first:100){totalCount nodes{
... on CheckRun{name status conclusion detailsUrl} ... on StatusContext{context state targetUrl}}}}}}}
"""

# A correction can be on an earlier page. GitHub's timeline totalCount also
# includes events outside itemTypes, so follow the cursors for all three lists.
DISCUSSION = {
    "comments": """comments(last:100,before:$before){
      totalCount pageInfo{hasPreviousPage startCursor}
      nodes{url author{login} editor{login} createdAt lastEditedAt body}}""",
    "reviews": """reviews(last:100,before:$before){
      totalCount pageInfo{hasPreviousPage startCursor}
      nodes{databaseId url author{login} editor{login} state submittedAt lastEditedAt commit{oid} body}}""",
    "reviewEvents": """reviewEvents:timelineItems(last:100,before:$before,itemTypes:[
      READY_FOR_REVIEW_EVENT,CONVERT_TO_DRAFT_EVENT,REVIEW_REQUESTED_EVENT,REVIEW_REQUEST_REMOVED_EVENT]){
      pageInfo{hasPreviousPage startCursor}
      nodes{__typename
        ... on ReadyForReviewEvent{url actor{login} createdAt}
        ... on ConvertToDraftEvent{url actor{login} createdAt}
        ... on ReviewRequestedEvent{id actor{login} createdAt requestedReviewer{
          __typename ... on Actor{login} ... on Team{slug} ... on EnterpriseTeam{slug}}}
        ... on ReviewRequestRemovedEvent{id actor{login} createdAt requestedReviewer{
          __typename ... on Actor{login} ... on Team{slug} ... on EnterpriseTeam{slug}}}
      }}""",
}


def gh(*args):
    done = subprocess.run(["gh", *args], capture_output=True, text=True)
    if done.returncode:
        raise SystemExit(f"gh {args[0]} failed: {done.stderr.strip()}")
    return done.stdout


def read_pull(repo, number, fields, before=None):
    owner, name = repo.split("/")
    query = """query($o:String!,$r:String!,$n:Int!,$before:String){
      repository(owner:$o,name:$r){pullRequest(number:$n){headRefOid baseRefOid
    """ + fields + "}}}"
    args = ["-f", f"query={query}", "-f", f"o={owner}", "-f", f"r={name}", "-F", f"n={number}"]
    if before is not None:
        args.extend(["-f", f"before={before}"])
    response = json.loads(gh("api", "graphql", *args))
    if response.get("errors"):
        raise SystemExit(f"GitHub could not read the PR: {response['errors']}")
    project = response["data"]["repository"]
    if project is None or project["pullRequest"] is None:
        raise SystemExit(f"Cannot read {repo}#{number}")
    return project["pullRequest"]


def read_discussion(repo, number, pull, key, fields):
    page = pull[key]
    total = page["totalCount"] if key != "reviewEvents" else None
    segments = [page["nodes"]]
    seen = set()
    while page["pageInfo"]["hasPreviousPage"]:
        cursor = page["pageInfo"]["startCursor"]
        if not cursor or cursor in seen:
            raise SystemExit(f"Missing or repeated cursor for {key}")
        seen.add(cursor)
        older = read_pull(repo, number, fields, cursor)
        if any(pull[ref] != older[ref] for ref in ("headRefOid", "baseRefOid")):
            raise SystemExit("PR head or base changed while reading the discussion")
        page = older[key]
        if total is not None and page["totalCount"] != total:
            raise SystemExit(f"PR {key} count changed while reading the discussion")
        segments.append(page["nodes"])
    nodes = [row for segment in reversed(segments) for row in segment]
    if total is None:
        return {"observedCount": len(nodes), "paginationExhausted": True, "nodes": nodes}
    if len(nodes) != total:
        raise SystemExit(f"PR {key} count does not match the number of collected nodes")
    return {"totalCount": total, "nodes": nodes}


def bundle(repo, number):
    pull = read_pull(repo, number, DETAILS + "\n".join(DISCUSSION.values()))
    base, head = pull["baseRefOid"], pull["headRefOid"]
    pull["diff"] = gh("api", f"repos/{repo}/compare/{base}...{head}",
                      "-H", "Accept: application/vnd.github.diff")
    for key, fields in DISCUSSION.items():
        pull[key] = read_discussion(repo, number, pull, key, fields)
    latest = read_pull(repo, number, "comments(last:1){totalCount} reviews(last:1){totalCount}")
    if (latest["baseRefOid"], latest["headRefOid"]) != (base, head):
        raise SystemExit("PR head or base changed while collecting the bundle")
    for key in ("comments", "reviews"):
        if latest[key]["totalCount"] != pull[key]["totalCount"]:
            raise SystemExit(f"PR {key} count changed while collecting the bundle")
    return pull


if __name__ == "__main__":
    repo, number = sys.argv[1:]
    json.dump(bundle(repo, number), sys.stdout, ensure_ascii=False)
