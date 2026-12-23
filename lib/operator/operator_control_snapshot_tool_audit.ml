(** Current metrics-ledger tool audit for operator control snapshots. *)

type read =
  | Read of Keeper_status_metrics.tool_audit_snapshot
  | Unreadable of string

let read config (meta : Keeper_meta_contract.keeper_meta) =
  match
    Keeper_status_metrics.latest_tool_audit_snapshot_from_files config ~keeper_name:meta.name
  with
  | Error error -> Unreadable (Dated_jsonl.read_error_to_string error)
  | Ok latest ->
    Read (Option.value latest ~default:Keeper_status_metrics.empty_tool_audit_snapshot)
;;

let json_of_string_opt = function
  | Some value -> `String value
  | None -> `Null
;;

let json_of_int_opt = function
  | Some value -> `Int value
  | None -> `Null
;;

let row_fields read =
  let latest, state, read_error =
    match read with
    | Read latest -> latest, Keeper_status_metrics.Tool_audit_read, `Null
    | Unreadable detail ->
      ( Keeper_status_metrics.empty_tool_audit_snapshot
      , Tool_audit_unreadable
      , `String detail )
  in
  [ "latest_tool_call_count", json_of_int_opt latest.latest_tool_call_count
  ; "latest_action_source", json_of_string_opt latest.latest_action_source
  ; "tool_audit_source", json_of_string_opt latest.tool_audit_source
  ; "tool_audit_at", json_of_string_opt latest.tool_audit_at
  ; ( Keeper_status_metrics.tool_audit_read_field
    , `String (Keeper_status_metrics.tool_audit_read_state_to_wire state) )
  ; Keeper_status_metrics.tool_audit_read_error_field, read_error
  ]
;;
