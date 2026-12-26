(** Approval audit and presentation effects, separate from queue persistence. *)
open Keeper_approval_queue_rules_types
open Keeper_approval_queue_result

let approval_sse_pending_event = "approval:pending"
let approval_sse_resolved_event = "approval:resolved"
let approval_sse_summary_event = "approval:summary_updated"

let input_preview_of_json (json : Yojson.Safe.t) =
  (* Per-leaf marker-aware truncation: a naive [String.sub] on the
     serialized form would chop a [masc:blob ...] marker mid-field and
     leave sha256/bytes/mime malformed so the approval-queue viewer
     cannot round-trip the preview. *)
  Observability_redact.approval_preview_of_json ~max_len:200 json
;;

type shown_input =
  { input : Yojson.Safe.t
  ; masked : bool
  ; original : Yojson.Safe.t option
  }

(* An outside-text review holds the arguments of the held call as the JSON text
   [Keeper_outside_text] printed. In any other request a string is the caller's
   own, whatever its field is called, and may be what runs. *)
let mask_secret_keys (entry : pending_approval) =
  let input =
    match entry.input with
    | `Assoc fields when Keeper_gate_types.is_scoped_review entry.tool_name ->
      `Assoc
        (List.map
           (function
             | "arguments", `String text ->
               "arguments", `String (Secret_key_name.mask_json_text text)
             | field -> field)
           fields)
    | input -> input
  in
  Secret_key_name.mask_json input
;;

(* The masks of a chat approval, on the stored input, and the value of every key
   that names a secret: a chat approval shows [db_password], for it has no original
   to open. The printed line is masked once more there, and a mask over a number
   leaves text that is no JSON: that text is shown as one string. *)
let shown_input (entry : pending_approval) =
  let redaction =
    Keeper_secret_redaction.snapshot
      ~base_path:entry.audit_base_path
      ~keeper_name:entry.keeper_name
  in
  let printed =
    Keeper_tool_approval_policy.printed_input
      ~redact_text:(Keeper_secret_redaction.redact_approval_text redaction)
      (mask_secret_keys entry)
  in
  if String.equal printed (Yojson.Safe.to_string entry.input)
  then { input = entry.input; masked = false; original = None }
  else
    { input =
        (match Yojson.Safe.from_string printed with
         | json -> json
         | exception Yojson.Json_error _ -> `String printed)
    ; masked = true
    ; original = Some entry.input
    }
;;

type input_fields =
  | No_input
  | Masked_input
  | Masked_and_original_input of { decides : string -> bool }

let input_json_fields (entry : pending_approval) = function
  | No_input -> []
  | (Masked_input | Masked_and_original_input _) as fields ->
    let shown = shown_input entry in
    [ "input", shown.input
    ; "input_preview", `String (input_preview_of_json shown.input)
    ; "input_masked", `Bool shown.masked
    ]
    @
    (match fields with
     | Masked_and_original_input { decides } ->
       [ ( "original_input"
         , match shown.original with
           | Some original when decides entry.keeper_name -> original
           | Some _ | None -> `Null )
       ]
     | No_input | Masked_input -> [])
;;

(* The audit witness keeps the stored route. The dashboard and SSE show
   only its public coordinates. *)
let origin_json_fields ~channel (entry : pending_approval) =
  [ "origin", Keeper_approval_origin.to_yojson entry.origin
  ; "continuation_channel", channel entry.continuation_channel
  ]
;;

let audit_origin = origin_json_fields ~channel:Keeper_continuation_channel.to_yojson

