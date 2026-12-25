open Keeper_approval_queue_rules
open Keeper_approval_queue_result
open Keeper_approval_queue_grant

let record_resolution_delivery_failure ~keeper_name ~approval_id reason =
  Otel_metric_store.inc_counter
    Keeper_metrics.(to_string ApprovalQueueFailures)
    ~labels:
      [ "keeper", keeper_name
      ; ( "site"
        , Keeper_approval_queue_failure_site.(to_label Resolution_delivery) )
      ]
    ();
  Log.Keeper.error
    ~keeper_name
    "hitl resolution delivery failed approval=%s: %s"
    approval_id
    reason
;;

let signal_resolution_after_commit ~base_path ~keeper_name ~approval_id =
  try
    let outcome =
      Keeper_registry.wakeup_running
        ~intent:Keeper_registry.Hitl_resolution
        ~base_path
        keeper_name
    in
    let outcome_label, detail =
      match outcome with
      | Keeper_registry.Signaled -> "signaled", "running"
      | Keeper_registry.Deferred_unregistered ->
        "deferred_unregistered", "unregistered"
      | Keeper_registry.Deferred_not_running phase ->
        "deferred_not_running", Keeper_state_machine.phase_to_string phase
      | Keeper_registry.Deferred_lifecycle denial ->
        ( "deferred_lifecycle"
        , Keeper_lifecycle_admission.autonomous_denial_to_wire denial )
    in
    Otel_metric_store.inc_counter
      Keeper_metrics.(to_string ApprovalResolutionSignal)
      ~labels:[ "keeper", keeper_name; "outcome", outcome_label ]
      ();
    Log.Keeper.info
      ~keeper_name
      "hitl resolution committed approval=%s signal=%s phase=%s"
      approval_id
      outcome_label
      detail
  with
  | Eio.Cancel.Cancelled _ as exn -> raise exn
  | exn ->
    Otel_metric_store.inc_counter
      Keeper_metrics.(to_string ApprovalQueueFailures)
      ~labels:
        [ "keeper", keeper_name
        ; "site", Keeper_approval_queue_failure_site.(to_label Resolution_signal)
        ]
      ();
    Log.Keeper.error
      ~keeper_name
      "hitl resolution signal failed after durable commit approval=%s: %s"
      approval_id
      (Printexc.to_string exn)
;;

let commit_keeper_approval_resolution
    ~base_path ~keeper_name ~approval_id ~decision
    ~(channel : Keeper_continuation_channel.t) =
  match
    try
      Keeper_registry_event_queue.enqueue_hitl_resolution_durable_result
        ~base_path
        ~keeper_name
        ~approval_id
        ~decision
        ~channel
    with
    | Eio.Cancel.Cancelled _ as exn -> raise exn
    | exn ->
      Error
        (Keeper_registry_event_queue.Hitl_enqueue_failed
           (Printexc.to_string exn))
  with
  | Ok () -> Ok ()
  | Error Keeper_registry_event_queue.Hitl_recipient_absent as error ->
    (* No Keeper exists with the addressed name. That is a terminal
       disposition the caller settles, not a delivery failure, so it gets
       neither the failure counter nor an ERROR log here. *)
    error
  | Error (Keeper_registry_event_queue.Hitl_enqueue_failed reason) as error ->
    record_resolution_delivery_failure ~keeper_name ~approval_id reason;
    error
;;

let hitl_resolution_decision_of_approval_decision = function
  | Decision.Approve -> Keeper_event_queue.Hitl_approved
  | Decision.Reject rationale -> Keeper_event_queue.Hitl_rejected rationale
;;

let deliver_resolution ~base_path (entry : pending_approval) decision =
  commit_keeper_approval_resolution
    ~base_path
    ~keeper_name:entry.keeper_name
    ~approval_id:entry.id
    ~decision:(hitl_resolution_decision_of_approval_decision decision)
    ~channel:entry.continuation_channel
;;

(* The resolving side and the turn that takes the decision both ask for this
   row, and either may write it first. Reading who decided here gives both the
   same row. *)
let ensure_resolution_chat_projection ~base_path ~keeper_name ~approval_id ~tool_name ~decision =
  Keeper_approval_queue_projection.ensure_resolution_chat_projection
    ~base_path ~keeper_name ~approval_id ~tool_name ~decision
    ~decided_by:(decided_by ~base_path ~id:approval_id)
;;

let ensure_replay_chat_projection =
  Keeper_approval_queue_projection.ensure_replay_chat_projection
let continuation_settled_chat_projection_present =
  Keeper_approval_queue_projection.continuation_settled_chat_projection_present

