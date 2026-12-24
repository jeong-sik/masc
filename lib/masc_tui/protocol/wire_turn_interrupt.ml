open Json_decode_fields
open Wire_common
open Result.Syntax

let keeper_turn_interrupt_path = "/api/v1/keepers/turn/interrupt"

type interrupt_skipped =
  | Skipped_not_current
  | Skipped_settling
  | Skipped_maintenance_running
  | Skipped_held_by_autonomous_turn

type applied_interrupt =
  | Applied_nothing_named
  | Applied_signalled
  | Applied_interrupt_failed of string
  | Applied_skipped of interrupt_skipped

type interactive_outcome =
  | Interactive_applied of applied_interrupt
  | Interactive_stale_control
  | Interactive_paused
  | Interactive_replayed

type turn_interrupt_response = {
  signalled : bool;
  paused : bool;
  chat_control_token : string option;
  reason : string option;
}

let interrupt_skipped_of_string raw =
  match String.lowercase_ascii (String.trim raw) with
  | "not_current" -> Some Skipped_not_current
  | "settling" -> Some Skipped_settling
  | "maintenance_running" -> Some Skipped_maintenance_running
  | "held_by_autonomous_turn" -> Some Skipped_held_by_autonomous_turn
  | _ -> None

(* An applied receipt reports at most one of signalled, interruptError and
   interruptSkipped; none when the Steer named no target. *)
let decode_applied_interrupt inter =
  let* signalled = required_bool_field inter "signalled" in
  let* error = optional_object_field inter "interruptError" in
  let* skipped =
    decode_optional_enum ~field:"interruptSkipped" interrupt_skipped_of_string inter
  in
  match signalled, error, skipped with
  | false, None, None -> Ok Applied_nothing_named
  | true, None, None -> Ok Applied_signalled
  | false, Some error, None ->
      let* message = required_nonblank_string error "message" in
      Ok (Applied_interrupt_failed message)
  | false, None, Some reason -> Ok (Applied_skipped reason)
  | true, Some _, _ | true, None, Some _ | false, Some _, Some _ ->
      Error "interactive receipt reports more than one interrupt result"

let decode_interactive_outcome inter =
  let* raw = required_nonblank_string inter "outcome" in
  match String.lowercase_ascii (String.trim raw) with
  | "applied" ->
      let* interrupt = decode_applied_interrupt inter in
      Ok (Interactive_applied interrupt)
  | "stale_control" -> Ok Interactive_stale_control
  | "paused" -> Ok Interactive_paused
  | "replayed" -> Ok Interactive_replayed
  | word -> Error (Printf.sprintf "unknown outcome value %S" word)

let decode_turn_interrupt_response json =
  let* _, body = unwrap_v2_or_raw json in
  let* signalled = decode_bool_field_or body "signalled" ~default:false in
  let* paused = decode_bool_field_or body "paused" ~default:false in
  let* chat_control_token = optional_nonblank_string body "chat_control_token" in
  let* reason = optional_nonblank_string body "reason" in
  Ok { signalled; paused; chat_control_token; reason }
