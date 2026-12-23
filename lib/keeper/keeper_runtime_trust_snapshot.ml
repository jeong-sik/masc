open Keeper_meta_contract
open Keeper_runtime_trust_timeline

module Trust_core = Keeper_runtime_trust_snapshot_core
module Turn = Keeper_runtime_trust_turn

(* A receipt may land before the registry clears a failure. Within one
   registration, even at the same turn number, neither a healthy row nor
   an intervention may answer a lookup for the other. Keep diagnostic
   text and receipt bodies out of the key. *)
let identity ~(config : Workspace.config) ~(meta : keeper_meta)
    (reading : Keeper_status_bridge.runtime_reading) =
  let module Receipt = Keeper_execution_receipt in
  let action = function
    | None -> ""
    | Some (kind, reason) ->
      Receipt.operator_disposition_kind_to_string kind ^ "/"
      ^ Receipt.operator_disposition_reason_to_string reason
  in
  let lane, observed_trace, phase, reported =
    match reading.registry_entry with
    | None -> "", "", "", ""
    | Some entry ->
      Keeper_lane.Id.to_string (Keeper_lane.id entry.lane),
      Keeper_id.Trace_id.to_string entry.meta.runtime.trace_id,
      Keeper_state_machine.phase_to_string entry.phase,
      Option.fold ~none:"" ~some:(fun at -> Int64.to_string (Int64.bits_of_float at))
        entry.last_failure_at
  in
  let blocker =
    Option.fold reading.fault ~none:"" ~some:(fun (surface : Keeper_status_bridge.runtime_blocker_surface) ->
      Keeper_status_bridge.runtime_blocker_class_to_string surface.blocker_class)
  in
  let actions = reading.actions in
  Printf.sprintf "%S:%S:%S:%S:%S:%b:%d:%Lx:%s:%s:%b:%s:%b:%s:%s"
    config.base_path meta.name lane observed_trace (Keeper_id.Trace_id.to_string meta.runtime.trace_id)
    meta.paused meta.runtime.last_turn_id (Int64.bits_of_float meta.runtime.usage.last_turn_ts)
    phase reported reading.keepalive_running blocker actions.receipt_current
    (action actions.recorded) (action actions.effective)
;;

let cache_identity ~config ~meta =
  identity ~config ~meta (Keeper_status_bridge.observe_runtime config meta)
;;

module Snapshot_cache = struct
  (* A cold read must finish pending approvals before sampling the
     registry and receipt. Only a warm entry needs an early version
     check. Do that check outside the cache mutex. *)
  type key = string * string

  type entry =
    { identity : string
    ; approval_revision : int
    ; value : Yojson.Safe.t
    ; expires_at : float
    }

  let tbl : (key, entry) Hashtbl.t = Hashtbl.create 64
  let mu = Stdlib.Mutex.create ()
  let ttl_sec = 0.5
  let max_size = 256

  let get ~now key ~approval_revision =
    Stdlib.Mutex.protect mu (fun () ->
        match Hashtbl.find_opt tbl key with
        | Some entry when entry.expires_at > now && entry.approval_revision = approval_revision ->
          Some entry
        | _ -> None)

  let set ~now key ~identity ~approval_revision value =
    Stdlib.Mutex.protect mu (fun () ->
        if Hashtbl.length tbl >= max_size && not (Hashtbl.mem tbl key) then (
          Hashtbl.filter_map_inplace
            (fun _ entry -> if entry.expires_at <= now then None else Some entry) tbl;
          if Hashtbl.length tbl >= max_size then Hashtbl.clear tbl);
        Hashtbl.replace tbl key { identity; approval_revision; value; expires_at = now +. ttl_sec })
end

module Completion_contract_result = Keeper_completion_contract_result_label

