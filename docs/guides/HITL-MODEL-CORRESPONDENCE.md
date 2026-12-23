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
| `hs_wake_target` | A process-local scheduling signal (`Hwt_none | Hwt_origin_lane | Hwt_other_lane`), cleared on model restart or consumption. It is neither the decision store nor the event-queue row. |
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
| `Hitl_signal_origin` | Only after durable enqueue and the requested standing-rule step succeed does `complete_delivery` call `signal_resolution_after_commit`. It passes the original entry's Keeper and base path to `Keeper_registry.wakeup_running`. An offline lane or signal exception does not undo the decision or its accepted wake. |
| `Hitl_restart` | Queue installation restores the journaled deliveries and spent-grant flags. `complete_delivery` can replay an unspent delivery; it skips another wake for an already consumed grant. Losing a process-local signal therefore does not erase the decision. Installation, schema rejection, corrupt stores and physical crash durability are outside this model's successful-store assumption. |
| `Hitl_consume_once` | `consume_approved_resolution` checks the stored workspace, approved decision, original Keeper, exact tool and input fingerprint. It persists `grant_consumed = true` before publishing that state. A subsequent call returns `Consumption_already_committed`, not another permission. A direct operation can observe the journaled decision before a wake, so model consumption intentionally does not require `hs_wake_durable = true`. |

`Hitl_progress_origin` and `Hitl_progress_other` abstract independent work.
The Rocq proofs establish finite-step existential reachability (`exists s_prog`
advancing `hs_other_progress` by arbitrary `k : nat`) and 1-step enabledness
(`exists s_done` reaching `Hitl_consumed` from any reachable `Hitl_resolved`
state, including after `Hitl_restart` clears `hs_wake_target`), rather than an
infinite-trace temporal weak-fairness formula; they are not evidence that a
missing, stopped or failing consumer will run. The model does not promise fair
filesystem locks or isolate a stalled global store write. It also excludes
rejection presentation, recipient removal, standing-rule failures, delivery-row
retirement, response transmission, multiple approvals and external-effect crash
recovery. Those paths must keep their own production evidence.

## Verification

[`proofs/verify.sh`](../../proofs/verify.sh) verifies the `keeper_scheduling`
Rocq suite inside the pinned `Coq 8.20.1` + `OCaml 5.3.0` container, checking
that every theorem reports `Closed under the global context` with zero axioms.

| Theorem | Proved property |
| --- | --- |
| `hitl_deferred_safety_invariant` | Unbounded reachability preserves immediate nonblocking deferral, origin-only wake targeting, wake signaling only after durable enqueue, and at-most-once consumption (`hs_consume_count <= 1`, `0` while `Hitl_resolved`). |
| `hitl_deferred_progress_and_restart_persistence` | An unrelated lane can advance by arbitrary `k : nat` steps without changing `hs_phase`, and any reachable `Hitl_resolved` state (including after restart clears the transient signal) can step directly to `Hitl_consumed`. |
| `bug_hitl_blocking_and_wake_and_consume_violate_safety` | Constructive counterexamples showing blocking submission, waking another lane, and double grant consumption each break `hitl_safety`. |
| `bug_hitl_early_signal_and_restart_forget_violate_invariants` | Constructive counterexamples showing early signaling before durable enqueue breaks `hitl_safety` and forgetting a committed decision on restart admits a reachable `Hitl_pending <-> Hitl_resolved` cycle (breaking eventual consumption). |

This is mechanized model verification and source correspondence for the abstract
state machine, not a full end-to-end filesystem refinement proof, live Keeper
scenario or CI result.
