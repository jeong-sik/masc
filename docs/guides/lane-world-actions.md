# Lane package connections to MASC

A Lane package contributes observations, relationships, optional Skills, and
optional actions to an existing MASC run. The container is the package's
environment; it does not replace a Keeper, the Keeper's tools, or its lifecycle.
Package-specific behavior belongs in the package's manifest, Skills and scripts.
The host and Dashboard use the same protocol for every domain.

An installation connects the package to a run using a declaration under the
resolved configuration root's `lane-addons/` directory:

```toml
id = "my-world-layer"
run_id = "my-project"
manifest_path = "../packages/my-world-layer/lane.toml"

[binding]
sources = []
```

Paths resolve from the declaration directory. Prepare the image in the
container engine selected by the manifest, or the MCP stdio executable for
a host-process package. Reconciliation starts the worker using that prepared
environment. See the [operator guide](web-lane-addons.md) for the installation
flow and what reaches a Keeper turn, and [output composition](lane-output-composition.md)
for connecting one installation to another.

## The connections

| Direction | Declaration / protocol | Meaning |
| --- | --- | --- |
| Existing world → package | `binding.sources` | Explicit captured sources, including another installation's latest completed output. |
| Package → world | `lane_observe` output | Rows, source coverage, clock coordinates and original evidence. |
| Package → Keeper discovery | `[world.skills] directory = "skills"` | Read-only entries in the existing Skill catalog and existing resource reader. |
| User or Keeper → package | `[world.actions] tool = "lane_act"` | An optional action request to this worker incarnation, with a durable receipt. |
| Package → retained evidence | `artifacts` in its output | Explicit bytes, hashed and retained by MASC; rows reference them by local artifact ID. |

MSX and Browser source adapters continue observing their existing owners. A
package may instead own its environment, as an emulator package does. A
consumer package can read another package's output without a new emulator or
Keeper. These are package roles, not a progression that every package must follow.

## Optional actions

An acting package declares both its contribution and its advertised MCP tool:

```toml
contributions = ["observe", "act"]

[world.actions]
tool = "lane_act"

[world.skills]
directory = "skills"
```

The existing `resources` table remains required. Its container and reply limits
apply to this package; they do not impose a Keeper turn or cost budget.

The package advertises an action tool schema requiring exactly `context`,
`request_id`, and `action`. The host supplies context; callers supply the action:

```json
{
  "context": {"instance_id": "worker-id", "incarnation": "worker-id"},
  "request_id": "request-id",
  "action": {"kind": "package-defined-operation"}
}
```

Inspect exposes the advertised schema. The host validates supported object,
array and scalar constraints using the existing tool validators. Unsupported
schema keywords are rejected explicitly; this is not full JSON Schema support.
Acting workers also receive context in their observation requests. Read-only
workers retain the ordinary `binding` and `sources` observation request.

When the entire action port needs an Exact output, the worker can add
`"x-io.github.jeong-sik/masc.requires-exact-output": "palette"` to the root
of its action input schema. The host consumes this annotation at discovery.
If the installation did not select the named output, Inspect has no action
schema and neither direct nor scheduled actions reach the worker. A different
enabled output or an open operator question port cannot satisfy the dependency.
Observations and private reads remain available. Existing schedules remain
registered until their owner cancels them.

One instance UUID identifies one worker lifetime. It is also the incarnation in
this version. Replacement creates a new identity. In-place machine reset,
checkpoint restore, and a separate shared machine incarnation are outside this
contract; the UUID alone does not protect an independently owned MSX machine.

Use `POST /api/v1/lane-addons/actions` or the generic `masc_lane_act` tool with:

```json
{
  "instance_id": "worker-id",
  "expected_incarnation": "worker-id",
  "request_id": "request-id",
  "action": {"kind": "package-defined-operation"}
}
```

An authenticated request is persisted before the package is invoked. Acceptance
returns promptly; the optional worker handles it in its own execution flow.
The Dashboard's row and manual forms track each request by account, workspace
endpoint, installation (or manual instance), worker and request ID. Switching
workspaces or leaving the screen cannot replay a submission. In the same tab,
session storage preserves pending addresses, their last known state and a
request-specific digest across reloads. The action and result stay in memory.
If the browser blocks storage, reloading loses the local list. If a digest
cannot be computed, read the receipt or explicitly stop tracking it before
sending more input after a reload.

The status button and observation refresh only read receipts. After a lost
reply, submitting the same input looks up the original worker first. If the
host returns HTTP 400 and the original worker is still selected, that explicit
submission may retry admission with the same ID and input. This never treats
the error as proof that the request was absent. The host checks its ledger.
An acknowledged queued or running action is checked on updates from its
own live worker and again before repeating the input. After replacement,
the status button still checks the original address. Updates from the new
worker do not poll the old one. Once the action has settled successfully or
failed before dispatch, a new submission gets a new ID. The form never retries
an old address against a replacement worker. For an unknown outcome or an
unrecoverable receipt the operator can confirm that tracking should stop.
This clears only the local record. It cannot cancel an accepted request and a
new submission may duplicate its effect.

