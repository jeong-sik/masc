# HITL decision, wake and grant model

`proofs/keeper_scheduling/KeeperSchedulingLaws.v` (Section 2c) models one approved
external effect request for an existing Keeper in Rocq (Coq 8.20.1). Its
boundaries are the committed pending request, committed decision, durable wake
acceptance, process-local signal and one-shot grant consumption. These
boundaries are separate in production: a decision survives failure to enqueue or
signal its wake.

## State interpretation

| Model value | Production meaning |
| --- | --- |
| `hs_phase = Hitl_absent` | No pending request or resolution delivery for this logical request. |
| `hs_phase = Hitl_pending` | The pending journal owns the accepted request. |
| `hs_phase = Hitl_resolved` | The decision is journaled in `deliveries`; its matching grant remains unconsumed. This does not assert successful wake delivery. |
| `hs_phase = Hitl_consumed` | Matching approval grant consumption is committed. It does not assert that the external effect succeeded. |
| `hs_wake_durable` | The addressed `Hitl_resolved` stimulus has been accepted by the durable event-queue boundary. It is a monotonic witness in this abstract model, not a claim that the row remains queued forever. |
| `hs_wake_sent` | The process-local signal to the Keeper was sent. Model restart and consumption clear it. It is neither the decision store nor the event-queue row. |
| `hs_consume_count` | Successful logical grant consumptions, rather than model invocations, wake attempts or tool effects. |
| `hs_submitter_blocked` | Waiting for the operator's decision. Ordinary journal I/O and scheduling can still suspend. |

The committed store is the abstract state. A rejected write before commit is a
stuttering step. Restart preserves committed state and loses only the transient
signal. Progress counters (`hs_origin_progress`, `hs_other_progress`) are
unbounded natural numbers; there is no runtime budget, timeout or admission limit.

## Production correspondence

The source was read at `c5337092c70bc5cf6a615f481684810db40a7116`. Function names
below identify the inspected boundaries; they are not generated source-parity
assertions. A later change to one of these boundaries needs a new correspondence
review, even when the model still passes.

| Model action | Actual boundary and ordering |
| --- | --- |
| `Hitl_submit_deferred` | [`Keeper_approval_queue.submit_pending`](../../lib/keeper/keeper_approval_queue_submit.ml) calls `persist_snapshot_with_sequence_unlocked` before publishing the new pending map or returning a created receipt. [`Keeper_gate.defer`](../../lib/keeper/keeper_gate.ml) turns successful submission into `Deferred`; it does not wait for a human resolution. Deduplicated requests and existing grants are separate production outcomes, outside this one-new-request model. |
| `Hitl_resolve_origin` | `Keeper_approval_queue_journal.journal_resolution` removes the pending entry and adds the decision delivery only after the store operation succeeds. `resolve_with_policy` records the journaled decision before calling `complete_delivery`. No wake has been implied by this action. |
| `Hitl_commit_wake` | `complete_delivery` calls `deliver_resolution` with `delivery.entry.keeper_name`. [`Keeper_registry_event_queue.enqueue_hitl_resolution_durable_result`](../../lib/keeper/keeper_registry_event_queue.ml) checks recipient existence and the shutdown intake fence, then uses `enqueue_durable_result_unfenced`. That owner publishes the pending event only after `Keeper_event_queue_persistence.update_checked_result` succeeds. An enqueue error leaves the journaled delivery available for replay. |
| `Hitl_signal_keeper` | Only after durable enqueue and the requested standing-rule step succeed does `complete_delivery` call `signal_resolution_after_commit`. It passes the original entry's Keeper and base path to `Keeper_registry.wakeup_running`. An offline lane or signal exception does not undo the decision or its accepted wake. |
| `Hitl_restart` | Queue installation restores the journaled deliveries and spent-grant flags. `complete_delivery` can replay an unspent delivery; it skips another wake for an already consumed grant. Losing a process-local signal therefore does not erase the decision. Installation, schema rejection, corrupt stores and physical crash durability are outside this model's successful-store assumption. |
| `Hitl_consume_once` | `consume_approved_resolution` checks the stored workspace, approved decision, original Keeper, exact tool and input fingerprint. It persists `grant_consumed = true` before publishing that state. A subsequent call returns `Consumption_already_committed`, not another permission. A direct operation can observe the journaled decision before a wake, so model consumption intentionally does not require `hs_wake_durable = true`. |