let pending_entry_json_fields ~input (entry : pending_approval) =
  [ "id", `String entry.id
  ; "keeper_name", `String entry.keeper_name
  ; "tool_name", `String entry.tool_name
  ; "input_hash", `String entry.input_hash
  ; "sequence", `Int entry.sequence
  ; "requested_at", `Float entry.requested_at
  ; "waiting_s", `Float (Unix.gettimeofday () -. entry.requested_at)
  ; "turn_id", Json_encode.int_opt entry.turn_id
  ; "task_id", Json_encode.string_opt entry.task_id
  ; "goal_id", Json_encode.string_opt entry.goal_id
  ; ( "cable_handover"
    , Option.fold ~none:`Null ~some:cable_handover_to_yojson entry.cable_handover )
  ]
  @ origin_json_fields ~channel:Keeper_continuation_channel.public_yojson entry
  @ input_json_fields entry input
    @ [ "summary_status", summary_status_to_yojson entry.summary_status
      ; "exact_attempt", exact_attempt_state_to_yojson entry.exact_attempt
      ; ( "summary_attempt_disposition"
        , summary_attempt_disposition_to_yojson
            entry.summary_attempt_disposition )
      ; ( "phase"
        , approval_queue_phase_to_yojson
            (phase_of_summary_attempt
               ~disposition:entry.summary_attempt_disposition
               ~exact_attempt:entry.exact_attempt
               ~summary_status:entry.summary_status) )
      ]
;;

(* Every reader of the Keeper gets this event, and not all of them may decide. *)
let broadcast_pending entry audit_receipt =
  try
    Option.iter
      (fun about ->
        Sse.broadcast ~about
          (`Assoc
              [ "type", `String approval_sse_pending_event
              ; ( "payload"
                , `Assoc
                    (pending_entry_json_fields
                       ~input:Masked_input
                       entry
                     @ [ "audit", Keeper_approval.Audit.receipt_to_yojson audit_receipt ]) )
              ]))
      (Keeper_event_topic.of_keeper_name entry.keeper_name)
  with
  | Eio.Cancel.Cancelled _ as e -> raise e
  | exn ->
    Keeper_approval_queue_rules.record_queue_failure
      ~keeper_name:entry.keeper_name
      ~site:"broadcast_pending"
      ~id:entry.id
      ~event_type:(Keeper_approval.Audit.event_to_string Keeper_approval.Audit.Pending)
      exn
;;

let append_chat_projection ~base_path ~keeper_name lifecycle =
  Keeper_chat_store.append_approval_lifecycle_once
    ~base_dir:base_path
    ~keeper_name
    ~lifecycle
  |> Result.map (fun (_ : Keeper_chat_store.append_once_result) -> ())
;;

let record_pending ~call_summary (entry : pending_approval) =
  Log.Keeper.info
    "HITL_APPROVAL_PENDING: id=%s sequence=%d keeper=%s tool=%s"
    entry.id
    entry.sequence
    entry.keeper_name
    entry.tool_name;
  let audit_receipt =
    Keeper_approval.Audit.record
      ~base_path:entry.audit_base_path
      ~event_type:Keeper_approval.Audit.Pending
      ~extra_fields:(audit_origin entry)
      ~id:entry.id
      ~keeper_name:entry.keeper_name
      ~tool_name:entry.tool_name
      ?turn_id:entry.turn_id
      ?task_id:entry.task_id
      ?goal_id:entry.goal_id
      ()
  in
  broadcast_pending entry audit_receipt;
  (* The parked call becomes visible before its answer does. The turn that
     asked keeps running, so without this row the operator sees a tool call
     and then nothing at all until the resolution lands. A projection failure
     is logged and dropped: it must not stop the approval from being queued.
     [call_summary] is the producer's own one-line statement of the call,
     carried on the Gate request; this queue never derives one from the
     input. *)
  (match
     append_chat_projection
       ~base_path:entry.audit_base_path
       ~keeper_name:entry.keeper_name
       { Keeper_chat_store.approval_id = entry.id
       ; tool_name = Some entry.tool_name
       ; held_tool =
           Keeper_gate_types.held_tool ~operation:entry.tool_name ~input:entry.input
       ; phase = Keeper_approval_lifecycle.Approval_requested
       ; artifact_ref = None
       ; call_summary
       ; decided_by = None
       }
   with
   | Ok () -> ()
   | Error detail ->
     Log.Keeper.error
       "approval request chat projection failed approval=%s: %s"
       entry.id
       detail);
  audit_receipt
;;

let summary_audit_extras (entry : pending_approval) : (string * Yojson.Safe.t) list =
  match entry.summary_status with
  | Summary_available summary -> [ "model_run_id", `String summary.model_run_id ]
  | Summary_failed { reason } -> [ "failure_reason", `String reason ]
  | Summary_not_requested | Summary_pending -> []
;;

let record_summary_updated ~now (entry : pending_approval) =
  let event_ts =
    match entry.summary_status with
    | Summary_available summary -> summary.generated_at
    | Summary_not_requested | Summary_pending | Summary_failed _ -> now
  in
  (* See Keeper_approval.Audit.record: it logs write failures; the summary broadcast must still run. *)
  ignore
    (Keeper_approval.Audit.record
       ~base_path:entry.audit_base_path
       ~event_type:Keeper_approval.Audit.Summary_updated
       ~id:entry.id
       ~keeper_name:entry.keeper_name
       ~tool_name:entry.tool_name
       ~summary_status:entry.summary_status
       ~exact_attempt:entry.exact_attempt
       ~summary_attempt_disposition:entry.summary_attempt_disposition
       ~timestamp:event_ts
       ~extra_fields:(audit_origin entry @ summary_audit_extras entry)
       ());
  try
    Option.iter
      (fun about ->
        Sse.broadcast ~about
          (`Assoc
             [ "type", `String approval_sse_summary_event
             ; ( "payload"
               , `Assoc
                   (pending_entry_json_fields
                      ~input:No_input
                      entry) )
             ]))
      (Keeper_event_topic.of_keeper_name entry.keeper_name)
  with
  | Eio.Cancel.Cancelled _ as e -> raise e
  | exn ->
    Keeper_approval_queue_rules.record_queue_failure
      ~keeper_name:entry.keeper_name
      ~site:"broadcast_summary"
      ~id:entry.id
      ~event_type:approval_sse_summary_event
      exn
