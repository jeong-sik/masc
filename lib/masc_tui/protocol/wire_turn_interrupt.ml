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

type target = [ `Turn_token of string | `Operation_id of string ]

type turn_interrupt_response =
  | Signal_sent
  | Pending_control_invalidated
  | Not_signalled of interrupt_skipped
  | Interrupt_failed of { detail : string; incident_id : string }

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

let encode ~keeper ~target ~expected_control_token =
  let fields =
    match target with
    | `Turn_token token -> [ "interrupt_token", `String token ]
    | `Operation_id id ->
        ("request_id", `String id)
        :: Option.to_list
             (Option.map (fun token -> "expected_control_token", `String token) expected_control_token)
  in
  `Assoc (("name", `String keeper) :: fields)

let decode_turn_interrupt_response ~keeper ~target ~expected_control_token json =
  let* _, body = unwrap_v2_or_raw json in
  let field, expected, changed, unavailable =
    match target with
    | `Operation_id id -> "request_id", id, "operation_not_current", "owner_unavailable"
    | `Turn_token token -> "interrupt_token", token, "observed_turn_changed", "interrupt_failed"
  in
  let shape extra optional =
    let* _ = object_fields ~context:"turn interrupt"
        ~required:([ "keeper_name"; "actor"; field; "signalled" ] @ extra) ~optional body in
    Ok ()
  in
  let* () = require_string_value body "keeper_name" keeper in
  let* () = require_string_value body field expected in
  let* _actor = required_nonblank_string body "actor" in
  let* signalled = required_bool_field body "signalled" in
  let control () = required_nonblank_string body "chat_control_token" in
  if signalled then (
    let* () = shape [ "chat_control_token" ] [] in
    let* _ = control () in
    Ok Signal_sent)
  else
    let* reason = required_string_field body "reason" in
    if String.equal reason "cancel_failed" || String.equal reason unavailable then (
      let* () = shape [ "reason"; "detail"; "incident_id"; "error_code" ]
          (if String.equal reason "cancel_failed" then [ "chat_control_token" ] else []) in
      let* () = if String.equal reason "cancel_failed" then Result.map ignore (control ()) else Ok () in
      let* _code = required_nonblank_string body "error_code" in
      let* incident_id = required_nonblank_string body "incident_id" in
      let* detail = required_nonblank_string body "detail" in
      Ok (Interrupt_failed { detail; incident_id }))
    else
      let* token = control () in
      let required = [ "reason"; "chat_control_token" ] in
      match reason with
      | "paused_pending_admission" ->
          let* () = shape ("paused" :: required) [] in
          let* paused = required_bool_field body "paused" in
          (match target, expected_control_token with
           | `Operation_id _, Some sent
             when paused && String.trim sent <> "" && not (String.equal sent token) ->
               Ok Pending_control_invalidated
           | (`Operation_id _ | `Turn_token _), (Some _ | None) ->
               Error "unexpected pending admission response")
      | reason when String.equal changed reason ->
          let* () = match target with
            | `Turn_token _ -> shape required []
            | `Operation_id _ ->
                let* () = shape required [ "current_request_id" ] in
                if has_field body "current_request_id"
                then Result.map ignore (required_nonblank_string body "current_request_id")
                else Ok ()
          in
          Ok (Not_signalled Skipped_not_current)
      | reason ->
          let* () = shape required [] in
          match reason with
          | "settling" -> Ok (Not_signalled Skipped_settling)
          | "maintenance_running" -> Ok (Not_signalled Skipped_maintenance_running)
          | "slot_held_by_autonomous_turn" -> Ok (Not_signalled Skipped_held_by_autonomous_turn)
          | _ -> Error "unrecognized turn interrupt outcome"
