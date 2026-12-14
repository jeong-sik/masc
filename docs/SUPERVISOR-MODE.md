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
- Full-surface operator judgment write (`/mcp`):
  - `masc_operator_judgment_write`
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

The server does not retry that review, and a restart does not resume it. An
operator closes the stopped attempt and the server reviews the same submission
again. This does not mark the Task done and does not write a verdict.

1. If the stop came from a failure the walk now moves past (a Claude Code
   failure before the turn was written, or a Codex start-up time-out before
   `turn/start`, #59302), deploy that fix first. Otherwise the new attempt can
   stop on the same slot again.
2. Read the Task's assignee and `verification_id`, and `backlog_version`, with
   `masc_operator_snapshot`. A stale version is refused as `Version mismatch (expected N, got M)`, where
   `M` is the current one.
3. Call `masc_operator_task_recovery_resolve` once per Task. It takes effect at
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

4. Read the result. `review_scheduled=true` means a new attempt is queued.

A refused call changes nothing. It refuses, for example, when the backlog
version, assignee or verification id moved, when the backlog could not be read,
when the review is still running, when it already holds a judgment, or when an
automatic retry applies. Read the error before drawing a conclusion: a version
mismatch can come from a change to another Task, so read the version again and
retry.

## Intervention Policy

Every action is staged first. `masc_operator_action` returns a preview and a
`confirm_token`, and the action runs when `masc_operator_confirm` is called with
that token.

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
- For benchmark work, use [BENCHMARK-RUNBOOK.md](./BENCHMARK-RUNBOOK.md).
