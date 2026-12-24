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
recovery. Those paths must keep their own production evidence.

## Which line receives the decision

`Decision_line` follows one approval of one chat request beside the intakes of
autonomous turns. `whose` is extracted and the intake calls it.

| Model value or action | Production meaning |
| --- | --- |
| `run` | [`Keeper_chat_operation_store.inspect_request_approvals`](../../lib/keeper_chat_operations/keeper_chat_operation_store.ml) reads in one transaction the state of the request and which approvals its run names (`Keeper_semantic_execution.gate_approval_ids`). The intake reads the state as a `stage`. The approval's stored origin gives the request. |
| `whose` | [`Keeper_heartbeat_stimulus_intake`](../../lib/keeper/keeper_heartbeat_stimulus_intake.ml) leaves the row in the queue (`Not_yet`), acknowledges it without a turn (`Nobody`), or admits it to a turn or lends it to one (`A_turn`). A decision that somebody has received is acknowledged without a turn as well. |
| `received` | The approval's continuation slot in the chat store holds a settlement. |
| `It_stops`, `It_waits_again` | [`Keeper_direct_gate_continuation.suspend`](../../lib/keeper/keeper_direct_gate_continuation.ml) stores the wait with its approvals. |
| `It_takes_the_decision` | `Keeper_direct_gate_continuation.load` reads the decision from the approval store and resumes the request. When a server stop cuts that run in an open native call, `reload` reads the same decision for the run that goes on. |
| `It_settles_the_slot`, then `It_stops_naming` | `discharge` before an Agent Core run whose checkpoint holds the outcome, and `complete_native` after a run whose model acts on the decision itself: an official client, or an approved call that the host does not make. Both go through one function that keeps this order. An Agent Core run that fails before its model answered settles nothing: the request ends with the approval still named (`It_is_over`), and the next turn takes it. |
| `It_is_over` | The request failed or was cancelled. `Settle` keeps the approvals that it had not handed on. `called_off` is a request that a person took out of the queue or whose turn a person stopped (`Cancelled`, `Turn_cancelled`). |
| `It_leaves_it_open` | The run ended, or stopped for something else, without a wait on this approval. |

The model leaves out a store that cannot be read. An unreadable approval or
request keeps the row in the queue. An unreadable slot counts as open, so a
turn can then receive a decision again. It also leaves out a restart that
repeats the very call that asked.

## Verification

[`proofs/verify.sh`](../../proofs/verify.sh) verifies the `keeper_scheduling`
Rocq suite inside the pinned `Coq 8.20.1` + `OCaml 5.3.0` container, checking
that every theorem reports `Closed under the global context` with zero axioms.

| Theorem | Proved property |
| --- | --- |
| `hitl_deferred_safety_invariant` | Unbounded reachability preserves immediate nonblocking deferral, wake signaling only after durable enqueue, and at-most-once consumption (`hs_consume_count <= 1`, `0` while `Hitl_resolved`). |
| `hitl_deferred_progress_and_restart_persistence` | An unrelated lane can advance by arbitrary `k : nat` steps without changing `hs_phase`, and any reachable `Hitl_resolved` state (including after restart clears the transient signal) can step directly to `Hitl_consumed`. |
| `bug_hitl_blocking_and_consume_violate_safety` | Constructive counterexamples showing blocking submission and double grant consumption each break `hitl_safety`. |
| `bug_hitl_early_signal_and_restart_forget_violate_invariants` | Constructive counterexamples showing early signaling before durable enqueue breaks `hitl_safety` and forgetting a committed decision on restart admits a reachable `Hitl_pending <-> Hitl_resolved` cycle (breaking eventual consumption). |
| `Decision_line.a_decision_has_one_taker` | No autonomous turn takes a decision that the chat request received or can still receive, for any order of rows, reads and ends. |
| `Decision_line.no_decision_is_lost` | The row stays while the request runs or can still receive the decision. After that the next intake gives the decision to a turn, unless somebody received it or a person called the request off. |
| `Composition.Decision.an_answer_waits_for_its_request` | The intake holds the decision that releases a waiting request while the request waits or runs. If the request is over before it received the decision, a turn takes it. |

This is mechanized model verification and source correspondence for the abstract
state machine, not a full end-to-end filesystem refinement proof, live Keeper
scenario or CI result.
