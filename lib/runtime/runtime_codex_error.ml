open Result.Syntax

(* [CodexErrorInfo] from the app-server's generated protocol schema
   (codex-cli 0.156.0, [codex app-server generate-json-schema],
   v2/ErrorNotification.json, definitions.CodexErrorInfo), without
   [contextWindowExceeded]: that value is read into
   {!error.Context_window_exceeded}, so a failed turn never carries it.
   A value the schema does not name is kept whole in [Unrecognized]. *)
module Codex_error_info = struct
  type non_steerable_turn_kind =
    | Review
    | Compact

  type t =
    | Session_budget_exceeded
    | Usage_limit_exceeded
    | Rate_limit_exceeded
    | Server_overloaded
    | Cyber_policy
    | Misalignment_policy_violation
    | Internal_server_error
    | Unauthorized
    | Bad_request
    | Thread_rollback_failed
    | Sandbox_error
    | Other
    | Http_connection_failed of { http_status_code : int option }
    | Response_stream_connection_failed of { http_status_code : int option }
    | Response_stream_disconnected of { http_status_code : int option }
    | Response_too_many_failed_attempts of { http_status_code : int option }
    | Active_turn_not_steerable of { turn_kind : non_steerable_turn_kind }
    | Unrecognized of Yojson.Safe.t
end

type error =
  | Invalid_config of string
  | Spawn_refused of Process_eio.spawn_refusal
  | Reasoning_effort_admission_failed of { model : string; detail : string }
  | Thread_not_isolated
      (* The thread/start answer does not say that Codex took the thread as an
         isolated one. A client that does not know the field ignores it, and
         its own tools would be on. No turn was sent. *)
  | Turn_input_write_failed of string
      (* The client and thread were initialized, but complete turn-input
         transmission is unconfirmed. Partial delivery must not be replayed
         as a proven pre-spawn failure. *)
  | Protocol_error of
      { stage : string
      ; detail : string
      }
  | Rpc_error of
      { method_ : string
      ; code : int option
      ; message : string
      ; data : Yojson.Safe.t option
      }
  | Account_read_failed of
      { code : int option
      ; message : string
      ; data : Yojson.Safe.t option
      }
      (* The account/read call of the startup handshake. It is sent before
         thread/resume and turn/start, so nothing in this exchange touched
         the session: a settled session's resume information must not be
         revised by it. Carries the same payload as {!Rpc_error} but its
         own constructor, because a thread/resume refusal is a different
         fact -- that resume really was refused. *)
  | Subscription_required of string
  | Unsupported_server_request of string
  | Context_window_exceeded of
      { message : string
      ; tool_effect_attempted : bool
      ; response_emitted : bool
      }
  | Turn_failed of
      { detail : string
      ; codex_error_info : Codex_error_info.t option
      ; tool_effect_attempted : bool
      ; response_emitted : bool
      }
  | Stopped_by_host of Runtime_codex_turn.host_stop
  | Turn_interrupted
  | Runtime_shutting_down
  | Process_exited of
      { detail : string
      ; turn_accepted : bool
      }
  | Timeout of Runtime_timeout_payload.t

type input_capacity = { actual_chars : int; max_chars : int }

(* Codex app-server reports this typed data independently of its human message:
   openai/codex 8f2c15c39871c0698cd76a22ae239d36f7e8c9b8,
   codex-rs/app-server/src/request_processors/turn_processor.rs, input_too_large_error.
   A generic invalid-params error never authorizes shrinking conversation input. *)
