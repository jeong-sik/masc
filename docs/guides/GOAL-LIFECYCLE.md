# Suspending and restoring a Goal

Use **Pause** when you want to stop Goal progression temporarily, or **Block**
when a dependency prevents progress. Both preserve the live state the Goal will
return to: executing, verifying, or awaiting human confirmation. Switching between
Pause and Block preserves that restore state. Completed or dropped Goals must be
reopened before they can be suspended.

| Current state | Action | Result |
|---|---|---|
| Executing / verifying / awaiting confirmation | Pause or Block | Suspended with the current state saved |
| Paused | Resume | Restore the saved state |
| Blocked | Unblock | Restore the saved state |
| Paused | Block | Blocked, with the same restore state |
| Blocked | Pause | Paused, with the same restore state |
| Paused or blocked | Drop | Dropped |
| Paused or blocked | Reopen | Executing; the old proof request is reset |

The dashboard Goal detail shows the available controls, the restore state and
separate paused/blocked counts. TUI Goal detail uses `p` Pause, `r` Resume,
`b` Block and `u` Unblock; press the action key again to submit the armed action.
These detail keys take precedence over global navigation/refresh. Suspended Goals
remain in the TUI's default nonterminal list. `x` Drop and `o` Reopen still work.
The MCP operation is `masc_goal_transition` with `goal_id`, `action` and optional
`note`; `masc_goal_list` accepts `phase: "paused"` or `phase: "blocked"`.

Suspension applies to the Goal and admission of new Goal verification work.
Linked Tasks and unrelated Keeper turns continue under their own lifecycle.
Suspend those separately when that is intended.

An already bound verifier may finish while the Goal is suspended. Its exact
result is retained without advancing the Goal or creating a completion notice.
Resuming a verifying Goal explicitly wakes the verifier, which reconciles a
retained verdict or continues the existing pending request. Successful proof
still requires human confirmation. A paused Goal cannot be confirmed.

Editing the title, measure or procedure while suspended preserves Pause/Block but
changes the restore state to executing. The new criterion revision invalidates
old proof bindings. Editing due date or priority does not reset the restore state.

## Edit a Goal in the dashboard

In **Work → Goals**, use **새 목표** to create a Goal or select the Goal
and choose **목표 수정**. The optional deadline is a UTC calendar day. It
falls due at 23:59:59 UTC. Clear the date input to remove the deadline.

The editor submits only changed fields. It includes the observed criterion
revision, priority, deadline and phase in `expected_goal`. For a suspended
Goal this includes the phase it would resume. The server checks those values
under the write lock. If they changed, the form keeps your input and shows
what changed. You can also load the latest Goal with **목표 다시 읽기**.
Review the new values and choose which edits to keep where both versions
changed. The measure, including its unit and target, stays together.
Reviewing updates the form. Use **목표 저장** to submit it.

Goal JSON retains a string `phase`. A suspended row additionally requires a
`resume_phase` naming one of the three live states; live/terminal rows omit it.
The decoder rejects missing/invalid restore states and restore targets attached
to unsuspended Goals. The lifecycle and its audit intent commit together under
the Goal store lock. Older binaries cannot read suspended rows; restore or reopen
them using a version that supports suspension before rolling back.

This implements the [D4 decision in #41014](https://github.com/jeong-sik/masc/issues/41014).
Creation-time criterion feasibility appraisal (D3) remains separate work.

## Submitting evidence from the dashboard

Open an executing Goal under Work → Goals. Expand **검증 근거 선택** to
enter Board post IDs and Task IDs, one per line in the respective fields.
Public, Unlisted and Internal posts are eligible. A Direct post or an
unavailable source prevents submission of the whole selection.
You can also pick a linked Task. Review the list, then choose
**완료 검증 요청**. The verifier gets the post and comments or the
Task record as they were when the server accepted the request. A Task
record does not establish external acceptance.

On another request for the same criterion, use **이전 근거 확인** to
see the references saved with that request. Opening the list does not
resubmit the IDs. Leaving the selection empty keeps the previous
snapshot if one exists. Selecting sources replaces it. Choose
**이번에는 이전 근거 제외** to submit without that earlier evidence.
If the Goal criterion or previous request changes, check the updated
Goal before selecting evidence again. When the server cannot read a
source, the error identifies the submitted ID when the server can
attribute the failure to it. Return to the same Goal in this tab to
correct the selection and submit again. A submitted request
still requires a verdict and final operator confirmation.

## Record a quantity over a time window

Open **Work → Goals → 측정값 기록** on a quantity Goal. Select **기간별 수치**
for an observed number, or **기간별 미측정 사유** for a missing aggregate.
The dashboard takes UTC times. The API accepts whole-second RFC 3339 timestamps
with a known offset and stores UTC. The start is inclusive and the end exclusive.

A Keeper can read the criterion revision with `masc_goal_list` and submit
`masc_goal_measure` with one of `observed_value` (free text) or `window`.

Each report replaces the latest reading for that Goal. If the procedure
counts launches this week, recount all eligible launches through the stated
cutoff. A single release dated before the week contributes nothing. Record
that exclusion on its Task. Sending zero to the Goal would replace the whole
week's reading. Leave a future period unmeasured until it begins and the
procedure permits a reading.

Here is a fictional daily reader count.

```json
{
  "goal_id": "daily-readers",
  "criterion_revision": "replace-with-current-revision",
  "window": {
    "unit": "DAU",
    "source": "Reader report",
    "scope": "Distinct readers per UTC day, probes excluded",
    "start_at": "2026-12-01T00:00:00Z",
    "end_at": "2026-12-02T00:00:00Z",
    "value": 0
  },
  "evidence": "note:Daily distinct readers report, December 1 UTC"
}
```

If the source reports visits only, replace `"value": 0` with
`"unavailable_reason": "The report does not identify distinct readers"`.
Only a quantity Goal accepts a window. Its unit must match the reported unit
exactly. Both timestamps need a known offset and whole seconds. The end must
be at or before the server's recording time. Decide in the procedure whether
a week starts at a release instant or at local midnight. Wait until the
window closes and the source has settled. Use a separate Goal for each metric. Specify the aggregation method
and population in the procedure and check the source. MASC cannot decide
whether a number reported as DAU actually counts distinct users.

The latest measurement keeps at most one `previous_window` with its ID,
window and evidence. The server attaches this under the Goal lock. The caller
cannot supply it. Corrections to the same interval, source and scope keep the
same baseline. Reports follow commit order. An intervening free text report
or a criterion edit starts the next series with no baseline.

The write receipt's `comparison.state` is `comparable` only for adjacent
equal-duration windows with the same source, scope and unit, with values
available on both sides. The receipt gives `change` as `increased`,
`decreased` or `unchanged`. Other states are `first_window`,
`different_source`, `different_scope`, `different_duration`, `not_adjacent`
and `missing_value`. A comparison says nothing about causality or Goal completion.

A changed reading or evidence can signal a Keeper through
[`out.measured`](../examples/patches/08-goal-measurement-review.toml).
The Goal and workspace `out.all` jacks also hear it. The signal carries a Goal
reference, with the measurement ID as the event ID. Read the latest Goal
before acting. The producer starts at the end of the ledger and suppresses
consecutive identical readings it has seen. No schedule or analytics account
is created.
