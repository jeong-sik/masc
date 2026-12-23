(** Server_dashboard_http_composite — Composite fleet snapshot,
    runtime attention, and recommended-actions JSON builders.

    Extracted from server_dashboard_http.ml during godfile decomposition.
    Depends on Server_dashboard_http_json_utils, Server_dashboard_compact_receipt_json,
    Server_dashboard_fleet_readiness, and various Keeper modules. *)


let json_member = Server_dashboard_http_json_utils.json_member
let json_string key json = Json_util.get_string json key
let json_float key json = Json_util.get_float json key

let compact_receipt_error_json = Server_dashboard_compact_receipt_json.compact_receipt_error_json
let compact_receipt_runtime_json = Server_dashboard_compact_receipt_json.compact_receipt_runtime_json

module Receipt = Keeper_execution_receipt
module Observer = Keeper_composite_observer
module Advice = Keeper_state_machine_laws.Advice

let composite_config_drift_json ~config ~keeper_name =
  match Keeper_meta_store.read_meta config keeper_name with
  | Ok (Some meta) ->
    let sources = Keeper_status_bridge.source_provenance config meta in
    let override_fields =
      List.map Keeper_status_bridge_override.field_name sources.overrides
    in
    `Assoc
      [ "present", `Bool true
      ; "status", `String "ok"
      ; "runtime_override", `Bool false
      ; "override_fields", Json_util.json_string_list override_fields
      ; "default_runtime_id", `Null
      ; "live_runtime_id", `Null
      ; "active_config_root", `String (Keeper_status_bridge.active_config_root sources)
      ]
  | Ok None ->
    `Assoc
      [ "present", `Bool false
      ; "status", `String "keeper_missing"
      ; "runtime_override", `Bool false
      ; "override_fields", `List []
      ; "default_runtime_id", `Null
      ; "live_runtime_id", `Null
      ; "active_config_root", `Null
      ]
  | Error message ->
    `Assoc
      [ "present", `Bool false
      ; "status", `String "read_error"
      ; "error", `String message
      ; "runtime_override", `Bool false
      ; "override_fields", `List []
      ; "default_runtime_id", `Null
      ; "live_runtime_id", `Null
      ; "active_config_root", `Null
      ]
;;

type execution =
  { observation : Receipt.latest_observation
  ; fields : (string * Yojson.Safe.t) list
  }

let terminal_code = Keeper_row_facts.unique_string "terminal_reason_code"

let observe_execution ~(config : Workspace.config) ~keeper_name =
  let config_drift = composite_config_drift_json ~config ~keeper_name in
  let observation = Receipt.observe_latest config keeper_name in
  let fields = match observation.row with
  | None ->
      [ "latest_receipt_present", `Bool false
      ; "runtime_lane_observation", `Null
      ; "recorded_at", `Null
      ; "outcome", `Null
      ; "terminal_reason_code", `Null
      ; "operator_disposition", `Null
      ; "operator_disposition_reason", `Null
      ; "model_used", `Null
      ; "stop_reason", `Null
      ; "completion_contract_result", `Null
      ; "duration_ms", `Null
      ; "error", `Null
      ; "runtime", `Null
      ; "config_drift", config_drift
      ]
  | Some row ->
    let receipt = row.json in
    let disposition = Lazy.force row.decision in
    let action_radius = json_member "action_radius" receipt in
    let kind, reason = match disposition with
      | Some (kind, reason) ->
        `String (Receipt.operator_disposition_kind_to_string kind),
        `String (Receipt.operator_disposition_reason_to_string reason)
      | None -> `Null, `Null
    in
      [ "latest_receipt_present", `Bool true
      ; ( "runtime_lane_observation"
        , Lazy.force row.lane
          |> Keeper_execution_receipt.runtime_lane_observation_to_yojson )
      ; "recorded_at", Json_util.string_opt_to_json (Keeper_row_facts.unique_string "recorded_at" receipt)
      ; "outcome", Json_util.string_opt_to_json (Keeper_row_facts.unique_string "outcome" receipt)
      ; ( "terminal_reason_code"
        , Json_util.string_opt_to_json (terminal_code receipt) )
      ; "operator_disposition", kind
      ; "operator_disposition_reason", reason
      ; "model_used", `Null
      ; "stop_reason", Json_util.string_opt_to_json (json_string "stop_reason" receipt)
      ; ( "completion_contract_result"
        , Json_util.string_opt_to_json (json_string "completion_contract_result" receipt) )
      ; ( "duration_ms"
        , Json_util.float_opt_to_json (json_float "duration_ms" action_radius) )
      ; "error", compact_receipt_error_json receipt
      ; "runtime", compact_receipt_runtime_json receipt
      ; "config_drift", config_drift
      ]
  in
  { observation; fields }
;;

let execution_json execution = `Assoc execution.fields

let composite_execution_receipt_json ~config ~keeper_name =
  `Assoc (observe_execution ~config ~keeper_name).fields
;;

let keeper_activation_readiness_json = Server_dashboard_fleet_readiness.keeper_activation_readiness_json

let requires_attention disposition receipt =
  match disposition with
  | Some (_, reason) ->
    reason = Receipt.Reason_input_required
    || Keeper_status_bridge_blocker.receipt_waits_on_person disposition
  | None ->
    (* An older row may have no operator pair. Its error can still warrant
       inspection, but it cannot name a specific intervention. *)
    Option.exists (fun code ->
      Keeper_turn_disposition.requires_attention (Keeper_turn_disposition.of_wire code))
      (terminal_code receipt)
    || Option.is_some (Json_util.get_string_nonempty (json_member "error" receipt) "kind")
;;

let composite_execution_blocked receipt =
  requires_attention (Receipt.receipt_operator_disposition receipt) receipt
;;

(* The closed set of [runtime_attention.state] wire values.
   [composite_runtime_attention] judges a keeper in the registry and yields one
   of the first five. [Server_dashboard_http_keeper_api.offline_keeper_composite_json]
   answers for a keeper that has meta on disk but no registry entry and yields
   [Attention_paused] or [Attention_offline]. *)
type runtime_attention_state =
  | Attention_blocked
  | Attention_stop_requested
  | Attention_idle_stale
  | Attention_stale
  | Attention_ok
  | Attention_paused
  | Attention_offline

let runtime_attention_state_to_wire = function
  | Attention_blocked -> "blocked"
  | Attention_stop_requested -> "stop_requested"
  | Attention_idle_stale -> "idle_stale"
  | Attention_stale -> "stale"
  | Attention_ok -> "ok"
  | Attention_paused -> "paused"
  | Attention_offline -> "offline"
;;

type response = Keeper_state_machine_laws.Advice.response =
  | Inspect_effect
  | Inspect_setup
  | Inspect_operator_action
  | Inspect_stop
  | Inspect_idle
  | Inspect_stall
  | Inspect_mismatch
  | No_response

let classify_blocker (disposition : Receipt.operator_disposition option) : Advice.blocker =
  match Option.bind disposition Keeper_status_bridge.operator_blocker with
  | Some { blocker_class = Blocked_by_effect_review; _ } -> Effect
  | Some { blocker_class = Blocked_by_turn_configuration_error; _ } -> Setup
  | Some { blocker_class =
      (Blocked_by_turn_failures | Blocked_by_heartbeat_failures | Blocked_by_runtime_exhaustion
      | Blocked_by_provider_runtime_error
      | Blocked_by_unresolved_fiber | Blocked_by_exception | Blocked_by_operator_interrupt
      | Blocked_by_sandbox_lane); _ }
  | None -> Operator
;;

type blocker_source =
  | Registry_failure
  | Execution_receipt
  | Turn_decision
  | Turn_evidence of Keeper_status_bridge.turn_problem
  | Runtime_fault of Keeper_status_bridge.runtime_blocker_class

type pending_window = {
  idle_since : float;
  stale_after_s : float;
}

type composite_runtime_attention =
  { cra_is_live : bool
  ; cra_fiber_stop_requested : bool
  ; cra_pending_window : pending_window option
  ; cra_blocker_source : blocker_source option
  ; cra_execution_current : bool
  ; cra_stale_execution_receipt : bool
  ; cra_live_turn_started_at : float option
  ; cra_live_turn_last_progress_at : float option
  ; cra_needs_attention : bool
  ; cra_reason : string option
  ; cra_state : runtime_attention_state
  ; cra_response : response
  }

(* Bound the quiet interval by the life of this registration, this
   source and the latest observed turn progress. A skip is not progress.
   Invalid or future clocks cannot establish that work is overdue. *)
let pending_window ~(snapshot : Observer.snapshot) ~registered_at ~head ~receipt =
  let timestamp at =
    if at > 0. && at <= snapshot.ts && Float.is_finite at then Some at else None
  in
  let ( let* ) = Option.bind in
  let* first = Option.bind head timestamp in
  let* registered = timestamp registered_at in
  let start = Float.max first registered in
  let* last = if snapshot.last_turn_ts = 0. then Some start else timestamp snapshot.last_turn_ts in
  let* ended =
    match snapshot.last_outcome with
    | None -> Some start
    | Some outcome -> timestamp outcome.ended_at
  in
  let* recorded =
    match receipt with
    | None -> Some start
    | Some receipt -> Option.bind (Receipt.recorded_at receipt) timestamp
  in
  let stale_after_s = Env_config_runtime.Dashboard.keeper_action_stale_sec () in
  if Float.is_finite snapshot.ts && Float.is_finite stale_after_s && stale_after_s >= 0.
  then Some { idle_since = Float.max start (Float.max last (Float.max ended recorded)); stale_after_s }
  else None
;;

let observed_work ~(snapshot : Observer.snapshot) ~registered_at ~receipt =
  match snapshot.run_state with
  | In_turn _ -> Advice.In_progress, None
  | Suspended _ -> Advice.Not_running, None
  | Waiting { rs_queue_depth = 0; _ } -> Advice.Waiting_empty, None
  | Waiting { rs_head_arrived_at; _ } ->
    let window = pending_window ~snapshot ~registered_at ~head:rs_head_arrived_at ~receipt in
    let overdue = Option.exists
        (fun w -> w.stale_after_s = 0. ||
           (snapshot.ts > w.idle_since && snapshot.ts >= w.idle_since +. w.stale_after_s))
        window
    in
    Advice.Waiting_queued overdue, window
;;

let blocking_fault ~meta (reading : Keeper_status_bridge.runtime_reading) =
  match Keeper_status_bridge.runtime_attention ~meta reading with
  | _, Some problem -> Some (Turn_evidence problem)
  | (Attention_clear | Attention_retrying), None -> None
  | Attention_blocked _, None ->
    Option.map (fun fault -> Runtime_fault fault.Keeper_status_bridge.blocker_class) reading.fault
;;

let composite_runtime_attention ~config ~(entry : Keeper_registry.registry_entry)
      ~(snapshot : Observer.snapshot) ~execution =
  let is_live = snapshot.is_live in
  let fiber_stop_requested = snapshot.fiber_stop_flag in
  let reading =
    Keeper_status_bridge.read_runtime ~receipt:execution.observation
      config entry.meta ~registry_entry:(Some entry)
  in
  let actions = reading.actions in
  let execution_current = actions.receipt_current in
  let stale_execution_receipt = Option.is_some execution.observation.row && not execution_current in
  let current_receipt =
    if execution_current then Option.map (fun row -> row.Receipt.json) execution.observation.row
    else None
  in
  let disposition = actions.effective in
  let blocker_source =
    match actions.report with
    | Active_report _ -> Some Registry_failure
    | Decision_review -> Some Turn_decision
    | Superseded_by_receipt | Unreported ->
      if Option.exists (requires_attention disposition) current_receipt
      then Some Execution_receipt
      else blocking_fault ~meta:entry.meta reading
  in
  let work, window = observed_work ~snapshot ~registered_at:entry.started_at ~receipt:current_receipt in
  let phase = if snapshot.invariants.phase_derivation_agreement then Some snapshot.phase else None in
  let stopping = fiber_stop_requested || snapshot.conditions.stop_requested in
  let response =
    Advice.recommend phase work stopping snapshot.conditions.operator_paused
      (Option.map (fun _ -> classify_blocker disposition) blocker_source)
  in
  let state, reason =
    match response with
    | Inspect_effect | Inspect_setup | Inspect_operator_action ->
      let reason = match blocker_source, disposition with
        | Some (Turn_evidence problem), _ -> problem.detail
        | Some (Runtime_fault fault), _ ->
          Keeper_status_bridge.runtime_blocker_class_to_string fault
        | (Some (Registry_failure | Execution_receipt | Turn_decision) | None), Some (_, reason) ->
          Receipt.operator_disposition_reason_to_string reason
        | (Some (Registry_failure | Execution_receipt | Turn_decision) | None), None ->
          Option.bind current_receipt terminal_code
          |> Option.value ~default:"runtime_blocked"
      in
      Attention_blocked, Some reason
    | Inspect_stop ->
      Attention_stop_requested, Some (if fiber_stop_requested then "fiber_stop_requested" else "stop_requested")
    | Inspect_idle -> Attention_idle_stale, Some "idle_composite"
    | Inspect_stall -> Attention_stale, Some "crashed"
    | Inspect_mismatch -> Attention_stale, Some "phase_mismatch"
    | No_response -> Attention_ok, None
  in
  { cra_is_live = is_live
  ; cra_fiber_stop_requested = fiber_stop_requested
  ; cra_pending_window = window
  ; cra_blocker_source = blocker_source
  ; cra_execution_current = execution_current
  ; cra_stale_execution_receipt = stale_execution_receipt
  ; cra_live_turn_started_at = Option.map (fun (t : Observer.live_turn) -> t.started_at) snapshot.live_turn
  ; cra_live_turn_last_progress_at = Option.map (fun (t : Observer.live_turn) -> t.last_progress_at) snapshot.live_turn
  ; cra_needs_attention = response <> No_response
  ; cra_reason = reason
  ; cra_state = state
  ; cra_response = response
  }
;;

let composite_runtime_attention_json attention ~snapshot =
  `Assoc
    [ "state", `String (runtime_attention_state_to_wire attention.cra_state)
    ; "needs_attention", `Bool attention.cra_needs_attention
    ; "blocked", `Bool (Option.is_some attention.cra_blocker_source)
    ; "fiber_stop_requested", `Bool attention.cra_fiber_stop_requested
    ; "reason", Json_util.string_opt_to_json attention.cra_reason
    ; ( "next_human_action"
      , match attention.cra_response with
        | Inspect_effect -> `String Keeper_turn_disposition.effect_review_action
        | Inspect_setup | Inspect_operator_action | Inspect_stop | Inspect_idle
        | Inspect_stall | Inspect_mismatch | No_response -> `Null )
    ; "raw_phase", Json_util.string_opt_to_json (json_string "phase" snapshot)
    ; "is_live", `Bool attention.cra_is_live
    ; "execution_current", `Bool attention.cra_execution_current
    ; "stale_execution_receipt", `Bool attention.cra_stale_execution_receipt
    ; "pending_idle_since",
      Json_util.float_opt_to_json (Option.map (fun window -> window.idle_since) attention.cra_pending_window)
    ; "stale_after_s",
      Json_util.float_opt_to_json (Option.map (fun window -> window.stale_after_s) attention.cra_pending_window)
    ; "live_turn_started_at",
      Json_util.float_opt_to_json attention.cra_live_turn_started_at
    ; "live_turn_last_progress_at",
      Json_util.float_opt_to_json attention.cra_live_turn_last_progress_at
    ; ( "source"
      , `String
          (match attention.cra_blocker_source with
           | Some Registry_failure -> "registry_failure"
           | Some Execution_receipt -> "execution_receipt"
           | Some Turn_decision -> "turn_decision"
           | Some (Turn_evidence problem) -> Keeper_attention_reason.to_wire problem.reason
           | Some (Runtime_fault _) -> "runtime_blocker"
           | None when attention.cra_fiber_stop_requested -> "registry_fiber_stop"
           | None when attention.cra_stale_execution_receipt && attention.cra_is_live -> "live_turn"
           | None -> "composite_snapshot") )
    ]
;;
