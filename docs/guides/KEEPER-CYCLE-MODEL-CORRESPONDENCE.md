# Keeper turn selection

[Keeper_cycle_laws](../../proofs/keeper_cycle/KeeperCycleLaws.v) decides how
one Keeper opens a turn after stimulus intake.
[Keeper_world_observation](../../lib/keeper/keeper_world_observation.ml)
calls the extracted `separate` and `decide`. A decision records one primary
channel and an ordered list of reasons. For example, a mention can open a
`Reactive` turn that also serves a due schedule. The turn pulse then reports
`Reacted` and the prompt includes `Scheduled_automation_due`.

## Which work may open a turn?

| Input | Effect |
| --- | --- |
| Paused | Skip the turn, even with queued work. |
| A person's Keeper without a Runtime | Skip the turn that any row below would open. Queued work waits for the first cycle after its owner assigns one. `Keeper_world_observation` decides this after `decide`. |
| Enabled reaction | Keep the first trigger and the remaining triggers in order. |
| Due schedule | A queue occurrence or a positive store count adds one schedule duty. Either suffices, including when reactions and spontaneous work are disabled. |
| Deferred runtime suffix | Resume unfinished work even before the periodic boundary. Preserve the separate periodic flag. A suffix that a possible effect left is not unfinished work: it opens no turn, and the turn that another input opens starts with its runtimes. |
| Approved Task | Carry on an eligible turn. With spontaneous work disabled it may still open the turn at a periodic boundary. |
| Patchbay Work Event | A `now` row wakes the Keeper at once and an `at_tick` row at its next tick. Either is a reaction trigger when the cycle admits it. A `carry` row is carried as an approved Task is. |
| Periodic boundary | With autonomy enabled, open the turn. |

A server start brings up every Keeper together, so a lane begins at rest. A
row that was saved before the start asks for a cycle by its own kind of wake,
and the first self-wake comes at the Keeper's next place on the tick grid.
Until then a cycle has the source `Attention`, or `Deferred false` when the lane
restored a deferred runtime suffix. `before_boundary_only_input_runs` says that
with `Attention` a waiting reaction or a due schedule opens its turn and an
empty queue opens none. A restored suffix wakes nothing by itself: the first
cycle after the start, at a wake or at the first tick, opens its turn even with
an empty queue (`deferred_resumes_without_tick`). `early_cycle_keeps_boundary` says that
a turn that served no due schedule leaves the self-wake where it was. The first
turn also waits for the Add-ons that the Keeper reads to start, at the latest
until the Keeper's second tick. Which Add-ons those are is known once the server
has gone through the declarations, so until then every Keeper waits.
`krq_a_held_start_adds_at_most_the_hold` in
[KeeperSchedulingLaws.v](../../proofs/keeper_scheduling/KeeperSchedulingLaws.v)
says that such a wait makes no row wait longer than its bound by more than the
wait itself.

[Composition.v](../../proofs/keeper_cycle/Composition.v) relates the
`keeper_heartbeat` wake table to these decisions. A scheduled stimulus has
policy `Now` for every sender. After admission it contributes exactly one
duty to a running turn, including when several occurrences are ready. This
coalesces a reason only. Queue rows retain their individual identities.
An approval has policy `Carry` for both kinds of completion authority.

## Which boundary does the next self-wake use?

[The heartbeat loop](../../lib/keeper/keeper_heartbeat_loop.ml) passes the
wake, actual status, channel and schedule service to `Cadence.settle`.
[Keeper_keepalive_signal](../../lib/keeper/keeper_keepalive_signal.ml) stores
the extracted idle state. It instantiates `Cadence.advance` with the
`keeper_heartbeat` backoff policy. Each Keeper tracks its own boundary,
stage, first reaction time and activity since the previous self-wake.

