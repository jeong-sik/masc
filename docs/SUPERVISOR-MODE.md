---
status: runbook
---

# Supervisor Mode

Supervisor Mode is the operator workflow for observing and guiding a workspace through
`/mcp/operator`.

```text
snapshot -> diagnose -> preview -> human confirm -> execute -> re-check
```

## Scope

- Supervisor endpoint: `/mcp/operator`
- Worker endpoint: `/mcp`
- Primary tools on `/mcp/operator`:
  - `masc_operator_snapshot`
  - `masc_operator_digest`
  - `masc_operator_action`
  - `masc_operator_confirm`
  - `masc_operator_task_recovery_resolve`
- Runtime follow-up:
  - namespace/task hygiene tools
  - keeper lifecycle and keeper messaging tools

## What It Does

Supervisor Mode is for:

- reading namespace and keeper state at low cost
- previewing disruptive actions before a human confirms them
- issuing namespace broadcasts, keeper probes, and keeper recovery

## Golden Loop

1. Call `masc_operator_snapshot(view="summary")`.
2. Call `masc_operator_digest()`.
3. Decide whether the next step is:
   - `broadcast`
   - `task_inject`
   - `keeper_message`
   - `keeper_probe`
   - `keeper_recover`
4. Call `masc_operator_action`.
5. Inspect the preview and wait for human approval. Every action returns
   `confirm_required=true` with a `confirm_token`; nothing runs before step 6.
6. Call `masc_operator_confirm`.
7. Re-check with `masc_operator_snapshot` and `masc_operator_digest`.

## Reviews That Stopped Without A Verdict

A Task can stay in `awaiting_verification` with this server log line:

```text
system LLM completion authority requires original reconciliation task_id=<task> verification_id=<verification> reason=<detail>
```

The server cannot tell what that reviewer did: the execution's journal is missing
or damaged, a tool call has no recorded result, or the recorded reports do not
give one accepted verdict. It does not retry that review, and a restart does not resume it. An
operator closes the stopped attempt and the server reviews the same submission
again. This does not mark the Task done and does not write a verdict.

Other reviews without a verdict need no operator step here:

- A review that a restart or a cancelled run cut is asked again as a new attempt
  when the server starts or the review is woken.
- When an official client exits or a service's reply is lost before a verdict was
  reported, the next step of that job (`verifier_exact`) is asked. If none gives a
  verdict, a timer asks again.
- A verdict that could not be written to its Task is kept. When the log line says
  `will retry: Commit_failed`, the server writes it again and asks no reviewer.
- `will retry: Infrastructure_unavailable{stage=review_preparation}` means the
  record store could not be read or written. When it comes back every minute with
  the same reason, a record file needs repair. Such a file stops the review it
  belongs to and no other. That review goes on by itself once the file can be read.
- `will retry: Infrastructure_unavailable{stage=lookup_surface}` means the SSH
  machine with the submitter's files did not answer. No reviewer was asked. The
  server asks the machine again every minute, and the review goes on by itself
  once it answers. A changed host key and a refused login look the same to the
  server, so when the line keeps coming back, read the `ssh` error in its reason.
  With `in_sec=0.0` something else asked for the review while it ran, so the next
  line says how it ended.
- A refused review runs again by itself when its log line says `will retry`.
  When the line says `producer or operator must act`, it runs again after the
  runtime configuration is saved, an account signs in, or the server starts. See
  [Reviewer quota recovery](./operations/reviewer-quota-recovery.md).

To close an attempt that stopped with the line above:

1. Read the Task's assignee and `verification_id`, and `backlog_version`, with
   `masc_operator_snapshot`. A stale version is refused as `Version mismatch (expected N, got M)`, where
   `M` is the current one.
2. Call `masc_operator_task_recovery_resolve` once per Task. It takes effect at
   once; there is no `masc_operator_confirm` step.

   ```json
   {
     "task_id": "<task>",
     "expected_assignee": "<assignee>",
     "expected_version": <backlog version>,
     "expected_verification_id": "<verification_id>",
     "reason": "<what the server log showed>"
   }
   ```

3. Read the result. `review_scheduled=true` means a new attempt is queued.

The same call also closes an attempt that ended without a verdict and is still
open, for example because the server could not save its result. The server closes
such an attempt itself the next time it looks at the review; the call does it at
once.

A refused call changes nothing. It refuses, for example, when the backlog
version, assignee or verification id moved, when the backlog could not be read,
when the review is still running, when it already holds a judgment, or when the
attempt is closed already. Read the error before drawing a conclusion: a version
mismatch can come from a change to another Task, so read the version again and
retry.

## Intervention Policy

Every action is staged first. `masc_operator_action` returns a preview and a
`confirm_token`, and the action runs when `masc_operator_confirm` is called with
that token. The preview shows the payload that will run. A payload with a field
the action does not take, or without one it needs, is refused and nothing is
staged.

| Action | Use when |
|---|---|
| `broadcast` | Namespace-wide guidance is needed |
| `task_inject` | A backlog task should be added to the namespace |
| `keeper_message` | One keeper needs direct corrective input |
| `keeper_probe` | A keeper needs a fresh diagnostic snapshot |
| `keeper_recover` | A keeper whose keepalive has stopped needs a controlled restart |

## Notes

- Treat dashboard surfaces as read models, not canonical write paths.
- For implementation work, start from repo workspace collaboration and keeper/runtime tools.
- For benchmark work, use [benchmarks/coding/README.md](../benchmarks/coding/README.md).
