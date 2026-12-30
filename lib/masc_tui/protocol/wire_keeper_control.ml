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
  text : string;
  created_at : float;
  created_by : string;
  delivery : Shared_types.Operator_note.delivery;
}

type keeper_directive =
  | Directive_pause
  | Directive_wakeup
  | Directive_resume of { operator_operation_id : string }

let note_from_body ~keeper body =
  let* () = require_string_value body "keeper" keeper in
  let* pending = required_bool_field body "pending" in
  let* raw = required_object_field body "note" in
  let* { Shared_types.Operator_note.text; created_at; created_by; delivery } =
    Shared_types.Operator_note.of_json raw
  in
  match pending, delivery with
  | true, Pending | false, Consumed _ -> Ok { keeper; text; created_at; created_by; delivery }
  | false, Pending | true, Consumed _ -> Error "Note status conflicts with delivery stamp"

let decode_keeper_operator_note ~keeper json =
  let* _, body = unwrap_v2_or_raw json in
  if has_field body "error" || has_field body "error_code"
     || (has_field body "ok" && required_bool_field body "ok" <> Ok true)
  then Error "Operator note read also reported a failure"
  else note_from_body ~keeper body

let decode_operator_note_write ~keeper ~text json =
  let* () = require_write_ok json in
  let* note = note_from_body ~keeper json in
  match note.delivery with
  | Pending when String.equal text note.text -> Ok note
  | Pending | Consumed _ -> Error "Expected the pending note with the submitted text"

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

let operator_note_max_bytes = Shared_types.Operator_note.max_bytes

let encode_operator_note_body ~text = `Assoc [ ("text", `String text) ]

type priority_receipt =
  | Prioritized
  | Interrupt_signalled
  | Interrupt_failed of { incident_id : string }

let sent_token = function
  | Some token when not (String.equal (String.trim token) "") -> Some (String.trim token)
  | Some _ | None -> None

let decode_keeper_run_next ~keeper ~request_id ~interrupt_token json =
  let* () = require_string_value json "keeper_name" keeper in
  let* () = require_string_value json "request_id" request_id in
  let* prioritized = required_bool_field json "prioritized" in
  let* signalled = required_bool_field json "signalled" in
  let* _ = required_nonblank_string json "detail" in
  let contradicts key = has_field json key && required_bool_field json key <> Ok true in
  if not prioritized || has_field json "error" || contradicts "ok" || contradicts "success"
  then Error "Priority change not established"
  else
    match sent_token interrupt_token, signalled, has_field json "error_code",
          has_field json "incident_id" with
    | _, false, false, false -> Ok Prioritized
    | Some _, true, false, false -> Ok Interrupt_signalled
    | Some _, false, true, true ->
        let* () = require_string_value json "error_code" "interrupt_failed" in
        let* incident_id = required_nonblank_string json "incident_id" in
        Ok (Interrupt_failed { incident_id })
    | _ -> Error "Inconsistent interruption in queue priority receipt"

let encode_keeper_run_next_body ~keeper ~request_id ?interrupt_token () =
  let base =
    [ ("name", `String keeper); ("request_id", `String request_id) ]
  in
  let extra =
    match sent_token interrupt_token with
    | Some tok -> [ ("interrupt_token", `String tok) ]
    | None -> []
  in
  `Assoc (base @ extra)
