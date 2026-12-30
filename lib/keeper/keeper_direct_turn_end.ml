module Start = Keeper_direct_turn_start
module Outcome = Keeper_request_outcome
module Failure = Keeper_request_failure
module Gate = Keeper_direct_gate_continuation
module Saved = Keeper_direct_checkpoint_continuation

type run =
  { settlement : Keeper_agent_run.turn_settlement
  ; latency_ms : int
  ; turn_ctx_cell : Keeper_tool_call_log.turn_ctx_cell
  ; world_observation : Keeper_world_observation.world_observation
  ; repetition : Keeper_repetition_scope.Execution.t
  ; asked_approvals : string list
  ; deferred_lane : Keeper_walk_order.deferred_runtime_lane option
  ; lane_terminal_error : Keeper_lane_walk.lane_terminal_error option
  ; runtime_attempt_errors : Keeper_unified_turn_types.runtime_attempt_error list
  ; last_checkpoint : (Keeper_turn_history.snapshot, string) result option
  ; asked_to_start_over : bool
  }

type ending =
  { outcome : Outcome.t
  ; failed_with : Agent_core.Error.t option
  }

type turn =
  { config : Workspace.config
  ; start : Start.t
  ; run : run
  ; on_continuation_committed : unit -> unit
  ; restore_keepalive : Keeper_meta_contract.keeper_meta -> unit
  }