let input_capacity_refusal = function
  | Rpc_error { method_ = "turn/start"; code = Some (-32602);
                data = Some (`Assoc fields); _ } ->
    let unique key =
      match List.filter (fun (name, _) -> String.equal name key) fields with
      | [(_, value)] -> Some value
      | _ -> None
    in
    (match unique "input_error_code", unique "actual_chars", unique "max_chars" with
     | Some (`String "input_too_large"), Some (`Int actual_chars), Some (`Int max_chars)
       when max_chars > 0 && actual_chars > max_chars -> Some {actual_chars; max_chars}
     | _ -> None)
  | Account_read_failed _
  | Invalid_config _ | Spawn_refused _ | Reasoning_effort_admission_failed _
  | Thread_not_isolated
  | Turn_input_write_failed _ | Protocol_error _ | Rpc_error _ | Subscription_required _
  | Unsupported_server_request _ | Context_window_exceeded _ | Turn_failed _
  | Stopped_by_host _ | Turn_interrupted | Runtime_shutting_down | Process_exited _
  | Timeout _ -> None
;;

let error_to_string = function
  | Invalid_config detail -> "invalid Codex app-server config: " ^ detail
  | Spawn_refused refusal ->
    "failed to start Codex app-server: " ^ Process_eio.spawn_refusal_to_string refusal
  | Turn_input_write_failed detail -> "Codex turn/start input write failed: " ^ detail
  | Reasoning_effort_admission_failed { model; detail } ->
    Printf.sprintf "Codex reasoning effort admission failed for %s: %s" model detail
  | Thread_not_isolated ->
    "this Codex keeps its own tools on: it did not start the thread with MASC's tools only. \
     Update Codex; codex-cli 0.179.0 and later start such a thread"
  | Protocol_error { stage; detail } ->
    Printf.sprintf "Codex app-server protocol error during %s: %s" stage detail
  | Rpc_error { method_; code; message; _ } ->
    let code = Option.fold ~none:"" ~some:(Printf.sprintf " (code %d)") code in
    Printf.sprintf "Codex app-server RPC %s failed%s: %s" method_ code message
  | Account_read_failed { code; message; _ } ->
    let code = Option.fold ~none:"" ~some:(Printf.sprintf " (code %d)") code in
    Printf.sprintf "Codex app-server RPC account/read failed%s: %s" code message
  | Subscription_required detail ->
    "Codex authentication required: " ^ detail
  | Unsupported_server_request method_ ->
    "Codex app-server requested unsupported host action: " ^ method_
  | Context_window_exceeded { message; tool_effect_attempted; _ } ->
    (* The [response_emitted] axis is carried in the typed value for parity
       with the other adapters but is not rendered here, as before. *)
    Printf.sprintf
      "Codex app-server context window exceeded (tool_effect_attempted=%b): %s"
      tool_effect_attempted
      message
  | Turn_failed { detail; _ } ->
    "Codex app-server turn failed: " ^ detail
  | Stopped_by_host (Runtime_codex_turn.Terminal_tool_boundary { tool_name; _ }) ->
    Printf.sprintf "Codex app-server stopped at terminal tool boundary: tool=%s" tool_name
  | Turn_interrupted -> "Codex app-server turn was interrupted"
  | Runtime_shutting_down ->
    "MASC runtime shutdown interrupted the active Codex turn"
  | Process_exited { detail; turn_accepted } ->
    Printf.sprintf "Codex app-server exited before completion (turn_accepted=%b): %s"
      turn_accepted detail
  | Timeout { seconds; turn_accepted = Some true; _ } ->
    Printf.sprintf
      "Codex app-server did not finish an admission-bounded step within %.3fs after \
       turn/start was written"
      seconds
  | Timeout { seconds; turn_accepted = (Some false | None); _ } ->
    Printf.sprintf "Codex app-server did not finish an admission step within %.3fs" seconds
;;

(* Every constructor is listed so a new [codexErrorInfo] value or a new
   failure stops compilation here until someone decides whether it spends
   the account. *)
