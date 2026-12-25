open Result.Syntax
open Json_decode_fields
open Wire_common

let keeper_operator_note_path ~keeper =
  Printf.sprintf "/api/v1/keepers/%s/operator-note" (percent_encode keeper)

let keeper_boot_path ~keeper =
  Printf.sprintf "/api/v1/keepers/%s/boot" (percent_encode keeper)

let keeper_up_path ~keeper =
  Printf.sprintf "/api/v1/keepers/%s/up" (percent_encode keeper)

let keeper_shutdown_path ~keeper =
  Printf.sprintf "/api/v1/keepers/%s/shutdown" (percent_encode keeper)

let keeper_reset_path ~keeper =
  Printf.sprintf "/api/v1/keepers/%s/reset" (percent_encode keeper)

let keeper_clear_path ~keeper =
  Printf.sprintf "/api/v1/keepers/%s/clear" (percent_encode keeper)

let keeper_directive_path ~keeper =
  Printf.sprintf "/api/v1/keepers/%s/directive" (percent_encode keeper)

let keeper_run_next_path = "/api/v1/keepers/turn/run-next"

type keeper_operator_note = {
  keeper : string;
  pending : bool;
  text : string;
  created_at : float;
  created_by : string;
  consumed_at : float option;
  consumed_turn : int option;
}

type keeper_directive =
  | Directive_pause
  | Directive_wakeup
  | Directive_resume of { operator_operation_id : string }

let decode_keeper_operator_note ~keeper:expected_keeper json =
  let* _, body = unwrap_v2_or_raw json in
  let* keeper = required_nonblank_string body "keeper" in
  let* () =
    if String.equal keeper expected_keeper then Ok ()
    else Error "operator note response belongs to a different Keeper"
  in
  let* note = required_object_field body "note" in
  let* text = required_string_field note "text" in
  let* created_at = required_finite_float note "created_at" in
  let* created_by_opt = optional_nonblank_string note "created_by" in
  let created_by = Option.value ~default:"operator" created_by_opt in
  let* consumed_at = optional_finite_float note "consumed_at" in
  let* consumed_turn = optional_int_field note "consumed_turn" in
  let* pending_opt = optional_bool_field body "pending" in
  let pending = Option.value ~default:(Option.is_none consumed_at) pending_opt in
  Ok { keeper; pending; text; created_at; created_by; consumed_at; consumed_turn }

let expected_workspace_json (ws : Wire_common.expected_workspace) =
  `Assoc
    [
      ("base_path", `String ws.base_path);
      ("masc_root", `String ws.masc_root);
    ]

let encode_keeper_up_body ?expected_workspace () =
  match expected_workspace with
  | None -> `Assoc []
  | Some ws -> `Assoc [ ("expected_workspace", expected_workspace_json ws) ]

let encode_keeper_clear_body ~reason ~preserve_system_prompt =
  `Assoc
    [
      ("reason", `String (String.trim reason));
      ("preserve_system_prompt", `Bool preserve_system_prompt);
    ]

let encode_keeper_directive_body ~expected_workspace directive =
  let base =
    match directive with
    | Directive_pause -> [ ("action", `String "pause") ]
    | Directive_wakeup -> [ ("action", `String "wakeup") ]
    | Directive_resume { operator_operation_id } ->
        [
          ("action", `String "resume");
          ("operator_operation_id", `String operator_operation_id);
        ]
  in
  `Assoc (base @ [ ("expected_workspace", expected_workspace_json expected_workspace) ])

let operator_note_max_bytes = 4096

let encode_operator_note_body ~text = `Assoc [ ("text", `String text) ]

let encode_keeper_run_next_body ~keeper ~request_id ?interrupt_token () =
  let base =
    [ ("name", `String keeper); ("request_id", `String request_id) ]
  in
  let extra =
    match interrupt_token with
    | Some tok when not (String.equal (String.trim tok) "") ->
        [ ("interrupt_token", `String (String.trim tok)) ]
    | Some _ | None -> []
  in
  `Assoc (base @ extra)