| Outcome | Next self-wake |
| --- | --- |
| Rollover or pending stall retry | Preserve the whole state for the retry. |
| Completed schedule with a reaction | Serve the boundary at the base interval. The next self-wake sees the reaction and uses the base interval once more. |
| Completed schedule alone | Serve the boundary at the base interval. Preserve any earlier reaction. |
| Reaction at a periodic boundary | Serve it and remember the reaction. |
| Earlier reaction | Use the earlier of the existing deadline and one base interval after the first reaction. |
| Ordinary self-wake | Consume the activity flag. Reset after a reaction, otherwise double up to four times the base. |
| Deferred suffix or undecided cycle at the boundary | Hold the current stage. |

An actual reactive turn counts even on failure, crash or interruption.
A turn that never started cannot create that activity. A failed reaction
retries at the pulled boundary. A resumed path or ordinary rollover runs
immediately. To decide whether to start another cycle right away, the
adapter calls `pending_stimulus_remains` only on `Inspect_pending`. The
later tick calculation can check for pending tick work independently. [Cadence tests](../../test/test_keeper_keepalive_helpers.ml)
exercise these effects with the default 30-minute base and monotonic
completion times. [The RFC](../rfc/RFC-keeper-reaction-and-queue.md) describes
follow-up work in section 4.3 and idle intervals in section 4.4.

## What happens when a turn ends?

[Keeper_heartbeat_loop](../../lib/keeper/keeper_heartbeat_loop.ml) classifies
the cycle result once for the batch, continuation and final report. The extracted `Exit.batch` selects which inputs
the turn may acknowledge. `Exit.continuation` determines how to record
the outcome of an approval handed to that turn. `Exit.finish` reads the
queue error flag after all attempts. An error reports a crashed cycle
and suppresses the success announcement. The error does not roll back a receipt
that was already committed.

| Exit | Inputs eligible for ACK | Approval continuation | Cycle without a queue error |
| --- | --- | --- | --- |
| Completed | All | Record | Successful with announcement |
| Checkpoint | Delivered attention | Record | Successful |
| Roll-over or input required | None | Keep | Successful |
| Failed | None | Record failure if the provider answered, otherwise keep | Failed |
| Rested | None | Keep | Rested |
| Skipped, cancelled or absent | None | Keep | Without turn |

An eligible input still needs its own terminal. In particular, an
approval needs its own successful continuation projection. A failure
after the provider answered can settle the continuation without
granting authority to remove a queue entry.

[Service.provider_service](../../proofs/keeper_cycle/Composition.v)
connects a served schedule to admission, provider return and the tool
events observed for that turn. The accepted event stream starts with
zero outstanding calls. The keys distinguish invocations and must cover
every observed event. A missing return leaves the projected audit at
`Awaiting_tool_result` even when the product turn completed and the
schedule was served. `Service.outstanding_control` gives this history.
At zero outstanding calls, a dropped event or an unmatched return can
still leave coverage incomplete. `Service.balanced_provider_service`
covers the corresponding phase plan for balanced tool rounds.

The provider projection assumes a stop reason preserved through
finalization, including installed input waits. The adapter supplies
the observations of that turn, the revalidated selections in order,
the results for each entry and the queue failure flag. Writing audit
rows is best effort. The theorem describes the selected transitions
and leaves their persistence and announcement delivery to the adapter.

`Service.service_iff` includes roll-over, phase-gate cancellation,
skipped turns and failures. A missing registry entry is a failure.
Operator interruption bypasses the normal report and uses
`Cadence.Interrupted`, which confers no schedule service.
`Service.checkpoint_control` exhibits a successful checkpoint that
releases the queue after withdrawal while leaving the schedule unserved.

## What proves schedule service?

Dispatch revalidates the admitted sources. A selection withdrawn before
that check leaves the settlement list. Its text can remain in a request
prepared from the earlier observation. Each remaining selection has its
own terminal. The loop visits every eligible source, even after an earlier
failure. `Receipt.summarize` then makes two separate decisions.

