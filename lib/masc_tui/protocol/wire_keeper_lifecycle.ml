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

let equal_keeper_lifecycle_op a b =
  match (a, b) with
  | Keeper_boot, Keeper_boot
  | Keeper_wakeup, Keeper_wakeup
  | Keeper_pause, Keeper_pause
  | Keeper_shutdown, Keeper_shutdown
  | Keeper_reset, Keeper_reset ->
      true
  | ( Keeper_resume { operator_operation_id = x }
    , Keeper_resume { operator_operation_id = y } ) ->
      String.equal x y
  | ( Keeper_boot
    , ( Keeper_wakeup
      | Keeper_pause
      | Keeper_resume _
      | Keeper_shutdown
      | Keeper_reset ) )
  | ( Keeper_wakeup
    , ( Keeper_boot
      | Keeper_pause
      | Keeper_resume _
      | Keeper_shutdown
      | Keeper_reset ) )
  | ( Keeper_pause
    , ( Keeper_boot
      | Keeper_wakeup
      | Keeper_resume _
      | Keeper_shutdown
      | Keeper_reset ) )
  | ( Keeper_resume _
    , ( Keeper_boot
      | Keeper_wakeup
      | Keeper_pause
      | Keeper_shutdown
      | Keeper_reset ) )
  | ( Keeper_shutdown
    , ( Keeper_boot
      | Keeper_wakeup
      | Keeper_pause
      | Keeper_resume _
      | Keeper_reset ) )
  | ( Keeper_reset
    , ( Keeper_boot
      | Keeper_wakeup
      | Keeper_pause
      | Keeper_resume _
      | Keeper_shutdown ) ) ->
      false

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
      ("expected_workspace", encode_ws_pair expected_workspace);
    ]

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
