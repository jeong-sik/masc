open Result.Syntax

type startup_failure_reason =
  | Org_config_required_unavailable
  | Org_config_refused
  | Other_startup_failure of string

type error =
  | Invalid_config of string
  | Spawn_refused of Process_eio.spawn_refusal
  | Protocol_error of
      { stage : string
      ; detail : string
      }
  | Subscription_required of string
  | Unsupported_control_request of string
  | Turn_transport_interrupted of
      { stage : string
      ; tool_effect_attempted : bool
      ; detail : string
      }
  | Context_window_exceeded of
      { message : string
      ; tool_effect_attempted : bool
      ; response_emitted : bool
      }
  | Turn_failed of string
  | Turn_failed_with_observation of
      { detail : string
      ; api_error_status : int option
      ; api_error_cause : Runtime_claude_turn.api_error_cause option
      ; tool_effect_attempted : bool
      ; response_emitted : bool
      }
  | Startup_refused of
      { reason : startup_failure_reason
      ; api_error_status : int option
      ; detail : string
      }
  | Stopped_by_host of
      { stop : Runtime_claude_turn.host_stop
      ; latest_request_input : Runtime_claude_turn.request_input option
        (** Input side of the newest assistant request before the host
            ended the turn. No result frame arrives after a host stop, so
            the turn's spend is not observed. *)
      }
  | Quota_blocked of
      { api_error_status : int option
      ; block : Runtime_claude_turn.quota_block
      ; tool_effect_attempted : bool
      ; response_emitted : bool
      }
  | Process_exited of
      { detail : string
      ; turn_admitted : bool
      }
  | Unhandled_exception of string
  | Timeout of Runtime_timeout_payload.t

exception Runtime_error of error

let error_to_string = function
  | Invalid_config detail -> "invalid Claude Code config: " ^ detail
  | Spawn_refused refusal ->
    "failed to start Claude Code: " ^ Process_eio.spawn_refusal_to_string refusal
  | Protocol_error { stage; detail } ->
    Printf.sprintf "Claude Code protocol error during %s: %s" stage detail
  | Subscription_required detail ->
    "Claude Code authentication required: " ^ detail
  | Unsupported_control_request subtype ->
    "Claude Code requested unsupported control action: " ^ subtype
  | Turn_transport_interrupted { stage; tool_effect_attempted; detail } ->
    Printf.sprintf
      "Claude Code turn transport interrupted during %s (tool_effect_attempted=%b): %s"
      stage
      tool_effect_attempted
      detail
  | Context_window_exceeded
      { message; tool_effect_attempted; response_emitted } ->
    Printf.sprintf
      "Claude Code context window exceeded (tool_effect_attempted=%b response_emitted=%b): %s"
      tool_effect_attempted
      response_emitted
      message
  | Turn_failed detail -> "Claude Code turn failed: " ^ detail
  | Turn_failed_with_observation { detail; _ } ->
    "Claude Code turn failed: " ^ detail
  | Startup_refused { detail; _ } ->
    "Claude Code startup refused: " ^ detail
  | Stopped_by_host { stop = Runtime_claude_turn.Terminal_tool_boundary { tool_name; _ }; _ } ->
    Printf.sprintf "Claude Code stopped at terminal tool boundary: tool=%s" tool_name
  | Quota_blocked
      { api_error_status; block; tool_effect_attempted; response_emitted } ->
    let block =
      match block with
      | Runtime_claude_turn.Quota_spent { resets_at; windows } ->
        Printf.sprintf
          "spent windows=%s resets_at=%s"
          (Runtime_claude_turn.quota_windows_label windows)
          (Option.fold ~none:"unknown" ~some:string_of_int resets_at)
      | Runtime_claude_turn.Rate_throttled -> "throttled"
    in
    let api_status =
      Option.fold ~none:"unknown" ~some:string_of_int api_error_status
    in
    Printf.sprintf
      "Claude Code quota blocked (%s api_status=%s tool_effect_attempted=%b response_emitted=%b)"
      block
      api_status
      tool_effect_attempted
      response_emitted
  | Process_exited { detail; turn_admitted } ->
    Printf.sprintf "Claude Code exited before terminal result (turn_admitted=%b): %s"
      turn_admitted detail
  | Unhandled_exception detail -> "Claude Code runtime raised: " ^ detail
  | Timeout { seconds; _ } ->
    Printf.sprintf "Claude Code did not finish an admission step within %.3fs" seconds
;;

let error_kind = function
  | Invalid_config _ -> "invalid_config"
  | Spawn_refused _ -> "spawn_refused"
  | Protocol_error _ -> "protocol_error"
  | Subscription_required _ -> "subscription_required"
  | Unsupported_control_request _ -> "unsupported_control_request"
  | Turn_transport_interrupted _ -> "turn_transport_interrupted"
  | Context_window_exceeded _ -> "context_window_exceeded"
  | Turn_failed _ -> "turn_failed"
  | Turn_failed_with_observation _ -> "turn_failed"
  | Startup_refused _ -> "startup_refused"
  | Stopped_by_host _ -> "stopped_by_host"
  | Quota_blocked _ -> "quota_blocked"
  | Process_exited _ -> "process_exited"
  | Unhandled_exception _ -> "unhandled_exception"
  | Timeout _ -> "timeout"
;;

let protocol_error stage detail = Error (Protocol_error { stage; detail })

let session_id_mismatch_error ~stage ~received ~expected =
  protocol_error
    stage
    (Printf.sprintf
       "session_id does not match the active Claude session (received=%S expected=%S)"
       received
       expected)
;;

(* The three official-client runtimes speak the same line-delimited JSON
   protocol and differ only in the error constructor they fail with. The shape
   checks live once in {!Runtime_official_client_json}; this instantiates them
   against this runtime's own [error]. *)
module Shared_json = Runtime_official_client_json.Make (struct
  type t = error

  let protocol ~stage ~detail = Protocol_error { stage; detail }
end)

open Shared_json

let parse_json_value ~stage text =
  try Ok (Yojson.Safe.from_string text) with
  | Yojson.Json_error detail -> protocol_error stage ("invalid JSON: " ^ detail)
;;

let optional_int stage name fields =
  match List.assoc_opt name fields with
  | None | Some `Null -> Ok None
  | Some (`Int value) -> Ok (Some value)
  | Some _ ->
    protocol_error stage (Printf.sprintf "field %S must be an integer or null" name)
;;

let optional_string_list stage name fields =
  match List.assoc_opt name fields with
  | None | Some `Null -> Ok []
  | Some (`List items) ->
    List.fold_left
      (fun acc item ->
         let* strings = acc in
         match item with
         | `String value ->
           let trimmed = String.trim value in
           Ok (if trimmed = "" then strings else trimmed :: strings)
         | _ ->
           protocol_error
             stage
             (Printf.sprintf "field %S must be a list of strings" name))
      (Ok [])
      items
    |> Result.map List.rev
  | Some _ ->
    protocol_error
      stage
      (Printf.sprintf "field %S must be a list of strings" name)
;;

(* Empty text starts a block; whitespace-only token pieces are content. *)
let text_value stage fields =
  let* value = required_member stage "text" fields in
  match value with
  | `String text -> Ok text
  | _ -> protocol_error stage "text must be a string"
;;