`Hitl_progress_origin` and `Hitl_progress_other` abstract independent work.
The Rocq proofs establish finite-step existential reachability (`exists s_prog`
advancing `hs_other_progress` by arbitrary `k : nat`) and 1-step enabledness
(`exists s_done` reaching `Hitl_consumed` from any reachable `Hitl_resolved`
state, including after `Hitl_restart` clears `hs_wake_sent`), rather than an
infinite-trace temporal weak-fairness formula; they are not evidence that a
missing, stopped or failing consumer will run. The model does not promise fair
filesystem locks or isolate a stalled global store write. It also excludes
rejection presentation, recipient removal, standing-rule failures, delivery-row
retirement, response transmission, multiple approvals and external-effect crash
recovery. [What a turn does with an approved call](#what-a-turn-does-with-an-approved-call)
covers the last two. The other paths must keep their own production evidence.

## Which line receives the decision

`Decision_line` follows one approval of one chat request beside the intakes of
autonomous turns. `whose` is extracted and the intake calls it.

| Model value or action | Production meaning |
| --- | --- |
| `run` | [`Keeper_chat_operation_store.inspect_request_approvals`](../../lib/keeper_chat_operations/keeper_chat_operation_store.ml) reads in one transaction the state of the request and which approvals its run names (`Keeper_semantic_execution.gate_approval_ids`). The intake reads the state as a `stage`. The approval's stored origin gives the request. |
| `whose` | [`Keeper_heartbeat_stimulus_intake`](../../lib/keeper/keeper_heartbeat_stimulus_intake.ml) leaves the row in the queue (`Not_yet`), acknowledges it without a turn (`Nobody`), or admits it to a turn or lends it to one (`A_turn`). A decision that somebody has received is acknowledged without a turn as well. |
| `received` | The approval's continuation slot in the chat store holds a settlement. |
| `It_stops`, `It_waits_again` | [`Keeper_direct_gate_continuation.suspend`](../../lib/keeper/keeper_direct_gate_continuation.ml) stores the wait with its approvals. A request that goes on from a checkpoint or on another runtime with an unused approval names it in the same way, without a new wait. |
| `It_takes_the_decision` | `Keeper_direct_gate_continuation.load` reads the decision from the approval store and resumes the request. A run that goes on from a checkpoint, on another runtime or after a server stop reads the same decision with `reload`. |
| `It_settles_the_slot`, then `It_stops_naming` | `discharge` before an Agent Core run whose checkpoint holds the outcome, and `finish_run` after a run whose model acts on the decision itself: an official client, or an approved call that the Keeper makes. Both go through one function that keeps this order. An Agent Core run that fails before its model answered settles nothing: the request ends with the approval still named (`It_is_over`), and the next turn takes it. |
| `It_is_over` | The request failed or was cancelled. `Settle` keeps the approvals that it had not handed on. `called_off` is a request that a person took out of the queue or whose turn a person stopped (`Cancelled`, `Turn_cancelled`). |
| `It_leaves_it_open` | The run ended, or stopped for something else, without a wait on this approval. |

The model leaves out a store that cannot be read. An unreadable approval or
request keeps the row in the queue. An unreadable slot counts as open, so a
turn can then receive a decision again. It also leaves out a restart that
repeats the very call that asked.

## What a turn does with an approved call

[`approved_effect`](../../proofs/approved_effect/ApprovedEffectLaws.v) follows
one approval through visits, failed writes, turn ends and process ends, in any
order. `visit`, `known` and `after_the_turn` are extracted, and the product
calls them. Its composition follows several approvals of one turn, and one
approval of a chat request to the end of its run.

| Model value or action | Production meaning |
| --- | --- |
| `progress` | [`Keeper_approval_queue.approved_resolution_delivery`](../../lib/keeper/keeper_approval_queue_delivery.ml) reads it from `grant_consumed` and the journal of results. A result without a spend does not load. |
| `Host_makes`, `Keeper_makes` | [`Keeper_gate_types.maker_of_operation`](../../lib/keeper/keeper_gate_types.ml). The host makes each call that it can repeat from the stored input. The Keeper makes a call that was held for a review, and a Keeper management tool. |
| `Readable`, `Unreadable` | [`Keeper_gate_replay`](../../lib/keeper/keeper_gate_replay.ml) reads the stored input once for each visit (`maker_of_request`). |
| `Visited` | `Keeper_gate_replay.replay_approved_effect_with_receipt` asks `visit` and does what it says. `unwritten` is a result that this process has and could not write yet. |
| `Spend_written` | `consume_approved_resolution` returned. For a call of the host the Gate does this before the call goes: [`take_matching_cycle_grant`](../../lib/keeper/keeper_gate_authorization.ml), also when the input is no longer the approved one, and `start_exempt` for a call that needs no decision here. The replay does it before it writes a result for an unspent approval. When that write is the one that spends it, no call began, so an end that the producer could not name is written as not started (`known`). |
| `Began`, `Returned` | The producer that `Keeper_gate_replay.start` hands the call to. The effect disposition of its result says whether the call began. A command that runs on in the background began when the server accepted it. Its end arrives later as a receipt. |
| `Result_written` | `record_consumed_resolution_replay` returned. |
| `keep_unused` | A later turn can still make the Keeper's call with the approval. [`settle_hitl_continuations`](../../lib/keeper/keeper_heartbeat_loop.ml) asks `keeps_unused`: a turn that stopped at a checkpoint keeps them all, a turn that ended after it used one keeps the others, and a turn that used none lets only the first go. `Keeper_direct_gate_continuation.finish_run` says so for a chat request that goes on and waits for no other approval, and for a run that no model answered. |
| `Closed` | `settled_continuation_readiness` spent the approval of a call that the Keeper did not make before its work ended. The same call asks again. |
| `Died` | The process ended, or a person stopped the turn in the middle of the call, and `unwritten` is gone. The next visit finds a spend without a result. A media reading looks for the reply that it kept. Every other call is told as unknown. |

The model leaves out a store that cannot be read, and an approval that the store
does not know. The first ends the turn before the model is asked, and the row
stays. The second is told to the model, and its row is retired.

## Verification

[`proofs/verify.sh`](../../proofs/verify.sh) verifies the `keeper_scheduling`
and `approved_effect` Rocq suites inside the pinned `Coq 8.20.1` +
`OCaml 5.3.0` container, checking that every theorem reports
`Closed under the global context` with zero axioms.

| Theorem | Proved property |
| --- | --- |
| `hitl_deferred_safety_invariant` | Unbounded reachability preserves immediate nonblocking deferral, wake signaling only after durable enqueue, and at-most-once consumption (`hs_consume_count <= 1`, `0` while `Hitl_resolved`). |
| `hitl_deferred_progress_and_restart_persistence` | An unrelated lane can advance by arbitrary `k : nat` steps without changing `hs_phase`, and any reachable `Hitl_resolved` state (including after restart clears the transient signal) can step directly to `Hitl_consumed`. |
| `bug_hitl_blocking_and_consume_violate_safety` | Constructive counterexamples showing blocking submission and double grant consumption each break `hitl_safety`. |
| `bug_hitl_early_signal_and_restart_forget_violate_invariants` | Constructive counterexamples showing early signaling before durable enqueue breaks `hitl_safety` and forgetting a committed decision on restart admits a reachable `Hitl_pending <-> Hitl_resolved` cycle (breaking eventual consumption). |
| `Decision_line.a_decision_has_one_taker` | No autonomous turn takes a decision that the chat request received or can still receive, for any order of rows, reads and ends. |
| `Decision_line.no_decision_is_lost` | The row stays while the request runs or can still receive the decision. After that the next intake gives the decision to a turn, unless somebody received it or a person called the request off. |
| `Composition.Decision.an_answer_waits_for_its_request` | The intake holds the decision that releases a waiting request while the request waits or runs. If the request is over before it received the decision, a turn takes it. |
| `a_call_begins_at_most_once` (`approved_effect`) | One approval starts its call at most once, however visits, failed writes and restarts follow one another. |
| `a_written_result_is_true` (`approved_effect`) | A result that says that nothing started is written only for a call that did not begin. |
| `a_call_that_stopped_before_its_spend_is_known` (`approved_effect`) | A call that stopped before its approval was spent is never written as unknown. |
| `one_turn_is_enough` (`approved_effect`) | While the store answers and the process lives, a turn that ends its work leaves nothing of an approval that it does not keep. |
| `Composition.a_turn_that_ends_leaves_fewer_rows` (`approved_effect`) | A turn that ends takes the rows of the approvals that it used, and when it used none, the first row. The approvals of a list of calls cannot come back for ever. |
| `Composition.a_turn_lets_only_the_first_go` (`approved_effect`) | An approval ends unused only with a turn that used none, and only the first of that turn does. |
| `only_an_unused_approval_is_kept` (`approved_effect`) | A turn whose work goes on keeps only the approval of a call that the Keeper has not made yet, and a later turn makes that call with it once. |
| `Composition.an_approval_goes_with_its_work` (`approved_effect`) | A chat request that goes on takes an unused approval along, and no autonomous turn takes it meanwhile. One that ends before a model read the decision leaves it to the next turn of the Keeper. |

This is mechanized model verification and source correspondence for the abstract
state machine, not a full end-to-end filesystem refinement proof, live Keeper
scenario or CI result.