(* Only after the run: a keepalive that starts before it takes the LLM slots
   the run needs (#2610). *)
let restore_keepalive ctx (meta : Keeper_meta_contract.keeper_meta) =
  match (Keeper_keepalive.start_keepalive ctx meta : Keeper_keepalive.start_keepalive_outcome) with
  | Keepalive_started _ | Keepalive_already_registered _ -> ()
  | ( Keepalive_lane_ownership_lost | Keepalive_lifecycle_denied _
    | Keepalive_registration_rejected _ | Keepalive_fiber_start_rejected _
    | Keepalive_launch_callback_failed _ | Keepalive_fork_rejected _
    | Keepalive_account_refused _ ) as outcome ->
    Log.Keeper.error "keeper message turn did not restore keepalive name=%s outcome=%s" meta.name
      (Keeper_keepalive.start_keepalive_outcome_to_string outcome)
;;

(* {1 Ways out without the run's answer} *)

let ends outcome = { outcome; failed_with = None }

let unpersisted turn stage detail =
  Outcome.unpersisted ~turn_ref:turn.start.turn_ref stage detail
;;

(* A failed commit is logged and the turn keeps its outcome. The next turn then
   resolves its spend from the same cursor. *)
let commit_spend turn =
  let { Start.meta; keeper_turn_id; _ } = turn.start in
  let { Keeper_agent_run.spend; settled_start; _ } = turn.run.settlement in
  match
    Keeper_turn_spend_commit.commit ~config:turn.config ~keeper_turn_id ~before:meta
      ~attempt_spend:spend ~settled_start
      (Keeper_turn_spend_commit.count_turn meta)
  with
  | Ok committed -> committed
  | Error error ->
    Log.Keeper.warn ~keeper_name:meta.name "direct turn %d ended without committing its spend: %s"
      keeper_turn_id
      (Keeper_turn_spend_commit.error_to_string error);
    meta
;;

(* A handoff, restart or wait for approval returns to the keepalive
   without writing a failed or rested decision. *)
let close ~record_failure ~restore_keepalive { outcome; failed_with } =
  Option.iter record_failure failed_with;
  restore_keepalive ();
  outcome
;;

let close_turn turn ending =
  (* Commit spend before the keepalive can start another turn. *)
  let meta = commit_spend turn in
  let record_failure error =
    let { settlement; latency_ms; turn_ctx_cell; world_observation; _ } = turn.run in
    Keeper_unified_turn_failure.record_chat_turn_failure
      ~config:turn.config ~meta:turn.start.meta ~keeper_turn_id:turn.start.keeper_turn_id
      ~turn_ctx_cell ~observation:world_observation ~latency_ms
      ~degraded_retry_applied:settlement.degraded_retry_applied
      ~degraded_retry_deferred:settlement.degraded_retry_deferred
      ~deferred_runtime_lane:turn.run.deferred_lane
      ~lane_terminal_error:turn.run.lane_terminal_error
      ~runtime_attempt_errors:turn.run.runtime_attempt_errors error;
    Keeper_row_broadcast.changed ~keeper_name:meta.name
  in
  close ~record_failure ~restore_keepalive:(fun () -> turn.restore_keepalive meta) ending
;;

(* {1 Where the request can go on from} *)

type stopping_point =
  | Saved_history of Keeper_turn_history.t
  | Settled_session of
      { settled_session : Keeper_official_client_session_store.t
      ; frame : Keeper_repetition_snapshot.t
      }

let stopping_point turn (result : Keeper_agent_run.run_result) =
  match result.history, result.official_client_settlement with
  | Some history, _ -> Ok (Saved_history history)
  | None, Some settled_session ->
    Keeper_repetition_scope.Execution.snapshot turn.run.repetition
    |> Result.map (fun frame -> Settled_session { settled_session; frame })
    |> Result.map_error Keeper_repetition_snapshot.error_to_string
  | None, None -> Error "the run left neither a saved history nor a settled client session"
;;

(* The checkpoint of a run that failed before its runtime was ready to read it. *)
let unread_checkpoint turn error =
  match turn.start.resume, Keeper_internal_error.guidance_preparation_failure error with
  | Checkpoint admission, Some _ -> Some admission
  | Checkpoint _, None | (Admitted_input | Native_call _ | Runtime_retry _ | Gate_decision _), _ ->
    None
;;

let failure_cause error =
  (Failure.of_core_error (Keeper_internal_error.without_guidance_preparation_authority error)).cause
;;

(* {1 A request whose approval was decided} *)

(* Each answered request of an Agent Core run leaves one reading, so an answer
   counts even when a later request of the same run failed. *)
let model_answered (settlement : Keeper_agent_run.turn_settlement) =
  List.exists
    (fun (attempt : Keeper_turn_spend.attempt) -> not (List.is_empty attempt.readings))
    settlement.spend
  ||
  match settlement.result with
  | Ok _ -> true
  | Error error ->
    Keeper_runtime_failure_route.response_observed (Keeper_unified_turn_failure.failure_route error)
;;

(* Whether the run left the request something to go on from: another runtime, a
   checkpoint nothing read, or the one a turn made to stop for newer work. A
   new approval or a person's input holds the request instead. *)
let goes_on turn =
  List.is_empty turn.run.asked_approvals
  &&
  match turn.run.settlement.result with
  | Error error ->
    Option.is_some turn.run.deferred_lane || Option.is_some (unread_checkpoint turn error)
  | Ok { stop_reason = Runtime_agent.InputRequired _; _ } -> false
  | Ok
      { stop_reason =
          ( Runtime_agent.Completed _
          | Runtime_agent.Yielded_to_durable_stimulus _
          | Runtime_agent.Rolled_over _ )
      ; turn_outcome
      ; _
      } -> Keeper_turn_outcome.equal turn_outcome Keeper_turn_outcome.Continuation_checkpoint
;;

let settle_decision turn =
  let result = turn.run.settlement.result in
  match turn.start.approval with
  | None -> None, result
  | Some admission ->
    let { Keeper_direct_native_continuation.keeper_name; operation_id; _ } = turn.start.binding in
    let result, run_end =
      Gate.finish_run ~config:turn.config ~keeper_name ~operation_id
        ~model_answered:(model_answered turn.run.settlement) ~goes_on:(goes_on turn) admission result
    in
    Some (admission, run_end), result
;;

(* A failed run that cannot wait for its approval again ends the request, with
   the cause the Gate layer names or with what it could not read. The run failed
   either way, so both carry its error. A client that refused to go on did no
   work that could fail. *)
let decision_ending ~keeper_name ~turn_ref ~failed_run_end ~decided ~result =
  match decided, result with
  | None, (Ok _ | Error _) | Some _, Ok _ -> Ok ()
  | Some decided, Error run_error ->
    let failed outcome = Error { outcome; failed_with = Some run_error } in
    (match failed_run_end ~run_error decided with
     | Ok Gate.Stays_open -> Ok ()
     | Ok (Gate.Goes_to_next_turn why) ->
       Error (ends (Outcome.handed_over ~keeper_name ~turn_ref (Gate.Conversation_elsewhere why)))
     | Ok (Gate.Ends_with cause) ->
       Log.Keeper.warn ~keeper_name "direct Gate continuation ended: %s"
         (Failure.summary { Failure.cause });
       failed (Outcome.failed ~turn_ref cause)
     | Error detail -> failed (Outcome.unpersisted ~turn_ref Failure.Gate_suspend detail))
;;

(* {1 A request that waits for an approval} *)

let waiting_point turn = function
  | Ok result ->
    stopping_point turn result
    |> Result.map (function
      | Saved_history history -> Gate.Returned_agent_core history
      | Settled_session { settled_session; frame } ->
        Gate.Returned_official_client { settled_session; frame })
  | Error error ->
    (match turn.run.last_checkpoint with
     | Some kept -> Result.map (fun snapshot -> Gate.Captured_agent_core snapshot) kept
     | None ->
       Error
         ("the run failed before it kept a checkpoint to wait at: "
          ^ Failure.summary { Failure.cause = failure_cause error }))
;;

(* What the Keeper wrote to the person before it stopped is theirs to read now:
   the run that goes on writes its own answer. A run that delivered through a
   tool has no words of its own left. *)
let words_before_waiting : (Keeper_agent_run.run_result, Agent_core.Error.t) result -> string
  = function
  | Ok { response_text; turn_outcome = Keeper_turn_outcome.Visible_reply; _ } -> response_text
  | Ok
      { turn_outcome =
          ( Keeper_turn_outcome.Continuation_checkpoint
          | Keeper_turn_outcome.Input_restart
          | Keeper_turn_outcome.Terminal_effect_settled
          | Keeper_turn_outcome.Awaiting_gate_approval
          | Keeper_turn_outcome.Handed_to_next_turn
          | Keeper_turn_outcome.No_visible_reply )
      ; _
      }
  | Error (_ : Agent_core.Error.t) -> ""
;;

let wait_for_approval turn ~decided ~result =
  let { Keeper_direct_native_continuation.keeper_name; operation_id; session_dir; session_id; _ } =
    turn.start.binding
  in
  let waits =
    match decided with
    (* The approval it takes along is decided: a wait for it would be over at
       once. *)
    | Some (_, Gate.Taken_along) -> Ok false
    | Some (_, (Gate.Received | Gate.Left)) | None ->
      Gate.suspend ~source:(waiting_point turn result) ?runtime_lane:turn.run.deferred_lane
        ~config:turn.config ~keeper_name ~operation_id ~session_dir ~session_id
        ~approval_ids:turn.run.asked_approvals ()
  in
  match waits with
  | Ok false -> Ok ()
  | Error detail -> Error (ends (unpersisted turn Failure.Gate_suspend detail))
  | Ok true ->
    turn.on_continuation_committed ();
    (match Gate.reconcile ~config:turn.config ~meta:turn.start.meta with
     | Ok () -> ()
     | Error Gate.Owner_stopping ->
       Log.Keeper.debug ~keeper_name
         "direct Gate reconciliation left to the next start: the Owner is stopping"
     | Error (Gate.Not_reconciled detail) ->
       Log.Keeper.warn ~keeper_name "direct Gate reconciliation: %s" detail);
    Error
      (ends
         (Outcome.answered ~text:(words_before_waiting result) ~turn_ref:turn.start.turn_ref
            Keeper_turn_outcome.Awaiting_gate_approval))
;;

(* {1 A failed run} *)

let goes_on_later turn deferred turn_outcome =
  match deferred with
  | Ok () ->
    turn.on_continuation_committed ();
    ends (Outcome.answered ~turn_ref:turn.start.turn_ref turn_outcome)
  | Error detail -> ends (unpersisted turn Failure.Runtime_continuation_defer detail)
;;

let failed_run turn error =
  let { Keeper_direct_native_continuation.base_path
      ; keeper_name
      ; operation_id
      ; execution_digest
      ; session_dir
      ; session_id
      }
    =
    turn.start.binding
  in
  match turn.run.deferred_lane with
  | Some lane ->
    goes_on_later turn
      (Keeper_direct_runtime_continuation.defer ~base_path ~keeper_name ~operation_id ~session_dir
         ~session_id ~dispatch_snapshot:turn.start.dispatch_snapshot lane)
      Keeper_turn_outcome.Continuation_checkpoint
  | None when turn.run.asked_to_start_over ->
    goes_on_later turn
      (Keeper_direct_input_restart.defer ~base_path ~keeper_name ~operation_id
         ~restarts_so_far:turn.start.input_restarts_used ~now:(Time_compat.now ()))
      Keeper_turn_outcome.Input_restart
  | None ->
    let kept =
      match unread_checkpoint turn error with
      | None -> Ok ()
      | Some admission ->
        Saved.wait_preparation ~base_path ~keeper_name ~operation_id ~execution_digest
          ~failure:error admission
        |> Result.map turn.on_continuation_committed
    in
    let outcome =
      match kept with
      | Ok () -> Outcome.failed ~turn_ref:turn.start.turn_ref (failure_cause error)
      | Error detail -> unpersisted turn Failure.Checkpoint_retain detail
    in
    { outcome; failed_with = Some error }
;;

(* {1 A finished run} *)

let save_checkpoint turn result ~receipt_waits =
  let { Keeper_direct_native_continuation.base_path
      ; keeper_name
      ; operation_id
      ; session_dir
      ; session_id
      ; _
      }
    =
    turn.start.binding
  in
  match stopping_point turn result with
  | Error _ as error -> error
  | Ok (Saved_history history) ->
    Saved.defer ~base_path ~keeper_name ~operation_id ~session_dir ~session_id ~history
      ~receipt_waits
  | Ok (Settled_session { settled_session; frame }) ->
    Saved.defer_official ~base_path ~keeper_name ~operation_id ~settled_session ~frame
      ~receipt_waits
;;

(* The receipt may have arrived while the turn was ending. A failure here leaves
   the wait to the next maintenance pass. *)
let take_early_receipts ~base_path ~keeper_name =
  match Keeper_receipt_wait_sweep.after_wait ~base_path ~keeper_name with
  | Ok () -> ()
  | Error detail ->
    Log.Keeper.warn ~keeper_name "receipt wait not resolved after the turn: %s" detail
;;

(* Saves what the request goes on from when the turn stopped before the request
   was done. The waits the turn asked for go into the transaction that saves its
   checkpoint, so a turn that asked and did not stop at one is an error, not a
   dropped wait. *)
let keep_continuation turn (result : Keeper_agent_run.run_result) =
  let open Result.Syntax in
  let { Keeper_direct_native_continuation.base_path; keeper_name; operation_id; _ } =
    turn.start.binding
  in
  let* receipt_waits =
    Keeper_receipt_wait_resolution.obligations_of_terminal_effect result.terminal_effect_receipt
  in
  match result.stop_reason, receipt_waits with
  | Runtime_agent.InputRequired _, _ :: _ ->
    Error "a turn cannot wait for a receipt and for input at once"
  | Runtime_agent.InputRequired { request; _ }, [] ->
    let+ (_ : Keeper_chat_operation.t) =
      Keeper_owner_registry.defer_direct_input_wait ~base_path ~keeper_name ~operation_id ~request
      |> Result.map_error Keeper_owner_registry.command_error_to_string
    in
    turn.on_continuation_committed ()
  | ( ( Runtime_agent.Completed _
      | Runtime_agent.Yielded_to_durable_stimulus _
      | Runtime_agent.Rolled_over _ )
    , _ )
    when Keeper_turn_outcome.equal result.turn_outcome Keeper_turn_outcome.Continuation_checkpoint
    ->
    let+ () = save_checkpoint turn result ~receipt_waits in
    turn.on_continuation_committed ();
    if not (List.is_empty receipt_waits) then take_early_receipts ~base_path ~keeper_name
  | ( Runtime_agent.Completed _
    | Runtime_agent.Yielded_to_durable_stimulus _
    | Runtime_agent.Rolled_over _ ), [] -> Ok ()
  | ( Runtime_agent.Completed _
    | Runtime_agent.Yielded_to_durable_stimulus _
    | Runtime_agent.Rolled_over _ ), _ :: _ ->
    Error "the turn asked to wait for a receipt but did not end on a checkpoint"
;;

let delivered_to : Keeper_tool_execution.terminal_effect_receipt option -> _ = function
  | Some (Surface_post_completed target) ->
    Some (Keeper_surface_post.delivery_target_of_post_target target)
  | Some (Receipt_wait_requested _) | None -> None
;;

let answer turn ~progress (result : Keeper_agent_run.run_result) =
  let { Start.meta; keeper_turn_id; turn_ref; _ } = turn.start in
  let { settlement; latency_ms; turn_ctx_cell; world_observation; _ } = turn.run in
  let (Keeper_unified_turn_success.Completed committed) =
    Keeper_unified_turn_success.handle ~config:turn.config ~meta ~turn_ctx_cell
      ~observation:world_observation ~latency_ms
      ~degraded_retry_applied:settlement.degraded_retry_applied
      ~degraded_retry_deferred:settlement.degraded_retry_deferred ~keeper_turn_id
      ~spend:settlement.spend ~settled_start:settlement.settled_start
      (Keeper_execution_outcome.create ~lane:Keeper_execution_outcome.Direct result)
  in
  (* The turn is counted in the pulse now, so the Keeper's row is read again. *)
  Keeper_row_broadcast.changed ~keeper_name:meta.name;
  let kept = keep_continuation turn result in
  turn.restore_keepalive committed;
  match kept with
  | Error detail -> unpersisted turn Failure.Checkpoint_retain detail
  | Ok () ->
    Progress.Tracker.complete progress
      ~message:
        (Printf.sprintf "Turn completed: %d tool calls" (Keeper_agent_result.tool_call_count result))
      ();
    Outcome.answered ~text:result.response_text
      ?delivered_to:(delivered_to result.terminal_effect_receipt)
      ?reply_capture:settlement.reply_capture ~turn_ref result.turn_outcome
;;

let settle ~ctx ~on_continuation_committed ~progress (start : Start.t) run =
  let turn =
    { config = ctx.Keeper_types_profile.config
    ; start
    ; run
    ; on_continuation_committed
    ; restore_keepalive = restore_keepalive ctx
    }
  in
  let decided, result = settle_decision turn in
  let finished =
    let open Result.Syntax in
    let* () =
      decision_ending ~keeper_name:start.meta.name ~turn_ref:start.turn_ref
        ~failed_run_end:
          (Gate.failed_run_end ~config:turn.config ~keeper_name:start.meta.name)
        ~decided ~result
    in
    let* () = wait_for_approval turn ~decided ~result in
    Result.map_error (failed_run turn) result
  in
  match finished with
  | Error ending -> close_turn turn ending
  | Ok result -> answer turn ~progress result
;;

module For_testing = struct
  let close = close
  let decision_ending = decision_ending
end
