(** Compact runtime-trust JSON + degraded snapshot row helpers,
    extracted from operator_control_snapshot.ml. *)

module Trust = Keeper_runtime_trust_snapshot

let project_compact_runtime_trust runtime_trust =
  let member key =
    match Json_util.assoc_member_opt key runtime_trust with
    | Some v -> v
    | None -> `Null
  in
  `Assoc
    [ "disposition", member "disposition"
    ; "disposition_reason", member "disposition_reason"
    ; "operator_disposition", member "operator_disposition"
    ; "operator_disposition_reason", member "operator_disposition_reason"
    ; "needs_attention", member "needs_attention"
    ; "attention_reason", member "attention_reason"
    ; "next_human_action", member "next_human_action"
    ; "execution", member "execution"
    ; "latest_terminal_reason", member "latest_terminal_reason"
    ; "latest_next_action", member "latest_next_action"
    ; "latest_causal_event", member "latest_causal_event"
    ; "recent_tool_calls_unavailable", member "recent_tool_calls_unavailable"
    ; "approval_audit_unavailable", member "approval_audit_unavailable"
    ; "turn_issue", member "turn_issue"
    ]
;;

let compact_observation (observation : Dashboard_projection_read.observation) =
  {observation with json = project_compact_runtime_trust observation.json}
;;

let unavailable detail =
  { Dashboard_projection_read.json = `Null; completeness = Partial detail }
;;

let read_row ~words ~source ~config ~meta =
  let sample () =
    let capture : Trust.summary_source = source ~meta in
    let observation = compact_observation (capture.read_summary ~words) in
    observation, capture.read_runtime ()
  in
  let settled reading =
    Keeper_status_bridge.trace_changed reading
    || Keeper_status_bridge.registration_matches config meta reading
  in
  let ((_, reading) as first) = sample () in
  if settled reading then first
  else
    (* A forced lazy value belongs to the previous lane. Give the new
       registration its own capture and never publish a mixed row. *)
    let ((_, reading) as second) = sample () in
    if settled reading then second
    else unavailable Keeper_status_bridge.trace_changed_reason, reading
;;

let failure_class_of_exn exn =
  match System_error_class.classify_exn exn with
  | (System_error_class.Fd_exhaustion
    | System_error_class.Disk_exhaustion
    | System_error_class.Permission_denied
    | System_error_class.Connection_refused
    | System_error_class.Timeout) as cls ->
    System_error_class.to_short_tag cls
  | System_error_class.Other _ ->
    Printexc.exn_slot_name exn
;;

let observe_row ~words ~source ~config ~meta =
  try read_row ~words ~source ~config ~meta with
  | Eio.Cancel.Cancelled _ as exn -> raise exn
  | exn ->
    let detail = Printexc.to_string exn in
    Log.Dashboard.warn
      "operator snapshot trust compact failed for keeper %s: %s"
      meta.Keeper_meta_contract.name
      (failure_class_of_exn exn);
    let visible_detail =
      if words then detail else "the Keeper's runtime trust could not be read"
    in
    unavailable visible_detail, Keeper_status_bridge.observe_runtime config meta
;;

let keeper_runtime_trust_observation ~words ~config ~meta =
  fst (observe_row ~words ~source:(Trust.summary_source ~config) ~config ~meta)
;;

let fleet_rows ~keeper_names ~profile_snapshot ~config =
  let source, attention = Trust.fleet_sources ~keeper_names ~profile_snapshot ~config in
  (fun ~words ~meta -> observe_row ~words ~source ~config ~meta), attention
;;
