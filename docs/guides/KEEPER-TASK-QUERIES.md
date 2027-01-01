# Reading tasks without scanning the backlog

## Choosing the next action

A direct or autonomous turn reads the group's instructions and
`[group].goals` together. In **Active Goals**, a row with
`group_reference=true` names a Goal the team follows. Other teams' open
Goals stay visible in the same order. **Group Goal References** lists only
the remaining declared IDs. A Goal awaiting confirmation, a closed Goal
or an unreadable catalog can all leave an ID here. A standalone System
without a catalog includes all references in the group block.

Read the current criterion, phase and latest measurement with
`masc_goal_list` for the relevant ID. Group membership grants no Task
ownership or permission. Held Task links, proof decisions and outstanding
human confirmations have their own observations. A native continuation
can reuse the exact System it recorded earlier.

A marked row uses the same `keeper.world.active_goals.row` or
`row_untitled` template as the rest of the catalog. Its rendered text
is quoted in `row`. Data omitted by a saved template, such as the ID in
a title-only layout, travels alongside that text. If a saved
`keeper.group_goals` template omits `{{goal_ids}}`, the list follows it.

Before opening another Task, look for the work that would supply the
missing evidence. Check ongoing work with `keeper_tasks_list` by Goal and
read the contract of the relevant Task. Help the existing owner when the
work is already in progress. Record the remaining question and who can
resolve it on the original request.

The turn's Namespace State also lists your outstanding review references
from one primary backlog revision. These survive delivery of a notification.
They carry no review text.

Keep the resubmission procedure in `keeper.world.review_follow_up`. The
turn sends it with a rejection. Once the notice is consumed, outstanding
review references carry it in Namespace State. That keeps it available
when a client resumes a conversation with an older System.

| Review | Next action |
| --- | --- |
| `pending` | Wait for a decision on this submission. Check its history if a later notice arrived. |
| `returned` | Read the exact Task and verification together with `include_current=true` and `limit=1`. If still returned to you, address the finding, repeat the affected check and resubmit the same Task. |
| `unknown` | Resolve the conflicting Task and review records before acting. No verification ID is provided for this row. |

A recovered backlog or conflicting assignment cannot establish a current
review. If a Task changes hands, its previous rejection is historical
context. Approval of a review report says that the report was accepted.
Read its actual conclusion before acting on the work it evaluated.

## When a delegation result returns

A `keeper_delegate_completed` row can show `recent_turns` for the same
operation and answering Keeper. These are the asking Keeper's own turns.
The reader checks up to `own_turns_max` recent admissions on this trace
and shows the last five matches in order. `older_matches` counts earlier
matches within that window. `turn_history="incomplete"` flags missing
evidence. An absent list cannot establish a first delivery.

Check the destination before repeating work. A cancelled turn may have
already sent a reply, scheduled a follow-up or changed a Task. To read
the answer again, use `masc_keeper_delegate_status` with the target and
the original operation ID.

## Selecting tasks

`keeper_tasks_list` applies explicit filters before pagination and before building
the recent-task window. All supplied predicates are ANDed. The response's
`matching_count` counts the filtered tasks, not the whole workspace.

| Question | Arguments |
| --- | --- |
| Read known task contracts together | `task_ids=["task-123","task-456"], projection="full"` |
| Find work connected to one Goal | `goal_id="goal-123"` |
| Find one Keeper's ongoing work | `assignee="code-reviewer", status="in_progress"` |
| Find an existing release task | `query="release", status="todo"` |
| Count completed tasks and inspect their timestamps | `status="done", projection="compact"` |

`query` is a literal substring over title and description, ignoring ASCII case.
It does not infer semantic relevance or search receipt bodies. An exact ID or
Goal is preferable when already known. A zero-result query says only that these
filters matched no rows; it does not prove that no related work exists.

An exact `task_ids` lookup includes every lifecycle state when you omit both
`status` and `include_done`. General discovery defaults to active tasks.
An explicit `include_done=false` excludes completed and cancelled tasks.
`include_done=true` adds completed tasks. An explicit status such as
`status="cancelled"` takes precedence. `assignee` matches the performer,
including after completion, and never treats a canceller as one.

