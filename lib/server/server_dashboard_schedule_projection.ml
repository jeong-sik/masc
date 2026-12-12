(** Schedule projection owner.

    Sole producer of the [masc.dashboard.scheduled_automation.v1] JSON. Reads
    {!Schedule_store} directly; no other module renders this projection.

    Extracted from [server_dashboard_http_runtime_info.ml], where it sat
    alongside the tool inventory and was published as a nested field of
    [/api/v1/dashboard/tools]. The dedicated route
    [/api/v1/dashboard/scheduled-automation] now serves it, so a surface that
    needs schedule state no longer fetches the whole tool inventory to get it.

    Callers run on an Eio fiber, so route handlers wrap the entry point in
    [Domain_pool_ref.submit_io_or_inline]: the schedule ledger read is disk I/O
    and belongs on a worker domain, not the request fiber.

    A schedule-store read failure is reported as a typed fact
    ([status = "unknown"], null counts, [schedule_store_read_error]); it is
    never flattened to zero, which would read as "no schedules" rather than
    "the ledger could not be read". *)

(* TEL-OK: every function here is a pure [record -> Yojson.Safe.t] renderer over
   state the caller already read. This projection dispatches nothing and mutates
   no durable state. Queue evidence uses the non-locking, non-compacting
   request-local snapshot, while reaction evidence is one request-local batch
   per Keeper. Read failures remain typed projection facts. Telemetry for the
   described actions lives with Schedule_runner for dispatch and
   Keeper_event_queue for wake intake.

   The telemetry ratchet flags these as new handlers because this module is a
   new file; the code moved here verbatim from
   server_dashboard_http_runtime_info.ml, where it was equally untelemetered. *)

let take = Server_dashboard_http_runtime_info_json.take

let schedule_projection_request_limit = 20

let unix_iso_json ts = `String (Masc_domain.iso8601_of_unix_seconds ts)

let unix_iso_option_json = function
  | None -> `Null
  | Some ts -> unix_iso_json ts
;;

let schedule_status_count schedules status =
  List.fold_left
    (fun count (request : Schedule_domain.schedule_request) ->
      if request.status = status then count + 1 else count)
    0 schedules
;;

let schedule_counts_json schedules =
  `Assoc
    (List.map
       (fun status ->
         ( Schedule_domain.schedule_status_to_string status
         , `Int (schedule_status_count schedules status) ))
       Schedule_domain.all_schedule_statuses)
;;

type schedule_payload_support =
  | Supported
  | Unsupported
  | Unknown

let schedule_payload_support (request : Schedule_domain.schedule_request) =
  match Schedule_payload_projection.support_status request with
  | Schedule_payload_projection.Supported -> Supported
  | Schedule_payload_projection.Unsupported -> Unsupported
  | Schedule_payload_projection.Unknown -> Unknown
;;

let schedule_payload_support_to_string = function
  | Supported -> "supported"
  | Unsupported -> "unsupported"
  | Unknown -> "unknown"
;;

let schedule_payload_support_status request =
  schedule_payload_support request |> schedule_payload_support_to_string
;;

let schedule_payload_support_json schedules =
  Schedule_payload_projection.support_summary_to_yojson schedules
;;

let schedule_request_active (request : Schedule_domain.schedule_request) =
  not (Schedule_domain.is_terminal request.status)
;;

let schedule_due_candidate (request : Schedule_domain.schedule_request) =
  match request.status with
  | Schedule_domain.Scheduled | Schedule_domain.Due ->
    true
  | Schedule_domain.Running
  | Schedule_domain.Succeeded
  | Schedule_domain.Failed
  | Schedule_domain.Cancelled
  | Schedule_domain.Expired ->
    false
;;

let schedule_next_due_at schedules =
  schedules
  |> List.filter schedule_due_candidate
  |> List.fold_left
       (fun acc (request : Schedule_domain.schedule_request) ->
         match acc with
         | None -> Some request.due_at
         | Some ts -> Some (min ts request.due_at))
       None
;;

let schedule_fsm_state schedules =
  let count status = schedule_status_count schedules status in
  if count Schedule_domain.Running > 0
  then "running"
  else if count Schedule_domain.Due > 0
  then "due"
  else if count Schedule_domain.Scheduled > 0
  then "scheduled"
  else "idle"
;;

let wake_record_dashboard_json (wake : Schedule_domain.wake_record) =
  match Schedule_domain.wake_record_to_yojson wake with
  | `Assoc fields ->
    `Assoc
      (fields
       @ [ "started_at_iso", unix_iso_json wake.started_at
         ; "finished_at_iso", unix_iso_option_json wake.finished_at
         ])
  | other -> other
;;