Read the receipt with `GET /api/v1/lane-addons/actions?instance_id=...&request_id=...`
or `masc_lane_action_status`. A repeated request with the same normalized input
returns the existing receipt. A different input under the same request identity
is rejected. Receipt identity and SHA-256 include the host-generated context.

| State | What the receipt establishes |
| --- | --- |
| `queued` | The host durably accepted this request. |
| `running` | The host recorded dispatch to the actual container. |
| `confirmed` | The package reported confirmation and its output was retained. Read the evidence for what it actually confirmed. |
| `failed_before_effect` | The request was not dispatched, or the package explicitly reported failure before effect. |
| `outcome_unknown` | A dispatched request has no usable durable result, or the package could not establish its outcome. |

The authenticated requester and actual container executor remain distinct. The
host does not infer a model or provider identity. A package confirmation is not
independent verification, nor does transport success establish an external
effect. Package-specific tests must read the resulting state or artifact.

A persisted `confirmed` receipt must retain an object-valued `result`. A missing
result is a receipt error for status reads and duplicate requests; it does not
authorize replay or rewrite the corrupted receipt. An `outcome_unknown` receipt
may still have no result when the worker reply was lost, and an undispatched
`failed_before_effect` receipt does not require one.

If observation publication fails after rename, the host reserves that sequence
and retains the proposed output with a failed, incomplete producer status.
Visible-byte verification failure remains explicit; visibility establishes
neither durable evidence nor action confirmation. A later observation uses the
next sequence rather than colliding forever with the published record. Retained
record reads strictly sync the exact file and parent directory before accepting
its bytes. The original action remains `outcome_unknown`; a successful later
observation does not upgrade or replay it. A failure before rename leaves the
observation sequence unchanged.

A retained action receipt is accepted only after the exact opened file and its
parent directory have been synced, and its bytes and both path identities have
been verified again. A receipt visible after rename is insufficient when sync
failed. Failed fallback persistence keeps the live uncertainty; a later read
also reconfirms durability after detachment or process restart. If that
verification fails, status and repeated submission return an error without
reporting confirmation or dispatching the action again. This verification
preserves the package result; it does not establish success beyond its claim.