| Final admitted batch | May look for more queued work | Schedule service |
| --- | --- | --- |
| Empty, retained row, missing continuation or write error | No | No |
| All settled, at least one withdrawal | Yes | No |
| Some rows ended, the others left for the next turn on purpose | Yes | No |
| Every row left for the next turn | No | No |
| Receipt committed but a follow-up failed, all rows settled | Yes | No, the loop records the queue failure |
| All receipts committed or replayed successfully | Yes | Only on success with at least one schedule |

The historical `stimuli_acked` field controls the queue check. A withdrawn
row requires no redelivery and contributes no acknowledgement. A schedule
can advance the periodic boundary only when every admitted row has a
confirmed receipt. A simultaneous reaction or periodic wake still has its
own timing rules. [Scheduler tests](../../test/test_schedule_consumer_dispatch.ml)
cover cancellation before and after dispatch, supersession, retirement and
both orders of a mixed batch. Projection can retire an older turn receipt.
The loop retains the outcome of each call as it completes this batch.
A later replay can count a receipt only if the queue still confirms it.

## Which scheduled inputs can run?

An older snapshot can contain a pending occurrence alongside an earlier
cancellation or completion for the same post. The queue keeps both for
inspection. At intake the owner reads the occurrences and the receipt
file, groups them by post and checks each schedule independently. The
[extracted walk](../../proofs/event_queue_transition/EventQueueTransitionLaws.v)
accepts a later revision only after a transfer with a matching receiving
binding. Two pending priorities, incompatible sources and unreadable
evidence withhold the affected post. Other work can still run.

The dispatch check, checkpoint retention and the final write repeat
the check under the queue lock. An exact operation replay uses its own
receipt. The [working-context reader](../../lib/keeper/keeper_librarian_context_readership.ml)
also checks that the reference identifies the current selection before
showing a pocket. Failure to read the history does not authorize
retiring a pocket. [Terminal.pocket_iff](../../proofs/queue_operation/Composition.v)
assumes the stored reference encodes that selection correctly.

## Why can a checkpoint release the queue?

Only delivered attention can receive a checkpoint ACK. The owner-locked
retention transaction reports the original selections it found withdrawn
as well as failures. The loop matches the queue entry and admission revision
from that transaction. It never infers a withdrawal from a later empty read.
A replacement, a failed commit or an unconfirmed entry keeps the batch
incomplete. `Checkpoint.decide` classifies each eligible row before
`Receipt.summarize` determines whether the batch has settled.

For a dispatched schedule and a bootstrap signal, a concurrent cancellation
can withdraw the schedule while the signal gets its own ACK. The next cycle
then checks for immediate work. If only a `Coalesce` input remains, the
check leaves it for a later turn. When the schedule stays pending, the loop
waits and the entry rotates for another opportunity.
[Checkpoint tests](../../test/test_keeper_connector_attention_batch_clock.ml)
exercise both input orders and a priority change back to the original
value. The admitted generation changes on both edits. The
[Board integration test](../../test/test_keeper_board_turn_ack.ml) exercises
a Board-only request, a completed mixed turn and cancellation while the
loopback provider holds its request.

## Boundaries of the proof

The adapter reads scope, board, lifecycle flags and the scheduler. It maps
typed queue events to reasons and supplies the ordered reaction list and the
time since the previous autonomous turn. The proof takes these observations
as input. It permits repeated reactive triggers.
The time values and boundary origins are opaque to Rocq. OCaml supplies
monotonic seconds, interval arithmetic, tick alignment and actual sleeping.
A decision alone gives no evidence of delivery, acknowledgement or model
output.

[Lifecycle cases](../../test/test_keeper_lifecycle_global_gate.ml) check
the channel, run or skip reasons, presence of the age and pulse cause over
all combinations of four wake cases and seven flags. The flags represent
pause, reaction, autonomy, mention, queued schedule, observed schedule and
approval. [Queue cases](../../test/test_keeper_scheduled_stimulus_channel.ml)
exercise repeated schedule signals and an accompanying mention.
See [Rocq verification](ROCQ-VERIFICATION.md) for how to check the proof
sources and their extracted OCaml modules.
