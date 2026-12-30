open Runtime_acp_driver

(* What the agent was last seen doing. A prompt waits on the agent with no
   silence deadline, so when one ends without an answer this is how the
   operator learns where the agent stopped: the last frame it sent, or the last
   MASC tool call it was waiting on. *)
type agent_activity =
  | Client_started
  | Request_write_started of string
  | Request_sent of string
  | Agent_message
  | Agent_media_output
  | Agent_thought
  | Agent_tool_call_started of
      { title : string
      ; status : Runtime_acp_protocol.tool_call_status
      }
  | Agent_tool_call_updated of
      { title : string option
      ; status : Runtime_acp_protocol.tool_call_status option
      }
  | Agent_usage
  | Agent_mode of string
  | Agent_config_options
  | Agent_session_update of string option
  | Agent_permission_request of string option
  | Masc_tool_started
  | Masc_tool_finished

type activity_trace =
  { last : agent_activity
  ; age_s : float
  ; masc_tools_in_flight : int
  }

let tool_call_status_to_string = function
  | Runtime_acp_protocol.Tool_pending -> "pending"
  | Runtime_acp_protocol.Tool_in_progress -> "in_progress"
  | Runtime_acp_protocol.Tool_completed -> "completed"
  | Runtime_acp_protocol.Tool_failed -> "failed"
  | Runtime_acp_protocol.Tool_other_status s -> s
;;

let agent_activity_to_string = function
  | Client_started -> "the ACP client started"
  | Request_write_started method_name ->
    Printf.sprintf "MASC began writing %s" method_name
  | Request_sent method_name ->
    Printf.sprintf "nothing since MASC sent %s" method_name
  | Agent_message -> "the agent sent answer text"
  | Agent_media_output -> "the agent sent an image"
  | Agent_thought -> "the agent sent thinking text"
  | Agent_tool_call_started { title; status } ->
    Printf.sprintf
      "the agent started its own tool call %S (%s)"
      title
      (tool_call_status_to_string status)
  | Agent_tool_call_updated { title; status } ->
    Printf.sprintf
      "the agent updated its own tool call %s (%s)"
      (match title with
       | Some title -> Printf.sprintf "%S" title
       | None -> "without a title")
      (match status with
       | Some status -> tool_call_status_to_string status
       | None -> "no status")
  | Agent_usage -> "the agent sent a usage report"
  | Agent_mode mode -> Printf.sprintf "the agent switched to mode %S" mode
  | Agent_config_options -> "the agent sent a config options update"
  | Agent_session_update (Some kind) ->
    Printf.sprintf "the agent sent a session/update of kind %S" kind
  | Agent_session_update None -> "the agent sent a session/update without a kind"
  | Agent_permission_request (Some title) ->
    Printf.sprintf "the agent asked permission for %S" title
  | Agent_permission_request None -> "the agent asked permission for a tool call"
  | Masc_tool_started -> "a MASC tool call started"
  | Masc_tool_finished -> "a MASC tool call finished"
;;

let activity_trace_to_string { last; age_s; masc_tools_in_flight } =
  Printf.sprintf
    "last activity: %s %.0fs ago; %s"
    (agent_activity_to_string last)
    age_s
    (match masc_tools_in_flight with
     | 0 -> "no MASC tool call running"
     | 1 -> "1 MASC tool call running"
     | n -> Printf.sprintf "%d MASC tool calls running" n)
;;

type error =
  | Invalid_config of string
  | Login_missing
  | Spawn_refused of Process_eio.spawn_refusal
  | Protocol_error of
      { stage : string
      ; detail : string
      }
  | Rpc_error of
      { method_name : string
      ; code : int
      ; message : string
      ; data : Yojson.Safe.t option
      ; refusal : Llm_provider.Retry.signal_refusal option
      ; answer_or_tool_began : bool
      }
  | Timeout of Runtime_timeout_payload.t
  | Process_exited of
      { detail : string
      ; stderr_tail : string
      ; last_activity : activity_trace option
      }
  | Host_turn_failed of
      { code : string
      ; message : string
      ; refusal : Llm_provider.Retry.signal_refusal option
      ; answer_or_tool_began : bool
      }
  | Client_closed
  | Message_over_client_limit of Runtime_acp_driver.message_over_limit

let rec redact_string_value ~depth (raw : string) : string =
  let trimmed = String.trim raw in
  let looks_like_json =
    String.length trimmed > 0 && (trimmed.[0] = '{' || trimmed.[0] = '[')
  in
  if depth < 2 && looks_like_json
  then
    if String.length trimmed <= 16384
    then (
      match Yojson.Safe.from_string trimmed with
      | parsed ->
        Yojson.Safe.to_string
          (Secret_patterns.redact_json_with
             ~on_string:(redact_string_value ~depth:(depth + 1))
             parsed)
      | exception Yojson.Json_error _ ->
        Printf.sprintf "[redacted malformed JSON string (%d bytes)]" (String.length raw))
    else Printf.sprintf "[redacted oversized JSON string (%d bytes)]" (String.length raw)
  else Secret_patterns.redact_text raw
;;

