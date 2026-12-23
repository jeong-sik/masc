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

let ensure_resolution_chat_projection =
  Keeper_approval_queue_projection.ensure_resolution_chat_projection
let ensure_replay_chat_projection =
  Keeper_approval_queue_projection.ensure_replay_chat_projection
let continuation_settled_chat_projection_present =
  Keeper_approval_queue_projection.continuation_settled_chat_projection_present

type continuation_projection_result =
  Keeper_approval_queue_result.continuation_projection_result =
  | Continuation_projection_recorded
  | Continuation_projection_not_ready

type delivery_mode = Host_turn | Native_input

let settled_continuation_readiness mode
      ~base_path ~keeper_name ~(resolution : Keeper_event_queue.hitl_resolution) =
  match resolution.decision with
  | Keeper_event_queue.Hitl_rejected _ -> Ok (Continuation_ready None)
  | Keeper_event_queue.Hitl_approved ->
    (match approved_resolution_delivery ~base_path ~id:resolution.approval_id with
     | Ok { request; _ } when Keeper_gate_types.requires_human request.tool_name ->
       (* Only the receiving turn may spend this decision. Close any unused
          review before writing its receipt. A retry can finish the receipt
          after a crash without giving the next turn an executable grant. *)
       (match close_human_review ~base_path ~keeper_name
                ~id:resolution.approval_id ~channel:resolution.channel with
        | Error error -> Error (grant_error_to_string error)
        | Ok Consumption_not_matching -> Error "human review does not match its continuation"
        | Ok (Consumption_committed _ | Consumption_already_committed) ->
          Ok (Continuation_ready (Some request.tool_name)))
     | Ok delivery ->
       (match mode with
        | Host_turn -> Ok (continuation_readiness_of_delivery delivery)
        | Native_input ->
          if String.equal delivery.request.keeper_name keeper_name
          then Ok (Continuation_ready (Some delivery.request.tool_name))
          else Error "native continuation belongs to another Keeper")
     | Error error -> Error (grant_error_to_string error))
;;

let record_delivery mode
      ~base_path ~keeper_name ~(resolution : Keeper_event_queue.hitl_resolution) =
  Result.bind (settled_continuation_readiness mode ~base_path ~keeper_name ~resolution)
    (fun readiness ->
      Keeper_approval_queue_projection.record_settled_continuation
        ~base_path ~keeper_name ~approval_id:resolution.approval_id ~readiness)
;;

let ensure_settled_continuation_chat_projection = record_delivery Host_turn
let record_native_continuation_delivery = record_delivery Native_input

let ensure_failed_continuation_chat_projection
      ~base_path ~keeper_name ~(resolution : Keeper_event_queue.hitl_resolution)
      ~(route : Keeper_runtime_failure_route.route) =
  Result.bind (settled_continuation_readiness Host_turn ~base_path ~keeper_name ~resolution)
    (fun readiness ->
      Keeper_approval_queue_projection.record_failed_continuation
        ~base_path ~keeper_name ~approval_id:resolution.approval_id ~readiness ~route)
;;