;;

(* An outside-text review is queued under the Gate operation that asks it. Its
   input names the tool it holds, and the decision history shows that name. *)
let held_tool_field (entry : pending_approval) =
  Keeper_gate_types.held_tool ~operation:entry.tool_name ~input:entry.input
  |> Json_util.string_field_if_present "held_tool"
;;

(* The decision's [Resolved] row, without any broadcast. [attempt] says
   whether an earlier attempt may already have written it (#38541). *)
let record_resolution_row
      ~attempt
      ~base_path
      ~resolved_at
      (entry : pending_approval)
      ~(source : decision_source)
      ?actor
      (decision : decision)
  =
  Keeper_approval.Audit.record_resolved
    ~base_path
    ~attempt
    ~resolved_at
    ~extra_fields:(audit_origin entry @ held_tool_field entry)
    ~id:entry.id
    ~keeper_name:entry.keeper_name
    ~tool_name:entry.tool_name
    ?turn_id:entry.turn_id
    ?task_id:entry.task_id
    ?goal_id:entry.goal_id
    ?actor
    ~decision_source:source
    ~decision
    ~summary_status:entry.summary_status
    ~exact_attempt:entry.exact_attempt
    ()
;;

let resolve_entry
      ?(before_terminal_publish = fun () -> ())
      ~base_path
      ~resolved_at
      (entry : pending_approval)
      ~(source : decision_source)
      ?actor
      (decision : decision)
  =
  let decision_str = approval_decision_to_string decision in
  Log.Keeper.info
    "HITL_APPROVAL_RESOLVED: id=%s keeper=%s tool=%s decision_source=%s decision=%s"
    entry.id
    entry.keeper_name
    entry.tool_name
    (decision_source_to_string source)
    decision_str;
  let resolved_receipt =
    record_resolution_row
      ~attempt:Keeper_approval.Audit.First_resolved_append
      ~base_path
      ~resolved_at
      entry
      ~source
      ?actor
      decision
  in
  before_terminal_publish ();
  (try
     Option.iter
       (fun about ->
         Sse.broadcast ~about
           (`Assoc
               [ "type", `String approval_sse_resolved_event
               ; ( "payload"
                 , `Assoc
                     [ "id", `String entry.id
                     ; "keeper_name", `String entry.keeper_name
                     ; "tool_name", `String entry.tool_name
                     ; "decision", `String decision_str
                     ; ( "audit"
                       , Keeper_approval.Audit.resolved_receipt_to_yojson resolved_receipt )
                     ] )
               ]))
       (Keeper_event_topic.of_keeper_name entry.keeper_name)
   with
   | Eio.Cancel.Cancelled _ as e -> raise e
   | exn ->
     Keeper_approval_queue_rules.record_queue_failure
       ~keeper_name:entry.keeper_name
       ~site:"broadcast_resolved"
       ~id:entry.id
       ~event_type:(Keeper_approval.Audit.event_to_string Keeper_approval.Audit.Resolved)
       exn);
  resolved_receipt
;;

type requested_call =
  { held_tool : string option
  ; call_summary : string option
  }

(* Every phase row after the request copies what the request row says of the
   call. Only [record_pending] had the request in hand; a resolution, replay,
   or continuation writer has the approval id and nothing of the producer, so
   it reads the stored row back rather than deriving either from the input.
   Both are [None] when the request row is absent. *)
let requested_call ~base_path ~keeper_name ~approval_id =
  match
    Keeper_chat_store.approval_request_lifecycle
      ~base_dir:base_path
      ~keeper_name
      ~approval_id
  with
  | None -> { held_tool = None; call_summary = None }
  | Some { Keeper_chat_store.held_tool; call_summary; _ } -> { held_tool; call_summary }
;;

let ensure_resolution_chat_projection
      ~base_path
      ~keeper_name
      ~approval_id
      ~tool_name
      ~decision
      ~decided_by
  =
  let phase =
    match decision with
    | Decision.Approve -> Keeper_approval_lifecycle.Approval_resolved_approved
    | Decision.Reject _ -> Keeper_approval_lifecycle.Approval_resolved_rejected
  in
  let { held_tool; call_summary } = requested_call ~base_path ~keeper_name ~approval_id in
  append_chat_projection
    ~base_path
    ~keeper_name
    { Keeper_chat_store.approval_id
    ; tool_name
    ; held_tool
    ; phase
    ; artifact_ref = None
    ; call_summary
    ; decided_by
    }
;;

let replay_chat_projection
      ~reconcile
      ~base_path
      ~keeper_name
      ~approval_id
      ~tool_name
      ~outcome
  =
  let { held_tool; call_summary } = requested_call ~base_path ~keeper_name ~approval_id in
  let phase, artifact_ref =
    match outcome with
    | Replay_applied { artifact_ref; retained_artifacts = _ } ->
      Keeper_approval_lifecycle.Approval_replay_applied, artifact_ref
    | Replay_applied_with_warning { artifact_ref; retained_artifacts = _ } ->
      Keeper_approval_lifecycle.Approval_replay_applied_with_warning, artifact_ref
    | Replay_failed { artifact_ref; retained_artifacts = _ } ->
      Keeper_approval_lifecycle.Approval_replay_failed, artifact_ref
    | Replay_indeterminate { artifact_ref; retained_artifacts = _ } ->
      Keeper_approval_lifecycle.Approval_replay_indeterminate, artifact_ref
  in
  reconcile
    ~base_dir:base_path
    ~keeper_name
    ~lifecycle:
      { Keeper_chat_store.approval_id
      ; tool_name
      ; held_tool
      ; phase
      ; artifact_ref = Some artifact_ref
      ; call_summary
      ; decided_by = None
      }
;;

let reconcile_replay_chat_projection ~base_path ~keeper_name ~approval_id ~tool_name ~outcome =
  replay_chat_projection
    ~reconcile:Keeper_chat_store_approval_lifecycle.reconcile_approval_replay_lifecycle_durable
    ~base_path ~keeper_name ~approval_id ~tool_name ~outcome
;;

let ensure_replay_chat_projection ~base_path ~keeper_name ~approval_id ~tool_name ~outcome =
  replay_chat_projection ~reconcile:Keeper_chat_store.reconcile_approval_replay_lifecycle_once
    ~base_path ~keeper_name ~approval_id ~tool_name ~outcome
  |> Result.map (fun (_ : Keeper_chat_store.append_once_result) -> ())
;;

module For_testing = struct
  let reconcile_replay_chat_projection ~append_io ~base_path ~keeper_name ~approval_id ~tool_name ~outcome =
    replay_chat_projection
      ~reconcile:(Keeper_chat_store_approval_lifecycle.For_testing.reconcile_approval_replay_lifecycle_durable ~append_io)
      ~base_path ~keeper_name ~approval_id ~tool_name ~outcome
end

let continuation_settled_chat_projection_present
      ~base_path
      ~keeper_name
      ~approval_id
  =
  Keeper_chat_store.approval_continuation_settled
    ~base_dir:base_path
    ~keeper_name
    ~approval_id
;;

type continuation_projection_append =
  | Continuation_appended of Keeper_chat_store.append_once_result
  | Continuation_not_ready
  | Continuation_left

let project_settled_continuation
      ~base_path
      ~keeper_name
      ~approval_id
      ~readiness
      ~phase
  =
  match readiness with
  | Continuation_waiting_for_replay -> Ok Continuation_not_ready
  | Continuation_left_for_next_turn -> Ok Continuation_left
  | Continuation_ready tool_name ->
    let { held_tool; call_summary } = requested_call ~base_path ~keeper_name ~approval_id in
    Result.map
      (fun result -> Continuation_appended result)
      (Keeper_chat_store.append_approval_lifecycle_once
         ~base_dir:base_path
         ~keeper_name
         ~lifecycle:
           { Keeper_chat_store.approval_id
           ; tool_name
           ; held_tool
           ; phase
           ; artifact_ref = None
           ; call_summary
           ; decided_by = None
           })
;;

let publish_settled_continuation = function
  | Error _ as error -> error
  | Ok Continuation_not_ready -> Ok Continuation_projection_not_ready
  | Ok Continuation_left -> Ok Continuation_projection_left_for_next_turn
  | Ok (Continuation_appended (_ : Keeper_chat_store.append_once_result)) ->
    Ok Continuation_projection_recorded
;;

let record_settled_continuation ~base_path ~keeper_name ~approval_id ~readiness =
  project_settled_continuation
    ~base_path ~keeper_name ~approval_id ~readiness
    ~phase:Keeper_approval_lifecycle.Approval_continuation_recorded
  |> publish_settled_continuation
;;

(* #32956: the turn that received the replay failed after the provider
   answered, so the model has already seen the evidence. The receipt settles
   the continuation slot as failed; the intake then retires the queued wake
   instead of carrying the same evidence into every later cycle. The WARN is
   written once, when the row is appended, and names the route, so a fleet
   grep counts failed continuations by route rather than calls. *)
type failed_route =
  { kind : string
  ; class_ : string
  }

let failed_route route =
  { kind = Keeper_runtime_failure_route.route_kind_label route
  ; class_ = Keeper_runtime_failure_route.route_class_label route
  }
;;

let record_failed_continuation
      ~base_path
      ~keeper_name
      ~approval_id
      ~readiness
      ~(route : failed_route)
  =
  let projected =
    project_settled_continuation
      ~base_path
      ~keeper_name
      ~approval_id
      ~readiness
      ~phase:Keeper_approval_lifecycle.Approval_continuation_failed
  in
  (match projected with
   | Ok (Continuation_appended (Keeper_chat_store.Appended _)) ->
     Log.Keeper.warn
       "HITL_APPROVAL_CONTINUATION_FAILED: id=%s keeper=%s route=%s class=%s"
       approval_id
       keeper_name
       route.kind
       route.class_
   | Ok (Continuation_appended (Keeper_chat_store.Already_present _))
   | Ok (Continuation_not_ready | Continuation_left)
   | Error _ -> ());
  publish_settled_continuation projected
;;