Compact rows keep identity, priority, lifecycle state, actors and timestamps;
completion notes are available through `projection="full"`. `new_tasks` is an
extra discovery window only on the first page. Continuation pages carry an empty
window and retain the complete ordered page stream. Restart from the first page
to discover new arrivals; paging is not a frozen historical snapshot.

When `truncated=true`, pass `next_cursor` as `cursor` with the same filters and projection.
Changing a filter invalidates that cursor instead of silently restarting it.
For a repeated read of the same selection/page, pass its `revision` as
`if_revision`; `kind="unchanged"` means the prior result still applies. It does
not carry another copy of the rows. Revisions include selection and returned data.

Goal selection reads the authoritative link registry. An unreadable registry is
an error, not an empty result. No Keeper state, task ownership or scheduling
policy changes when using these filters.

## Resume a task you already hold

When the primary backlog confirms ownership of the current task, direct and
autonomous turns also show the IDs of your other claimed or in-progress tasks.
The list omits ambiguous IDs and work awaiting verification. A recovery copy
cannot supply this list. The IDs give you a way to look up work without
changing the selected task or taking another claim.

If the current task is blocked, pick up independent work you already hold.
Read only the IDs you need. When the blocker clears, check which effects
already landed before continuing from the next unfinished step.

After a rejection, check the current assignee and status with an exact lookup.
A rejected task returns to `in_progress`, so that status alone does not identify
the rejected submission. If needed, use `masc_task_history` with the same
`task_id` to compare the notice's `verification_id` with recorded verdicts.
Check for newer activity, including a submission still awaiting verification.
If the records are inconclusive, resolve the uncertainty before resubmitting.
When the rejection still applies to your own in-progress task, correct the
missing work and submit the result and evidence through `keeper_task_done`.

## Follow one submission across turns

After a rejection, a release ends delivery to the previous owner. The
Task keeps the rejected ID separately as `released_rejection_verification_id`.
Both `keeper_tasks_list` projections and `keeper_task_claim`'s `claimed_task`
return it when present. Use it as `verification_id` with that same
`task_id` and `limit=1` to read the original decision and reason.
The ID alone cannot establish what the new owner read or fixed.

Further claims, starts and releases keep the ID. The next committed
submission records `follows_rejected_verification_id`, even when the owner
changed or submitted directly from the claimed state. The rejected
version's summary then records `followed_by_verification_id`. Cancellation
clears the ID without a successor. A replacement of a pending submission
links only to that submission. A failed capture consumes no link.
An earlier release that kept no ID cannot be reconstructed from a note,
an assignee or the order of events.

Keep both IDs from each notification, even if a turn receives two versions
of one Task. For a decision check, call `masc_task_history` with the pair
and request no change bodies.

```json
{"task_id":"task-123","verification_id":"vrf-example","limit":0}
```

When acting on a delayed notification, include `"include_current": true` in
that request. You can also use it with a positive limit. It returns the same
`verification` history and a separate `current_review` observation.

| `current_review.state` | Meaning at the time of the read |
| --- | --- |
| `pending` | The named submission is still awaiting a decision under its submitter. |
| `returned` | The named rejection still belongs to its original producer in progress. |
| `inactive` | The submission has a successor, has settled, or has no matching live assignment. |
| `unknown` | The reader cannot establish the relation. Stop and check the missing evidence. |

Only the first two states include `current_review.reader_is_submitter`.
A rejection can still be open after the submission or decision expires.
With the exact pair and `include_current=true`, only its current producer
can confirm this from `current_review.source = "current_rejection"`.
If the decision remains, its authority must match the return. Read its
reason from the verdict row or `verification.reason` as usual. If the
decision is gone, a positive `limit` adds `current_review.reason`. The live
record supplies no historical timestamp or verdict. The history can still
say `not_observed` or `submission_only`. Acknowledging the notification does
not end a return.
Release, resubmission or a conflicting record prevents using that reason
as a current correction.