let bounded_redacted_json_summary (json : Yojson.Safe.t) =
  let max_bytes = 512 in
  let redacted =
    Yojson.Safe.to_string
      (Secret_patterns.redact_json_with ~on_string:(redact_string_value ~depth:0) json)
  in
  if String.length redacted <= max_bytes
  then redacted
  else String_util.utf8_prefix ~max_bytes:(max_bytes - 3) redacted ^ "..."
;;

let process_exited_to_string ~detail ~stderr_tail ~last_activity =
  let activity =
    match last_activity with
    | Some trace -> "; " ^ activity_trace_to_string trace
    | None -> ""
  in
  let tail = String.trim stderr_tail in
  if tail = ""
  then Printf.sprintf "ACP process exited: %s%s" detail activity
  else Printf.sprintf "ACP process exited: %s%s (stderr: %s)" detail activity tail
;;

let error_to_string = function
  | Invalid_config detail -> "invalid ACP config: " ^ detail
  | Login_missing ->
    "the ACP client is not logged in: the login file its account names is not on this host"
  | Spawn_refused refusal ->
    "failed to start ACP client: " ^ Process_eio.spawn_refusal_to_string refusal
  | Protocol_error { stage; detail } ->
    Printf.sprintf "ACP protocol error (%s): %s" stage detail
  | Rpc_error { method_name; code; message; data; _ } ->
    (match data with
     | None -> Printf.sprintf "ACP RPC error in %s (code %d): %s" method_name code message
     | Some json ->
       Printf.sprintf
         "ACP RPC error in %s (code %d): %s (data: %s)"
         method_name
         code
         message
         (bounded_redacted_json_summary json))
  | Timeout { seconds; stage = Some stage; _ } ->
    Printf.sprintf "ACP timeout in %s after %.1fs" stage seconds
  | Timeout { seconds; _ } -> Printf.sprintf "ACP timeout after %.1fs" seconds
  | Process_exited { detail; stderr_tail; last_activity } ->
    process_exited_to_string ~detail ~stderr_tail ~last_activity
  | Host_turn_failed { code; message; _ } ->
    Printf.sprintf "ACP host recorded the prompt as failed (%s): %s" code message
  | Client_closed -> "ACP client is closed"
  | Message_over_client_limit { message_bytes; max_bytes } ->
    Printf.sprintf
      "message of %d bytes is over the %d bytes the ACP host keeps whole; it was not sent"
      message_bytes
      max_bytes
;;

type jsonrpc_code =
  | Jsonrpc_parse_error
  | Jsonrpc_invalid_request
  | Jsonrpc_method_not_found
  | Jsonrpc_invalid_params
  | Jsonrpc_internal_error
  | Jsonrpc_server_error of int
  | Jsonrpc_http_status of int
  | Jsonrpc_other_code of int

let jsonrpc_code_of_int = function
  | -32700 -> Jsonrpc_parse_error
  | -32600 -> Jsonrpc_invalid_request
  | -32601 -> Jsonrpc_method_not_found
  | -32602 -> Jsonrpc_invalid_params
  | -32603 -> Jsonrpc_internal_error
  | n when n >= -32099 && n <= -32000 -> Jsonrpc_server_error n
  | n when n >= 400 && n <= 599 -> Jsonrpc_http_status n
  | n -> Jsonrpc_other_code n
;;

(* The moment a host dates a spent quota with. One outside the calendar MASC
   can read back, such as microseconds in the millisecond field, is no date,
   as in a Claude Code refusal ([Runtime_provider_usage_limits]'s
   [reset_for_routing]): kept, it would rest the account until the server
   restarts. *)
let calendar_moment at = Option.map (fun (_ : Ptime.t) -> at) (Ptime.of_float_s at)

let rpc_error ~method_name ~code ~message ~data =
  let module Retry = Llm_provider.Retry in
  let http_status =
    match jsonrpc_code_of_int code with
    | Jsonrpc_http_status status -> Some status
    | Jsonrpc_parse_error
    | Jsonrpc_invalid_request
    | Jsonrpc_method_not_found
    | Jsonrpc_invalid_params
    | Jsonrpc_internal_error
    | Jsonrpc_server_error _
    | Jsonrpc_other_code _ -> None
  in
  let structured_data =
    match data with
    | Some (`String raw) -> Llm_provider.Json_util.from_string_bounded raw |> Result.to_option
    | other -> other
  in
  let refusal =
    match
      Retry.classify_structured_json ?http_status ~fallback_message:message
        (Option.value ~default:`Null structured_data)
    with
    | Some (Retry.Signal_hard_quota { message; refusal; retry_after; resets_at }) ->
      let resets_at = Option.bind resets_at calendar_moment in
      Some (Retry.Signal_hard_quota { message; refusal; retry_after; resets_at })
    | ( Some
          ( Retry.Signal_context_overflow _
          | Retry.Signal_request_body_too_large _
          | Retry.Signal_rate_limited _
          | Retry.Signal_auth_error _
          | Retry.Signal_authorization_error _
          | Retry.Signal_provider_unavailable _ )
      | None ) as other -> other
  in
  Rpc_error { method_name; code; message; data; refusal; answer_or_tool_began = false }
;;