let refused_for_spent_usage = function
  | Turn_failed { codex_error_info = Some info; _ } ->
    (match info with
     | Codex_error_info.Usage_limit_exceeded | Codex_error_info.Session_budget_exceeded -> true
     | Codex_error_info.Rate_limit_exceeded
     | Codex_error_info.Server_overloaded
     | Codex_error_info.Cyber_policy
     | Codex_error_info.Misalignment_policy_violation
     | Codex_error_info.Internal_server_error
     | Codex_error_info.Unauthorized
     | Codex_error_info.Bad_request
     | Codex_error_info.Thread_rollback_failed
     | Codex_error_info.Sandbox_error
     | Codex_error_info.Other
     | Codex_error_info.Http_connection_failed _
     | Codex_error_info.Response_stream_connection_failed _
     | Codex_error_info.Response_stream_disconnected _
     | Codex_error_info.Response_too_many_failed_attempts _
     | Codex_error_info.Active_turn_not_steerable _
     | Codex_error_info.Unrecognized _ -> false)
  | Turn_failed { codex_error_info = None; _ }
  | Invalid_config _
  | Spawn_refused _
  | Reasoning_effort_admission_failed _
  | Thread_not_isolated
  | Turn_input_write_failed _
  | Protocol_error _
  | Rpc_error _
  | Account_read_failed _
  | Subscription_required _
  | Unsupported_server_request _
  | Context_window_exceeded _
  | Stopped_by_host _
  | Turn_interrupted
  | Runtime_shutting_down
  | Process_exited _
  | Timeout _ -> false
;;

let error_kind = function
  | Invalid_config _ -> "invalid_config"
  | Spawn_refused _ -> "spawn_refused"
  | Reasoning_effort_admission_failed _ -> "reasoning_effort_admission_failed"
  | Thread_not_isolated -> "thread_not_isolated"
  | Turn_input_write_failed _ -> "turn_input_write_failed"
  | Protocol_error _ -> "protocol_error"
  | Rpc_error _ -> "rpc_error"
  | Account_read_failed _ -> "account_read_failed"
  | Subscription_required _ -> "subscription_required"
  | Unsupported_server_request _ -> "unsupported_server_request"
  | Context_window_exceeded _ -> "context_window_exceeded"
  | Turn_failed _ -> "turn_failed"
  | Stopped_by_host _ -> "stopped_by_host"
  | Turn_interrupted -> "turn_interrupted"
  | Runtime_shutting_down -> "runtime_shutting_down"
  | Process_exited _ -> "process_exited"
  | Timeout _ -> "timeout"
;;

let protocol_error stage detail = Error (Protocol_error { stage; detail })

(* The three official-client runtimes speak the same line-delimited JSON
   protocol and differ only in the error constructor they fail with. The shape
   checks live once in {!Runtime_official_client_json}; this instantiates them
   against this runtime's own [error]. *)
module Shared_json = Runtime_official_client_json.Make (struct
  type t = error

  let protocol ~stage ~detail = Protocol_error { stage; detail }
end)

(* Names the first field carrying invalid UTF-8 so a refused write points at
   its producer rather than at a byte offset. *)
let invalid_utf8_field json =
  let rec walk path json =
    match json with
    | `String s when not (String_util.is_valid_utf8 s) ->
      Some (if path = "" then "<root>" else path)
    | `Assoc fields ->
      List.find_map
        (fun (k, v) -> walk (if path = "" then k else path ^ "." ^ k) v)
        fields
    | `List items -> List.find_map (walk (path ^ "[]")) items
    | _ -> None
  in
  walk "" json
;;

(* Present and a string, with no constraint on its contents. For payload
   fields whose value this decoder does not read: an emptiness rule there
   ends the turn over a byte nobody looks at. *)
let required_string_any stage name fields =
  match List.assoc_opt name fields with
  | Some (`String value) -> Ok value
  | Some _ -> protocol_error stage (Printf.sprintf "field %S must be a string" name)
  | None -> protocol_error stage (Printf.sprintf "missing field %S" name)
;;

let required_int stage name fields =
  match List.assoc_opt name fields with
  | Some (`Int value) -> Ok value
  | Some _ -> protocol_error stage (Printf.sprintf "field %S must be an integer" name)
  | None -> protocol_error stage (Printf.sprintf "missing field %S" name)
;;

(* A token count: an integer that is not negative. *)
let required_count stage name fields =
  let* value = required_int stage name fields in
  if value < 0
  then protocol_error stage (Printf.sprintf "field %S must not be negative" name)
  else Ok value
;;
