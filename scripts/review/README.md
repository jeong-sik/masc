# Stack review admission

Review ordinary stacks from source. Review function, logic and code cleanliness;
approve when P0/P1/P2 are resolved and retain P3 for later. Source approval does
not wait for an Actions run. Release/Tag merge and publication decisions separately
require completed full verification for the candidate head.

Read the PR's current head, base, full diff and relevant source context. If the
reviewed change differs, review it again. The GitHub CLI can display the diff:

```sh
gh pr diff N --repo O/R
```

An independent reviewer can publish directly using the reviewed head:

```sh
gh api --method POST repos/O/R/pulls/N/reviews \
  -f event=APPROVE -f commit_id=HEAD_SHA
```

A reviewer must not approve their own change, and GitHub does not permit the PR author account to
approve its own PR. A commit author or committer account can be shared by
independent sessions; matching that account does not itself disqualify a review.
Read back the submitted review ID, state and commit ID. If publication or readback
is uncertain, inspect the existing effect before trying again.

A review's GitHub account, decision and commit ID do not establish which Keeper
session performed the review, which base and complete diff it saw, or a Release
CI run. Report the scope actually reviewed and distinguish unverified facts. Two Keepers
sharing a GitHub account do not create two authenticated account reviews.

## Reading one pull request at once

```sh
python3 scripts/review/pr-bundle.py O/R N
```