type continuation_projection_result =
  Keeper_approval_queue_result.continuation_projection_result =
  | Continuation_projection_recorded
  | Continuation_projection_not_ready
  | Continuation_projection_left_for_next_turn

(* Close an unused approval before its receipt is written. A retry can finish
   the receipt after a crash without giving the next turn an executable
   grant. The request names the Keeper that asked: an operator can give the
   row to another one, and that one's turn closes the approval. *)
let close_unused ~base_path ~id ~channel (request : approved_resolution_request) =
  let { keeper_name; tool_name; input } = request in
  let closed =
    if Keeper_gate_types.is_scoped_review tool_name
    then close_review ~base_path ~id ~keeper_name ~channel
    else close_approved_resolution ~base_path ~id ~keeper_name ~tool_name ~input
  in
  match closed with
  | Error error -> Error (grant_error_to_string error)
  | Ok Consumption_not_matching -> Error "the approval does not match its continuation"
  | Ok (Consumption_committed _ | Consumption_already_committed) -> Ok ()
;;

(* No turn takes a decision of a chat request that was called off, so nobody
   makes the call any more, and nobody waits for the rest of one that began. *)
let settle_called_off
      ~base_path ~keeper_name ~(resolution : Keeper_event_queue.hitl_resolution) =
  let id = resolution.approval_id in
  let closed =
    match resolution.decision with
    | Keeper_event_queue.Hitl_rejected _ -> Ok None
    | Keeper_event_queue.Hitl_approved ->
      (match approved_resolution_delivery ~base_path ~id with
       | Error error -> Error (grant_error_to_string error)
       | Ok { progress = Spent _; request } -> Ok (Some request.tool_name)
       | Ok { progress = Unspent; request } ->
         close_unused ~base_path ~id ~channel:resolution.channel request
         |> Result.map (fun () -> Some request.tool_name))
  in
  Result.bind closed (fun tool_name ->
    Keeper_approval_queue_projection.record_settled_continuation
      ~base_path ~keeper_name ~approval_id:id ~readiness:(Continuation_ready tool_name))
  |> Result.map (fun (_ : continuation_projection_result) -> ())
;;

let approval_is_spent ~base_path (resolution : Keeper_event_queue.hitl_resolution) =
  match resolution.decision with
  | Keeper_event_queue.Hitl_rejected _ -> Ok false
  | Keeper_event_queue.Hitl_approved ->
    approved_resolution_delivery ~base_path ~id:resolution.approval_id
    |> Result.map (fun (delivery : approved_resolution_delivery) ->
      match delivery.progress with
      | Spent _ -> true
      | Unspent -> false)
;;

let settled_continuation_readiness
      ~base_path ~keep_unused ~(resolution : Keeper_event_queue.hitl_resolution) =
  match resolution.decision with
  | Keeper_event_queue.Hitl_rejected _ -> Ok (Continuation_ready None)
  | Keeper_event_queue.Hitl_approved ->
    let id = resolution.approval_id in
    (match approved_resolution_delivery ~base_path ~id with
     | Error error -> Error (grant_error_to_string error)
     | Ok { request; progress } ->
       let ready = Continuation_ready (Some request.tool_name) in
       let maker = Keeper_gate_types.maker_of_operation request.tool_name in
       (match Approved_effect_laws.after_the_turn progress maker keep_unused with
        | Done -> Ok ready
        | Wait ->
          (match maker with
           | Keeper_makes -> Ok Continuation_left_for_next_turn
           | Host_makes _ -> Ok Continuation_waiting_for_replay)
        | Close ->
          close_unused ~base_path ~id ~channel:resolution.channel request
          |> Result.map (fun () -> ready)))
;;

let ensure_settled_continuation_chat_projection
      ~base_path ~keeper_name ~keep_unused
      ~(resolution : Keeper_event_queue.hitl_resolution) =
  Result.bind (settled_continuation_readiness ~base_path ~keep_unused ~resolution)
    (fun readiness ->
      Keeper_approval_queue_projection.record_settled_continuation
        ~base_path ~keeper_name ~approval_id:resolution.approval_id ~readiness)
;;

let ensure_failed_continuation_chat_projection
      ~base_path ~keeper_name ~keep_unused
      ~(resolution : Keeper_event_queue.hitl_resolution)
      ~(route : Keeper_runtime_failure_route.route) =
  Result.bind (settled_continuation_readiness ~base_path ~keep_unused ~resolution)
    (fun readiness ->
      Keeper_approval_queue_projection.record_failed_continuation
        ~base_path ~keeper_name ~approval_id:resolution.approval_id ~readiness ~route)
;;