A different caller may still have helped implement the change. Confirm who
worked on the revision before treating a review as independent. The read
does not inspect the Git head, capture files or confer authority. A released
rejection remains useful history, including for its next owner. It cannot
authorize work from an older notification. Recheck after a handoff.

Read `verification.state`. A submission can wake a Keeper before review
finishes. Pass the same two IDs to the next Keeper so it can check again
when a decision arrives. Reading history never starts or retries a review.

| State | What the records establish |
| --- | --- |
| `submission_only` | A submission is visible without its decision. Check the current Task if you need to know whether review is still active. An old decision may have been removed. |
| `approved` or `rejected` | This verification has a decision. Read `authority_kind` and `authority_actor`. A ledger decision also supplies `decided_at`. |
| `superseded` | A replacement explicitly names this pending submission. Use `superseded_by_verification_id` to inspect the replacement separately. |
| `not_observed` | No matching submission, decision or successor link was found. The pair may be wrong, or the records may be older than the server keeps them. |
| `indeterminate` | Records conflict, cannot be verified, lack completion confirmation or contain only a correction link. Inspect the history before relying on the result. |

The Task ledger answers first. When a decision is missing, the system
verifier can still establish it for a live or archived Task. The original
request, linked attempts, Task commit and acknowledged completion must
agree. In that case `verification.source` is `verifier_commit`. The receipt
has its own clock, so the decision time stays absent. A reviewer response
alone cannot settle a submission. If a human decision has left the ledger,
this lookup cannot recover it from a verifier's earlier opinion.

Both sources have an end. The ledger keeps `jsonl_retention_days`. The verifier
keeps a finished review for `completion_review_retention_days` under
`[maintenance]` in `runtime.toml`, 14 by default, and the next server start
removes it. An older decision is no longer found here, whatever it was. The
current Task still shows whether the work was accepted.

When the verifier cannot confirm a decision, `indeterminate` keeps any
unambiguous submission time and links from the Task ledger. It omits the
decision time, authority and rejection reason. If present,
`verification.review_issue` describes the observation at read time.

| Review issue | What is known |
| --- | --- |
| `store_unavailable` | The store could not establish a stable read of the directory or selected files. |
| `record_invalid` | The store read malformed metadata or found a missing or mismatched request body, or the verifier rejected the original binding, attempt chain or receipt. |
| `task_read_failed` | The workspace could not verify the Task against its authoritative records. |
| `commit_intended` | An intent exists without a confirmed Task change. |
| `commit_unknown` | The outcome of applying the change is uncertain. |
| `commit_conflict` | The verifier encountered a different Task state. |
| `publication_unconfirmed` | The change was observed but registration or completion lacks confirmation. |

The verifier checks that the Task still exists before returning a finished
decision. It can report an issue before checking the Task, even after a
deletion. An issue alone says nothing about current ownership, whether the
Task exists or whether a future read will succeed. Conflicting ledger rows
and a lone correction link can also produce `indeterminate` without a
verifier issue. A change marked `commit_unknown` may already have taken
effect. Never resubmit work or repeat a tool call on the strength of an
uncertain result alone. Recheck the Task and its history before acting.

When a submission is visible, `submitted_at` records its time. A correction
links back with `follows_rejected_verification_id` and the rejection points
forward with `followed_by_verification_id`. A replacement links back with
`supersedes_verification_id`. A successor can arrive before the original.
Its replacement link establishes supersession. A correction link alone
identifies the next submission but cannot supply the missing decision.
Only explicit links appear. Never infer a
revision from the next timestamp or copy its verdict to the earlier version.

`changes` is empty. `older_changes` counts the selected version's retained
rows, excluding the successor. `unreadable_rows` reports damage across the
ledger. When it is nonzero, missing history may include this Task.
For a rejection reason, use the same IDs and `limit=1` after a decision.
Read the verdict row in `changes`, or `verification.reason` when the source
is `verifier_commit`. The latter leaves the ledger counts unchanged and
can appear with an empty `changes` list. Request both rows when you also
need the handoff and evidence references. Only the retained submission
row can supply them. Check the event type and verification ID in each row.
