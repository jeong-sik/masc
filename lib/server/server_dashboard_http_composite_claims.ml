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
  { receipt : Yojson.Safe.t option
  ; disposition : Receipt.operator_disposition option
  ; fields : (string * Yojson.Safe.t) list
  }

let observe_execution ~(config : Workspace.config) ~keeper_name =
  let config_drift = composite_config_drift_json ~config ~keeper_name in
  let receipt = Receipt.latest_json config keeper_name in
  let disposition = Option.bind receipt Receipt.receipt_operator_disposition in
  let fields = match receipt with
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
  | Some receipt ->
    let action_radius = json_member "action_radius" receipt in
    let kind, reason = match disposition with
      | Some (kind, reason) ->
        `String (Receipt.operator_disposition_kind_to_string kind),
        `String (Receipt.operator_disposition_reason_to_string reason)
      | None -> `Null, `Null
    in
      [ "latest_receipt_present", `Bool true
      ; ( "runtime_lane_observation"
        , Keeper_execution_receipt.runtime_lane_observation_of_receipt_json receipt
          |> Keeper_execution_receipt.runtime_lane_observation_to_yojson )
      ; "recorded_at", Json_util.string_opt_to_json (json_string "recorded_at" receipt)
      ; "outcome", Json_util.string_opt_to_json (json_string "outcome" receipt)
      ; ( "terminal_reason_code"
        , Json_util.string_opt_to_json (json_string "terminal_reason_code" receipt) )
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
  { receipt; disposition; fields }
;;

let execution_json execution = `Assoc execution.fields

let composite_execution_receipt_json ~config ~keeper_name =
  `Assoc (observe_execution ~config ~keeper_name).fields
;;

let keeper_activation_readiness_json = Server_dashboard_fleet_readiness.keeper_activation_readiness_json

let requires_attention disposition receipt =
  Option.exists (fun (kind, _) -> Receipt.needs_operator_broadcast kind) disposition
  || Option.exists (fun code ->
       Keeper_turn_disposition.requires_attention (Keeper_turn_disposition.of_wire code))
       (Json_util.get_string_nonempty receipt "terminal_reason_code")
  || Option.is_some (Json_util.get_string_nonempty (json_member "error" receipt) "kind")
;;

let composite_execution_blocked receipt =
  requires_attention (Receipt.receipt_operator_disposition receipt) receipt
;;

let receipt_time receipt =
  match Keeper_row_facts.unique_member "recorded_at" receipt with
  | Some (`String at) -> Masc_domain.parse_iso8601_opt at
  | None | Some (`Assoc _ | `Bool _ | `Float _ | `Int _ | `Intlit _ | `List _ | `Null) -> None
;;

let receipt_is_current ~trace_id (snapshot : Observer.snapshot) receipt =
  (* A delayed append can arrive after another turn has started. The
     Keeper turn number is stable across this reordering. A legacy row
     with no comparable identity can only use the observed times. *)
  let module Row = Keeper_row_facts in
  let compatible = Row.belongs_to_trace ~trace_id receipt in
  let timing () =
    let since ts = Option.exists (fun at -> at >= ts) (receipt_time receipt) in
    match snapshot.live_turn, snapshot.last_outcome with
    | Some live, _ -> since live.started_at
    | None, Some last -> since last.ended_at
    | None, None -> true
  in
  compatible &&
  match Row.turn_number "turn_count" receipt with
  | Some n when Option.is_some (Row.trace_id receipt) ->
    (match snapshot.live_turn, snapshot.last_outcome with
     | Some live, _ -> n = live.turn_id
     | None, Some last -> n >= last.turn_id
     | None, None -> true)
  | Some _ -> timing ()
  | None ->
    (* Only an absent or explicitly null number is unnumbered. A
       repeated key, wrong type or negative number is invalid evidence. *)
    let unnumbered =
      match receipt with
      | `Assoc fields ->
        not (List.mem_assoc "turn_count" fields)
        || Row.unique_member "turn_count" receipt = Some `Null
      | `Bool _ | `Float _ | `Int _ | `Intlit _ | `List _ | `Null | `String _ -> false
    in
    unnumbered && timing ()
;;

let last_activity (snapshot : Observer.snapshot) receipt =
  [ Option.map (fun (turn : Observer.live_turn) -> turn.last_progress_at) snapshot.live_turn
  ; Option.map (fun (turn : Observer.last_outcome) -> turn.ended_at) snapshot.last_outcome
  ; Option.bind receipt receipt_time ]
  |> List.filter_map Fun.id
  |> function
  | [] -> None
  | first :: rest -> Some (List.fold_left Float.max first rest)
;;

let idle (snapshot : Observer.snapshot) =
  snapshot.ktc_turn_phase = Keeper_registry.Packed Turn_idle
  && snapshot.kdp_decision = Keeper_registry.Packed Decision_undecided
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

type response =
  | Inspect_effect
  | Inspect_setup
  | Inspect_operator_action
  | Inspect_stop
  | Inspect_idle
  | Inspect_stall
  | No_response

let response_to_blocker (disposition : Receipt.operator_disposition option) =
  match disposition with
  | Some (Disp_effect_review_required, _) -> Inspect_effect
  | Some (Disp_operator_action_required, reason)
    when reason = Reason_config_invalid || reason = Reason_authorization_refused -> Inspect_setup
  | Some ((Disp_operator_action_required | Disp_unknown | Disp_pass
          | Disp_fail_open_next_runtime | Disp_retry_later | Disp_pass_next_model
          | Disp_user_cancelled | Disp_skipped), _)
  | None -> Inspect_operator_action
;;

type blocker_source = Registry_failure | Execution_receipt

type composite_runtime_attention =
  { cra_is_live : bool
  ; cra_fiber_stop_requested : bool
  ; cra_idle_attention : bool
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

let composite_runtime_attention ~trace_id ~failure ~(snapshot : Observer.snapshot) ~execution =
  let is_live = snapshot.is_live in
  let fiber_stop_requested = snapshot.fiber_stop_flag in
  let current_receipt = match execution.receipt with
    | Some row as receipt when receipt_is_current ~trace_id snapshot row -> receipt
    | Some _ | None -> None
  in
  let execution_current = Option.is_some current_receipt in
  let stale_execution_receipt = Option.is_some execution.receipt && not execution_current in
  let intervention =
    Option.bind failure (fun reason -> snd (Keeper_status_bridge.failure_observation reason))
  in
  let blocker_source, disposition =
    match intervention with
    | Some action -> Some Registry_failure, Some (Receipt.intervention_disposition action)
    | None when Option.exists (requires_attention execution.disposition) current_receipt ->
      Some Execution_receipt, execution.disposition
    | None -> None, None
  in
  let stale_long_enough =
    match last_activity snapshot current_receipt with
    | Some ts -> snapshot.ts -. ts >= 600.0
    | None -> not is_live
  in
  let idle_attention = is_live && idle snapshot && stale_long_enough in
  let state, reason, response =
    if Option.is_some blocker_source then
      let reason = match disposition with
        | Some (_, reason) -> Receipt.operator_disposition_reason_to_string reason
        | None ->
          Option.bind current_receipt (fun row -> Json_util.get_string_nonempty row "terminal_reason_code")
          |> Option.value ~default:"runtime_blocked"
      in
      Attention_blocked, Some reason, response_to_blocker disposition
    else if fiber_stop_requested then
      Attention_stop_requested, Some "fiber_stop_requested", Inspect_stop
    else if idle_attention then Attention_idle_stale, Some "idle_composite", Inspect_idle
    else if not is_live && stale_long_enough then Attention_stale, Some "not_live", Inspect_stall
    else Attention_ok, None, No_response
  in
  { cra_is_live = is_live
  ; cra_fiber_stop_requested = fiber_stop_requested
  ; cra_idle_attention = idle_attention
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
        | Inspect_stall | No_response -> `Null )
    ; "raw_phase", Json_util.string_opt_to_json (json_string "phase" snapshot)
    ; "is_live", `Bool attention.cra_is_live
    ; "execution_current", `Bool attention.cra_execution_current
    ; "stale_execution_receipt", `Bool attention.cra_stale_execution_receipt
    ; "live_turn_started_at",
      Json_util.float_opt_to_json attention.cra_live_turn_started_at
    ; "live_turn_last_progress_at",
      Json_util.float_opt_to_json attention.cra_live_turn_last_progress_at
    ; ( "source"
      , `String
          (match attention.cra_blocker_source with
           | Some Registry_failure -> "registry_failure"
           | Some Execution_receipt -> "execution_receipt"
           | None when attention.cra_fiber_stop_requested -> "registry_fiber_stop"
           | None when attention.cra_stale_execution_receipt && attention.cra_is_live -> "live_turn"
           | None -> "composite_snapshot") )
    ]
;;
