module Laws = Keeper_receipt_wait_state_laws

let visible_to ~viewer ~owner =
  Laws.visible_to Keeper_execution_scope_id.equal viewer owner
;;

let first_conflict ~owner ~scope requests =
  Laws.first_conflict Keeper_execution_scope_id.equal owner scope requests
;;

type awaiting =
  | No_receipts
  | Receipt_pending
  | Receipts_arrived

let obligation_to_laws (obligation : Keeper_semantic_execution.receipt_obligation) =
  match obligation.state with
  | Keeper_semantic_execution.Pending -> Laws.Obs_pending
  | Keeper_semantic_execution.Arrived Keeper_semantic_execution.Receipt_in_outbox ->
    Laws.Obs_in_outbox
  | Keeper_semantic_execution.Arrived Keeper_semantic_execution.Source_lost ->
    Laws.Obs_source_lost
;;

let awaiting_of_laws = function
  | Laws.Aw_no_receipts -> No_receipts
  | Laws.Aw_receipt_pending -> Receipt_pending
  | Laws.Aw_receipts_arrived -> Receipts_arrived
;;

let awaiting_to_laws = function
  | No_receipts -> Laws.Aw_no_receipts
  | Receipt_pending -> Laws.Aw_receipt_pending
  | Receipts_arrived -> Laws.Aw_receipts_arrived
;;

let awaiting (obligations : Keeper_semantic_execution.receipt_obligation list) =
  List.map obligation_to_laws obligations |> Laws.derive_awaiting |> awaiting_of_laws
;;

module Admission = Laws.Admission
module Semantic = Keeper_semantic_execution

(* The recovery origin determines which evidence matters. Project times
   here, so equality with the deadline is already eligible. *)
let admission_phase ~now ~placed_at (phase : Semantic.phase) =
  let observe f = Admission.observe (fun a b -> Float.compare a b < 0) f placed_at now in
  match phase with
  | Preparation_wait _ -> Admission.Preparing, false
  | Suspended _ -> Admission.Saved, false
  | Recovering {origin; _} ->
    (match origin with
     | Checkpointed _ | Official_checkpointed _ -> Admission.Saved, false
     | Gate_binding _ -> Admission.Binding, false
     | Input_wait _ -> Admission.Await_input, false
     | Gate_wait gate -> Admission.Gate (Option.is_some gate.resolution), false
     | Runtime_retry {not_before=None; _} -> Admission.Retry false, false
     | Runtime_retry {not_before=Some at; _} -> observe (fun early -> Admission.Retry early) at
     | Input_restart restart ->
       observe (fun early -> Admission.Restart_input early) restart.earliest_start
     | Unconfirmed_sources | Confirmed_undispatched | Interrupted_execution -> Admission.Plain, false)
  | Preparing | Ready | Running | Preparing_checkpoint _ | Resuming_runtime_retry _
  | Resuming_gate _ | Settled _ -> Admission.Plain, false
;;

type placement = Admission.placement = Blocked | In_place | Join_tail

let placement ~now (execution : Semantic.t) =
  let phase, scheduled = admission_phase ~now ~placed_at:execution.updated_at execution.phase in
  let receipts = List.map obligation_to_laws execution.receipt_obligations in
  Admission.place (Laws.derive_awaiting receipts) phase scheduled
;;

let release_at_tail ~before ~after = Admission.move before after

module Restart = Laws.Restart

type lost_to = Restart.cause = Process_ended | Store_lost
type lost_run = Restart.verdict = Left_running | Comes_back | Fails

let call_of_lost_run ~journal_read = function
  | Keeper_native_call.No_native_call -> Restart.Settled
  | Keeper_native_call.Active _ -> if journal_read then Restart.Still_open else Restart.Unread
  | Keeper_native_call.Terminal_unacknowledged (_, { Agent_core.Agent.recovery; outcome }) ->
    (match recovery, outcome with
     | Agent_core.Agent.Operator_repair_required Agent_core.Agent.Effect_outcome_unknown,
       ( Agent_core.Agent.Terminal_succeeded
       | Agent_core.Agent.Terminal_failed
       | Agent_core.Agent.Terminal_cancelled ) -> Restart.Effect_unknown
     | Agent_core.Agent.Retire, Agent_core.Agent.Terminal_cancelled -> Restart.Called_off
     | Agent_core.Agent.Retire,
       (Agent_core.Agent.Terminal_succeeded | Agent_core.Agent.Terminal_failed) -> Restart.Settled)
;;

(* A run that took a stored wait up has consumed it, so the input is what is
   left. After a person's answer opened a branch, the input is not the whole
   request: the answer went into the run that is gone. *)
let start_after_lost_run ~now (row : Semantic.t) =
  match row.phase, row.input_branch with
  | (Running | Resuming_runtime_retry _ | Resuming_gate _), None -> Restart.Input
  | (Running | Resuming_runtime_retry _ | Resuming_gate _), Some _ -> Restart.Nowhere
  | Preparing_checkpoint _, (Some _ | None) -> Restart.Stored Admission.Preparing
  | (Preparing | Ready | Preparation_wait _ | Suspended _ | Recovering _ | Settled _),
    (Some _ | None) ->
    Restart.Stored (fst (admission_phase ~now ~placed_at:row.updated_at row.phase))
;;

let lost_run why ~journal_read ~now (execution : Semantic.t option) =
  match execution with
  | None -> Restart.verdict_of why Restart.Settled Restart.Input
  | Some row ->
    Restart.verdict_of why
      (call_of_lost_run ~journal_read row.native_call)
      (start_after_lost_run ~now row)