After a worker exits, orphaned running receipts become `outcome_unknown` and
undispatched queued receipts become `failed_before_effect`. They are never
automatically replayed against a replacement. An action that a schedule still
owes is given to the next worker under a new receipt, and only when no worker
was called with it ([Scheduled actions](#scheduled-actions)). Detachment retains receipts and
committed observations. A slow action may occupy its own worker; other workers,
Slice queries and Keeper work do not acquire that action's completion dependency.

## Scheduled actions

A Schedule with payload kind `masc.lane_act` hands one action to a declared
installation's live worker at each due time:

```json
{"kind": "masc.lane_act",
 "body": {"installation_id": "operator-quiz", "action": {"kind": "compose", "questions": 5}}}
```

Create one with `masc_schedule_lane_act_create` and change it with
`masc_schedule_lane_act_update`. Both take `installation_id` and `action`.
`masc_schedule_create` and `masc_schedule_update` wake a Keeper and take
neither field. The recurrence and due-time fields are the same in both pairs.

`installation_id` is the declaration id. Creation and change check that it is
not blank, that `action` is an object, and that the caller could request the
action directly. A change keeps the schedule's scheduler, so it also checks that
they could request the action. An installation id that no declaration or saved
instance has yet is accepted. Whether the action fits the package's schema is
checked when the action is handed to a worker, against that worker.

A schedule is listed to who may read its installation. Cancelling it or adding
a note to it takes the right to request an action on that installation. On one
that only the operator uses, both are for an administrator, also when a Keeper
made the schedule.

Each due occurrence is queued through the same path as a direct action
request:

- The request id is the occurrence id. The requester is
  `schedule:<schedule_id>:<scheduler id>`. The occurrence is checked with the
  access a direct action request of the scheduler would have at that time: a
  person's schedule as that person, an administrator's as the operator, a
  Keeper's as that Keeper. On an installation that not everyone may read, the
  schedule of a person whose account was disabled, or who is no longer an
  administrator where only the operator may act, is refused with
  `scheduler_not_allowed`. While the server cannot read its authorization records, an
  occurrence for such an installation stays due. Removing a Keeper cancels the
  Lane action schedules it created.
- The occurrence stays due until its action has started. Then it succeeds, and
  its schedule history names the receipt (`installation_id`, `instance_id`,
  `request_id`). What came of the action is the receipt's to say.
- Until then the schedule shows the hold `target_not_started`, with the
  installation and what the occurrence waits for:
  - `target_unread`: the declarations were not read yet, or not all of them. A
    complete reading ends the wait.
  - `no_worker`: the installation is declared and on, and no worker of it takes
    actions now. Its worker is being replaced, for example, or could not attach.
    The next worker that attaches ends the wait.
  - `in_queue`: a worker has the action, and its turn had not come when the
    schedule runner last asked. The runner asks on every tick. The wait ends
    when the turn comes or when that worker ends.
- When a worker ends before it was called with the action, the occurrence stays
  due and the next worker gets the action. When the worker may have been called,
  no other worker gets it: the occurrence succeeds, and the receipt says
  `outcome_unknown`. The receipts of an action stay until its occurrence is
  closed, also when their worker was superseded.
- Right before the call the runtime reads the schedule again. An action whose
  schedule was cancelled or changed, or has expired, while it waited is not
  started, and its receipt says `failed_before_effect`. If the primary ledger
  cannot be read, the action stays queued. After the next successful schedule
  tick the worker checks the primary again, including for cancellations.
  Other actions can proceed meanwhile. An action that has
  started runs to its end, and its occurrence does not expire. Until the runner
  has recorded the start, on its next tick, a change of the schedule is refused
  with `transition_refused`: the changed schedule would start an action for the
  same due time again.
- One occurrence of a schedule is open at a time. When a recurring one waited
  past later due times, the schedule goes on at the first due time still ahead.
  The runner hands an action over on one tick and records its start on a later
  one, so a schedule starts an action on every second tick at most. An interval
  shorter than two ticks is refused.

An occurrence fails with a reason, and a later recurrence tries again, when the
declaration is missing (`declaration_missing`) or disabled
(`declaration_disabled`), when the worker could not record the start
(`start_not_recorded`), when the scheduler may not use the Add-on now
(`scheduler_not_allowed`), or when the worker's action port or its schema
refuses the action (`action_refused`).

## Artifact output

Any package may include artifact bytes in its observations. Action-result output
uses the same envelope:

```json
{
  "rows": [],
  "coverage": [],
  "artifacts": [
    {"id": "state", "mime_type": "application/octet-stream", "data_base64": "AA=="}
  ]
}
```

A row references those exact bytes with `{"artifact_id":"state"}` in its
`evidence` list. MASC enforces the package's reply envelope, decodes canonical
base64, computes SHA-256, and writes a content-addressed blob. No URI is fetched
to obtain an artifact. Existing URI references are references, not evidence that
MASC has read or retained their destination bytes.

The blob stays while a stored record leads to it, directly or through another
stored JSON blob. Once no record does, a later server start deletes it. MASC
removes the records of an instance once a newer instance of the same
installation has replaced it and made its first observation, so an ordinary
artifact is gone about two server starts after it was sent.

Add `"preserve": true` to an artifact that has to stay longer, such as an
exported log:

```json
{"id": "log", "mime_type": "application/x-ndjson", "data_base64": "e30K", "preserve": true}
```

MASC then writes a record that names the blob below
`.masc/lane-addons/preserved/` and deletes neither of the two. To let go of the
bytes, delete that record: the next server start deletes the blob unless another
record leads to it. Leave the mark out for bytes that every observation sends
anew, such as frames. A host that does not know the mark refuses the whole
packet, so update the host before the package.

The `artifacts` member is optional when there are no bytes to publish. Producing
evidence does not require an `act` contribution.

An action result requires `status`, an object-valued `result`, and `output`. Its status is one of
`confirmed`, `failed_before_effect`, or `outcome_unknown`. The package must state
what it checked in `result` and return the corresponding observation evidence.

- A worker reporting `confirmed` must include a valid observation packet.
- With `failed_before_effect` or `outcome_unknown`, a worker unable to observe
  the resulting state may explicitly send `"output": null`. The host records
  the receipt and preserves the current rows and observation sequence.
- A packet with empty `rows` and `coverage` is an observed empty state and
  advances the sequence. Omitting `output` is a protocol error in every state.

An older host treats a null packet as a lost worker reply and records an
unknown outcome without advancing the view. Update the host first to retain
the package result and its explicit refusal or uncertainty.
Raw observations do not gain semantic confidence or inferred causal claims.

## Qualification boundary

The workflow tests cover public dispatch, request deduplication, stale identity,
schema validation, retained receipts and exact action output through Slice.
A held worker fixture checks that another observer and Slice continue and that
detaching cancels undispatched actions without replaying the running request.
Orphan receipt tests exercise recovery without dispatch. These tests do not
establish real emulator behavior, a whole-server restart, or a Keeper model turn.

The DOS package passed this bounded scenario on host and Dashboard revision
`4218e1c05e2029e7b63d8847aa857a18dd6db084`, using package source commit
`e0d4e0c35ae9b550d53a952c3340709f2deac4c6`: TOML installation, Skill document
discovery/read, one common Dashboard action, independently decoded retained
STATE and VGA pixels changing from counter 0 to 1, and evidence retained after
detach. Another observer continued during the workflow. The host came from
[native CI](https://github.com/jeong-sik/masc/actions/runs/34699821571) and
[Dashboard CI](https://github.com/jeong-sik/masc/actions/runs/34699823363); the
[package CI](https://github.com/jeong-sik/masc/actions/runs/34699775204) separately
exercised actual DOS on amd64 and arm64. These identities describe the qualified
candidates, not a production deployment or every later merge.

Future packages must likewise freeze the host, install through TOML, act through
the common surface when applicable, and independently inspect their state,
retained bytes and Dashboard. If the domain needs another host dispatcher or
component branch, package-only extensibility has not passed. The DOS proof does
not establish strategic gameplay, Keeper model use, long-duration continuity or
performance improvement.