(* The provider-runtime class keeps its blocker label in the typed payload
   instead of collapsing to a single "provider_error" literal. A class with no
   disposition of its own keeps its label in [Unknown]: replacing it with
   "unknown_error" made every such blocker look alike on the alert and in the
   operator broadcast (#25797). [Unknown] carries no typed authority; what it
   carries is the label a reader needs to see. *)
let disposition_of_runtime_blocker_class
      (blocker_class : Keeper_status_bridge.runtime_blocker_class)
  =
  let label = Keeper_status_bridge.runtime_blocker_class_to_string blocker_class in
  match blocker_class with
  | Keeper_status_bridge.Blocked_by_runtime_exhaustion ->
    Keeper_turn_disposition.Provider_error
      (Keeper_turn_terminal_code.Provider_runtime_error label)
  | Keeper_status_bridge.Blocked_by_unresolved_fiber ->
    Keeper_turn_disposition.Provider_error Keeper_turn_terminal_code.Fiber_unresolved
  | Keeper_status_bridge.Blocked_by_heartbeat_failures
  | Keeper_status_bridge.Blocked_by_turn_failures
  | Keeper_status_bridge.Blocked_by_provider_runtime_error
  | Keeper_status_bridge.Blocked_by_effect_review
  | Keeper_status_bridge.Blocked_by_turn_configuration_error
  | Keeper_status_bridge.Blocked_by_exception
  | Keeper_status_bridge.Blocked_by_operator_interrupt
  | Keeper_status_bridge.Blocked_by_sandbox_lane ->
    Keeper_turn_disposition.Unknown { raw_error = label }

let terminal_reason_of_runtime_blocker
      (blocker : Keeper_status_bridge.runtime_blocker_surface)
  =
  let disposition =
    match blocker.diagnostic with
    | Some (Keeper_status_bridge_blocker.Effect_review { reason; code; _ }) ->
      Keeper_turn_disposition.Effect_review_required { reason; code }
    | Some (Keeper_status_bridge_blocker.Provider_signature _) | None ->
      disposition_of_runtime_blocker_class blocker.blocker_class
  in
  Keeper_turn_terminal.of_disposition ~source:"runtime_blocker"
    ~summary:(Lazy.force blocker.summary) disposition

(* Detailed snapshots carry the ordered rows for their timeline. The fleet
   summary carries unit and retains only the fields used by [pending_first]. *)
type 'entries pending_approval_projection =
  { entries : 'entries
  ; first : Yojson.Safe.t option
  ; count : int option
  ; state : Yojson.Safe.t
  ; error : Keeper_approval_queue_result.storage_error option
  }

let pending_projection ~entries = function
  | Ok (count, first) ->
    { entries; first; count = Some count
    ; state = Keeper_approval_queue_result.approval_queue_ready_state_json; error = None }
  | Error error ->
    { entries; first = None; count = None
    ; state = Keeper_approval_queue_result.approval_queue_unavailable_state_json error
    ; error = Some error }
;;

let pending_approval_projection_with_reader ~read_pending ~base_path ~keeper_name =
  let rows = Keeper_runtime_trust_timeline.pending_approval_json_with_reader
      ~read_pending ~base_path ~keeper_name in
  pending_projection ~entries:(Result.to_option rows)
    (Result.map (fun rows -> List.length rows, List.nth_opt rows 0) rows)
;;

let fleet_pending_reader ~base_path =
  let module Names = Set_util.StringMap in
  let capture () =
    Keeper_approval_queue.list_pending_entries_for_workspace ~base_path
    |> Result.map (fun entries ->
      (* The queue returns sequence then id order. Keeping the first entry
         when requested_at ties matches the detail view's stable sort. *)
      let add by_keeper (entry : Keeper_approval_queue_rules_types.pending_approval) =
        Names.update entry.keeper_name (function
          | None -> Some (1, entry)
          | Some (count, first) ->
            let first = if Float.compare entry.requested_at first.requested_at > 0
              then entry else first in
            Some (count + 1, first)) by_keeper
      in
      List.fold_left add Names.empty entries
      |> Names.map (fun (count, (first : Keeper_approval_queue_rules_types.pending_approval)) ->
        let row = `Assoc ["id", `String first.id; "tool_name", `String first.tool_name;
                          "task_id", Json_util.string_opt_to_json first.task_id] in
        pending_projection ~entries:() (Ok (count, Some row))))
  in
  let captured = Eio.Lazy.from_fun ~cancel:`Restart capture in
  let empty = pending_projection ~entries:() (Ok (0, None)) in
  fun ~keeper_name -> match Eio.Lazy.force captured with
    | Ok by_keeper -> Option.value ~default:empty (Names.find_opt keeper_name by_keeper)
    | Error error -> pending_projection ~entries:() (Error error)
;;

let approval_queue_attention_of_projection
      ~base_path
      (projection : _ pending_approval_projection)
  =
  match projection.count, projection.error with
  | Some count, None -> Keeper_status_bridge.Approval_queue_ready count
  | _, Some error -> Keeper_status_bridge.Approval_queue_unavailable error
  | None, None ->
    Keeper_status_bridge.Approval_queue_unavailable
      { path = Keeper_gate_path.pending ~base_path
      ; reason = "approval queue projection has no current state"
      }

let approval_queue_state_of_projection
    (projection : _ pending_approval_projection) =
  match projection.count, projection.error with
  | Some count, None -> Trust_core.Approval_queue_available count
  | _, Some _ | None, None -> Trust_core.Approval_queue_unavailable
;;

let trust_model_json_fields (model : Trust_core.t) =
  let operator_disposition, operator_disposition_reason =
    match model.receipt_operator_disposition with
    | Some (kind, reason) ->
      ( `String (Keeper_execution_receipt.operator_disposition_kind_to_string kind),
        `String (Keeper_execution_receipt.operator_disposition_reason_to_string reason) )
    | None -> `Null, `Null
  in
  [ "disposition", `String (Keeper_trust_disposition.to_wire model.disposition)
  ; "disposition_reason", `String (Trust_core.disposition_reason_to_wire model.disposition_reason)
  ; "operator_disposition", operator_disposition
  ; "operator_disposition_reason", operator_disposition_reason
  ; "needs_attention", `Bool model.needs_attention
  ; ( "attention_reason"
    , Json_util.string_opt_to_json
        (Option.map Trust_core.attention_reason_to_wire model.attention_reason) )
  ; "next_human_action", Json_util.string_opt_to_json model.next_human_action
  ]
;;

let unread_keeper_json ~disposition ~disposition_reason ~attention_reason
    ~next_human_action =
  `Assoc
    (trust_model_json_fields
       { Trust_core.disposition
       ; disposition_reason
       ; receipt_operator_disposition = None
       ; needs_attention = true
       ; attention_reason = Some attention_reason
       ; next_human_action = Some next_human_action
       })
;;

let decision_log_persistence_surface = "keeper_runtime_trust_decision_log"

let report_decision_log_read_drop ~reason ~path ~detail =

  let reason_wire = Read_drop_reason.to_wire reason in
  Safe_ops.report_persistence_read_drop
    ~on_drop:(fun () ->
      Otel_metric_store.inc_counter Otel_metric_store.metric_persistence_read_drops
        ~labels:[("surface", decision_log_persistence_surface); ("reason", reason_wire)]
        ())
    ~surface:decision_log_persistence_surface
    ~reason
    ~path
    ~detail

(* The newest turn in the tail of the Keeper's mixed decision record, read
   from the file. This is the read of the kept row
   ([Keeper_row_facts.newest_decision]): it fails rather than answer [None]
   for a file it could not read. *)
let latest_decision_result ~(config : Workspace.config) ~(keeper_name : string) :
    (Yojson.Safe.t option, Keeper_memory_recall_exn_class.t) result =
  let path = Keeper_types_support.keeper_decision_log_path config keeper_name in
  match
    Keeper_memory_recall.read_tail_of_file
      path
      ~max_bytes:Keeper_row_facts.decision_window_bytes
      ~max_lines:Keeper_row_facts.decision_window_lines
  with
  | Error exn_class -> Error exn_class
  | Ok Keeper_memory_recall.No_file -> Ok None
  | Ok (Keeper_memory_recall.Tail { lines; completion; from_file_start = _ }) ->
    Ok
      (lines
       |> List.rev
       (* [List.rev] puts the newest row first, so index 0 is the file's last
          line. The decision log is append-only and this read is not
          synchronised with the writer, so that one line can be mid-write.
          When the reader reports the tail as unterminated, its parse failure
          is an in-flight append rather than corruption: [find_map] falls
          through to the previous complete row and the next read sees it
          whole. Position alone is not enough — a genuinely malformed last
          line is newline-terminated and must keep [entry_load_error]. *)
       |> List.mapi (fun index line -> index, line)
       |> List.find_map (fun (index, line) ->
         match Keeper_row_facts.decision_line line with
         | Keeper_row_facts.Decision_row json -> Some json
         | Keeper_row_facts.Other_event -> None
         | Keeper_row_facts.Not_json detail ->
           let reason =
             match index, completion with
             | 0, Keeper_memory_recall.Partial_last_line -> Read_drop_reason.Tail_partial_write
             | 0, Keeper_memory_recall.Complete
             | _, Keeper_memory_recall.Partial_last_line
             | _, Keeper_memory_recall.Complete -> Read_drop_reason.Entry_load_error
           in
           report_decision_log_read_drop ~reason ~path ~detail;
           None
         | Keeper_row_facts.Not_an_object ->
           report_decision_log_read_drop
             ~reason:Read_drop_reason.Invalid_payload
             ~path
             ~detail:"decision log row is not a JSON object";
           None))

(* In the process that writes the record the row comes from memory once it
   was read, and the record's writer moves it. A row passed over is reported
   when the file is read, so once for a kept row. *)
let latest_decision_json ~(config : Workspace.config) ~(keeper_name : string) :
    Yojson.Safe.t option =
  let path = Keeper_types_support.keeper_decision_log_path config keeper_name in
  match
    Keeper_row_facts.newest_decision ~path ~read:(fun () ->
      latest_decision_result ~config ~keeper_name)
  with
  | Fact_cell.Held row | Fact_cell.Read_and_kept row | Fact_cell.Read_not_kept row -> row
  | Fact_cell.Read_failed exn_class ->
    Keeper_memory_recall.record_memory_recall_read_error
      ~site:"keeper_runtime_trust_decisions"
      path
      exn_class;
    None


let latest_turn_id ~trace_id ~reference ~(turn : Turn.t) ~latest_tool_call =
  let from_tool json =
    if Keeper_row_facts.belongs_to_turn ~trace_id ~reference
         ~number_key:"keeper_turn_id" ~observed_at:Keeper_runtime_trust_timeline.tool_time json
    then Keeper_row_facts.turn_number "keeper_turn_id" json
    else None
  in
  let projected () =
    match turn.decision, turn.receipt with
    | Some _, _ | None, Some _ -> turn.turn_id
    | None, None -> Option.bind latest_tool_call from_tool
  in
  match reference with
  | Some Keeper_row_facts.Other_trace -> None
  | Some (Keeper_row_facts.During { number; _ }) -> Some number
  | Some (After { number; _ }) -> Some (Option.value ~default:number (projected ()))
  | None -> projected ()
;;

let pending_first_json = function
  | Some first ->
      let tool_name = json_string_opt_member "tool_name" first in
      let approval_id = json_string_opt_member "id" first in
      let task_id = json_string_opt_member "task_id" first in
      let blocker_class = None in
      `Assoc
        [
          ("id", Json_util.string_opt_to_json approval_id);
          ("tool_name", Json_util.string_opt_to_json tool_name);
          ("task_id", Json_util.string_opt_to_json task_id);
          ("blocker_class", Json_util.string_opt_to_json blocker_class);
        ]
  | None -> `Null

let approval_state_json ~pending_approval_projection
    ~latest_approval_audit =
  let latest_rule_match =
    Option.bind latest_approval_audit (fun json ->
        match json_member "rule_match" json with
        | `Assoc _ as rule_match -> Some rule_match
        | _ -> None)
  in
  let latest_event_kind =
    Option.bind latest_approval_audit (json_string_opt_member "event")
  in
  let decision_source =
    Option.bind latest_approval_audit (json_string_opt_member "decision_source")
  in
  let state =
    match pending_approval_projection.count with
    | None -> "unavailable"
    | Some pending_approval_count when pending_approval_count > 0 -> "pending"
    | Some _ -> (
        match latest_event_kind with
        | Some "resolved" -> "resolved"
        | Some "gate_allowed" -> "allowed"
        | Some _ -> "observed"
        | None -> "idle")
  in
  `Assoc
    [
      ("state", `String state);
      ( "queue_state",
        pending_approval_projection.state );
      ( "pending_count",
        match pending_approval_projection.count with
        | Some count -> `Int count
        | None -> `Null );
      ("decision_source", Json_util.string_opt_to_json decision_source);
      ("latest_event_kind", Json_util.string_opt_to_json latest_event_kind);
      ( "latest_event_at",
        match Option.bind latest_approval_audit (json_float_opt_member "ts") with
        | Some ts -> `String (Masc_domain.iso8601_of_unix_seconds ts)
        | None -> `Null );
      ( "rule_id",
        match latest_rule_match with
        | Some json -> json |> json_string_opt_member "rule_id" |> Json_util.string_opt_to_json
        | None -> `Null );
      ("pending_first", pending_first_json pending_approval_projection.first);
    ]

let approval_queue_unavailable_timeline_event ~observed_at_unix
    pending_approval_projection =
  match pending_approval_projection.error with
  | None -> None
  | Some (error : Keeper_approval_queue_result.storage_error) ->
      let ts_unix = observed_at_unix in
      Some
        (`Assoc
          [
            ("ts", `String (Masc_domain.iso8601_of_unix_seconds ts_unix));
            ("ts_unix", `Float ts_unix);
            ("kind", `String "approval_queue_unavailable");
            ( "title",
              `String
                Keeper_approval_queue_result.approval_queue_unavailable_title );
            ( "summary",
              `String
                (Printf.sprintf "%s: %s" error.path error.reason) );
            ( "severity",
              `String
                Keeper_approval_queue_result.approval_queue_unavailable_severity );
            ("task_id", `Null);
            ("goal_ids", `List []);
            ("next_human_action", `String "runtime reset required");
            ("observation_only", `Bool false);
          ])

let execution_summary_json ~(meta : Keeper_meta_contract.keeper_meta) ~(turn : Turn.t) ~receipt_row =
  let latest_receipt = Option.map (fun row -> row.Keeper_execution_receipt.json) turn.receipt in
  let sandbox_kind =
    match latest_receipt with
    | Some receipt ->
        receipt |> json_member "sandbox"
        |> json_string_opt_member "kind"
    | None -> Some (Keeper_types_profile_sandbox.sandbox_profile_to_string meta.sandbox_profile)
  in
  let network_mode =
    match latest_receipt with
    | Some receipt ->
        receipt |> json_member "sandbox"
        |> json_string_opt_member "network_mode"
    | None -> Some (Keeper_types_profile_sandbox.network_mode_to_string meta.network_mode)
  in
  let sandbox_root =
    match latest_receipt with
    | Some receipt ->
        receipt |> json_member "sandbox"
        |> json_string_opt_member "sandbox_root"
    | None -> None
  in
  let completion_contract_result =
    Option.bind latest_receipt (json_string_opt_member "completion_contract_result")
  in
  let completion_contract_result_raw =
    match completion_contract_result with
    | Some value when value <> "" -> Some value
    | Some _ | None -> None
  in
  let typed_completion_contract_result =
    Option.bind completion_contract_result Completion_contract_result.of_string
  in
  let runtime_json =
    match latest_receipt with
    | Some receipt -> json_member "runtime" receipt
    | None -> `Null
  in
  let runtime_attempt_count =
    match runtime_json with
    | `Null -> None
    | json -> json_int_opt_member "attempt_count" json
  in
  let runtime_fallback_applied =
    match runtime_json with
    | `Null -> None
    | json -> json_bool_opt_member "fallback_applied" json
  in
  let runtime_outcome =
    match runtime_json with
    | `Null -> None
    | json -> json_string_opt_member "outcome" json
  in
  let runtime_selected_model =
    match runtime_json with
    | `Null -> None
    | json -> json_string_opt_member "selected_model" json
  in
  let completion_observation_summary =
    match typed_completion_contract_result with
    | Some result -> Completion_contract_result.to_string result
    | None ->
        (match completion_contract_result_raw with
         | Some raw -> "unknown_completion_contract_result:" ^ raw
         | None -> "not_observed")
  in
  `Assoc
    [
      ("completion_contract_result", Json_util.string_opt_to_json completion_contract_result);
      ( "runtime_lane_observation",
        (* A prior lane observation carries its own trace and turn, even
           when it cannot supply a model for the current trace. *)
        match receipt_row with
        | None -> `Null
        | Some (row : Keeper_execution_receipt.observed_row) ->
            Keeper_execution_receipt.runtime_lane_observation_to_yojson (Lazy.force row.lane) );
      ( "provider_attempt_count",
        match runtime_attempt_count with
        | Some value -> `Int value
        | None -> `Null );
      ( "provider_fallback_applied",
        match runtime_fallback_applied with
        | Some value -> `Bool value
        | None -> `Null );
      ( "provider_selected_model",
        Json_util.string_opt_to_json runtime_selected_model );
      ( "runtime_outcome",
        Json_util.string_opt_to_json runtime_outcome );
      ( "sandbox_summary",
        match (sandbox_kind, network_mode) with
        | Some kind, Some mode -> `String (Printf.sprintf "%s / %s" kind mode)
        | Some kind, None -> `String kind
        | None, Some mode -> `String mode
        | None, None -> `Null );
      ("sandbox_root", Json_util.string_opt_to_json sandbox_root);
      ("completion_observation_summary", `String completion_observation_summary);
      ( "latest_receipt_at",
        Json_util.string_opt_to_json (Option.bind latest_receipt (json_string_opt_member "ended_at")) );
    ]

let blocker_surface =
  Option.map
    (fun (blocker : Keeper_status_bridge.runtime_blocker_observation) ->
       blocker.surface)

(* The registry recorded when the failure behind an active blocker happened,
   so the event carries that time and is ordered among the other events by
   it. A blocker whose time the registry does not hold is only observed now,
   so it stays an observation dated now. *)
let runtime_blocker_timeline_event ~observed_at_unix ~meta ~next_human_action
    (runtime_blocker : Keeper_status_bridge.runtime_blocker_observation option) =
  Option.bind runtime_blocker
    (fun (blocker : Keeper_status_bridge.runtime_blocker_observation) ->
       let ts_unix, observation_only =
         match blocker.failed_at_unix with
         | Some failed_at_unix -> failed_at_unix, false
         | None -> observed_at_unix, true
       in
       blocker_timeline_event ~ts_unix ~observed_at_unix
         ~runtime_blocker:(Some blocker.surface)
         ?task_id:(Keeper_runtime_contract.current_task_id_opt meta)
         ~trace_id:(Keeper_id.Trace_id.to_string meta.runtime.trace_id)
         ~next_human_action ~observation_only ())

(* The cause of the state the snapshot reports. An active runtime blocker is
   that cause, by the same rule [project_turn] applies to the
   terminal reason; a success recorded before it does not explain an Alert.
   Without a blocker it is the newest event. *)
let latest_causal_event_of ~blocker_event timeline =
  match blocker_event with
  | Some event -> event
  | None -> latest_causal_from_timeline timeline

let turn_events (turn : Turn.t) =
  [ turn.terminal_event
  ; Option.bind turn.decision (decision_timeline_event ?next_human_action:turn.next_action)
  ; Option.bind turn.receipt (fun row ->
      receipt_timeline_event ?next_human_action:turn.next_action row.json)
  ]
  |> List.filter_map Fun.id
;;

let latest_causal_event_summary ~observed_at_unix ~meta ~turn
    ~latest_tool_call ~latest_approval_audit
    ~runtime_blocker ~next_human_action =
  let blocker_event =
    runtime_blocker_timeline_event ~observed_at_unix ~meta ~next_human_action
      runtime_blocker
  in
  Option.to_list (Option.bind latest_approval_audit approval_event_timeline_event)
  |> sort_timeline_events ~completed_turn:(turn_events turn)
       ~tool_calls:(Option.to_list latest_tool_call)
  |> fun events -> latest_causal_event_of ~blocker_event (`List events)

let approval_audit_rows_or_fail = function
  | Ok rows -> rows
  | Error error ->
    failwith
      ("approval audit unavailable: "
       ^ Keeper_approval.Audit.read_error_to_string error)
;;

type 'entries raw_observations =
  { reading : Keeper_status_bridge.runtime_reading
  ; turn : Turn.t
  ; latest_decision : Yojson.Safe.t option
  ; latest_approval_audit : Yojson.Safe.t option
  ; pending_approval_projection : 'entries pending_approval_projection
  ; approvals : Keeper_status_bridge.approval_queue_attention
  ; attention : Keeper_attention_reason.t option
  ; observed_at_unix : float
  }

type call_observations =
  { events : timeline_call list
  ; latest : Yojson.Safe.t option
  ; unavailable : string option
  }

type raw_snapshot =
  { observations : Yojson.Safe.t list option raw_observations
  ; runtime_contract : Yojson.Safe.t
  ; calls : call_observations
  ; recent_approval_audit_rows : Yojson.Safe.t list
  ; recent_transition_rows : Yojson.Safe.t list
  }

let collect_raw_observations ~read_runtime ~read_pending ~read_approval_audit
    ~(config : Workspace.config) ~(meta : keeper_meta) =
  let recent_approval_audit_rows =
    read_approval_audit meta.name
    |> approval_audit_rows_or_fail
  in
  let latest_approval_audit =
    match recent_approval_audit_rows with
    | json :: _ -> Some json
    | [] -> None
  in
  let pending_approval_projection = read_pending ~keeper_name:meta.name in
  (* Finish unrelated reads before sampling the two turn records. They
     still advance independently, so [Turn.select] checks their identities. *)
  let latest_decision = latest_decision_json ~config ~keeper_name:meta.name in
  let reading : Keeper_status_bridge.runtime_reading = read_runtime () in
  let turn =
    Turn.select ~trace_id:(Keeper_id.Trace_id.to_string meta.runtime.trace_id)
      ~actions:reading.actions ~decision:latest_decision ~receipt:reading.receipt.row
  in
  let approvals =
    approval_queue_attention_of_projection ~base_path:config.base_path pending_approval_projection
  in
  let attention, _ = Keeper_status_bridge.attention_of_reading meta reading approvals in
  let observed_at_unix = Time_compat.now () in
  ( { reading
    ; turn
    ; latest_decision
    ; latest_approval_audit
    ; pending_approval_projection
    ; approvals
    ; attention
    ; observed_at_unix
    }
  , recent_approval_audit_rows )
;;

(* Registry failures are current even when no turn wrote them. Keep the
   original rows for inspection, but never fill a field of one completed
   turn from a different one. Both public views use this projection. *)
let project_turn ~meta (raw : _ raw_observations) =
  let runtime_blocker = blocker_surface raw.reading.blocker in
  let terminal, next_action, receipt_operator_disposition =
    match runtime_blocker with
    | Some blocker ->
      let reason = terminal_reason_of_runtime_blocker blocker in
      Some reason, reason.next_action, None
    | None -> raw.turn.terminal, raw.turn.next_action, raw.turn.disposition
  in
  let model =
    if Keeper_status_bridge.trace_changed raw.reading then Trust_core.changed_trace
    else Trust_core.decide
      { approval_queue = approval_queue_state_of_projection raw.pending_approval_projection
      ; runtime_blocker_class =
          Option.map (fun blocker -> blocker.Keeper_status_bridge.blocker_class) runtime_blocker
      ; receipt_operator_disposition
      ; status_attention = raw.attention
      ; terminal
      ; turn_issue = raw.turn.issue
      }
  in
  let approval =
    approval_state_json
      ~pending_approval_projection:raw.pending_approval_projection
      ~latest_approval_audit:raw.latest_approval_audit
  in
  let fields =
    trust_model_json_fields model
    @ [ "approval_queue_state", raw.pending_approval_projection.state
      ; "approval", approval
      ; "execution", execution_summary_json ~meta ~turn:raw.turn ~receipt_row:raw.reading.receipt.row
      ; "turn_issue", Json_util.string_opt_to_json (Option.map Turn.issue_to_wire raw.turn.issue)
      ; "latest_terminal_reason", Option.fold ~none:`Null ~some:Keeper_turn_terminal.to_json terminal
      ; "latest_next_action", Json_util.string_opt_to_json next_action
      ]
  in
  model, fields
;;

let summary_json_of_raw ~latest_tool_call ~recent_tool_calls_unavailable ~(meta : keeper_meta) (raw : _ raw_observations) =
  let trust_model, fields = project_turn ~meta raw in
  let latest_causal_event =
    match
      approval_queue_unavailable_timeline_event
        ~observed_at_unix:raw.observed_at_unix
        raw.pending_approval_projection
    with
    | Some event -> event
    | None ->
        latest_causal_event_summary ~observed_at_unix:raw.observed_at_unix
          ~meta ~turn:raw.turn
          ~latest_tool_call
          ~latest_approval_audit:raw.latest_approval_audit
          ~runtime_blocker:raw.reading.blocker
          ~next_human_action:trust_model.next_human_action
  in
  `Assoc (fields @ [ "latest_causal_event", latest_causal_event
                   ; "recent_tool_calls_unavailable", recent_tool_calls_unavailable ])
;;

let effective_meta_for_trust
    ~(profile_snapshot : Keeper_types_profile.keeper_profile_snapshot option)
    ~(config : Workspace.config)
    (meta : keeper_meta)
  =
  match profile_snapshot with
  | Some snapshot ->
    (match Keeper_types_profile.snapshot_profile_defaults snapshot meta.name with
     | Ok defaults ->
       (match Keeper_meta_contract.effective_meta_of_profile_defaults defaults meta with
        | Ok effective -> effective
        | Error _ -> meta)
     | Error _ -> meta)
  | None ->
    (match Keeper_meta_contract.effective_meta_result ~base_path:config.base_path meta with
     | Ok effective -> effective
     | Error _ -> meta)
;;

(* Validate the workspace on the same handle that we read. A separately
   sampled registry path could describe another store after reinitialization. *)
let tool_store (config : Workspace.config) =
  match Keeper_tool_call_log.store () with
  | None ->
    (match Keeper_tool_call_log.configured_masc_root () with
     | None -> Ok None
     | Some _ -> Error "tool-call store unavailable")
  | Some store ->
    let expected = Dated_jsonl.Store.(dir (at (root_of_base_path ~base_path:config.base_path) Root.Tool_calls)) in
    let actual = Dated_jsonl.base_dir store in
    if String.equal actual expected
       || String.equal (Fs_compat.realpath_lenient actual) (Fs_compat.realpath_lenient expected)
    then Ok (Some store)
    else Error "tool-call store belongs to a different workspace"
;;

let latest_calls config keeper_names =
  match tool_store config with
  | Error _ as error -> error
  | Ok None -> Ok (fun ~keeper_name:_ -> None)
  | Ok (Some store) ->
    Keeper_tool_call_index.latest_by_keeper ~store ~keeper_names ~project:timeline_call
;;

let call_for_keeper calls ~keeper_name =
  match calls with
  | Error _ as error -> error
  | Ok lookup ->
    match lookup ~keeper_name with
    | None -> Ok None
    | Some value -> Result.map Option.some value
;;

let recent_calls config ~keeper_name =
  let rows =
    match tool_store config with
    | Error _ as error -> error
    | Ok None -> Ok []
    | Ok (Some store) -> Keeper_tool_call_index.recent_rows ~store ~keeper_name ~n:6 ()
  in
  match rows with
  | Error detail -> { events = []; latest = None; unavailable = Some detail }
  | Ok rows ->
    (* Keep valid observations. Never substitute an older row for a
       malformed latest one. Filter the one exposed payload just once. *)
    let events, latest, unavailable =
      List.fold_left (fun (events, _, error) row ->
        match timeline_call row with
        | Ok call -> call :: events, Some row, error
        | Error detail -> events, None, Some detail) ([], None, None) rows
    in
    { events = List.rev events; latest = Option.map tool_call_for_status latest; unavailable }
;;

let summary_observation_inner ~read_runtime ~read_pending ~read_approval_audit ~read_call
    ~(config : Workspace.config) ~(meta : keeper_meta) =
  let latest_tool_call, recent_tool_calls_unavailable, calls =
    match read_call ~keeper_name:meta.name with
    | Ok call -> call, `Null, Dashboard_projection_read.Complete
    | Error detail -> None, `String detail, Dashboard_projection_read.Partial detail
  in
  let raw, _ =
    collect_raw_observations ~read_runtime ~read_pending ~read_approval_audit ~config ~meta
  in
  let pending = match raw.pending_approval_projection.error with
    | None -> Dashboard_projection_read.Complete
    | Some error -> Partial (Keeper_approval_queue_result.storage_error_to_string error) in
  let turn =
    match raw.turn.issue with
    | None -> Dashboard_projection_read.Complete
    | Some issue -> Partial (Turn.issue_to_wire issue)
  in
  let completeness =
    Dashboard_projection_read.combine_completeness turn
      (Dashboard_projection_read.combine_completeness calls pending)
  in
  let completeness =
    if Keeper_status_bridge.trace_changed raw.reading then
      Dashboard_projection_read.combine_completeness
        (Partial Keeper_status_bridge.trace_changed_reason) completeness
    else completeness
  in
  { Dashboard_projection_read.json =
      (summary_json_of_raw ~latest_tool_call ~recent_tool_calls_unavailable ~meta raw
       |> Keeper_status_bridge.with_read_diagnostics raw.reading)
  ; next_deadline_unix = None
  ; completeness }
;;

let read_approval_audit (config : Workspace.config) ~n keeper_name =
  Keeper_approval.Audit.read_recent ~base_path:config.base_path ~keeper_name ~n ()
;;

type summary_source = {
  read_summary : unit -> Dashboard_projection_read.observation;
  read_runtime : unit -> Keeper_status_bridge.runtime_reading;
  observed_identity : unit -> string;
}

let make_source ~read_pending ~read_approval_audit ~read_call ~profile_snapshot ~config ~meta =
  let effective = Eio.Lazy.from_fun ~cancel:`Restart (fun () ->
    effective_meta_for_trust ~profile_snapshot ~config meta)
  in
  let runtime = Eio.Lazy.from_fun ~cancel:`Restart (fun () ->
    Keeper_status_bridge.observe_runtime config (Eio.Lazy.force effective))
  in
  let read_runtime () = Eio.Lazy.force runtime in
  let observed_identity () = identity ~config ~meta (read_runtime ()) in
  let read_summary () =
    let meta = Eio.Lazy.force effective in
    summary_observation_inner ~read_runtime ~read_pending ~read_approval_audit ~read_call ~config ~meta
  in
  {read_summary; read_runtime; observed_identity}
;;

let summary_source ~(config : Workspace.config) ~meta =
  let read_pending = pending_approval_projection_with_reader ~base_path:config.base_path
      ~read_pending:Keeper_approval_queue.list_pending_dashboard_json_for_workspace in
  let read_call ~keeper_name =
    call_for_keeper (latest_calls config [keeper_name]) ~keeper_name
  in
  make_source ~read_pending ~read_call ~read_approval_audit:(read_approval_audit config ~n:1)
    ~profile_snapshot:None ~config ~meta
;;

let summary_observation ~config ~meta = (summary_source ~config ~meta).read_summary ()

let fleet_sources ~keeper_names ~read_policy ~profile_snapshot ~(config : Workspace.config) =
  let calls = Eio.Lazy.from_fun ~cancel:`Restart (fun () -> latest_calls config keeper_names) in
  let read_call ~keeper_name =
    call_for_keeper (Eio.Lazy.force calls) ~keeper_name
  in
  let read_pending = fleet_pending_reader ~base_path:config.base_path in
  let read_audit = match read_policy with
    | Dashboard_projection_read.Current ->
      let audit = Eio.Lazy.from_fun ~cancel:`Restart (fun () ->
        Keeper_approval.Audit.latest_rows_by_keeper ~base_path:config.base_path) in
      (fun name -> (Eio.Lazy.force audit) name)
    | Reuse -> read_approval_audit config ~n:1
  in
  let attention ~keeper_name =
    approval_queue_attention_of_projection ~base_path:config.base_path (read_pending ~keeper_name)
  in
  make_source ~read_pending ~read_call ~read_approval_audit:read_audit
    ~profile_snapshot:(Some profile_snapshot) ~config, attention
;;

let fleet_readers ~keeper_names ~read_policy ~profile_snapshot ~config =
  let sources, approvals = fleet_sources ~keeper_names ~read_policy ~profile_snapshot ~config in
  (fun ~meta -> (sources ~meta).read_summary ()), approvals
;;

let summary_json ~config ~meta = (summary_observation ~config ~meta).json
;;

let timeline_limit = 12

let causal_timeline_json ~observed_at_unix ~tool_calls
    ~recent_approval_audit_rows ~recent_transition_rows ~meta
    ~turn ~runtime_blocker ~next_human_action
    ~pending_approval_projection =
  let approval_events =
    List.filter_map approval_event_timeline_event recent_approval_audit_rows
  in
  let transition_events =
    List.filter_map transition_timeline_event recent_transition_rows
  in
  let blocker_events =
    runtime_blocker_timeline_event ~observed_at_unix ~meta ~next_human_action
      runtime_blocker
    |> Option.to_list
  in
  let live_pending_events =
    match pending_approval_projection.entries with
    | Some entries ->
        (* The queue already put newest observations first. Later ones
           cannot enter the displayed prefix, even when timestamps tie. *)
        entries |> List.to_seq |> Seq.filter_map live_pending_approval_timeline_event
        |> Seq.take timeline_limit |> List.of_seq
    | None -> []
  in
  let approval_queue_state_events =
    List.filter_map Fun.id
      [
        approval_queue_unavailable_timeline_event ~observed_at_unix
          pending_approval_projection;
      ]
  in
  (* Each source contributes once. The newest call and newest approval
     are already in these reads. Different rows may share all display
     fields, so the presentation is never an event identifier. *)
  approval_events @ transition_events
  @ blocker_events @ live_pending_events @ approval_queue_state_events
  |> sort_timeline_events ~completed_turn:(turn_events turn) ~tool_calls
  |> take timeline_limit
  |> fun items -> `List items

let collect_raw_snapshot_with_pending_reader
    ~(read_pending :
       base_path:string ->
       (Yojson.Safe.t list, Keeper_approval_queue_result.storage_error) result)
    ~(config : Workspace.config) ~(meta : keeper_meta) =
  let runtime_contract =
    Keeper_runtime_contract.runtime_observability_contract_json meta
  in
  let calls = recent_calls config ~keeper_name:meta.name in
  let recent_transition_rows =
    match
      Keeper_transition_audit.recent_transitions_json
        ~keeper_name:meta.name ~limit:6
    with
    | `List items -> items
    | _ -> []
  in
  let observations, recent_approval_audit_rows =
    collect_raw_observations
      ~read_runtime:(fun () -> Keeper_status_bridge.observe_runtime config meta)
      ~read_pending:(pending_approval_projection_with_reader ~read_pending ~base_path:config.base_path)
      ~read_approval_audit:(read_approval_audit config ~n:8) ~config ~meta
  in
  { observations
  ; runtime_contract
  ; calls
  ; recent_approval_audit_rows
  ; recent_transition_rows
  }
;;

let snapshot_json_of_raw ~(meta : keeper_meta) (raw : raw_snapshot) =
  let observations = raw.observations in
  let trust_model, fields = project_turn ~meta observations in
  let runtime_phase =
    match observations.reading.registry_entry with
    | Some entry -> `String (Keeper_state_machine.phase_to_string entry.phase)
    | None -> `Null
  in
  let latest_tool_call = raw.calls.latest in
  let recent_tool_calls_unavailable = Json_util.string_opt_to_json raw.calls.unavailable in
  let causal_timeline =
    causal_timeline_json
      ~observed_at_unix:observations.observed_at_unix
      ~tool_calls:raw.calls.events
      ~recent_approval_audit_rows:raw.recent_approval_audit_rows
      ~recent_transition_rows:raw.recent_transition_rows ~meta
      ~turn:observations.turn
      ~runtime_blocker:observations.reading.blocker
      ~next_human_action:trust_model.next_human_action
      ~pending_approval_projection:observations.pending_approval_projection
  in
  let latest_causal_event =
    latest_causal_event_of
      ~blocker_event:
        (runtime_blocker_timeline_event
           ~observed_at_unix:observations.observed_at_unix ~meta
           ~next_human_action:trust_model.next_human_action
           observations.reading.blocker)
      causal_timeline
  in
  `Assoc
    ([ ("trace_id", `String (Keeper_id.Trace_id.to_string meta.runtime.trace_id))
     ; ( "turn_id"
       , match
           latest_turn_id ~trace_id:(Keeper_id.Trace_id.to_string meta.runtime.trace_id)
             ~reference:observations.reading.actions.reference
             ~turn:observations.turn ~latest_tool_call
         with
         | Some turn_id -> `Int turn_id
         | None -> `Null )
     ; ("phase", runtime_phase)
     ; ( "current_task_id"
       , Json_util.string_opt_to_json
           (Keeper_runtime_contract.current_task_id_opt meta) )
     ; ("active_model", Json_util.string_opt_to_json observations.turn.selected_model)
     ; ("runtime_contract", raw.runtime_contract)
     ; ( "runtime_blockers"
       , `Assoc
           (Keeper_status_bridge.runtime_blocker_fields_json_of_surface
              (blocker_surface observations.reading.blocker)) )
     ; ("recent_tool_calls_unavailable", recent_tool_calls_unavailable)
     ]
     @ fields
     @ [ ( "pending_approval_count"
         , match observations.pending_approval_projection.count with
           | Some count -> `Int count
           | None -> `Null )
       ; ( "pending_approvals"
         , match observations.pending_approval_projection.entries with
           | Some entries -> `List entries
           | None -> `Null )
       ; ( "latest_decision"
         , Option.value ~default:`Null observations.latest_decision )
       ; ( "latest_tool_call"
         , Option.value ~default:`Null latest_tool_call )
       ; ( "latest_receipt"
         , Option.fold ~none:`Null ~some:(fun row -> row.Keeper_execution_receipt.json) observations.reading.receipt.row )
       ; ("latest_causal_event", latest_causal_event)
       ; ("causal_timeline", causal_timeline)
       ; ( "last_event_bus_correlation"
         , match observations.reading.registry_entry with
           | Some entry ->
               Json_util.string_opt_to_json entry.last_event_bus_correlation
           | None -> `Null )
       ])
;;

type status_observation =
  { reading : Keeper_status_bridge.runtime_reading
  ; attention_fields : (string * Yojson.Safe.t) list
  ; runtime : Yojson.Safe.t
  ; trust : Yojson.Safe.t
  }

let snapshot_meta ~config meta =
  effective_meta_for_trust ~profile_snapshot:None ~config meta
;;

let collect_snapshot ~read_pending ~(config : Workspace.config) ~(meta : keeper_meta) =
  let raw = collect_raw_snapshot_with_pending_reader ~read_pending ~config ~meta in
  let trust =
    snapshot_json_of_raw ~meta raw
    |> Keeper_status_bridge.with_read_diagnostics raw.observations.reading
  in
  raw, trust
;;

let observe_status ~config ~meta =
  let meta = snapshot_meta ~config meta in
  let raw, trust =
    collect_snapshot ~config ~meta
      ~read_pending:Keeper_approval_queue.list_pending_dashboard_json_for_workspace
  in
  let { reading; approvals; attention; _ } = raw.observations in
  let attention_fields =
    Keeper_status_bridge.attention_fields_json_of meta approvals attention
    |> fun fields -> Keeper_status_bridge.attention_fields_with_runtime_trust fields trust
  in
  let runtime = Keeper_status_bridge.runtime_surface_of_reading config meta reading ~attention_fields in
  { reading; attention_fields; runtime; trust }
;;

let read_snapshot ~read_pending ~(config : Workspace.config) ~(meta : keeper_meta) =
  let raw, trust = collect_snapshot ~read_pending ~config ~meta in
  let complete =
    not (Keeper_status_bridge.trace_changed raw.observations.reading)
    && Option.is_none raw.calls.unavailable
    && Option.is_none raw.observations.turn.issue
    && Option.is_none raw.observations.pending_approval_projection.error
  in
  trust, (if complete then Some raw.observations.reading else None)
;;

let snapshot_json ~(config : Workspace.config) ~(meta : keeper_meta) =
  let approval_revision =
    Keeper_approval_queue.store_revision_for_workspace ~base_path:config.base_path
  in
  let meta = snapshot_meta ~config meta in
  let key = config.base_path, meta.name in
  let now = Time_compat.now () in
  match Snapshot_cache.get ~now key ~approval_revision with
  | Some entry when String.equal entry.identity (cache_identity ~config ~meta) -> entry.value
  | Some _ | None ->
    let value, reading =
      read_snapshot ~config ~meta
        ~read_pending:Keeper_approval_queue.list_pending_dashboard_json_for_workspace
    in
    Option.iter (fun reading ->
      Snapshot_cache.set ~now key ~identity:(identity ~config ~meta reading)
        ~approval_revision value) reading;
    value
;;

module For_testing = struct
  let snapshot_json_inner_with_pending_reader ~read_pending ~config ~meta =
    let meta = snapshot_meta ~config meta in
    fst (read_snapshot ~read_pending ~config ~meta)
  ;;
end