let schedule_dispatch_receipt_dashboard_json
  (wake : Schedule_domain.wake_record option)
  =
  match wake with
  | None -> `Null
  | Some wake ->
    (match wake.Schedule_domain.detail with
     | None -> `Null
     | Some detail ->
    (match Server_schedule_consumers.dispatch_receipt_of_detail detail with
     | Ok receipt ->
       (match Server_schedule_consumers.dispatch_receipt_to_yojson receipt with
        | `Assoc fields -> `Assoc (("projection_status", `String "recognized") :: fields)
        | other -> other)
     | Error reason ->
       `Assoc
         [ "projection_status", `String "unrecognized_detail"
         ; "reason", `String reason
         ]))
;;

module String_set = Set.Make (String)
module String_map = Map.Make (String)
module Occurrence_map = Map.Make (struct
    type t = string * string

    let compare (ka, sa) (kb, sb) =
      let cmp = String.compare ka kb in
      if cmp <> 0 then cmp else String.compare sa sb
  end)

type keeper_reaction_evidence_batch =
  ( Keeper_reaction_ledger.event_queue_reaction_evidence_outcome String_map.t
  , Keeper_reaction_ledger.event_queue_reaction_evidence_error )
  result

type schedule_evidence_snapshot =
  { queue_by_keeper :
      (Keeper_event_queue_state.t,
       Keeper_event_queue_persistence.snapshot_read_error list) result String_map.t
  ; disposition_by_occurrence :
      (Server_schedule_consumers.resolved_occurrence_disposition, string) result Occurrence_map.t
  ; reaction_by_keeper : keeper_reaction_evidence_batch String_map.t
  }

let schedule_keeper_receipt_identity (wake : Schedule_domain.wake_record option) =
  match wake with
  | None -> None
  | Some wake ->
    (match wake.Schedule_domain.detail with
     | None -> None
     | Some detail ->
       (match Server_schedule_consumers.dispatch_receipt_of_detail detail with
        | Error _
        | Ok
            ( Server_schedule_consumers.Lane_act_handed_over _
            | Server_schedule_consumers.Keeper_receipt_delivered _
            | Server_schedule_consumers.Patchbay_tick_emitted _ ) -> None
        | Ok
            (Server_schedule_consumers.Keeper_wake_enqueued
              { keeper_name; stimulus_id; _ }) ->
          Some (keeper_name, stimulus_id)))
;;

let schedule_reaction_owner disposition_by_occurrence ~keeper_name ~stimulus_id =
  match Occurrence_map.find_opt (keeper_name, stimulus_id) disposition_by_occurrence with
  | Some
      (Ok
        ( Server_schedule_consumers.Pending_at (owner, _)
        | Server_schedule_consumers.Transfer_projecting_at (owner, _, _)
        | Server_schedule_consumers.Terminal_completed_at (owner, _, _)
        | Server_schedule_consumers.Terminal_cancelled_at (owner, _, _, _) )) ->
    owner
  | None | Some (Error _ | Ok (Server_schedule_consumers.Absent_at _)) -> keeper_name
;;

let schedule_evidence_snapshot ~config wakes =
  let requested_stimulus_ids =
    List.fold_left
      (fun acc wake ->
         match schedule_keeper_receipt_identity wake with
         | None -> acc
         | Some (keeper_name, stimulus_id) ->
           let existing =
             match String_map.find_opt keeper_name acc with
             | Some existing -> existing
             | None -> String_set.empty
           in
           let requested =
             match stimulus_id with
             | None -> existing
             | Some stimulus_id -> String_set.add stimulus_id existing
           in
           String_map.add keeper_name requested acc)
      String_map.empty wakes
  in
  let queue_by_keeper = ref String_map.empty in
  (* Resolve queue authority before ledger projection. Every callback reads
     fresh bytes, so an owner enters the resolver cache at the same instant as
     its observation. Pre-capturing a target outside that cache could conceal
     a transfer-followed stale absence from the resolver's refresh rule. *)
  let read_state ~base_path keeper_name =
    let observed = Keeper_event_queue_persistence.observe_state_result ~base_path ~keeper_name in
    queue_by_keeper := String_map.add keeper_name observed !queue_by_keeper;
    Result.map_error
      (fun errors -> String.concat "; "
          (List.map (fun (error : Keeper_event_queue_persistence.snapshot_read_error) ->
               error.message) errors))
      observed
  in
  let occurrences =
    String_map.fold (fun keeper_name ids acc ->
        List.fold_left (fun acc id -> (keeper_name, id) :: acc)
          acc (String_set.elements ids)) requested_stimulus_ids []
  in
  let disposition_by_occurrence =
    Server_schedule_consumers.resolve_keeper_wake_occurrences_with
      ~read_state ~base_path:config.Workspace_utils.base_path occurrences
    |> List.fold_left
         (fun acc (keeper_name, stimulus_id, result) ->
            Occurrence_map.add (keeper_name, stimulus_id) result acc)
         Occurrence_map.empty
  in
  (* Legacy receipts without an identity still get explicit queue read
     errors, but cannot be resolved to an occurrence. *)
  String_map.iter (fun keeper_name _ ->
      if not (String_map.mem keeper_name !queue_by_keeper) then
        ignore (read_state ~base_path:config.Workspace_utils.base_path keeper_name))
    requested_stimulus_ids;
  (* Transfers preserve the occurrence ID. Read the ledger of the durable
     owner, including any transfers of the retained history rows. *)
  let reaction_stimulus_ids =
    Occurrence_map.fold
      (fun (keeper_name, stimulus_id) _ acc ->
         let owner = schedule_reaction_owner disposition_by_occurrence ~keeper_name ~stimulus_id in
         String_map.update owner (fun ids ->
           Some (String_set.add stimulus_id (Option.value ~default:String_set.empty ids))) acc)
      disposition_by_occurrence
      String_map.empty
  in
  let reaction_by_keeper =
    String_map.fold
      (fun keeper_name stimulus_ids acc ->
         let batch =
           Keeper_reaction_ledger.event_queue_reaction_evidence_batch_result
             ~base_path:config.Workspace_utils.base_path
             ~keeper_name
             ~stimulus_ids:(String_set.elements stimulus_ids)
           |> Result.map (fun pairs ->
                List.fold_left
                  (fun map (id, outcome) ->
                     if String_map.mem id map
                     then map
                     else String_map.add id outcome map)
                  String_map.empty
                  pairs)
         in
         String_map.add keeper_name batch acc)
      reaction_stimulus_ids
      String_map.empty
  in
  { queue_by_keeper = !queue_by_keeper; disposition_by_occurrence; reaction_by_keeper }
;;

type schedule_reaction_evidence_lookup =
  | Reaction_evidence_observed of
      Keeper_reaction_ledger.event_queue_reaction_evidence_outcome
  | Reaction_evidence_failed of
      Keeper_reaction_ledger.event_queue_reaction_evidence_error
  | Reaction_evidence_not_captured

let schedule_reaction_evidence_lookup snapshot ~keeper_name ~stimulus_id =
  match String_map.find_opt keeper_name snapshot.reaction_by_keeper with
  | None -> Reaction_evidence_not_captured
  | Some (Error error) -> Reaction_evidence_failed error
  | Some (Ok evidence_by_id) ->
    (match String_map.find_opt stimulus_id evidence_by_id with
     | Some evidence -> Reaction_evidence_observed evidence
     | None -> Reaction_evidence_not_captured)
;;

let schedule_queue_read_error_dashboard_json
  (error : Keeper_event_queue_persistence.snapshot_read_error)
  =
  `Assoc
    [ "kind", `String (Keeper_event_queue_persistence.snapshot_read_error_kind_to_string error.kind)
    ; ( "path"
      , match error.path with
        | None -> `Null
        | Some path -> `String path )
    ; "message", `String error.message
    ]
;;

let schedule_queue_match
  ~(schedule_instance_id : string)
  ~(schedule_id : string)
  ~(due_at : float)
  ~(payload_digest : string)
  ~(post_id : string)
  ~(stimulus_label : string)
  (queue : Keeper_event_queue.t)
  =
  queue
  |> Keeper_event_queue.to_list
  |> List.find_opt (fun (stimulus : Keeper_event_queue.stimulus) ->
    String.equal stimulus.post_id post_id
    && String.equal (Keeper_event_queue.payload_kind_label stimulus.payload) stimulus_label
    &&
    match stimulus.payload with
    | Keeper_event_queue.Schedule_due wake ->
      String.equal wake.occurrence_id post_id
      && String.equal wake.schedule_instance_id schedule_instance_id
      && String.equal wake.schedule_id schedule_id
      && Float.equal wake.due_at due_at
      && String.equal wake.payload_digest payload_digest
    | Keeper_event_queue.Bootstrap | Keeper_event_queue.Board_routing_pending _ | Keeper_event_queue.Board_signal _
    | Keeper_event_queue.Board_attention _ | Keeper_event_queue.Fusion_completed _
    | Keeper_event_queue.Connector_attention _ | Keeper_event_queue.Hitl_resolved _
    | Keeper_event_queue.Ask_answered _ | Keeper_event_queue.Completion_authority_rejected _
    | Keeper_event_queue.Task_cancelled _ | Keeper_event_queue.Workspace_message _
    | Keeper_event_queue.Delegate_completed _ | Keeper_event_queue.Composition_completed _
    | Keeper_event_queue.Tool_result_ready _ | Keeper_event_queue.Owned_job_completed _
    | Keeper_event_queue.Task_outcome _ -> false)
;;

let schedule_queue_match_fields ~now bucket (stimulus : Keeper_event_queue.stimulus) =
  let scheduled_wake =
    match stimulus.payload with
    | Keeper_event_queue.Schedule_due wake -> Some wake
    | Keeper_event_queue.Bootstrap | Keeper_event_queue.Board_routing_pending _ | Keeper_event_queue.Board_signal _
    | Keeper_event_queue.Board_attention _ | Keeper_event_queue.Fusion_completed _
    | Keeper_event_queue.Connector_attention _ | Keeper_event_queue.Hitl_resolved _
    | Keeper_event_queue.Ask_answered _ | Keeper_event_queue.Completion_authority_rejected _
    | Keeper_event_queue.Task_cancelled _ | Keeper_event_queue.Workspace_message _
    | Keeper_event_queue.Delegate_completed _ | Keeper_event_queue.Composition_completed _
    | Keeper_event_queue.Tool_result_ready _ | Keeper_event_queue.Owned_job_completed _
    | Keeper_event_queue.Task_outcome _ -> None
  in
  [ "matched_bucket", `String bucket
  ; "matched_post_id", `String stimulus.post_id
  ; "matched_payload_kind", `String (Keeper_event_queue.payload_kind_label stimulus.payload)
  ; "matched_arrived_at", `Float stimulus.arrived_at
  ; "matched_arrived_at_iso", unix_iso_json stimulus.arrived_at
  ; ( "matched_schedule_id"
    , match scheduled_wake with
      | Some wake -> `String wake.schedule_id
      | None -> `Null )
  ; ( "matched_schedule_instance_id"
    , match scheduled_wake with
      | Some wake -> `String wake.schedule_instance_id
      | None -> `Null )
  ; ( "matched_due_at"
    , match scheduled_wake with
      | Some wake -> `Float wake.due_at
      | None -> `Null )
  ; ( "matched_due_at_iso"
    , match scheduled_wake with
      | Some wake -> unix_iso_json wake.due_at
      | None -> `Null )
  ; ( "matched_payload_digest"
    , match scheduled_wake with
      | Some wake -> `String wake.payload_digest
      | None -> `Null )
  ; "matched_age_seconds", `Float (Float.max 0.0 (now -. stimulus.arrived_at))
  ]
;;

let schedule_keeper_queue_evidence_dashboard_json
  ~now
  ~evidence_snapshot
  ~(request : Schedule_domain.schedule_request)
  ~(schedule_status : Schedule_domain.schedule_status)
  (wake : Schedule_domain.wake_record option)
  =
  (* A cancelled schedule is an explicit operator withdrawal: no future
     occurrence will ever consume an already-enqueued wake, and the keeper it
     was aimed at is often gone or unknown (task-370 live evidence: 17
     cancelled rows stuck in awaiting_ack up to 22.8 days, across four
     restarts and three builds). Matching such a wake against the pending
     queue as [matched_pending] presents a withdrawn leftover as live
     in-flight work — the dashboard-side face of the infinite retain. Only
     Cancelled is reclassified: a Succeeded one-shot's awaiting-ack wake is
     a legitimately delivered stimulus the keeper may still consume, and
     Failed/Expired retain their current meaning. The wake stays visible
     with its identity fields, but as a retained remainder, not pending
     work. *)
  let schedule_cancelled =
    match schedule_status with
    | Schedule_domain.Cancelled -> true
    | Schedule_contract_values.Scheduled | Schedule_contract_values.Due
    | Schedule_contract_values.Running | Schedule_contract_values.Succeeded
    | Schedule_contract_values.Failed | Schedule_contract_values.Expired -> false
  in
  match wake with
  | None -> `Null
  | Some wake ->
    (match wake.Schedule_domain.detail with
     | None -> `Null
     | Some detail ->
       (match Server_schedule_consumers.dispatch_receipt_of_detail detail with
        | Error reason ->
          `Assoc
            [ ( "projection_status"
              , `String
                  (Schedule_contract_values.queue_projection_status_to_string
                     Schedule_contract_values.Queue_unrecognized_receipt) )
            ; "reason", `String reason
            ]
        (* A Lane action receipt and a Keeper receipt delivery have no Keeper queue
           or reaction ledger evidence; the receipt itself is the record
           (RFC operator-quiz §4.7). *)
        | Ok
            ( Server_schedule_consumers.Lane_act_handed_over _
            | Server_schedule_consumers.Keeper_receipt_delivered _
            | Server_schedule_consumers.Patchbay_tick_emitted _ ) -> `Null
        | Ok
            (Server_schedule_consumers.Keeper_wake_enqueued
              { keeper_name
              ; schedule_instance_id = _
              ; schedule_id
              ; urgency = _
              ; post_id
              ; queue
              ; stimulus
              ; patchbay_route
              ; stimulus_id
              ; reaction_ledger_status = _
              ; result_delivery_policy = _
              ; occurrence_status = _
              ; activation_outcome = _
              }) ->
          let due_at = wake.Schedule_domain.due_at in
          let payload_digest = wake.Schedule_domain.payload_digest in
          let snapshot =
            match String_map.find_opt keeper_name evidence_snapshot.queue_by_keeper with
            | Some (Ok state) ->
              { Keeper_event_queue_persistence.pending = Keeper_event_queue_state.pending state
              ; read_errors = [] }
            | Some (Error read_errors) ->
              { Keeper_event_queue_persistence.pending = Keeper_event_queue.empty; read_errors }
            | None ->
              { Keeper_event_queue_persistence.pending = Keeper_event_queue.empty
              ; read_errors =
                  [ { kind = Keeper_event_queue_persistence.Read_failed
                    ; path = None
                    ; message =
                        "queue evidence was not captured in the request snapshot"
                    }
                  ]
              }
          in
          let pending_match =
            schedule_queue_match
              ~schedule_instance_id:wake.schedule_instance_id
              ~schedule_id
              ~due_at
              ~payload_digest
              ~post_id
              ~stimulus_label:stimulus snapshot.pending
          in
          let read_errors =
            List.map schedule_queue_read_error_dashboard_json snapshot.read_errors
          in
          let base_fields =
            [ "source", `String "durable_event_queue_snapshot"
            ; "queue", `String queue
            ; "stimulus", `String stimulus
            ; "keeper_name", `String keeper_name
            ; "schedule_instance_id", `String wake.schedule_instance_id
            ; "schedule_id", `String schedule_id
            ; "post_id", `String post_id
            ; "wake_due_at", `Float due_at
            ; "wake_due_at_iso", unix_iso_json due_at
            ; "wake_payload_digest", `String payload_digest
            ; "schedule_status", `String (Schedule_domain.schedule_status_to_string schedule_status)
            ; "pending_count", `Int (Keeper_event_queue.length snapshot.pending)
            ; "read_errors", `List read_errors
            ]
          in
          let encode status fields =
            `Assoc
              (( "projection_status"
               , `String (Schedule_contract_values.queue_projection_status_to_string status) )
               :: base_fields @ fields)
          in
          let invalid reason =
            encode Schedule_contract_values.Queue_evidence_invalid
              [ "reason", `String reason ]
          in
          let source_matches source =
            let full_matches source =
              schedule_queue_match
                ~schedule_instance_id:wake.schedule_instance_id
                ~schedule_id ~due_at ~payload_digest ~post_id
                ~stimulus_label:stimulus
                (Keeper_event_queue.enqueue Keeper_event_queue.empty source)
            in
            let verify ~post_id:source_post_id ~urgency ~arrived_at ~source_ref =
              if not (String.equal payload_digest (Schedule_domain.payload_digest request.payload))
              then Error "current schedule payload cannot verify the durable occurrence"
              else
                match Keeper_schedule_input.for_routed_occurrence ~patchbay_route
                    ~request ~occurrence_id:post_id ~due_at ~arrived_at with
                | Error detail -> Error detail
                | Ok (_, expected) ->
                  if String.equal source_post_id expected.post_id
                     && urgency = expected.urgency
                     && String.equal source_ref
                          (Keeper_event_queue_state.source_snapshot_ref expected)
                  then (match full_matches expected with
                      | Some source -> Ok source
                      | None -> Error "durable source does not match this schedule occurrence")
                  else Error "durable source provenance conflicts with this occurrence"
            in
            match source with
            | Keeper_event_queue_state.Full_source source ->
              (match full_matches source with
               | None -> Error "durable source does not match this schedule occurrence"
               | Some source -> verify ~post_id:source.post_id ~urgency:source.urgency
                   ~arrived_at:source.arrived_at
                   ~source_ref:(Keeper_event_queue_state.source_snapshot_ref source))
            | Keeper_event_queue_state.Compact_source compact ->
              (* Recover every source byte through the same decoder as dispatch.
                 The hash binds title, message, delivery and exact identity. *)
              verify ~post_id:compact.post_id ~urgency:compact.urgency
                ~arrived_at:compact.arrived_at ~source_ref:compact.source_ref
          in
          let disposition = match stimulus_id with
            | None -> Error "dispatch receipt has no exact stimulus identity"
            | Some id ->
              (match Occurrence_map.find_opt (keeper_name, id) evidence_snapshot.disposition_by_occurrence with
               | Some result -> result
               | None -> Error "durable occurrence was not captured in the request snapshot")
          in
          let terminal owner source evidence ~status outcome reason =
            match source_matches source with
            | Error detail -> invalid detail
            | Ok source ->
              let fields = [ "resolved_owner", `String owner
                ; "terminal_outcome", `String outcome
                ; "terminal_reason", (match reason with None -> `Null | Some reason -> `String reason) ]
                @ schedule_queue_match_fields ~now "terminal" source in
              (match evidence with
               | Keeper_event_queue_state.Terminal_evidence_pending id ->
                 encode Schedule_contract_values.Queue_terminal_projection_pending
                   (("transition_id", `String id) :: fields)
               | Keeper_event_queue_state.Terminal_evidence_recorded -> encode status fields)
          in
          match stimulus_id, snapshot.read_errors, disposition with
          | None, _, _ -> encode Schedule_contract_values.Queue_unrecognized_receipt
              [ "reason", `String "dispatch receipt has no exact stimulus identity" ]
          | Some _, _ :: _, _ -> encode Schedule_contract_values.Queue_read_error []
          | Some _, [], Error reason ->
            encode Schedule_contract_values.Queue_read_error [ "reason", `String reason ]
          | Some _, [], Ok (Server_schedule_consumers.Terminal_completed_at (owner, source, evidence)) ->
            terminal owner source evidence
              ~status:Schedule_contract_values.Queue_matched_terminal_completed "completed" None
          | Some _, [], Ok (Server_schedule_consumers.Terminal_cancelled_at (owner, source, reason, evidence)) ->
            terminal owner source evidence
              ~status:Schedule_contract_values.Queue_matched_terminal_cancelled "cancelled"
              (Some reason)
          | Some _, [], Ok (Server_schedule_consumers.Transfer_projecting_at (owner, target, source)) ->
            (match source_matches source with
             | Error detail -> invalid detail
             | Ok source -> encode Schedule_contract_values.Queue_transfer_projection_pending
                 ([ "resolved_owner", `String owner; "transfer_target", `String target ]
                  @ schedule_queue_match_fields ~now "transfer" source))
          | Some _, [], Ok (Server_schedule_consumers.Pending_at (owner, source)) ->
            (match source_matches source with
             | Error detail -> invalid detail
             | Ok source ->
               let status, bucket = if schedule_cancelled
                 then Schedule_contract_values.Queue_retained_terminal_wake, "retained"
                 else Schedule_contract_values.Queue_matched_pending, "pending" in
               encode status (("resolved_owner", `String owner)
                 :: schedule_queue_match_fields ~now bucket source))
          | Some _, [], Ok (Server_schedule_consumers.Absent_at _) ->
            (* A true exact negative still needs ledger correlation in the UI.
               Dispatch-only evidence remains a miss. *)
            (match pending_match with
             | Some _ -> invalid "pending source conflicts with exact durable occurrence identity"
             | None ->
               encode
                 (if schedule_cancelled then Schedule_contract_values.Queue_withdrawn_at_cancel
                  else Schedule_contract_values.Queue_not_found)
                 [])))
;;

let schedule_keeper_reaction_evidence_dashboard_json
  ~evidence_snapshot
  (wake : Schedule_domain.wake_record option)
  =
  match wake with
  | None -> `Null
  | Some wake ->
    (match wake.Schedule_domain.detail with
     | None -> `Null
     | Some detail ->
       (match Server_schedule_consumers.dispatch_receipt_of_detail detail with
        | Error reason ->
          `Assoc
            [ ( "projection_status"
              , `String
                  (Schedule_contract_values.reaction_projection_status_to_string
                     Schedule_contract_values.Reaction_unrecognized_receipt) )
            ; "reason", `String reason
            ]
        (* A Lane action receipt and a Keeper receipt delivery have no Keeper queue
           or reaction ledger evidence; the receipt itself is the record
           (RFC operator-quiz §4.7). *)
        | Ok
            ( Server_schedule_consumers.Lane_act_handed_over _
            | Server_schedule_consumers.Keeper_receipt_delivered _
            | Server_schedule_consumers.Patchbay_tick_emitted _ ) -> `Null
        | Ok
            (Server_schedule_consumers.Keeper_wake_enqueued
              { keeper_name
              ; schedule_instance_id
              ; schedule_id
              ; urgency = _
              ; post_id
              ; queue = _
              ; stimulus
              ; patchbay_route = _
              ; stimulus_id
              ; reaction_ledger_status = _
              ; result_delivery_policy = _
              ; occurrence_status = _
              ; activation_outcome = _
              }) ->
          let keeper_name =
            match stimulus_id with
            | None -> keeper_name
            | Some stimulus_id ->
              schedule_reaction_owner
                evidence_snapshot.disposition_by_occurrence ~keeper_name ~stimulus_id
          in
          let status_field status =
            ( "projection_status"
            , `String (Schedule_contract_values.reaction_projection_status_to_string status) )
          in
          let base_fields =
            [ "source", `String "keeper_reaction_ledger"
            ; "keeper_name", `String keeper_name
            ; "schedule_instance_id", `String schedule_instance_id
            ; "schedule_id", `String schedule_id
            ; "post_id", `String post_id
            ; "stimulus", `String stimulus
            ; ( "reaction_kind"
              , `String
                  (Keeper_reaction_ledger.reaction_kind_to_string
                     Keeper_reaction_ledger.Turn_started) )
            ; ( "stimulus_kind"
              , `String
                  (Keeper_reaction_ledger.stimulus_kind_to_string
                     Keeper_reaction_ledger.Schedule_due) )
            ]
          in
          (match stimulus_id with
           | None ->
             `Assoc
               (status_field Schedule_contract_values.Reaction_missing_stimulus_id
                :: ("reason", `String "dispatch receipt predates stimulus_id projection")
                :: base_fields)
           | Some stimulus_id ->
             let evidence_fields
                   (evidence : Keeper_reaction_ledger.event_queue_reaction_evidence)
               =
               [ "stimulus_id", `String stimulus_id
                  ; "stimulus_seen", `Bool evidence.stimulus_seen
                  ; "turn_started_seen", `Bool evidence.turn_started_seen
                  ; ( "turn_finished_disposition"
                    , match evidence.turn_finished with
                      | None -> `Null
                      | Some disposition ->
                        `String
                          (Keeper_reaction_ledger.Turn_disposition.to_string
                             disposition) )
                  ; "event_queue_ack_seen", `Bool evidence.event_queue_ack_seen
                  ; ( "event_queue_cancelled_seen"
                    , `Bool evidence.event_queue_cancelled_seen )
                  ; "matched_record_count", `Int evidence.matched_record_count
                  ; ( "quarantined_record_count"
                    , `Int evidence.quarantined_record_count )
                  ; ( "stimulus_recorded_at"
                    , match evidence.stimulus_recorded_at with
                      | None -> `Null
                      | Some ts -> `Float ts )
                  ; ( "stimulus_recorded_at_iso"
                    , unix_iso_option_json evidence.stimulus_recorded_at )
                  ; ( "turn_finished_recorded_at"
                    , match evidence.turn_finished_recorded_at with
                      | None -> `Null
                      | Some ts -> `Float ts )
                  ; ( "turn_finished_recorded_at_iso"
                    , unix_iso_option_json evidence.turn_finished_recorded_at )
                  ; ( "turn_started_recorded_at"
                    , match evidence.turn_started_recorded_at with
                      | None -> `Null
                      | Some ts -> `Float ts )
                  ; ( "turn_started_recorded_at_iso"
                    , unix_iso_option_json evidence.turn_started_recorded_at )
                  ; ( "event_queue_ack_recorded_at"
                    , match evidence.event_queue_ack_recorded_at with
                      | None -> `Null
                      | Some ts -> `Float ts )
                  ; ( "event_queue_ack_recorded_at_iso"
                    , unix_iso_option_json evidence.event_queue_ack_recorded_at )
                  ; ( "event_queue_cancelled_recorded_at"
                    , match evidence.event_queue_cancelled_recorded_at with
                      | None -> `Null
                      | Some ts -> `Float ts )
                  ; ( "event_queue_cancelled_recorded_at_iso"
                    , unix_iso_option_json
                        evidence.event_queue_cancelled_recorded_at )
                  ; ( "latest_recorded_at"
                    , match evidence.latest_recorded_at with
                      | None -> `Null
                      | Some ts -> `Float ts )
                  ; ( "latest_recorded_at_iso"
                    , unix_iso_option_json evidence.latest_recorded_at )
                  ]
             in
             let projection_json ?reason ?(extra_fields=[]) status evidence =
               let reason_fields =
                 match reason with
                 | Some value -> [ "reason", `String value ]
                 | None -> []
               in
               `Assoc
                 (status_field status
                  :: base_fields
                  @ evidence_fields evidence
                  @ reason_fields
                  @ extra_fields)
             in
             (match
                schedule_reaction_evidence_lookup
                  evidence_snapshot
                  ~keeper_name
                  ~stimulus_id
              with
              | Reaction_evidence_failed
                  Keeper_reaction_ledger.Evidence_invalid_stimulus_id ->
                let error =
                  Keeper_reaction_ledger.Evidence_invalid_stimulus_id
                in
                `Assoc
                  (status_field Schedule_contract_values.Reaction_invalid_stimulus_id
                   :: ( "reason"
                      , `String
                          (Keeper_reaction_ledger
                           .event_queue_reaction_evidence_error_to_string
                             error) )
                   :: base_fields
                   @ [ "stimulus_id", `String stimulus_id ])
              | Reaction_evidence_failed
                  (Keeper_reaction_ledger.Evidence_read_error _ as error) ->
                `Assoc
                  (status_field Schedule_contract_values.Reaction_read_error
                   :: ( "reason"
                      , `String
                          (Keeper_reaction_ledger
                           .event_queue_reaction_evidence_error_to_string
                             error) )
                   :: base_fields
                   @ [ "stimulus_id", `String stimulus_id ])
              | Reaction_evidence_not_captured ->
                `Assoc
                  (status_field Schedule_contract_values.Reaction_read_error
                   :: ( "reason"
                      , `String
                          "reaction evidence was not captured in the request snapshot" )
                   :: base_fields
                   @ [ "stimulus_id", `String stimulus_id ])
              | Reaction_evidence_observed
                  (Keeper_reaction_ledger.Evidence_complete evidence) ->
                projection_json
                  (Schedule_occurrence_consumption.reaction_reading_to_status
                     (Schedule_occurrence_consumption.reaction_reading_of_evidence
                        evidence))
                  evidence
              | Reaction_evidence_observed
                  (Keeper_reaction_ledger.Evidence_quarantined
                    { evidence; first_reason }) ->
                projection_json
                  ~reason:
                    (Keeper_reaction_ledger.row_quarantine_reason_to_string
                       first_reason)
                  Schedule_contract_values.Reaction_quarantined
                  evidence))))
;;

let schedule_signal_projection_limit = 20

let schedule_signal_payload_kind_json (signal : Schedule_runner.wake_signal) =
  match signal.payload with
  | `Assoc fields ->
    (match List.assoc_opt "kind" fields with
     | Some (`String kind) -> `String kind
     | _ -> `Null)
  | _ -> `Null
;;

let schedule_signal_dashboard_json (signal : Schedule_runner.wake_signal) =
  let kind = Schedule_runner.signal_kind_to_string signal.kind in
  `Assoc
    [ ( "occurrence_id"
      , `String (Schedule_occurrence_id.to_string signal.occurrence_id) )
    ; "kind", `String kind
    ; "event_type", `String kind
    ; "schedule_instance_id", `String signal.schedule_instance_id
    ; "schedule_id", `String signal.schedule_id
    ; "emitted_at", `Float signal.emitted_at
    ; "emitted_at_iso", unix_iso_json signal.emitted_at
    ; "due_at", `Float signal.due_at
    ; "due_at_iso", unix_iso_json signal.due_at
    ; "payload_digest", `String signal.payload_digest
    ; "payload_kind", schedule_signal_payload_kind_json signal
    ]
;;

type schedule_signal_projection_entry =
  | Decoded_schedule_signal of Schedule_runner.wake_signal
  | Schedule_signal_decode_error of int * string

let schedule_signal_decode_error_dashboard_json ordinal error =
  `Assoc [ "ordinal", `Int ordinal; "error", `String error ]
;;

let schedule_signal_rows_and_errors config limit =
  let entries =
    Dated_jsonl.read_recent
      (Schedule_runner.signal_store config)
      limit
    |> List.mapi (fun ordinal json ->
      match Schedule_runner.wake_signal_of_yojson json with
      | Ok signal -> Decoded_schedule_signal signal
      | Error error -> Schedule_signal_decode_error (ordinal, error))
  in
  let signals_rev, errors_rev =
    List.fold_left
      (fun (signals, errors) entry ->
         match entry with
         | Decoded_schedule_signal signal -> signal :: signals, errors
         | Schedule_signal_decode_error (ordinal, error) ->
           signals, schedule_signal_decode_error_dashboard_json ordinal error :: errors)
      ([], [])
      entries
  in
  List.rev signals_rev, List.rev errors_rev
;;

(* The runner's own hold, read from the same [held] list [/health] reports.
   A held occurrence has no signal and no wake yet, so nothing else on the row
   can say why the schedule is waiting. [observed_at] is when the successful
   tick that saw it decided to hold it.
   Ticks that fail keep the list without looking again, so this says when the
   hold was last known to stand; whether it is still being checked is the
   page's [schedule_runner.status] (#38411). *)
let schedule_runner_hold_dashboard_json = function
  | None -> `Null
  | Some ({ signal; reason; observed_at } : Schedule_runner_status.held_occurrence) ->
    `Assoc
      [ ( "occurrence_id"
        , `String (Schedule_occurrence_id.to_string signal.occurrence_id) )
      ; "due_at", `Float signal.due_at
      ; "due_at_iso", unix_iso_json signal.due_at
      ; "reason", Schedule_runner.hold_reason_to_json reason
      ; "observed_at", `Float observed_at
      ; "observed_at_iso", unix_iso_json observed_at
      ]
;;

let schedule_request_dashboard_json
  ~now
  ~evidence_snapshot
  ~runner_status
  ?last_wake
  (request : Schedule_domain.schedule_request)
  =
  let next_due_at =
    match request.status with
    | Schedule_domain.Scheduled | Schedule_domain.Due -> Some request.due_at
    | Schedule_domain.Running
    | Schedule_domain.Succeeded
    | Schedule_domain.Failed
    | Schedule_domain.Cancelled
    | Schedule_domain.Expired ->
      None
  in
  let payload_target, payload_summary =
    Schedule_payload_projection.target_summary request
  in
  let payload_keeper_name =
    Schedule_payload_projection.wake_keeper_name request
  in
  `Assoc
    [ "schedule_instance_id", `String request.schedule_instance_id
    ; "schedule_id", `String request.schedule_id
    ; "status", `String (Schedule_domain.schedule_status_to_string request.status)
    ; "source", `String (Schedule_domain.schedule_source_to_string request.source)
    ; "requested_by", Schedule_domain.actor_to_yojson request.requested_by
    ; "scheduled_by", Schedule_domain.actor_to_yojson request.scheduled_by
    ; "requested_at", `Float request.requested_at
    ; "requested_at_iso", unix_iso_json request.requested_at
    ; "created_at", (match request.created_at with None -> `Null | Some ts -> `Float ts)
    ; "created_at_iso", unix_iso_option_json request.created_at
    ; "edited_at", (match request.edited_at with None -> `Null | Some ts -> `Float ts)
    ; "edited_at_iso", unix_iso_option_json request.edited_at
    ; "cancelled_at_iso", unix_iso_option_json request.cancelled_at
    ; ( "cancellation"
      , match request.cancellation with
        | None -> `Null
        | Some cancellation ->
          `Assoc
            [ "cancelled_by", Schedule_domain.actor_to_yojson cancellation.cancelled_by
            ; "reason", `String cancellation.reason
            ] )
    ; "due_at", `Float request.due_at
    ; "due_at_iso", unix_iso_json request.due_at
    ; ( "next_due_at"
      , match next_due_at with
        | None -> `Null
        | Some ts -> `Float ts )
    ; "next_due_at_iso", unix_iso_option_json next_due_at
    ; "expires_at", (match request.expires_at with None -> `Null | Some ts -> `Float ts)
    ; "expires_at_iso", unix_iso_option_json request.expires_at
    ; "recurrence", Schedule_domain.recurrence_to_yojson request.recurrence
    ; "recurrence_kind", `String (Schedule_domain.recurrence_kind_to_string request.recurrence)
    ; "recurrence_summary", `String (Schedule_domain.recurrence_summary request.recurrence)
    ; "payload_digest", `String (Schedule_domain.payload_digest request.payload)
    ; "payload", Schedule_domain.payload_to_yojson request.payload
    ; ( "payload_kind"
      , match Schedule_payload_projection.kind request with
        | None -> `Null
        | Some kind -> `String kind )
    ; "payload_support", `String (schedule_payload_support_status request)
    ; ( "payload_dispatch_tool"
        (* Display getter: use the non-logging result variant. The logging
           [dispatch_tool_for_request] emits a WARN per unsupported row on every
           dashboard read (terminal accept-then-die rows → ~600 WARN/5000 log
           lines); the genuine dispatch failure is logged once by the scheduler
           runner, not here. *)
      , match Schedule_payload_projection.dispatch_tool_for_request_result request with
        | Ok tool_name -> `String tool_name
        | Error _ -> `Null )
    ; ( "payload_target"
      , match payload_target with
        | None -> `Null
        | Some target -> `String target )
    ; ( "payload_keeper_name"
      , match payload_keeper_name with
        | None -> `Null
        | Some keeper_name -> `String keeper_name )
    ; ( "payload_summary"
      , match payload_summary with
        | None -> `Null
        | Some summary -> `String summary )
    ; ( "last_wake"
      , match last_wake with
        | None -> `Null
        | Some wake -> wake_record_dashboard_json wake )
    ; "dispatch_receipt", schedule_dispatch_receipt_dashboard_json last_wake
    ; ( "keeper_queue_evidence"
      , schedule_keeper_queue_evidence_dashboard_json
          ~now
          ~evidence_snapshot
          ~request
          ~schedule_status:request.status
          last_wake )
    ; ( "keeper_reaction_evidence"
      , schedule_keeper_reaction_evidence_dashboard_json
          ~evidence_snapshot
          last_wake )
    ; ( "runner_hold"
      , schedule_runner_hold_dashboard_json
          (Schedule_runner_status.held_occurrence
             runner_status
             ~schedule_instance_id:request.schedule_instance_id
             ~schedule_id:request.schedule_id) )
    ]
;;

let live_supported_evidence_ids_limit = 8

let schedule_live_supported_non_terminal_evidence_json schedules =
  let
    ( supported_request_count
    , supported_non_terminal_count
    , supported_live_count
    , supported_terminal_or_expired_count
    , unsupported_request_count
    , unknown_request_count
    , terminal_or_expired_count
    , matched_ids )
    =
    List.fold_left
      (fun
        ( supported_count
        , supported_non_terminal
        , supported_live
        , supported_terminal_or_expired
        , unsupported_count
        , unknown_count
        , terminal_or_expired
        , ids )
        (request : Schedule_domain.schedule_request)
       ->
         let live_row = schedule_request_active request in
         let terminal_or_expired_row = not live_row in
         let terminal_or_expired =
           if terminal_or_expired_row then terminal_or_expired + 1 else terminal_or_expired
         in
         match schedule_payload_support request with
         | Supported ->
           let non_terminal = not (Schedule_domain.is_terminal request.status) in
           let supported_non_terminal =
             if non_terminal then supported_non_terminal + 1 else supported_non_terminal
           in
           if live_row
           then (
             let ids =
               if List.length ids < live_supported_evidence_ids_limit
               then request.schedule_id :: ids
               else ids
             in
             ( supported_count + 1
             , supported_non_terminal
             , supported_live + 1
             , supported_terminal_or_expired
             , unsupported_count
             , unknown_count
             , terminal_or_expired
             , ids ))
           else
             ( supported_count + 1
             , supported_non_terminal
             , supported_live
             , supported_terminal_or_expired + 1
             , unsupported_count
             , unknown_count
             , terminal_or_expired
             , ids )
         | Unsupported ->
           ( supported_count
           , supported_non_terminal
           , supported_live
           , supported_terminal_or_expired
           , unsupported_count + 1
           , unknown_count
           , terminal_or_expired
           , ids )
         | Unknown ->
           ( supported_count
           , supported_non_terminal
           , supported_live
           , supported_terminal_or_expired
           , unsupported_count
           , unknown_count + 1
           , terminal_or_expired
           , ids ))
      (0, 0, 0, 0, 0, 0, 0, [])
      schedules
  in
  let request_count = List.length schedules in
  let projection_status =
    if supported_live_count > 0
    then "matched_supported_non_terminal"
    else if supported_request_count = 0 && request_count > 0
    then "no_supported_payload_rows"
    else "no_supported_non_terminal"
  in
  let reason =
    if supported_live_count > 0
    then "live schedule_store contains supported non-terminal rows"
    else if supported_request_count = 0 && request_count > 0
    then "current live schedule_store has no rows with a supported payload kind"
    else "supported rows are currently terminal"
  in
  `Assoc
    [ "schema", `String "masc.dashboard.scheduled_automation.live_supported_non_terminal_evidence.v1"
    ; "source", `String "schedule_store"
    ; "projection_status", `String projection_status
    ; ( "criteria"
      , `String
          "payload_support=supported && status is non-terminal" )
    ; "reason", `String reason
    ; "request_count", `Int request_count
    ; "supported_request_count", `Int supported_request_count
    ; "supported_non_terminal_count", `Int supported_non_terminal_count
    ; "supported_live_count", `Int supported_live_count
    ; "supported_terminal_or_expired_count", `Int supported_terminal_or_expired_count
    ; "unsupported_request_count", `Int unsupported_request_count
    ; "unknown_request_count", `Int unknown_request_count
    ; "terminal_or_expired_count", `Int terminal_or_expired_count
    ; ( "matched_schedule_ids"
      , `List (List.map (fun schedule_id -> `String schedule_id) (List.rev matched_ids)) )
    ; "matched_schedule_id_limit", `Int live_supported_evidence_ids_limit
    ]
;;

let selected_schedule_instances schedules =
  List.fold_left
    (fun acc (request : Schedule_domain.schedule_request) ->
       Occurrence_map.add (request.schedule_id, request.schedule_instance_id) () acc)
    Occurrence_map.empty
    schedules
;;

(* Retained wake outcomes across the selected schedules. [counts] describes
   definitions: a schedule that is Scheduled today says nothing about the 27
   attempts that failed behind it the day before, and the fleet page carried
   only the newest attempt of twenty rows. These numbers read every retained
   wake in the store, so a burst of failures survives its own retry. The
   store's retention ceiling travels with them: 32 per schedule is a window,
   not a history. [retained] counts the terminal attempts that ceiling
   applies to; an attempt still mid-dispatch is [running] and not in it.
   [active_with_failed_newest_wake] is the actionable one -- a live
   definition whose latest attempt did not land. *)
let schedule_wake_counts_json
      ~selected_instances
      (schedules : Schedule_domain.schedule_request list)
      (state : Schedule_store.state)
  =
  let retained, running, succeeded, failed =
    List.fold_left
      (fun (retained, running, succeeded, failed)
        (wake : Schedule_domain.wake_record) ->
         if Occurrence_map.mem (wake.schedule_id, wake.schedule_instance_id) selected_instances
         then (
           match wake.status with
           | Schedule_domain.Wake_running ->
             retained, running + 1, succeeded, failed
           | Schedule_domain.Wake_succeeded ->
             retained + 1, running, succeeded + 1, failed
           | Schedule_domain.Wake_failed ->
             retained + 1, running, succeeded, failed + 1)
         else retained, running, succeeded, failed)
      (0, 0, 0, 0)
      state.wakes
  in
  let active_with_failed_newest_wake =
    List.fold_left
      (fun count (request : Schedule_domain.schedule_request) ->
         if not (schedule_request_active request)
         then count
         else (
           match
             Schedule_store.last_wake_for_schedule_instance
               state
               ~schedule_instance_id:request.schedule_instance_id
               ~schedule_id:request.schedule_id
           with
           | Some { Schedule_domain.status = Schedule_domain.Wake_failed; _ } ->
             count + 1
           | Some { status = Schedule_domain.Wake_running | Schedule_domain.Wake_succeeded; _ }
           | None ->
             count))
      0
      schedules
  in
  `Assoc
    [ "retained", `Int retained
    ; "running", `Int running
    ; "succeeded", `Int succeeded
    ; "failed", `Int failed
    ; "active_with_failed_newest_wake", `Int active_with_failed_newest_wake
    ; ( "retention_per_schedule"
      , `Int Schedule_store.terminal_wakes_retained_per_schedule )
    ]
;;

(* The runner's status word, the one [/health] writes in its [schedule_runner]
   object, with the same threshold. Only the word: the rest of that object is
   the whole fleet's -- every target's held occurrences and every tick's totals
   -- and a page scoped to one target must not carry it (#38411). *)
let schedule_runner_dashboard_json ~now runner_status =
  `Assoc
    [ "schema", `String "masc.dashboard.scheduled_automation.schedule_runner.v1"
    ; ( "status"
      , `String
          (Schedule_contract_values.runner_status_to_string
             (Server_schedule_runner_policy.status ~now runner_status)) )
    ]
;;

let runner_page_view ~now (runner_status : Schedule_runner_status.snapshot) =
  let holds =
    match runner_status.last_success with
    | None -> []
    | Some { held; held_at; _ } ->
      List.map
        (fun ({ signal; reason } : Schedule_runner.held) ->
           `List
             [ `String signal.schedule_instance_id
             ; `String signal.schedule_id
             ; schedule_runner_hold_dashboard_json
                 (Some { Schedule_runner_status.signal; reason; observed_at = held_at })
             ])
        held
  in
  `List [ schedule_runner_dashboard_json ~now runner_status; `List holds ]
;;

let schedule_request_rows_dashboard_json ~config ~now ~runner_status state request_rows =
  let request_rows_with_wakes =
    List.map
      (fun (request : Schedule_domain.schedule_request) ->
         let last_wake =
           Schedule_store.last_wake_for_schedule_instance state
             ~schedule_instance_id:request.Schedule_domain.schedule_instance_id
             ~schedule_id:request.Schedule_domain.schedule_id
         in
         request, last_wake)
      request_rows
  in
  let evidence_snapshot =
    schedule_evidence_snapshot
      ~config
      (List.map snd request_rows_with_wakes)
  in
  List.map
    (fun (request, last_wake) ->
       schedule_request_dashboard_json
         ~now
         ~evidence_snapshot
         ~runner_status
         ?last_wake
         request)
    request_rows_with_wakes
;;

(* A target-scoped page answers "what is scheduled for this one Keeper", which
   the fleet page cannot: it caps at 20 rows with active ones first, so a
   Keeper whose schedules are terminal or simply further down is invisible
   there. An active-only page answers what is still going to run, which the
   fleet page cannot either: polling schedules alone can take all 20 rows.
   The selected limit is its own number because the fleet cap exists to bound
   a whole-store scan and a selected request is already narrowed, to one
   target or to the schedules that have not ended. *)
let schedule_projection_selected_request_limit = 200

(* A cursor records the actual ordering key and selector, not a list offset.
   The store may change between requests; the cursor preserves the boundary but
   does not turn independently read pages into a point-in-time snapshot. *)
type schedule_page_key =
  { page_active : bool
  ; page_due_at : float
  ; page_schedule_id : string
  }

let schedule_page_key (request : Schedule_domain.schedule_request) =
  { page_active = schedule_request_active request
  ; page_due_at = request.due_at
  ; page_schedule_id = request.schedule_id
  }

(* Active schedules first, then soonest due. All cursors use this order. *)
let compare_schedule_order ~left_active ~left_due_at ~left_id
    ~right_active ~right_due_at ~right_id =
  match Bool.compare right_active left_active with
  | 0 ->
    (match Float.compare left_due_at right_due_at with
     | 0 -> String.compare left_id right_id
     | order -> order)
  | order -> order
;;

let compare_schedule_requests (left : Schedule_domain.schedule_request)
    (right : Schedule_domain.schedule_request) =
  compare_schedule_order
    ~left_active:(schedule_request_active left) ~left_due_at:left.due_at
    ~left_id:left.schedule_id ~right_active:(schedule_request_active right)
    ~right_due_at:right.due_at ~right_id:right.schedule_id
;;

let compare_schedule_request_to_key (request : Schedule_domain.schedule_request) key =
  compare_schedule_order
    ~left_active:(schedule_request_active request) ~left_due_at:request.due_at
    ~left_id:request.schedule_id ~right_active:key.page_active
    ~right_due_at:key.page_due_at ~right_id:key.page_schedule_id
;;

let schedule_page_cursor_version = 2

let schedule_page_cursor ~payload_target ~active_only key =
  `Assoc
    [ "version", `Int schedule_page_cursor_version
    ; "target", (match payload_target with None -> `Null | Some target -> `String target)
    ; "active_only", `Bool active_only
    ; "active", `Bool key.page_active
    ; "due_at", `Float key.page_due_at
    ; "schedule_id", `String key.page_schedule_id
    ]
  |> Yojson.Safe.to_string
  |> Base64.encode_string ~pad:false ~alphabet:Base64.uri_safe_alphabet
;;

let schedule_page_key_of_cursor ~payload_target ~active_only raw =
  let invalid = Error "invalid schedule page cursor; start again from the first page" in
  match Base64.decode ~pad:false ~alphabet:Base64.uri_safe_alphabet raw with
  | Error (`Msg _) -> invalid
  | Ok decoded ->
    (match Yojson.Safe.from_string decoded with
     | `Assoc fields ->
       let target =
         match List.assoc_opt "target" fields with
         | Some `Null -> Some None
         | Some (`String target) -> Some (Some target)
         | None | Some (`Bool _ | `Int _ | `Intlit _ | `Float _ | `Assoc _ | `List _) -> None
       in
       let due_at =
         match List.assoc_opt "due_at" fields with
         | Some (`Float due) -> Some due
         | Some (`Int due) -> Some (float_of_int due)
         | None | Some (`Null | `Bool _ | `Intlit _ | `String _ | `Assoc _ | `List _) -> None
       in
       let active_only_field =
         match List.assoc_opt "active_only" fields with
         | Some (`Bool value) -> Some value
         | None | Some (`Null | `Int _ | `Intlit _ | `Float _ | `String _ | `Assoc _ | `List _) -> None
       in
       (match List.assoc_opt "version" fields, target, active_only_field,
              List.assoc_opt "active" fields, due_at,
              List.assoc_opt "schedule_id" fields with
        | Some (`Int version), Some target, Some cursor_active_only, Some (`Bool active),
          Some due, Some (`String schedule_id)
          when Int.equal version schedule_page_cursor_version
               && Option.equal String.equal target payload_target
               && Bool.equal cursor_active_only active_only
               && schedule_id <> "" ->
          (match classify_float due with
           | FP_normal | FP_subnormal | FP_zero ->
             Ok { page_active = active; page_due_at = due; page_schedule_id = schedule_id }
           | FP_infinite | FP_nan -> invalid)
        | (Some _ | None), (Some _ | None), (Some _ | None), (Some _ | None),
          (Some _ | None), (Some _ | None) -> invalid)
     | `Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `String _ | `List _ -> invalid
     | exception Yojson.Json_error _ -> invalid)
;;

let scheduled_automation_dashboard_page_json
  ?(payload_target : string option)
  ~active_only
  ?(cursor : string option)
  ?(after : schedule_page_key option)
  (config : Workspace.config)
  : Yojson.Safe.t
  =
  (* Read-only projection; the schedule store remains the status SSOT. *)
  let now = Unix.gettimeofday () in
  (* One read of the runner for the whole page, so each row's hold and the
     runner status beside the rows describe the same tick. *)
  let runner_status = Schedule_runner_status.snapshot () in
  let narrowed = active_only || Option.is_some payload_target in
  let request_limit =
    if narrowed
    then schedule_projection_selected_request_limit
    else schedule_projection_request_limit
  in
  let selects (request : Schedule_domain.schedule_request) =
    ((not active_only) || schedule_request_active request)
    &&
    match payload_target with
    | None -> true
    | Some target ->
      (match Schedule_payload_projection.target_summary request with
       | Some request_target, _ -> String.equal request_target target
       | None, _ -> false)
  in
  let all_signal_rows, signal_errors =
    schedule_signal_rows_and_errors config schedule_signal_projection_limit
  in
  (* A narrowed page keeps only the signals of the schedules it selected.
     Fleet-wide signal rows on a one-Keeper page read as that Keeper's, and on
     an active-only page the signal of a schedule that has ended reads as a
     live one's. A replaced instance may still have signals in the store. *)
  let signal_rows_for selected_instances =
    if not narrowed
    then all_signal_rows
    else
      List.filter
        (fun (signal : Schedule_runner.wake_signal) ->
           Occurrence_map.mem
             (signal.schedule_id, signal.schedule_instance_id)
             selected_instances)
        all_signal_rows
  in
  let base_fields_for signal_rows =
    [ "schema", `String "masc.dashboard.scheduled_automation.v1"
    ; "source", `String "schedule_store"
      (* A reader that cannot tell a scoped page from the fleet page would
         read one Keeper's counts as the fleet's. *)
    ; ( "payload_target_selector"
      , match payload_target with None -> `Null | Some target -> `String target )
      (* An active-only page counts no terminal schedule; without this a
         reader would take that zero for the ledger's. *)
    ; "active_only_selector", `Bool active_only
    ; "generated_at", `String (Masc_domain.now_iso ())
      (* A row's [runner_hold] is only as current as this says. *)
    ; "schedule_runner", schedule_runner_dashboard_json ~now runner_status
    ; "signal_source", `String "schedule_runner_signals"
    ; "signal_count", `Int (List.length signal_rows)
    ; "signal_limit", `Int schedule_signal_projection_limit
    ; "signals", `List (List.map schedule_signal_dashboard_json signal_rows)
    ; "signal_errors", `List signal_errors
    ]
  in
  match Schedule_store.read_state_result config with
  | Error err ->
    let read_error =
      "schedule store read failed: " ^ Schedule_store.read_error_to_string err
    in
    `Assoc
      (base_fields_for (signal_rows_for Occurrence_map.empty)
       @ [ "status", `String "unknown"
         ; "schedule_store_known", `Bool false
         ; "schedule_store_read_error", `String read_error
         ; "request_count", `Null
         ; "request_limit", `Int request_limit
         ; "keeper_targets", `Null
         ; "truncated", `Bool false
         ; "page_cursor", (match cursor with None -> `Null | Some value -> `String value)
         ; "next_cursor", `Null
         ; "counts", `Null
         ; "wake_counts", `Null
         ; "payload_support", `Null
         ; "live_supported_non_terminal_evidence", `Null
         ; ( "fsm"
           , `Assoc
               [ "state", `String "unknown"
               ; "active_count", `Null
               ; "terminal_count", `Null
               ; "next_due_at", `Null
               ] )
         ; "requests", `List []
         ])
  | Ok state ->
    let schedules = List.filter selects state.schedules in
    let selected_instances = selected_schedule_instances schedules in
    let keeper_targets =
      match payload_target with
      | Some _ -> `Null
      | None ->
        `List
          (schedules
           |> List.filter_map (fun request ->
             let payload = Schedule_domain.payload_to_yojson request.Schedule_domain.payload in
             match Schedule_payload_projection.creation_keeper_wake_target ~payload with
             | Ok name -> name
             | Error _ -> None)
           |> List.sort_uniq String.compare
           |> List.map (fun name -> `String name))
    in
    let active_count =
      List.fold_left
        (fun count request ->
           if schedule_request_active request then count + 1 else count)
        0 schedules
    in
    let terminal_count = List.length schedules - active_count in
    let payload_support = schedule_payload_support_json schedules in
    let sorted =
      schedules
      |> List.sort compare_schedule_requests
    in
    let remaining =
      match after with
      | None -> sorted
      | Some key ->
        List.filter
          (fun request -> compare_schedule_request_to_key request key > 0)
          sorted
    in
    let request_rows = take request_limit remaining in
    let next_cursor =
      if List.length remaining <= request_limit then None
      else
        match List.rev request_rows with
        | [] -> None
        | last :: _ ->
          Some (schedule_page_cursor ~payload_target ~active_only (schedule_page_key last))
    in
    let request_jsons =
      schedule_request_rows_dashboard_json
        ~config
        ~now
        ~runner_status
        state
        request_rows
    in
    `Assoc
      (base_fields_for (signal_rows_for selected_instances)
       @ [ "status", `String "ok"
         ; "schedule_store_known", `Bool true
         ; "schedule_store_read_error", `Null
         ; "request_count", `Int (List.length schedules)
         ; "request_limit", `Int request_limit
         ; "keeper_targets", keeper_targets
         ; "truncated", `Bool (List.length schedules > List.length request_rows)
         ; "page_cursor", (match cursor with None -> `Null | Some value -> `String value)
         ; "next_cursor", (match next_cursor with None -> `Null | Some value -> `String value)
         ; "counts", schedule_counts_json schedules
         ; "wake_counts", schedule_wake_counts_json ~selected_instances schedules state
         ; "payload_support", payload_support
         ; ( "live_supported_non_terminal_evidence"
           , schedule_live_supported_non_terminal_evidence_json schedules )
         ; ( "fsm"
           , `Assoc
               [ "state", `String (schedule_fsm_state schedules)
               ; "active_count", `Int active_count
               ; "terminal_count", `Int terminal_count
               ; "next_due_at", unix_iso_option_json (schedule_next_due_at schedules)
               ] )
         ; "requests", `List request_jsons
         ])
;;

let scheduled_automation_dashboard_json ?payload_target ?(active_only = false) ?cursor config =
  match cursor with
  | None -> scheduled_automation_dashboard_page_json ?payload_target ~active_only config
  | Some raw ->
    (match schedule_page_key_of_cursor ~payload_target ~active_only raw with
     | Ok after ->
       scheduled_automation_dashboard_page_json
         ?payload_target ~active_only ~cursor:raw ~after config
     | Error message ->
       `Assoc
         [ "schema", `String "masc.dashboard.scheduled_automation.v1"
         ; "status", `String "invalid_cursor"
         ; "cursor_error", `String message
         ])
;;

type exact_lookup_status =
  | Found
  | Not_found
  | Unavailable
  | Invalid_id

let exact_lookup_status_to_string = function
  | Found -> "found"
  | Not_found -> "not_found"
  | Unavailable -> "unavailable"
  | Invalid_id -> "invalid_id"
;;

let exact_lookup_json ~now ~schedule_id status fields =
  `Assoc
    ([ "schema", `String "masc.dashboard.scheduled_automation.lookup.v1"
     ; "source", `String "schedule_store"
     ; "generated_at", `String (Masc_domain.iso8601_of_unix_seconds now)
     ; "status", `String (exact_lookup_status_to_string status)
     ; "schedule_id", `String schedule_id
     ]
     @ fields)
;;

let scheduled_automation_exact_lookup_json config ~now ~schedule_id:raw_schedule_id =
  if String.trim raw_schedule_id = ""
  then
    exact_lookup_json
      ~now
      ~schedule_id:raw_schedule_id
      Invalid_id
      [ "reason", `String "schedule_id must be non-empty" ]
  else
    let schedule_id = raw_schedule_id in
    (match Schedule_store.read_state_result config with
     | Error err ->
       let reason =
         "schedule store read failed: " ^ Schedule_store.read_error_to_string err
       in
       exact_lookup_json
         ~now
         ~schedule_id
         Unavailable
         [ "reason", `String reason ]
     | Ok state ->
       (match Schedule_store.find_schedule state ~schedule_id with
        | None -> exact_lookup_json ~now ~schedule_id Not_found []
        | Some request ->
          let wakes =
            Schedule_store.wakes_for_schedule_instance
              state
              ~schedule_instance_id:request.schedule_instance_id
              ~schedule_id:request.schedule_id
          in
          let last_wake = List.nth_opt wakes 0 in
          let prior_wakes =
            List.concat_map
              (fun schedule_instance_id ->
                 Schedule_store.wakes_for_schedule_instance state ~schedule_instance_id ~schedule_id)
              request.prior_instance_ids
            |> List.stable_sort
                 (fun (a : Schedule_domain.wake_record) (b : Schedule_domain.wake_record) ->
                    Float.compare b.started_at a.started_at)
          in
          let evidence_snapshot =
            schedule_evidence_snapshot ~config
              (List.map Option.some (wakes @ prior_wakes))
          in
          let request_json =
            schedule_request_dashboard_json
              ~now ~evidence_snapshot
              ~runner_status:(Schedule_runner_status.snapshot ())
              ?last_wake request
          in
          let wake_json wake =
            match wake_record_dashboard_json wake with
            | `Assoc fields ->
              `Assoc
                (fields
                 @ [ "dispatch_receipt", schedule_dispatch_receipt_dashboard_json (Some wake)
                   ; ( "keeper_reaction_evidence"
                     , schedule_keeper_reaction_evidence_dashboard_json
                         ~evidence_snapshot (Some wake) )
                   ])
            | other -> other
          in
          exact_lookup_json
            ~now
            ~schedule_id
            Found
            [ "request", request_json
            ; "wakes", `List (List.map wake_json wakes)
            ; "prior_wakes", `List (List.map wake_json prior_wakes)
            ; "wake_count", `Int (List.length wakes)
            ; ( "wake_retention_per_schedule"
              , `Int Schedule_store.terminal_wakes_retained_per_schedule )
            ]))
;;