;;

type task =
  | Queued
  | Waiting
  | Ready
  | Running
  | Succeeded
  | Failed
  | Cancelled

let op_state_to_laws = function
  | Keeper_chat_operation.Queued -> Laws.Op_queued
  | Keeper_chat_operation.Running _ -> Laws.Op_running
  | Keeper_chat_operation.Succeeded _ -> Laws.Op_succeeded
  | Keeper_chat_operation.Failed _ -> Laws.Op_failed
  | Keeper_chat_operation.Cancelled _ -> Laws.Op_cancelled
;;

let task_of_laws = function
  | Laws.Tk_queued -> Queued
  | Laws.Tk_waiting -> Waiting
  | Laws.Tk_ready -> Ready
  | Laws.Tk_running -> Running
  | Laws.Tk_succeeded -> Succeeded
  | Laws.Tk_failed -> Failed
  | Laws.Tk_cancelled -> Cancelled
;;

let task_to_laws = function
  | Queued -> Laws.Tk_queued
  | Waiting -> Laws.Tk_waiting
  | Ready -> Laws.Tk_ready
  | Running -> Laws.Tk_running
  | Succeeded -> Laws.Tk_succeeded
  | Failed -> Laws.Tk_failed
  | Cancelled -> Laws.Tk_cancelled
;;

let task (state : Keeper_chat_operation.state) awaiting =
  Laws.derive_task (op_state_to_laws state) (awaiting_to_laws awaiting) |> task_of_laws
;;

type receipt_presence =
  | Receipt_written
  | Receipt_not_written

let presence_to_laws = function
  | Receipt_written -> Laws.Rp_written
  | Receipt_not_written -> Laws.Rp_not_written
;;

let presence_of_laws = function
  | Laws.Rp_written -> Receipt_written
  | Laws.Rp_not_written -> Receipt_not_written
;;

type event =
  | Claim
  | Wait of receipt_presence
  | Resolve
  | Complete
  | Fail
  | Cancel
  | Restart

let event_to_laws = function
  | Claim -> Laws.Ev_claim
  | Wait presence -> Laws.Ev_wait (presence_to_laws presence)
  | Resolve -> Laws.Ev_resolve
  | Complete -> Laws.Ev_complete
  | Fail -> Laws.Ev_fail
  | Cancel -> Laws.Ev_cancel
  | Restart -> Laws.Ev_restart
;;

let event_of_laws = function
  | Laws.Ev_claim -> Claim
  | Laws.Ev_wait presence -> Wait (presence_of_laws presence)
  | Laws.Ev_resolve -> Resolve
  | Laws.Ev_complete -> Complete
  | Laws.Ev_fail -> Fail
  | Laws.Ev_cancel -> Cancel
  | Laws.Ev_restart -> Restart
;;

type outcome =
  | Moves_to of task
  | Stays
  | Rejected

let outcome_of_laws = function
  | Laws.Out_moves_to next -> Moves_to (task_of_laws next)
  | Laws.Out_stays -> Stays
  | Laws.Out_rejected -> Rejected
;;

(* The 7x8 transition table is proved in
   [proofs/receipt_wait_state/ReceiptWaitStateLaws.v] and extracted to
   [Keeper_receipt_wait_state_laws]. Every boundary converter above is total
   and wildcard-free, so adding a task or event constructor fails compilation
   here until the proof, extracted laws, and converters all handle it.

   Paths, by event:
   - Claim: [Keeper_chat_operation_queue.claim_next]. [blocked_queued_scopes]
     skips an execution with a pending entry. Nothing is claimed otherwise
     when the slot is taken or the row is not [Queued].
   - Wait: [Keeper_chat_checkpoint_wait.defer_direct_checkpoint ~receipt_waits].
     Only a [Running] row is deferred; any other row is refused. A turn that
     waits for several requests records them in one transaction, and a
     request another active execution owns refuses all of them. A repeat of
     the exact earlier call confirms that commit and is not a new Wait.
   - Resolve: [Keeper_chat_receipts.resolve_receipt]. It finds the
     execution by the request. A request nobody owns changes nothing. RFC 3.2
     writes Rejected for a task that never waited, but a notification names a
     request, not a task, so it cannot tell that task from one that ended, and
     RFC 4.4 makes a notice for a missing entry a no-op. The table says Stays
     for both.
   - Complete, Fail: [succeed_running], [fail_running].
   - Cancel: [cancel_queued], which settles the execution in the same
     transaction and so releases its entries.
   - Restart: [settle_running_without_executor ~cause:After_process_restart],
     for a [Running] row whose request ends with its lost run ([lost_run]
     says [Fails]). One that comes back is [Queued] again where it stood and
     keeps its entries. *)
let step task event =
  Laws.step (task_to_laws task) (event_to_laws event) |> outcome_of_laws
;;

let all_tasks = List.map task_of_laws Laws.all_tasks

let all_events = List.map event_of_laws Laws.all_events
;;

let task_to_string = function
  | Queued -> "queued"
  | Waiting -> "waiting"
  | Ready -> "ready"
  | Running -> "running"
  | Succeeded -> "succeeded"
  | Failed -> "failed"
  | Cancelled -> "cancelled"
;;

let event_to_string = function
  | Claim -> "claim"
  | Wait Receipt_written -> "wait (receipt written)"
  | Wait Receipt_not_written -> "wait (receipt not written)"
  | Resolve -> "resolve"
  | Complete -> "complete"
  | Fail -> "fail"
  | Cancel -> "cancel"
  | Restart -> "restart"
;;
