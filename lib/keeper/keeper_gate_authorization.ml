open Keeper_gate_types

(* Public Gate calls share the resolver's workspace identity before looking
   up a mode, pending row, worker claim, exact rule or audit destination. *)
let canonical_base_path base_path =
  Config_dir_resolver.canonical_base_path base_path
  |> Result.map_error Config_dir_resolver.canonical_base_path_error_to_string
;;

let auto_judge_resume_failure_code_to_string = Keeper_gate_projection.auto_judge_resume_failure_code_to_string
let completion_rejection_of_exact_attempt = Keeper_gate_projection.completion_rejection_of_exact_attempt
let completion_rejection_operator_detail = Keeper_gate_projection.completion_rejection_operator_detail
let status_label = Keeper_gate_projection.status_label
let authorization_source_to_string = Keeper_gate_projection.authorization_source_to_string
let unavailable_reason_to_string = Keeper_gate_projection.unavailable_reason_to_string
let authorization_subject_id = Keeper_gate_projection.authorization_subject_id
let decision_to_yojson = Keeper_gate_projection.decision_to_yojson
let authorization_metadata = Keeper_gate_projection.authorization_metadata

type cycle_grant_entry =
  { approval_id : string
  ; channel : Keeper_continuation_channel.t
  }

(* An approval that Gate replay already consumed for a run that starts on a
   worker after the replay returns. It is made only by
   [carry_committed_cycle_grant], and only from [Consumption_committed]. The
   identity is the one consumption matched (workspace, Keeper, operation and
   the input's request fingerprint), so the worker's request takes it only
   when it is that same request. *)
type carried_grant_entry =
  { carried_approval_id : string
  ; consumption_audit_receipt : Keeper_approval.Audit.receipt
  ; carried_base_path : string
  ; carried_keeper_name : string
  ; carried_operation : string
  ; carried_input_fingerprint : string
  }

type cycle_grant_state =
  | Cycle_grant_available of cycle_grant_entry
  | Cycle_grant_carried of carried_grant_entry
  | Cycle_grant_consumed

type cycle_grant =
  { mutex : Cross_context_mutex.t
  ; state : cycle_grant_state Atomic.t
  }

type cycle_grant_take_result =
  | Cycle_grant_authorized of string * Keeper_approval.Audit.receipt
  | Cycle_grant_not_applicable
  | Cycle_grant_temporarily_unavailable of string * unavailable_reason

let cycle_grant_of_resolution (resolution : Keeper_event_queue.hitl_resolution) =
  match resolution.decision with
  | Keeper_event_queue.Hitl_approved ->
    Some
      { mutex = Cross_context_mutex.create ()
      ; state =
          Atomic.make
            (Cycle_grant_available { approval_id = resolution.approval_id; channel = resolution.channel })
      }
  | Keeper_event_queue.Hitl_rejected _ -> None
;;

let carried_grant_matches entry (request : request) =
  String.equal entry.carried_base_path request.base_path
  && String.equal entry.carried_keeper_name request.keeper_name
  && String.equal entry.carried_operation request.operation
  && String.equal
       entry.carried_input_fingerprint
       (Keeper_approval_request_fingerprint.request_fingerprint request.input)
;;

(* The host is making the call of this approval, and the approval is not what
   lets it start: the input is no longer the approved one, so the call is
   judged as a new request, or the call needs no decision here. The approval
   is spent before that: while it is unspent, the next wake takes it that
   nothing has begun and makes the call again. The approval of a call that the
   Keeper makes stays, because the turn that holds it makes other calls too. *)
let spend_host_approval ~base_path ~id =
  let open Result.Syntax in
  let* approved = Keeper_approval_queue.approved_resolution_request ~base_path ~id in
  match approved with
  | None -> Ok ()
  | Some { keeper_name; tool_name; input } ->
    (match maker_of_operation tool_name with
     | Keeper_makes -> Ok ()
     | Host_makes (_ : replayable) ->
       let* consumption =
         Keeper_approval_queue.consume_approved_resolution
           ~base_path
           ~id
           ~keeper_name
           ~tool_name
           ~input
       in
       (match consumption with
        | Keeper_approval_queue_result.Consumption_committed
            (_ : Keeper_approval.Audit.receipt)
        | Keeper_approval_queue_result.Consumption_already_committed -> Ok ()
        | Keeper_approval_queue_result.Consumption_not_matching ->
          Error (Keeper_approval_queue_result.Grant_request_mismatch id)))
;;

let take_matching_cycle_grant grant request =
  match Atomic.get grant.state with
  | Cycle_grant_consumed -> Cycle_grant_not_applicable
  | Cycle_grant_available _ | Cycle_grant_carried _ ->
    Cross_context_mutex.with_lock grant.mutex (fun () ->
      match Atomic.get grant.state with
      | Cycle_grant_consumed -> Cycle_grant_not_applicable
      | Cycle_grant_carried entry ->
        (* The approval was consumed before this run was handed over. A
           different request does not take it, as a non-matching
           consumption leaves an available grant in place. *)
        if carried_grant_matches entry request
        then (
          Atomic.set grant.state Cycle_grant_consumed;
          Cycle_grant_authorized
            (entry.carried_approval_id, entry.consumption_audit_receipt))
        else Cycle_grant_not_applicable
      | Cycle_grant_available entry ->
        let unavailable error =
          Cycle_grant_temporarily_unavailable
            (entry.approval_id, Approval_grant_unavailable error)
        in
        (match
           Keeper_approval_queue.consume_approved_resolution
             ~base_path:request.base_path
             ~id:entry.approval_id
             ~keeper_name:request.keeper_name
             ~tool_name:request.operation
             ~input:request.input
         with
         | Error error -> unavailable error
         | Ok Keeper_approval_queue_result.Consumption_not_matching ->
           Result.fold
             ~ok:(fun () -> Cycle_grant_not_applicable)
             ~error:unavailable
             (spend_host_approval ~base_path:request.base_path ~id:entry.approval_id)
         | Ok Keeper_approval_queue_result.Consumption_already_committed ->
           Atomic.set grant.state Cycle_grant_consumed;
           Cycle_grant_not_applicable
         | Ok (Keeper_approval_queue_result.Consumption_committed audit_receipt) ->
           Atomic.set grant.state Cycle_grant_consumed;
           Cycle_grant_authorized (entry.approval_id, audit_receipt)))
;;

let start_exempt ?cycle_grant ~base_path () =
  match cycle_grant with
  | None -> Ok ()
  | Some grant ->
    (match canonical_base_path base_path with
     | Error reason -> Error (Queue_storage_unavailable { path = base_path; reason })
     | Ok base_path ->
       Cross_context_mutex.with_lock grant.mutex (fun () ->
         match Atomic.get grant.state with
         | Cycle_grant_consumed | Cycle_grant_carried _ -> Ok ()
         | Cycle_grant_available
             { approval_id; channel = (_ : Keeper_continuation_channel.t) } ->
           spend_host_approval ~base_path ~id:approval_id
           |> Result.map_error (fun error -> Approval_grant_unavailable error)))
;;

let cycle_grant_covers grant ~base_path ~keeper_name ~operation ~input =
  match Atomic.get grant.state with
  | Cycle_grant_consumed | Cycle_grant_carried _ -> false
  | Cycle_grant_available { approval_id; channel = (_ : Keeper_continuation_channel.t) } ->
    Option.bind (Result.to_option (canonical_base_path base_path)) (fun base_path ->
      Keeper_approval_queue.approved_resolution_request ~base_path ~id:approval_id
      |> Result.to_option
      |> Option.join)
    |> Option.fold
         ~none:false
         ~some:(fun (approved : Keeper_approval_queue_result.approved_resolution_request) ->
           let fingerprint = Keeper_approval_request_fingerprint.request_fingerprint in
           String.equal approved.keeper_name keeper_name
           && String.equal approved.tool_name operation
           && String.equal (fingerprint approved.input) (fingerprint input))
;;

let request_turn_id request =
  Option.bind request.causal_context (fun context -> context.turn_id)
;;

let record_cycle_grant_unavailable
      ~base_path
      ~keeper_name
      ~operation
      ?turn_id
      ?task_id
      ~approval_id
      reason
  =
  Log.Keeper.warn
    ~keeper_name
    "one-shot Gate grant unavailable; this call did not consume it operation=%s reason=%s"
    operation
    (unavailable_reason_to_string reason);
  ignore
    (Keeper_approval.Audit.record
       ~base_path
       ~event_type:Keeper_approval.Audit.Gate_grant_unavailable
       ~id:approval_id
       ~keeper_name
       ~tool_name:operation
       ?turn_id
       ?task_id
       ~source_approval_id:approval_id
       ());
  Otel_metric_store.inc_counter
    Keeper_metrics.(to_string ApprovalQueueFailures)
    ~labels:[ "keeper", keeper_name; "site", "cycle_grant_lookup" ]
    ()
;;

type carried_grant_refusal =
  | Carried_grant_already_consumed
  | Carried_grant_not_matching
  | Carried_grant_unavailable of unavailable_reason

let carried_grant_refusal_to_string = function
  | Carried_grant_already_consumed -> "approval_already_consumed"
  | Carried_grant_not_matching -> "approval_not_matching"
  | Carried_grant_unavailable reason ->
    "approval_unavailable: " ^ unavailable_reason_to_string reason
;;

let carry_committed_cycle_grant
      grant
      ~base_path
      ~keeper_name
      ~operation
      ~input
      ?turn_id
      ?task_id
      ()
  =
  match canonical_base_path base_path with
  | Error reason ->
    Error
      (Carried_grant_unavailable
         (Queue_storage_unavailable { path = base_path; reason }))
  | Ok base_path ->
    Cross_context_mutex.with_lock grant.mutex (fun () ->
      match Atomic.get grant.state with
      | Cycle_grant_consumed | Cycle_grant_carried _ ->
        Error Carried_grant_already_consumed
      | Cycle_grant_available entry ->
        (match
           Keeper_approval_queue.consume_approved_resolution
             ~base_path
             ~id:entry.approval_id
             ~keeper_name
             ~tool_name:operation
             ~input
         with
         | Error error ->
           let reason = Approval_grant_unavailable error in
           record_cycle_grant_unavailable
             ~base_path
             ~keeper_name
             ~operation
             ?turn_id
             ?task_id
             ~approval_id:entry.approval_id
             reason;
           Error (Carried_grant_unavailable reason)
         | Ok Keeper_approval_queue_result.Consumption_not_matching ->
           Error Carried_grant_not_matching
         | Ok Keeper_approval_queue_result.Consumption_already_committed ->
           Atomic.set grant.state Cycle_grant_consumed;
           Error Carried_grant_already_consumed
         | Ok (Keeper_approval_queue_result.Consumption_committed audit_receipt) ->
           Atomic.set grant.state Cycle_grant_consumed;
           Ok
             { mutex = Cross_context_mutex.create ()
             ; state =
                 Atomic.make
                   (Cycle_grant_carried
                      { carried_approval_id = entry.approval_id
                      ; consumption_audit_receipt = audit_receipt
                      ; carried_base_path = base_path
                      ; carried_keeper_name = keeper_name
                      ; carried_operation = operation
                      ; carried_input_fingerprint =
                          Keeper_approval_request_fingerprint.request_fingerprint input
                      })
             }))
;;

let approval_sse_audit_event = "approval:audit"

(* Authorization is already committed when these receipts exist.  A failed
   audit append therefore cannot turn [Allow] into an error or invite the tool
   caller to retry the external effect.  Publish only the failed receipts as
   observation; the append boundary has already recorded the same failure in
   logs and metrics if no Dashboard SSE client is connected. *)
let broadcast_failed_authorization_audits ~keeper_name ~source receipts =
  let id = authorization_subject_id source in
  List.iter
    (fun (receipt : Keeper_approval.Audit.receipt) ->
       match receipt.write_result with
       | Ok () -> ()
       | Error _ ->
         (try
            (* An approval event goes to the Keeper's readers (RFC
               keeper-events-reach-their-readers §6-3). *)
            Option.iter
              (fun about ->
                Sse.broadcast ~about
                  (`Assoc
                      [ "type", `String approval_sse_audit_event
                      ; ( "payload"
                        , `Assoc
                            [ "id", Json_encode.string_opt id
                            ; "audit", Keeper_approval.Audit.receipt_to_yojson receipt
                            ] )
                      ]))
              (Keeper_event_topic.of_keeper_name keeper_name)
          with
          | Eio.Cancel.Cancelled _ as exn ->
            (* Authorization is already committed.  This observation lane must
               not turn cancellation into a lost [Allow] or consume a one-shot
               grant without giving the caller its authorization. *)
            Log.Keeper.warn
              ~keeper_name
              "approval audit failure SSE publish cancelled event=%s err=%s"
              (Keeper_approval.Audit.event_to_string receipt.event_type)
              (Printexc.to_string exn)
          | exn ->
            Log.Keeper.warn
              ~keeper_name
              "approval audit failure SSE publish failed event=%s err=%s"
              (Keeper_approval.Audit.event_to_string receipt.event_type)
              (Printexc.to_string exn)))
    receipts
;;

let allow request source audit_receipts =
  broadcast_failed_authorization_audits
    ~keeper_name:request.keeper_name
    ~source
    audit_receipts;
  Allow { source; audit_receipts }
;;

let observe_authorization_of_failed_result authorization =
  Log.Keeper.info
    "Gate-authorized tool call failed; authorization=%s"
    (Yojson.Safe.to_string (decision_to_yojson (Allow authorization)))
;;

(* The Gate's own [authorization_source] carries the identifier it resolved
   with; the audit event already records that identifier in its own fields, so
   what it is missing is the tag. Map to the payload-free contract variant
   rather than a string, so a new Gate authority cannot reach the audit log
   without this match being updated. *)
let audit_authorization_source
  : authorization_source -> Keeper_approval_queue_rules_types.authorization_source
  = function
  | One_shot_resolution _ -> Keeper_approval_queue_rules_types.One_shot_resolution
  | Exact_always_rule _ -> Keeper_approval_queue_rules_types.Exact_always_rule
  | Keeper_always_allow -> Keeper_approval_queue_rules_types.Keeper_always_allow
  | Workspace_always_allow ->
    Keeper_approval_queue_rules_types.Workspace_always_allow
  | Readonly_sandbox -> Keeper_approval_queue_rules_types.Readonly_sandbox
  | Local_output -> Keeper_approval_queue_rules_types.Local_output
  | Observed_in_box _ -> Keeper_approval_queue_rules_types.Observed_in_box
  | Judged_by_cable _ -> Keeper_approval_queue_rules_types.Judged_by_cable
;;

let audit_allow request ?rule_match ?source_approval_id ?decision_source source =
  Keeper_approval.Audit.record
    ~base_path:request.base_path
    ~event_type:Keeper_approval.Audit.Gate_allowed
    ~authorization_source:(audit_authorization_source source)
    ~id:
      (match source with
       | One_shot_resolution approval_id -> approval_id
       | Exact_always_rule rule_id -> rule_id
       | Judged_by_cable { call_id; _ } -> call_id
       | Keeper_always_allow
       | Workspace_always_allow
       | Readonly_sandbox
       | Local_output
       | Observed_in_box _ ->
         Keeper_approval_queue.generate_id ())
    ~keeper_name:request.keeper_name
    ~tool_name:request.operation
    ?turn_id:(request_turn_id request)
    ?task_id:request.task_id
    ?rule_match
    ?source_approval_id
    ?decision_source
    ()
;;

let request_origin (request : request) =
  match request.causal_context with
  | Some context -> context.origin
  | None -> Keeper_approval_origin.unavailable
;;

let open_request (request : request) =
  Keeper_approval_queue.open_request
    ~origin:(request_origin request)
    ~keeper_name:request.keeper_name
    ~tool_name:request.operation
    ~input:request.input
    ~base_path:request.base_path
    ?task_id:request.task_id
    ?continuation_channel:request.continuation_channel
    ()
;;

(* The judge of a waiting call reads its row, and finds the place of the call
   beside the turn that made it. *)
let request_context ?destination (context : causal_context) =
  match context.snapshot, destination with
  | `Assoc turn, Some place -> `Assoc (turn @ [ destination_key, place ])
  | snapshot, (Some _ | None) -> snapshot
;;

let submit ?observation ?cable_handover ?destination request =
  Keeper_approval_queue.submit_pending
    ~origin:(request_origin request)
    ~keeper_name:request.keeper_name
    ~tool_name:request.operation
    ~input:request.input
    ~call_summary:request.call_summary
    ~base_path:request.base_path
    ?turn_id:(request_turn_id request)
    ?request_context:(Option.map (request_context ?destination) request.causal_context)
    ?observation
    ?cable_handover
    ?task_id:request.task_id
    ?continuation_channel:request.continuation_channel
    ()
;;

(* What the box refused, in the shape the row stores and the judge reads.
   The stderr tail is bounded here, once, by the operator's knob,
   so the durable row and the keeper's own deferred receipt carry the same
   bytes. *)
let observed_refusal ~refusal_kind ~status ~stderr =
  Keeper_approval_queue_rules_types.observed_refusal
    ~max_stderr_bytes:File_setting.(read judge_stderr_bytes)
    ~refusal_kind
    ~status:
      (match status with
       | Unix.WEXITED code -> Keeper_approval_queue_rules_types.Observed_exit code
       | Unix.WSIGNALED signal -> Keeper_approval_queue_rules_types.Observed_signal signal
       | Unix.WSTOPPED signal -> Keeper_approval_queue_rules_types.Observed_stopped signal)
    ~stderr
;;