The JSON bundle includes the PR, head, base, files, reviews, review threads,
comments, checks and full `diff`. It reads earlier pages of PR comments, reviews
and `reviewEvents` so reviewers can follow the original request and later
corrections. The events cover Draft and Ready transitions, review requests,
their removal and [force pushes to the head branch](https://docs.github.com/en/graphql/reference/pulls#headrefforcepushedevent).
Use the links and edit times to
check the original conversation. Compare any commit named in a review with
its GitHub `commit.oid`. A shared account alone cannot identify the person
who gave an instruction.

After a rebase, GitHub may link an earlier review to the new commit. When the
latest force push points to the current head, `headForcePush.eventId` identifies
its entry in `reviewEvents.nodes`. Among reviews currently linked to that head,
`earlierReviewIds` lists those submitted before the push and `sameTimeReviewIds`
lists those with indistinguishable timestamps. Match each ID to `reviews.nodes[].id`.
Read the original review, both commits and the current changes before answering
a request for another review. A missing commit or a later ordinary push can
leave `headForcePush` null. The bundle reports timing only. It leaves GitHub's
review states and the merge decision unchanged.

The diff uses the initial base and head commit IDs. The command stops if
it detects a change in either ref, PR state, edit or update time, or comment
or review count. It also rejects overlapping pages and missing discussion
entries. Read the PR again if collection stops.
`reviewEvents.observedCount` counts returned filtered events. `paginationExhausted`
means the cursor reached its end. GitHub does not supply a count for the filter.
For partial lists such as inline comments, compare `totalCount` with the
returned `nodes` and read the remaining pages separately. A large answer is
stored, and `keeper_artifact_read` with `filter` reads the parts you need.

## Tracing a review wake

An operator with access to the receiving MASC installation can follow a
[review wake from a GitHub webhook delivery to the Keeper turns](../../docs/guides/keeper-review-wake.md).
Copy the `X-GitHub-Delivery` header or the delivery's `guid` from the
[repository webhook](../../docs/guides/lane-webhooks.md#find-the-sender-for-a-pr-review-wake).
The numeric delivery row ID is a separate identifier.

```sh
python3 -I scripts/review/wake-trace.py OWNER/REPO N --delivery GUID OTHER_GUID \
  --base-path /path/to/workspace --installation INSTALLATION --binding BINDING
```

The read-only report groups formal GitHub reviews by commit and lists each
receiving turn once, including the delivery IDs it took together. The command
reads only PR and review data from GitHub. It matches the repository and PR
IDs in locally retained bodies before using the received head SHA. A missing
receipt can reflect retention. A completed turn alone cannot establish which
session posted a review. Keep the output with the operator's private records.

## Reading current reviews

```sh
python3 scripts/review/github-reviews.py --repo O/R --pr N --head HEAD_SHA --gh gh
```

The command reads the PR and all review pages, then returns JSON with review IDs
in `approval_ids`, remaining `change_requests`, earlier
`superseded_change_requests`, `ambiguous_review_ids`, and provenance. It checks the PR identity before
and after the review read. Approval does not depend on account association or
review-body format. Exit 0 means at least one non-author approval on the requested
current head and no remaining change requests; exit 2
means those conditions or the requested head do not hold; exit 1 means the read
or review history could not be evaluated. It does not establish the independent
session, reviewed base/diff or Release run. A later formal approval replaces an
earlier change request by the same GitHub account; requests from other accounts
remain. COMMENTED and PENDING do not replace a formal decision, and a dismissed
review is not an approval. Matching approvals submitted in the same second count;
conflicting same-second decisions are shown as ambiguous for that account. A
duplicate review ID leaves the result unavailable. Do not infer ordering from IDs.
An unreadable or changed PR can be refused before an evaluation result exists;
in that case the command reports the reason on stderr rather than producing JSON.

Before using a later approval to conclude the code is ready, examine the original
concern and verify that it is actually addressed. A green CI result or approval
from a different account does not resolve another account's change request.
The native review state cannot automatically decide whether unstructured review
comments or other recorded blocking findings have been resolved; inspect them
before integration.

## Assigning and integrating reviews

Use the [PR patrol skill](../../.agents/skills/masc-pr-patrol/SKILL.md) for
both sides of the handoff. Send each PR's head, the behavior to check, and
the source of any special instructions. The reviewer decides from the actual
change, the evidence and the scope of the request. Preserve existing review
requests and check separately whether the review was posted.
Repository prompt changes do not themselves update a running Keeper's instructions.

Inspect the paginated open PR list for REST `stack` metadata. The individual
`pulls/N` response can omit it even on the bottom and top of the same stack.
The worker checks the matching PR identity, then compares every open layer
and its position with `stacks/N` before choosing the top. Missing, duplicate
or inconsistent rows stop admission. A matching standalone row still permits
the normal reservation path.

Every included PR requires its own reviewed current head and resolved
blocking findings. Recheck each head, base, complete diff and current reviews;
API failures are unknown.
**Merge a native stack whole, once, through its top PR; never merge it layer by
layer from the bottom.** Confirm the asynchronous result and all member PRs'
merged states. A non-native branch chain is handled parent first. See the
[Native GitHub Stacks guide](../../docs/guides/NATIVE-GITHUB-STACKS.md).

Release/Tag merge and publication decisions verify the completed Full CI run and
required jobs for that exact head. Record the run and review scope separately; a
native approval by itself proves neither. Source review, CI, merge, deployment
and observed runtime behavior are distinct evidence.

`queue-ledger.sh` reports review readiness and stack scope.

Offline unit tests cover `approval-auto-merge.py`, `approval-merge-sweep.py`,
`linked-issues.py`, and `github-reviews.py` with fake
GitHub boundaries (no API calls):

```sh
python3 -I -m unittest discover -s scripts/review -p 'test_*.py' -v
```

The `Review & merge script tests` workflow (`.github/workflows/review-script-tests.yml`)
runs all `scripts/review/test_*.py` suites automatically on pull requests
touching `scripts/review/**` or `scripts/ci/pr_source_changes.py`, and on
demand via `workflow_dispatch`.

## The `merge` check on main

The `Approval auto-merge` workflow (`.github/workflows/approval-auto-merge.yml`)
has one job named `merge`. It runs on `workflow_run` of `Approval merge
request`, so its result is attached to the head of `main` at that moment. A red
`merge` there means one merge attempt ended red (a hold, a refused read, or a
read that stayed failed after `github-get.py`'s bounded retries); it is not a
failed build or test run, and it does not rerun itself. Successful `merge`
runs carry the same name, so read the job log before treating a red one as
`main` red.

A pull request that changes a file under `.github/workflows/` is never armed
or submitted by the worker. For every member, the worker reads all pages of the
REST file list and checks both names of a renamed file. An unreadable or
potentially truncated listing cannot prove that a scope has no workflow
changes. The sweep skips known workflow paths from its single-path GraphQL
listing. The worker drops existing reservations for workflow changes and
reports `workflow_merge_needs_human` for an approved scope. Only the human
merge path lands it (#51452, #55517).
