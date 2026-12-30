open Json_decode_fields
open Wire_common
open Result.Syntax

let keeper_purge_path = "/api/v1/dashboard/agents/purge"

type keeper_lifecycle_op =
  | Keeper_boot
  | Keeper_wakeup
  | Keeper_pause
  | Keeper_resume of { operator_operation_id : string }
  | Keeper_shutdown
  | Keeper_reset

let keeper_lifecycle_path ~keeper = function
  | Keeper_boot ->
      Printf.sprintf "/api/v1/keepers/%s/boot" (percent_encode keeper)
  | Keeper_wakeup | Keeper_pause | Keeper_resume _ ->
      Printf.sprintf "/api/v1/keepers/%s/directive" (percent_encode keeper)
  | Keeper_shutdown ->
      Printf.sprintf "/api/v1/keepers/%s/shutdown" (percent_encode keeper)
  | Keeper_reset ->
      Printf.sprintf "/api/v1/keepers/%s/reset" (percent_encode keeper)

let encode_ws_pair (base_path, masc_root) =
  Wire_common.encode_expected_workspace { Wire_common.base_path; masc_root }

let encode_keeper_lifecycle_body ?expected_workspace = function
  | Keeper_boot | Keeper_shutdown | Keeper_reset -> `Assoc []
  | Keeper_wakeup ->
      let ws_field =
        match expected_workspace with
        | Some ws -> [ ("expected_workspace", encode_ws_pair ws) ]
        | None -> []
      in
      `Assoc (("action", `String "wakeup") :: ws_field)
  | Keeper_pause ->
      let ws_field =
        match expected_workspace with
        | Some ws -> [ ("expected_workspace", encode_ws_pair ws) ]
        | None -> []
      in
      `Assoc (("action", `String "pause") :: ws_field)
  | Keeper_resume { operator_operation_id } ->
      let ws_field =
        match expected_workspace with
        | Some ws -> [ ("expected_workspace", encode_ws_pair ws) ]
        | None -> []
      in
      `Assoc
        (("action", `String "resume")
        :: ("operator_operation_id", `String operator_operation_id)
        :: ws_field)

let encode_keeper_purge ~agent_name ~expected_workspace =
  `Assoc
    [
      ("agent_name", `String (String.trim agent_name));
      ("expected_target_kind", `String "keeper");
      ("expected_workspace", encode_ws_pair expected_workspace);
    ]

type purge_kind = Runtime_shutdown | Configuration_removal
type purge_receipt = { operation_id : string; kind : purge_kind }

let decode_keeper_purge ~keeper json =
  let* ok = required_bool_field json "ok" in
  let* accepted = required_bool_field json "accepted" in
  let* target = required_string_field json "target_kind" in
  let* name = required_string_field json "keeper_name" in
  let* operation_id = required_nonblank_string json "operation_id" in
  let* kind =
    if not (has_field json "operation_kind") then Ok Runtime_shutdown
    else
      let* kind = required_string_field json "operation_kind" in
      match kind with
      | "configuration_removal" -> Ok Configuration_removal
      | _ -> Error "Unknown Keeper deletion kind"
  in
  if ok && accepted && String.equal target "keeper" && String.equal name (String.trim keeper)
     && not (has_field json "error" || has_field json "error_code")
     && member "operation_id" json = `String operation_id
  then Ok { operation_id; kind }
  else Error "Keeper deletion was not confirmed for this request"

type keeper_lifecycle_reply = {
  ok : bool;
  action : string option;
  name : string option;
  already_live : bool;
  already_absent : bool;
  committed : bool;
  error : string option;
}

let decode_keeper_lifecycle_reply json =
  let* _, body = unwrap_v2_or_raw json in
  let* ok = required_bool_field body "ok" in
  let* action = optional_nonblank_string body "action" in
  let* name = optional_nonblank_string body "name" in
  let* already_live = decode_bool_field_or body "already_live" ~default:false in
  let* already_absent =
    decode_bool_field_or body "already_absent" ~default:false
  in
  let* committed = decode_bool_field_or body "committed" ~default:false in
  let* error =
    match optional_nonblank_string body "error" with
    | Error _ as err -> err
    | Ok (Some _ as msg) -> Ok msg
    | Ok None -> optional_nonblank_string body "message"
  in
  Ok { ok; action; name; already_live; already_absent; committed; error }
