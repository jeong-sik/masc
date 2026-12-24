(** Unified persistent ACP v1 (Agent Client Protocol) JSON-RPC 2.0 over stdio
    client for Antigravity, Kimi Code, Mistral Vibe, Muse Code and Grok Build. *)

open Result.Syntax

include Runtime_acp_driver
include Runtime_acp_profile

(* With a local open in each manifest, deriving.show uses this public module
   name for the constructor in diagnostics. The type equations keep these
   representations identical to the closed driver types. *)
type driver = Runtime_acp_driver.(driver) =
  | Antigravity
  | Kimi_code
  | Mistral_vibe
  | Muse_code
  | Grok_build
[@@deriving show]

type contributor_mode = Runtime_acp_driver.(contributor_mode) =
  | Contributor_off
  | Contributor_on
[@@deriving show]

type model_selection = Runtime_acp_driver.(model_selection) =
  | Keep_cli_default
  | Explicit_model of string
[@@deriving show]

type mcp_server_isolation = Runtime_acp_driver.(mcp_server_isolation) =
  | Single_pinned_server of string
  | Shared_or_multi_server
[@@deriving show]

type mcp_identifier_syntax = Runtime_acp_driver.(mcp_identifier_syntax) =
  | Mcp_call_wrapper
  | Mcp_paren_wrapper
  | Mcp_double_underscore
  | Mcp_dot_prefix
  | Mcp_underscore_prefix
  | Server_underscore_prefix
  | Implicit_vendor_mcp_kind
  | Grok_use_tool_wrapper
[@@deriving show]

let resolve_mode_for_posture ~driver ~(posture : Runtime_native_tools.posture) ~configured_mode =
  let profile = profile_of_driver driver in
  let desired_opt =
    match configured_mode with
    | None -> None
    | Some raw ->
      let trimmed = String.trim raw in
      if trimmed = "" then None else Some trimmed
  in
  match posture with
  | Runtime_native_tools.Native_none ->
    (match desired_opt with
     | Some m when not (String.equal m profile.mode_for_native_none) ->
       Log.Runtime_agent.warn
         "clamping configured ACP mode %S to %S for %s under Native_none posture"
         m
         profile.mode_for_native_none
         (driver_to_string driver)
     | Some _ | None -> ());
    profile.mode_for_native_none
  | Runtime_native_tools.Native_read ->
    (match desired_opt with
     | Some m
       when String.equal m profile.mode_for_native_none
            || String.equal m profile.mode_for_native_read -> m
     | Some m ->
       Log.Runtime_agent.warn
         "clamping configured ACP mode %S to %S for %s under Native_read posture"
         m
         profile.mode_for_native_read
         (driver_to_string driver);
       profile.mode_for_native_read
     | None -> profile.mode_for_native_read)
  | Runtime_native_tools.Native_full ->
    Option.value desired_opt ~default:profile.mode_for_native_full
;;

(* ── Named protocol constants ─────────────────────────────────────────────── *)

let protocol_version = 1
let cancel_write_timeout_s = 1.0
let default_reap_grace_seconds = 5.0

(* How long a close waits for the child to be reaped: one second past the
   default reap grace. *)
let reap_wait_seconds = default_reap_grace_seconds +. 1.0

(* 64 MiB: bounds single NDJSON stdout frames while accommodating >16 MiB Vibe ACP turn frames. *)
let max_ndjson_line_bytes = 64 * 1024 * 1024
let max_prompt_stream_bytes = 16 * 1024 * 1024
let max_outbound_queue = 256
let max_stderr_tail_bytes = 8192
let max_tracked_tool_calls = 4096

(* ── Configuration & wire types ───────────────────────────────────────────── *)

type mcp_http_server =
  { name : string
  ; url : string
  ; headers : (string * string) list
  ; tool_names : string list
  }

let mcp_http_server_of_bridge bridge =
  let { Runtime_official_client_mcp_http.url; headers } =
    Runtime_official_client_mcp_http.endpoint bridge
  in
  { name = Runtime_official_client_mcp_http.server_name bridge
  ; url
  ; headers
  ; tool_names = Runtime_official_client_mcp_http.tool_names bridge
  }
;;

(* Where the operator wants the host to compact its session: a fraction of the
   lane's limit, from [agent-compaction-threshold] and [max-context]. *)
type agent_compaction =
  { limit_tokens : int
  ; threshold : float
  }

let takes_compaction_point driver =
  match (profile_of_driver driver).compaction_point with
  | Muse_compaction_settings -> true
  | No_compaction_point -> false
;;

(* [-c] values are JSON. *)
let compaction_point_args (profile : driver_profile) agent_compaction =
  match profile.compaction_point, agent_compaction with
  | Muse_compaction_settings, Some { limit_tokens; threshold } ->
    [ "-c"
    ; Printf.sprintf "context_compaction.provider_context_limit_tokens=%d" limit_tokens
    ; "-c"
    ; "context_compaction.soft_threshold=" ^ Yojson.Safe.to_string (`Float threshold)
    ; "-c"
    ; "context_compaction.hard_threshold=1.0"
    ]
  | Muse_compaction_settings, None | No_compaction_point, (Some _ | None) -> []
;;

type config =
  { driver : driver
  ; cli_path : string
  ; args : string list
  ; strip_env : string list
  ; skills_dirs : string list
  ; contributor_mode : contributor_mode
  ; start_effort : Llm_provider.Reasoning_effort.t option
  ; cwd : string
  ; oauth_source : string option
  ; dangerously_skip_permissions : bool
  ; agent_compaction : agent_compaction option
  ; git_author_environment : (string * string) list
  }

let default_config ~driver ~cwd =
  let profile = profile_of_driver driver in
  { driver
  ; cli_path = profile.default_command
  ; args = profile.default_args
  ; strip_env = profile.default_strip_env
  ; skills_dirs = []
  ; contributor_mode = default_contributor_mode
  ; start_effort = None
  ; cwd
  ; oauth_source = None
  ; dangerously_skip_permissions = false
  ; agent_compaction = None
  ; git_author_environment = []
  }
;;

type agent_capabilities =
  { load_session : bool
  ; resume_session : bool
  ; close_session : bool
  ; additional_directories : bool
  ; image_prompt : bool
  ; embedded_context : bool
  ; mcp_http : bool
  ; antigravity_system_prompt_append : bool
  ; antigravity_tier : string option
  }

type config_option =
  { id : string
  ; name : string
  ; category : string option
  ; current_value : string
  ; available_values : string list
  }

type session_info =
  { session_id : string
  ; current_mode_id : string option
  ; available_modes : string list
  ; current_model_id : string option
  ; reported_model_id : string option
  ; reported_effort : string option
  ; available_models : string list
  ; config_options : config_option list
  ; antigravity_tier : string option
  ; replayed_context_used : int option
  ; replayed_context_size : int option
  }

include Runtime_acp_usage

type stop_reason =
  | End_turn
  | Max_tokens
  | Max_turn_requests
  | Refusal
  | Cancelled
  | Other_stop_reason of string

let stop_reason_to_string = function
  | End_turn -> "end_turn"
  | Max_tokens -> "max_tokens"
  | Max_turn_requests -> "max_turn_requests"
  | Refusal -> "refusal"
  | Cancelled -> "cancelled"
  | Other_stop_reason s -> s
;;

let parse_stop_reason = function
  | "end_turn" -> End_turn
  | "max_tokens" -> Max_tokens
  | "max_turn_requests" -> Max_turn_requests
  | "refusal" -> Refusal
  | "cancelled" -> Cancelled
  | other -> Other_stop_reason other
;;

type prompt_block =
  | Text_block of string
  | Image_block of
      { mime_type : string
      ; base64_data : string
      }

type tool_kind =
  | Tool_read
  | Tool_edit
  | Tool_delete
  | Tool_move
  | Tool_search
  | Tool_execute
  | Tool_think
  | Tool_fetch
  | Tool_switch_mode
  | Tool_other
  | Tool_vendor_mcp
  | Tool_unknown of string
[@@deriving show, eq]

let tool_kind_of_string raw =
  let trimmed = String.trim raw in
  match String.lowercase_ascii trimmed with
  | "read" -> Tool_read
  | "edit" -> Tool_edit
  | "delete" -> Tool_delete
  | "move" -> Tool_move
  | "search" -> Tool_search
  | "execute" -> Tool_execute
  | "think" -> Tool_think
  | "fetch" -> Tool_fetch
  | "switch_mode" -> Tool_switch_mode
  | "other" -> Tool_other
  | "mcp" -> Tool_vendor_mcp
  | _ -> Tool_unknown trimmed
;;

let tool_kind_to_string = function
  | Tool_read -> "read"
  | Tool_edit -> "edit"
  | Tool_delete -> "delete"
  | Tool_move -> "move"
  | Tool_search -> "search"
  | Tool_execute -> "execute"
  | Tool_think -> "think"
  | Tool_fetch -> "fetch"
  | Tool_switch_mode -> "switch_mode"
  | Tool_other -> "other"
  | Tool_vendor_mcp -> "mcp"
  | Tool_unknown s -> s
;;

type mcp_server_qualifier =
  | Explicit_server of string
  | Implicit_mcp_kind

type host_session_tool =
  | Plan_list
  | Mcp_tool_search
  | Session_wait
  | Saved_result_read
  | Context_compaction

type tool_call_identity =
  | Mcp_tool of
      { server : mcp_server_qualifier
      ; tool_name : string
      }
  | Managed_mcp_schema_read of
      { mcp_server_name : string
      ; path : string
      }
  | Host_session_tool of
      { tool : host_session_tool
      ; name : string option
      }
  | Native_tool of
      { name : string option
      ; kind : tool_kind option
      ; read_paths : string list option
      }

type tool_call_status =
  | Tool_pending
  | Tool_in_progress
  | Tool_completed
  | Tool_failed
  | Tool_other_status of string

include Runtime_acp_media

let observed_image_prompt_mu = Stdlib.Mutex.create ()
let observed_image_prompt_tbl : (driver * string, bool) Hashtbl.t = Hashtbl.create 8

let record_observed_image_prompt ~driver ~cli_path supported =
  Stdlib.Mutex.protect observed_image_prompt_mu (fun () ->
    Hashtbl.replace observed_image_prompt_tbl (driver, String.trim cli_path) supported)
;;

let observed_image_prompt ~driver ~cli_path =
  Stdlib.Mutex.protect observed_image_prompt_mu (fun () ->
    Hashtbl.find_opt observed_image_prompt_tbl (driver, String.trim cli_path))
;;

type stream_event =
  | Text_delta of
      { text : string
      ; message_id : string option
      }
  | Media_output of media_output
  | Thought_delta of string
  | Tool_call_started of
      { tool_call_id : string
      ; title : string
      ; kind : tool_kind option
      ; status : tool_call_status
      ; raw_input : Yojson.Safe.t option
      ; identity : tool_call_identity
      }
  | Tool_call_updated of
      { tool_call_id : string
      ; title : string option
      ; kind : tool_kind option
      ; status : tool_call_status option
      ; raw_input : Yojson.Safe.t option
      ; raw_output : Yojson.Safe.t option
      ; identity : tool_call_identity option
      ; media_outputs : media_output list
      }
  | Usage_updated of
      { used : int option
      ; size : int option
      ; prompt_tokens : int option
      ; completion_tokens : int option
      ; cached_tokens : int option
      ; cached_write_tokens : int option
      ; thought_tokens : int option
      ; total_tokens : int option
      }
  | Mode_updated of string
  | Config_options_updated of config_option list

type permission_policy =
  | Allow_all
  | Allow_masc_mcp_only of
      { mcp_server_name : string
      ; allowed_tool_names : string list
      }
  | Allow_read_and_masc_mcp of
      { mcp_server_name : string
      ; allowed_tool_names : string list
      ; read_roots : read_root list
      }
  | Allow_host_image_generation
  | Deny_all

(* An absolute directory as [Unix.realpath] gives it, so a call's resolved
   path is compared with it component by component. *)
and read_root = string

let read_root_of_dir dir =
  if Filename.is_relative dir || String.contains dir '\000'
  then Error (Printf.sprintf "the read folder %S is not an absolute path" dir)
  else (
    match Unix.realpath dir with
    | exception Unix.Unix_error (error, _, _) ->
      Error (Printf.sprintf "the read folder %s: %s" dir (Unix.error_message error))
    | canonical ->
      (match (Unix.stat canonical).Unix.st_kind with
       | exception Unix.Unix_error (error, _, _) ->
         Error (Printf.sprintf "the read folder %s: %s" dir (Unix.error_message error))
       | Unix.S_DIR -> Ok canonical
       | Unix.S_REG | Unix.S_CHR | Unix.S_BLK | Unix.S_LNK | Unix.S_FIFO | Unix.S_SOCK ->
         Error (Printf.sprintf "the read folder %s is not a directory" dir)))
;;

let permission_policy_of_posture ~mcp_server_name ~allowed_tool_names ~read_roots = function
  | Runtime_native_tools.Native_none ->
    Allow_masc_mcp_only { mcp_server_name; allowed_tool_names }
  | Runtime_native_tools.Native_read ->
    Allow_read_and_masc_mcp { mcp_server_name; allowed_tool_names; read_roots }
  | Runtime_native_tools.Native_full -> Allow_all
;;

type usage_source =
  | Usage_from_acp
  | Usage_from_muse_journal of Runtime_muse_session_log.turn
  | Usage_unreadable of Runtime_muse_session_log.error

type compaction_unknown =
  | Muse_journal_unreadable of Runtime_muse_session_log.error
  | Kimi_session_record_unreadable of Runtime_kimi_session_log.error

let compaction_unknown_to_string = function
  | Muse_journal_unreadable err ->
    "Muse journal: " ^ Runtime_muse_session_log.error_to_string err
  | Kimi_session_record_unreadable err ->
    "Kimi Code session record: " ^ Runtime_kimi_session_log.error_to_string err
;;

type context_compaction =
  | Not_compacted
  | Compacted
  | Compaction_unknown of compaction_unknown

(* A compaction either record shows wins: the session lost what was sent.
   Otherwise a record that could not be read leaves it unknown. *)
let either_compaction a b =
  match a, b with
  | Compacted, (Not_compacted | Compacted | Compaction_unknown _)
  | (Not_compacted | Compaction_unknown _), Compacted -> Compacted
  | (Compaction_unknown _ as unknown), (Not_compacted | Compaction_unknown _)
  | Not_compacted, (Compaction_unknown _ as unknown) -> unknown
  | Not_compacted, Not_compacted -> Not_compacted
;;

type prompt_result =
  { session_id : string
  ; stop_reason : stop_reason
  ; text : string
  ; final_message : string
  ; thought : string
  ; media_outputs : media_output list
  ; usage : usage
  ; usage_source : usage_source
  ; context_compaction : context_compaction
  ; tool_calls_observed : int
  ; wall_duration_s : float
  }

(* What the agent was last seen doing. A prompt waits on the agent with no
   silence deadline, so when one ends without an answer this is how the
   operator learns where the agent stopped: the last frame it sent, or the last
   MASC tool call it was waiting on. *)
type agent_activity =
  | Request_sent of string
  | Agent_message
  | Agent_media_output
  | Agent_thought
  | Agent_tool_call_started of
      { title : string
      ; status : tool_call_status
      }
  | Agent_tool_call_updated of
      { title : string option
      ; status : tool_call_status option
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
  | Tool_pending -> "pending"
  | Tool_in_progress -> "in_progress"
  | Tool_completed -> "completed"
  | Tool_failed -> "failed"
  | Tool_other_status s -> s
;;

let agent_activity_to_string = function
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
      }
  | Client_closed
  | Message_over_client_limit of message_over_limit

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
  | Rpc_error { method_name; code; message; data; refusal = _ } ->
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
  | Host_turn_failed { code; message; refusal = _ } ->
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
    | Some (Retry.Signal_hard_quota { message; retry_after; resets_at }) ->
      let resets_at = Option.bind resets_at calendar_moment in
      Some (Retry.Signal_hard_quota { message; retry_after; resets_at })
    | ( Some
          ( Retry.Signal_context_overflow _
          | Retry.Signal_request_body_too_large _
          | Retry.Signal_rate_limited _
          | Retry.Signal_auth_error _
          | Retry.Signal_authorization_error _
          | Retry.Signal_provider_unavailable _ )
      | None ) as other -> other
  in
  Rpc_error { method_name; code; message; data; refusal }
;;

let image_input_unsupported_detail driver =
  Printf.sprintf
    "ACP server (%s) does not advertise promptCapabilities.image support"
    (driver_to_string driver)
;;

(* A host decodes a line as UTF-8 before it parses it, and OCaml strings carry
   no such promise. Muse Code 1.5.1 refuses the whole line for one broken byte
   anywhere in it (-32700), and Mistral Vibe 3.1.0 skips the line and answers
   nothing. Broken bytes are sent as U+FFFD ({!wire_line}). What masc measures,
   and what it looks for in a host's own record, is the text as sent. *)
let wire_text = Llm_provider.Utf8_sanitize.repair_invalid_utf8

let prompt_text_bytes blocks =
  List.fold_left
    (fun total -> function
       | Text_block text -> total + String.length (wire_text text)
       | Image_block _ -> total)
    0
    blocks
;;

let validate_prompt_images ~driver ~(capabilities : agent_capabilities) blocks =
  let images =
    List.filter_map
      (function
        | Text_block _ -> None
        | Image_block { mime_type; base64_data } ->
          Some { Runtime_official_client_tool.media_type = mime_type; base64_data })
      blocks
  in
  match images with
  | [] -> Ok ()
  | _ :: _ ->
    if not capabilities.image_prompt
    then Error (Invalid_config (image_input_unsupported_detail driver))
    else
      Runtime_official_client_tool.validate_image_inputs images
      |> Result.map_error (fun detail -> Invalid_config detail)
;;

(* The size comes first: a message the host would cut is not sent whatever
   its images are. Only text blocks count; whether agy counts an image toward
   its cut was not measured (RFC-antigravity-runs-only-on-the-acp-driver 4.3). *)
let validate_prompt_blocks ~driver ~capabilities blocks =
  match check_message_bytes driver ~message_bytes:(prompt_text_bytes blocks) with
  | Error over -> Error (Message_over_client_limit over)
  | Ok () -> validate_prompt_images ~driver ~capabilities blocks
;;

(* ── Higher-rank polymorphic JSON decoding helpers ────────────────────────── *)

type 'a json_decoder = { decode : Yojson.Safe.t -> ('a, string) result }

let json_field key = function
  | `Assoc fields -> List.assoc_opt key fields
  | _ -> None
;;

let json_string_opt key json =
  match json_field key json with
  | Some (`String s) -> Some s
  | _ -> None
;;

let json_int_opt key json =
  match json_field key json with
  | Some (`Int n) -> Some n
  | Some (`Intlit s) -> int_of_string_opt s
  | _ -> None
;;

let json_bool_or ~default key json =
  match json_field key json with
  | Some (`Bool b) -> b
  | _ -> default
;;

let json_list_opt key json =
  match json_field key json with
  | Some (`List xs) -> Some xs
  | _ -> None
;;

let parse_tool_status = function
  | "pending" -> Tool_pending
  | "in_progress" -> Tool_in_progress
  | "completed" -> Tool_completed
  | "failed" -> Tool_failed
  | other -> Tool_other_status other
;;

let parse_option_values json =
  let extract_entry item =
    match json_string_opt "value" item with
    | Some v when String.trim v <> "" -> [ v ]
    | _ ->
      (match json_list_opt "options" item with
       | Some grouped ->
         List.filter_map
           (fun sub ->
              match json_string_opt "value" sub with
              | Some v when String.trim v <> "" -> Some v
              | _ -> None)
           grouped
       | None -> [])
  in
  match json_list_opt "options" json with
  | None -> []
  | Some items -> List.concat_map extract_entry items
;;

let parse_config_option json =
  match json_string_opt "id" json, json_string_opt "currentValue" json with
  | Some id, Some current_value ->
    let name = Option.value (json_string_opt "name" json) ~default:id in
    let category = json_string_opt "category" json in
    let available_values = parse_option_values json in
    Some { id; name; category; current_value; available_values }
  | _ -> None
;;

let config_snapshot json =
  Option.map (List.filter_map parse_config_option) (json_list_opt "configOptions" json)
;;

let parse_config_options json = Option.value (config_snapshot json) ~default:[]

let is_allowed_mcp_kind = function
  | None | Some (Tool_vendor_mcp | Tool_other) -> true
  | Some
      ( Tool_read
      | Tool_edit
      | Tool_delete
      | Tool_move
      | Tool_search
      | Tool_execute
      | Tool_think
      | Tool_fetch
      | Tool_switch_mode
      | Tool_unknown _ ) -> false
;;

let is_allowed_explicit_mcp_wrapper_kind = function
  | None | Some (Tool_vendor_mcp | Tool_other | Tool_execute) -> true
  | Some
      ( Tool_read
      | Tool_edit
      | Tool_delete
      | Tool_move
      | Tool_search
      | Tool_think
      | Tool_fetch
      | Tool_switch_mode
      | Tool_unknown _ ) -> false
;;

let is_read_only_tool_kind = function
  | Some (Tool_read | Tool_search | Tool_think) -> true
  | Some
      ( Tool_edit
      | Tool_delete
      | Tool_move
      | Tool_execute
      | Tool_fetch
      | Tool_switch_mode
      | Tool_other
      | Tool_vendor_mcp
      | Tool_unknown _ )
  | None -> false
;;

(* Partial-order security-restriction join for monotonic tool-kind merging:
   - [Branch_read_only]: [Tool_read] < ({!Tool_search}, {!Tool_think})
     ([Tool_read] additionally permits managed schema reads).
   - [Branch_mcp]: [Tool_vendor_mcp] < [Tool_other] < [Tool_execute]
     (progressively narrower MCP authorization predicates).
   - [Branch_restricted]: Edit/Delete/Move/Fetch/Switch_mode < Unknown —
     a native tool of these kinds is denied and effect-fenced everywhere.
     [Tool_unknown] is never admitted, so it ranks above the others: a
     conflict {!merge_tool_call_wire} marks on an [edit] frame is not lost
     (an MCP tool named by the host's tool-name field is admitted under every
     other kind, see {!kind_admits_mcp_identifier}).
   Merging within a branch takes the more restrictive kind; any cross-branch
   conflict (empty policy intersection, e.g. Read+Execute, Read+Other,
   Execute+Read) escalates to [Tool_unknown "conflict:<prior>-><incoming>"].
   Thus for every non-empty pair [(Some p, Some i)], every authorization
   predicate P satisfies [P(merge(Some p, Some i)) => P(Some p) && P(Some i)]. *)
type tool_kind_branch =
  | Branch_read_only
  | Branch_mcp
  | Branch_restricted

let branch_of_tool_kind = function
  | Tool_read | Tool_search | Tool_think -> Branch_read_only
  | Tool_vendor_mcp | Tool_other | Tool_execute -> Branch_mcp
  | Tool_edit | Tool_delete | Tool_move | Tool_fetch | Tool_switch_mode | Tool_unknown _ ->
    Branch_restricted
;;

(* [Tool_unknown] ranks above the other restricted
   kinds, so a conflict mark survives a merge with an [edit] frame. *)
let within_branch_rank = function
  | Tool_read -> 0
  | Tool_search | Tool_think -> 1
  | Tool_vendor_mcp -> 0
  | Tool_other -> 1
  | Tool_execute -> 2
  | Tool_edit | Tool_delete | Tool_move | Tool_fetch | Tool_switch_mode -> 3
  | Tool_unknown _ -> 4
;;

let merge_tool_kind ~(prior : tool_kind option) ~(incoming : tool_kind option)
  : tool_kind option
  =
  match prior, incoming with
  | None, inc -> inc
  | (Some _ as prev), None -> prev
  | Some p, Some i ->
    if equal_tool_kind p i
    then Some p
    else (
      match branch_of_tool_kind p, branch_of_tool_kind i with
      | Branch_restricted, (Branch_read_only | Branch_mcp) -> Some p
      | (Branch_read_only | Branch_mcp), Branch_restricted -> Some i
      | Branch_read_only, Branch_read_only
      | Branch_mcp, Branch_mcp
      | Branch_restricted, Branch_restricted ->
        if within_branch_rank i > within_branch_rank p then Some i else Some p
      | Branch_read_only, Branch_mcp | Branch_mcp, Branch_read_only ->
        Some
          (Tool_unknown
             (Printf.sprintf
                "conflict:%s->%s"
                (tool_kind_to_string p)
                (tool_kind_to_string i))))
;;

let trim_nonempty_opt = function
  | Some s ->
    let trimmed = String.trim s in
    if trimmed = "" then None else Some trimmed
  | None -> None
;;

let first_non_empty_json_string keys json =
  List.find_map
    (fun key -> trim_nonempty_opt (json_string_opt key json))
    keys
;;

let index_of_sub ~needle haystack =
  let h_len = String.length haystack in
  let n_len = String.length needle in
  if n_len = 0 || n_len > h_len
  then None
  else (
    let rec scan i =
      if i > h_len - n_len
      then None
      else if String.sub haystack i n_len = needle
      then Some i
      else scan (i + 1)
    in
    scan 0)
;;

(* What Mistral Vibe says in [_meta.checkpoint_kind] of a tool call that stands
   for a checkpoint of its session and not for a tool. *)
type checkpoint =
  | Compaction_checkpoint
  | Other_checkpoint of string
[@@deriving eq]

let checkpoint_of_string = function
  | "compaction" -> Compaction_checkpoint
  | other -> Other_checkpoint other
;;

type tool_call_wire =
  { tool_call_id : string
  ; title : string option
  ; name : string option
  ; kind : tool_kind option
  ; meta_server_name : string option
  ; meta_tool_name : string option
  ; checkpoint : checkpoint option
  ; raw_input : Yojson.Safe.t option
  ; locations : string list
  }

(* The structured proxy name Antigravity carries for its MCP call.
   Downstream branches on the closed sum, never on the wire string. *)
type antigravity_proxy_call =
  | Call_mcp_tool
  | Not_call_mcp_tool

let call_mcp_tool_name = "call_mcp_tool"

let antigravity_proxy_call_of_wire (wire : tool_call_wire) : antigravity_proxy_call =
  let candidate =
    match wire.meta_tool_name with
    | Some _ as candidate -> candidate
    | None -> (match wire.name with Some _ as candidate -> candidate | None -> wire.title)
  in
  match candidate with Some name when String.equal name call_mcp_tool_name -> Call_mcp_tool | _ -> Not_call_mcp_tool

let grok_tool_meta_key = "x.ai/tool"

(* The native tool through which Grok Build calls an MCP tool. *)
let grok_use_tool_name = Runtime_grok_home.host_tool_name Runtime_grok_home.Use_tool

(* The kind a Grok [use_tool] keeps when MASC cannot read it as an MCP
   call, so no kind the host sent can make it pass as a read. *)
let grok_unread_use_tool_kind = "use_tool:unread"

let parse_tool_call_wire (json : Yojson.Safe.t) : tool_call_wire =
  let tool_call_id =
    Option.value (trim_nonempty_opt (json_string_opt "toolCallId" json)) ~default:""
  in
  let title = trim_nonempty_opt (json_string_opt "title" json) in
  let name = trim_nonempty_opt (json_string_opt "name" json) in
  let kind = Option.map tool_kind_of_string (trim_nonempty_opt (json_string_opt "kind" json)) in
  let meta = json_field "_meta" json in
  let meta_server_name =
    Option.bind
      meta
      (first_non_empty_json_string [ "server_name"; "serverName"; "mcp_server"; "mcpServer" ])
  in
  (* Grok Build names the tool in [_meta."x.ai/tool".name] on the tool_call,
     its updates and the permission frame (grok 1.0.92, 2026-11-30). *)
  let grok_tool_meta = Option.bind meta (json_field grok_tool_meta_key) in
  let meta_tool_name =
    match Option.bind meta (first_non_empty_json_string [ "tool_name"; "toolName" ]) with
    | Some _ as named -> named
    | None -> Option.bind grok_tool_meta (first_non_empty_json_string [ "name" ])
  in
  let checkpoint =
    Option.bind meta (first_non_empty_json_string [ "checkpoint_kind" ])
    |> Option.map checkpoint_of_string
  in
  let raw_input =
    match json_field "rawInput" json with
    | Some _ as v -> v
    | None -> json_field "args" json
  in
  (* Grok Build sends the tool's input bare on the tool_call and adds the
     input's type as [variant] on the updates and the permission frame
     ({"variant": "UseTool", "tool_name": ..., "tool_input": ...} after
     {"tool_name": ..., "tool_input": ...}). The tag names the shape and is
     not an input, so it is read off here; left in, every Grok call would
     look like two frames disagreeing on the input. *)
  let raw_input =
    match grok_tool_meta, raw_input with
    | Some _, Some (`Assoc fields) ->
      Some (`Assoc (List.filter (fun (key, _) -> not (String.equal key "variant")) fields))
    | Some _, (Some _ | None) | None, (Some _ | None) -> raw_input
  in
  let locations =
    match json_list_opt "locations" json with
    | None -> []
    | Some entries ->
      List.filter_map
        (fun item -> trim_nonempty_opt (json_string_opt "path" item))
        entries
  in
  { tool_call_id
  ; title
  ; name
  ; kind
  ; meta_server_name
  ; meta_tool_name
  ; checkpoint
  ; raw_input
  ; locations
  }
;;

let is_non_empty_raw_input = function
  | None | Some (`Assoc []) | Some `Null -> false
  | Some _ -> true
;;

let has_ascii_whitespace s =
  String.exists (function ' ' | '\t' | '\n' | '\r' -> true | _ -> false) s
;;

let string_opt_conflicts prev inc =
  match prev, inc with
  | Some p, Some i -> not (String.equal p i)
  | Some _, None | None, (Some _ | None) -> false
;;

let mcp_title_identifier_conflicts prev inc =
  match prev, inc with
  | Some p, Some i ->
    (not (String.equal p i))
    && (not (has_ascii_whitespace p))
    && not (has_ascii_whitespace i)
  | Some _, None | None, (Some _ | None) -> false
;;

let raw_input_conflicts prev inc =
  if is_non_empty_raw_input prev && is_non_empty_raw_input inc
  then (
    match prev, inc with
    | Some p, Some i -> not (Yojson.Safe.equal (Yojson.Safe.sort p) (Yojson.Safe.sort i))
    | (Some _ | None), (Some _ | None) -> false)
  else false
;;

(* Monotonic merge: first-observed identity fields (meta_server_name,
   meta_tool_name, name, title, non-empty raw_input) are immutable, while [kind]
   follows {!merge_tool_kind}'s security-restriction lattice so neither a later
   downgrade (e.g. Execute -> Read) nor an initial placeholder (e.g. Other ->
   Execute/Edit) can weaken policy enforcement. Missing fields may still be
   enriched and locations are unioned. Any conflicting non-empty structured
   identity field ([name], [_meta.server_name], [_meta.tool_name],
   [_meta.checkpoint_kind], key-order-insensitive [raw_input]), a [name] that
   differs from the other frame's
   [_meta.tool_name] (either order), conflicting whitespace-free MCP identifier [title]
   (under any MCP- or wrapper-eligible kind including [Tool_execute] for
   Antigravity [mcp(<srv>/<tool>)], while preserving live ACP human-display
   title progress such as [kimi acp 2.7.2] "Read" -> "Reading hello.txt"), or
   late introduction of a differing structured name after an identifier-like
   [title] escalates [kind] to [Tool_unknown "conflict:identity"]. *)
let merge_tool_call_wire ~(prior : tool_call_wire) ~(incoming : tool_call_wire) : tool_call_wire =
  let keep_first prev inc = match prev with Some _ -> prev | None -> inc in
  let has_structured_tool_name =
    Option.is_some prior.meta_tool_name
    || Option.is_some incoming.meta_tool_name
    || Option.is_some prior.name
    || Option.is_some incoming.name
  in
  let merged_kind = merge_tool_kind ~prior:prior.kind ~incoming:incoming.kind in
  (* A host's tool name names an MCP call under any kind the client knows
     ([kind_admits_mcp_identifier]), so one that arrives after an
     identifier-like title and differs from it conflicts under every kind. *)
  let structured_name_introduced_conflict =
    Option.is_none prior.name
    && Option.is_none prior.meta_tool_name
    &&
    match prior.title with
    | Some p when not (has_ascii_whitespace p) ->
      let differs = function
        | Some s -> not (String.equal p s)
        | None -> false
      in
      differs incoming.name || differs incoming.meta_tool_name
    | Some _ | None -> false
  in
  (* The host writes both [name] and [_meta.tool_name], and
     {!classify_tool_call} reads [_meta.tool_name] first. If one frame's
     [name] differs from another frame's [_meta.tool_name], the later frame
     would switch which tool the call is judged as. So the two fields
     conflict across frames in either order. *)
  let cross_field_name_conflict =
    string_opt_conflicts prior.name incoming.meta_tool_name
    || string_opt_conflicts prior.meta_tool_name incoming.name
  in
  let checkpoint_conflict =
    match prior.checkpoint, incoming.checkpoint with
    | Some prior, Some incoming -> not (equal_checkpoint prior incoming)
    | Some _, None | None, (Some _ | None) -> false
  in
  (* Decides when two frames of one call disagree on
     which tool runs. A conflict sets [kind] to [Tool_unknown], so the call
     classifies as a native tool that only [Allow_all] admits. *)
  let identity_conflict =
    string_opt_conflicts prior.name incoming.name
    || string_opt_conflicts prior.meta_server_name incoming.meta_server_name
    || string_opt_conflicts prior.meta_tool_name incoming.meta_tool_name
    || cross_field_name_conflict
    || checkpoint_conflict
    || raw_input_conflicts prior.raw_input incoming.raw_input
    || structured_name_introduced_conflict
    || ((not has_structured_tool_name)
        && is_allowed_explicit_mcp_wrapper_kind merged_kind
        && mcp_title_identifier_conflicts prior.title incoming.title)
  in
  let raw_input =
    if is_non_empty_raw_input prior.raw_input
    then prior.raw_input
    else if is_non_empty_raw_input incoming.raw_input
    then incoming.raw_input
    else keep_first prior.raw_input incoming.raw_input
  in
  let locations =
    prior.locations
    @ List.filter (fun p -> not (List.mem p prior.locations)) incoming.locations
  in
  let kind =
    if identity_conflict
    then merge_tool_kind ~prior:merged_kind ~incoming:(Some (Tool_unknown "conflict:identity"))
    else merged_kind
  in
  { tool_call_id =
      if prior.tool_call_id <> "" then prior.tool_call_id else incoming.tool_call_id
  ; title = keep_first prior.title incoming.title
  ; name = keep_first prior.name incoming.name
  ; kind
  ; meta_server_name = keep_first prior.meta_server_name incoming.meta_server_name
  ; meta_tool_name = keep_first prior.meta_tool_name incoming.meta_tool_name
  ; checkpoint = keep_first prior.checkpoint incoming.checkpoint
  ; raw_input
  ; locations
  }
;;

let canonical_managed_schema_file ~schema_dir raw_path =
  if String.trim raw_path = ""
     || Filename.is_relative raw_path
     || String.contains raw_path '\000'
  then None
  else (
    try
      let canonical = Unix.realpath raw_path in
      let stat = Unix.lstat canonical in
      let base = Filename.basename canonical in
      if stat.Unix.st_kind = Unix.S_REG
         && String.equal (Filename.dirname canonical) schema_dir
         && Runtime_antigravity_policy.path_is_within ~root:schema_dir canonical
         && (not (String.equal canonical schema_dir))
         && (Filename.check_suffix base ".json" || String.equal base "instructions.md")
      then Some canonical
      else None
    with
    | Unix.Unix_error _ -> None)
;;

let schema_read_path_keys =
  [ "Path"
  ; "path"
  ; "file_path"
  ; "filePath"
  ; "AbsolutePath"
  ; "absolute_path"
  ; "target_file"
  ; "TargetFile"
  ; "DirectoryPath"
  ; "directory_path"
  ; "SearchPath"
  ; "search_path"
  ]
;;

let extract_schema_read_paths (wire : tool_call_wire) =
  let raw_input_paths =
    match wire.raw_input with
    | None -> Ok []
    | Some (`Assoc []) -> Ok []
    | Some (`Assoc fields) ->
      let matched =
        List.filter_map
          (fun (k, v) ->
             if List.mem k schema_read_path_keys
             then Some v
             else None)
          fields
      in
      if matched = []
      then Error ()
      else (
        let parsed =
          List.map
            (function
              | `String s when String.trim s <> "" -> Some s
              | _ -> None)
            matched
        in
        if List.for_all Option.is_some parsed
        then Ok (List.filter_map Fun.id parsed)
        else Error ())
    | Some _ -> Error ()
  in
  match raw_input_paths with
  | Error () -> None
  | Ok input_paths ->
    let combined = wire.locations @ input_paths in
    if combined = [] then None else Some combined
;;

(* Explicit [mcp(<server>/<tool>)] or [mcp(<server>:<tool>)] wrapper emitted by
   Antigravity ACP (including with [kind = "execute"]). *)
let parse_explicit_mcp_wrapper candidate =
  let trimmed = String.trim candidate in
  let len = String.length trimmed in
  if len > 5
     && not (has_ascii_whitespace trimmed)
     && String.starts_with ~prefix:"mcp(" trimmed
     && trimmed.[len - 1] = ')'
  then (
    let inner = String.sub trimmed 4 (len - 5) in
    let split_at sep =
      match String.index_opt inner sep with
      | Some idx when idx > 0 && idx + 1 < String.length inner ->
        let srv = String.sub inner 0 idx in
        let tool = String.sub inner (idx + 1) (String.length inner - idx - 1) in
        if String.contains srv '/'
           || String.contains srv ':'
           || String.contains tool '/'
           || String.contains tool ':'
           || String.contains tool '('
           || String.contains tool ')'
        then None
        else Some (Mcp_tool { server = Explicit_server srv; tool_name = tool })
      | _ -> None
    in
    match split_at '/' with
    | Some _ as m -> m
    | None -> split_at ':')
  else None
;;

let driver_allows_mcp_syntax driver syntax =
  let profile = profile_of_driver driver in
  List.exists (equal_mcp_identifier_syntax syntax) profile.mcp_identifier_syntaxes
;;

let accept_syntax_or_warn ~driver ~syntax ~candidate parsed =
  if driver_allows_mcp_syntax driver syntax
  then Some parsed
  else (
    Log.Runtime_agent.warn
      "rejecting cross-driver ACP MCP identifier %S (syntax %s not declared for driver %s)"
      candidate
      (show_mcp_identifier_syntax syntax)
      (driver_to_string driver);
    None)
;;

let match_mcp_identifier_syntax ?mcp_server_name ~(kind : tool_kind option) trimmed syntax =
  match syntax with
  | Mcp_call_wrapper | Mcp_paren_wrapper | Grok_use_tool_wrapper -> None
  | Mcp_double_underscore ->
    if String.starts_with ~prefix:"mcp__" trimmed
    then (
      let rest = String.sub trimmed 5 (String.length trimmed - 5) in
      match index_of_sub ~needle:"__" rest with
      | Some idx when idx > 0 && idx + 2 < String.length rest ->
        let srv = String.sub rest 0 idx in
        let tool = String.sub rest (idx + 2) (String.length rest - idx - 2) in
        Some (Mcp_tool { server = Explicit_server srv; tool_name = tool })
      | Some _ | None -> None)
    else None
  | Mcp_dot_prefix ->
    if String.starts_with ~prefix:"mcp_" trimmed
    then (
      let rest = String.sub trimmed 4 (String.length trimmed - 4) in
      match String.index_opt rest '.' with
      | Some idx when idx > 0 && idx + 1 < String.length rest ->
        let srv = String.sub rest 0 idx in
        let tool = String.sub rest (idx + 1) (String.length rest - idx - 1) in
        Some (Mcp_tool { server = Explicit_server srv; tool_name = tool })
      | Some _ | None -> None)
    else None
  | Mcp_underscore_prefix ->
    if String.starts_with ~prefix:"mcp_" trimmed
    then (
      let rest = String.sub trimmed 4 (String.length trimmed - 4) in
      match mcp_server_name with
      | Some expected_srv
        when expected_srv <> ""
             && String.starts_with ~prefix:(expected_srv ^ "_") rest
             && String.length rest > String.length expected_srv + 1 ->
        let prefix_len = String.length expected_srv + 1 in
        let tool = String.sub rest prefix_len (String.length rest - prefix_len) in
        Some (Mcp_tool { server = Explicit_server expected_srv; tool_name = tool })
      | Some _ | None -> None)
    else None
  | Server_underscore_prefix ->
    (match mcp_server_name with
     | Some expected_srv
       when expected_srv <> ""
            && String.starts_with ~prefix:(expected_srv ^ "_") trimmed
            && String.length trimmed > String.length expected_srv + 1 ->
       let prefix_len = String.length expected_srv + 1 in
       let tool = String.sub trimmed prefix_len (String.length trimmed - prefix_len) in
       Some (Mcp_tool { server = Explicit_server expected_srv; tool_name = tool })
     | Some _ | None -> None)
  | Implicit_vendor_mcp_kind ->
    (match kind with
     | Some Tool_vendor_mcp ->
       Some (Mcp_tool { server = Implicit_mcp_kind; tool_name = trimmed })
     | Some
         ( Tool_read
         | Tool_edit
         | Tool_delete
         | Tool_move
         | Tool_search
         | Tool_execute
         | Tool_think
         | Tool_fetch
         | Tool_switch_mode
         | Tool_other
         | Tool_unknown _ )
     | None -> None)
;;

let parse_qualified_mcp_identifier ~driver ?mcp_server_name ~(kind : tool_kind option) candidate =
  let trimmed = String.trim candidate in
  if trimmed = "" || has_ascii_whitespace trimmed || String.starts_with ~prefix:"mcp(" trimmed
  then None
  else (
    let profile = profile_of_driver driver in
    let explicit_declared =
      List.filter
        (fun s -> not (equal_mcp_identifier_syntax s Implicit_vendor_mcp_kind))
        profile.mcp_identifier_syntaxes
    in
    match
      List.find_map
        (match_mcp_identifier_syntax ?mcp_server_name ~kind trimmed)
        explicit_declared
    with
    | Some _ as matched -> matched
    | None ->
      (* Warn and fail closed on unambiguous cross-driver MCP prefixes
         (mcp__, mcp_<srv>., mcp_<srv>_) BEFORE considering
         [Implicit_vendor_mcp_kind] so foreign-driver prefixes paired with
         [kind = "mcp"] cannot silently skip the cross-driver warning. *)
      let explicit_cross_driver_syntaxes =
        [ Mcp_double_underscore; Mcp_dot_prefix; Mcp_underscore_prefix ]
      in
      let matched_cross_driver =
        List.fold_left
          (fun matched syntax ->
             if not (driver_allows_mcp_syntax driver syntax)
             then (
               match match_mcp_identifier_syntax ?mcp_server_name ~kind trimmed syntax with
               | Some _ ->
                 Log.Runtime_agent.warn
                   "rejecting cross-driver ACP MCP identifier %S (syntax %s not declared for driver %s)"
                   trimmed
                   (show_mcp_identifier_syntax syntax)
                   (driver_to_string driver);
                 true
               | None -> matched)
             else matched)
          false
          explicit_cross_driver_syntaxes
      in
      if matched_cross_driver
      then None
      else if driver_allows_mcp_syntax driver Implicit_vendor_mcp_kind
      then match_mcp_identifier_syntax ?mcp_server_name ~kind trimmed Implicit_vendor_mcp_kind
      else None)
;;

(* Where a frame's MCP identifier was read. The host fills [_meta.tool_name]
   and [name] with the name it registered the tool under. It writes [title]
   for display, often from the call's arguments ("Reading <path>",
   "bash: <command>"), so the model can shape it. *)
type identifier_field =
  | Host_tool_name of string
  | Display_title of string

let identifier_text = function
  | Host_tool_name text | Display_title text -> text
;;

(* Whether a frame of [kind] may name an MCP tool through [field]. A title
   needs the kind hosts give an MCP call ({!is_allowed_mcp_kind}): a native
   tool whose title reads like an MCP name still carries the native tool's
   kind. A host's tool name needs only a kind the client knows, because a
   host may kind an MCP tool by what the tool does. muse acp asked permission
   for MASC's keeper_artifact_read and Read with kind [read], for
   keeper_memory_search, keeper_capability_search, masc_board_search and Grep
   with kind [search], and for Write with kind [edit] (56 frames, 2026-11-26
   and 27). [Tool_unknown] is also the mark of a conflict
   {!merge_tool_call_wire} found, so it never admits.
   This decides which kinds may carry an MCP call. *)
let kind_admits_mcp_identifier ~kind = function
  | Display_title _ -> is_allowed_mcp_kind kind
  | Host_tool_name _ ->
    (match kind with
     | None
     | Some
         ( Tool_read
         | Tool_edit
         | Tool_delete
         | Tool_move
         | Tool_search
         | Tool_execute
         | Tool_think
         | Tool_fetch
         | Tool_switch_mode
         | Tool_other
         | Tool_vendor_mcp ) -> true
     | Some (Tool_unknown _) -> false)
;;

(* Mistral Vibe's own names in [_meta.tool_name] for the tools that stay inside
   its session (vibe 3.1.0, 2026-12-23). It names an MCP tool after its server,
   and below [Native_full] the allowlist admits MASC's server alone
   ({!vibe_enabled_tools}), so no other tool carries one of these names there. *)
let vibe_session_tool_of_name = function
  | "vibe.todo" -> Some Plan_list
  | "search_tool_functions" -> Some Mcp_tool_search
  | "self.sleep" | "self.wait" -> Some Session_wait
  | _ -> None
;;

(* Grok Build asks before its plan list ([todo_write], kind think) and its
   MCP tool search ([search_tool], kind other) once an [ask] rule applies
   (Runtime_grok_home, grok 1.0.92, 2026-11-30). Neither reads a file, runs a
   command or reaches the network; [search_tool] reads the schemas of the MCP
   servers the session has. Mistral Vibe reports the same tools with kind
   other, and its own compaction as a checkpoint with kind think.
   Only the host's structured name in [_meta] counts, and only with no kind,
   think or other: a kind that reads, edits, runs or fetches, or the conflict
   mark [Tool_unknown], leaves the call native. The kind alone says nothing:
   Vibe's sub-agents are think too. Muse Code's compaction carries no such
   name ({!report_muse_compactions}). *)
let host_session_tool_of_wire ~driver (wire : tool_call_wire) =
  match wire.kind with
  | None | Some (Tool_think | Tool_other) ->
    (match driver with
     | Grok_build ->
       (match Option.bind wire.meta_tool_name Runtime_grok_home.host_tool_of_name with
        | Some Runtime_grok_home.Todo_write -> Some Plan_list
        | Some Runtime_grok_home.Search_tool -> Some Mcp_tool_search
        | Some Runtime_grok_home.(Use_tool | Read_file | Grep | Image_gen) | None -> None)
     | Mistral_vibe ->
       (match wire.checkpoint, wire.meta_tool_name with
        | Some Compaction_checkpoint, None when Option.is_none wire.name ->
          Some Context_compaction
        | None, Some tool_name -> vibe_session_tool_of_name tool_name
        | Some (Compaction_checkpoint | Other_checkpoint _), (Some _ | None) | None, None ->
          None)
     | Antigravity | Kimi_code | Muse_code -> None)
  | Some
      ( Tool_read
      | Tool_edit
      | Tool_delete
      | Tool_move
      | Tool_search
      | Tool_execute
      | Tool_fetch
      | Tool_switch_mode
      | Tool_vendor_mcp
      | Tool_unknown _ ) -> None
;;

(* A path a [Native_read] host may read: absolute, resolvable, and inside
   one of its folders once resolved, so a link or [..] that leads out is
   refused. A relative path or one that does not resolve is refused: MASC
   cannot tell what the host would open. *)
let read_path_within ~read_roots raw =
  (not (Filename.is_relative raw))
  && (not (String.contains raw '\000'))
  &&
  match Unix.realpath raw with
  | exception Unix.Unix_error _ -> false
  | canonical ->
    List.exists
      (fun root -> Runtime_antigravity_policy.path_is_within ~root canonical)
      read_roots
;;

let is_file_read (wire : tool_call_wire) =
  match wire.name with
  | None | Some "read_file" -> Option.equal equal_tool_kind wire.kind (Some Tool_read)
  | Some _ -> false
;;

(* A read of what the host itself saved for its session: every path the call
   names is a file inside [saved_results_root], once links and [..] are
   resolved. A call that names an MCP server is that server's. *)
let reads_saved_results ~saved_results_root (wire : tool_call_wire) =
  match saved_results_root with
  | Some root when is_file_read wire && Option.is_none wire.meta_server_name ->
    (match extract_schema_read_paths wire with
     | Some (_ :: _ as paths) -> List.for_all (read_path_within ~read_roots:[ root ]) paths
     | Some [] | None -> false)
  | Some _ | None -> false
;;

let classify_tool_call
      ~driver
      ?managed_schema_root
      ?saved_results_root
      ?mcp_server_name
      (wire : tool_call_wire)
  : tool_call_identity
  =
  let fallback () =
    let name =
      match wire.meta_tool_name with
      | Some _ as n -> n
      | None ->
        (match wire.name with
         | Some _ as n -> n
         | None -> wire.title)
    in
    Native_tool { name; kind = wire.kind; read_paths = extract_schema_read_paths wire }
  in
  (* The proxy name Antigravity carries for its structured MCP call.
     Parsed once to a closed sum; downstream branches never compare the
     wire string again. *)
  let is_call_mcp_tool = antigravity_proxy_call_of_wire wire = Call_mcp_tool in
  (* 0. Grok Build's [use_tool] (see the Grok_build profile): the host names
        the MCP tool as [<server>__<tool>] in [rawInput.tool_name]. Only a
        frame whose [_meta."x.ai/tool".name] is [use_tool] and only under a
        driver that declares the wrapper is read this way. [rawInput.tool_name]
        is the call's identity; {!merge_tool_call_wire} marks frames that
        disagree on it. The title is checked only as the frames' merge kept
        it, which is the first frame's: it catches a lone permission frame
        whose title names another tool. A call that is not read as an MCP
        tool stays a native [use_tool] of kind [Tool_unknown], which only
        [Allow_all] admits, whatever kind the host sent.
        This decides which server and tool a Grok MCP call
        is judged as. The host's tool name is [_meta.tool_name] or
        [_meta.toolName] when present, else [_meta."x.ai/tool".name]
        ({!parse_tool_call_wire}); Grok sends the last. *)
  let is_grok_use_tool =
    driver_allows_mcp_syntax driver Grok_use_tool_wrapper
    && (match wire.meta_tool_name with
        | Some name -> Runtime_grok_home.host_tool_of_name name = Some Runtime_grok_home.Use_tool
        | None -> false)
  in
  (* -1. A host tool that touches only the host's own session
         ({!host_session_tool_of_wire}). *)
  match host_session_tool_of_wire ~driver wire with
  | Some tool -> Host_session_tool { tool; name = wire.meta_tool_name }
  | None ->
  if reads_saved_results ~saved_results_root wire
  then Host_session_tool { tool = Saved_result_read; name = wire.name }
  else
  if is_grok_use_tool
  then (
    let qualified =
      Option.bind wire.raw_input (first_non_empty_json_string [ "tool_name" ])
    in
    let title_agrees qualified =
      match wire.title with
      | None -> true
      | Some title -> String.equal title grok_use_tool_name || String.equal title qualified
    in
    let unread () =
      Native_tool
        { name = Some grok_use_tool_name
        ; kind = Some (Tool_unknown grok_unread_use_tool_kind)
        ; read_paths = extract_schema_read_paths wire
        }
    in
    match qualified with
    | Some qualified
      when is_allowed_explicit_mcp_wrapper_kind wire.kind
           && (not (has_ascii_whitespace qualified))
           && title_agrees qualified ->
      (match index_of_sub ~needle:"__" qualified with
       | Some idx when idx > 0 && idx + 2 < String.length qualified ->
         let srv = String.sub qualified 0 idx in
         let tool_name = String.sub qualified (idx + 2) (String.length qualified - idx - 2) in
         Mcp_tool { server = Explicit_server srv; tool_name }
       | Some _ | None -> unread ())
    | Some _ | None -> unread ())
  else if is_call_mcp_tool
  then (
    if not (driver_allows_mcp_syntax driver Mcp_call_wrapper)
    then (
      Log.Runtime_agent.warn
        "rejecting cross-driver call_mcp_tool wrapper under driver %s"
        (driver_to_string driver);
      fallback ())
    else if not (is_allowed_explicit_mcp_wrapper_kind wire.kind)
    then fallback ()
    else (
      let server =
        Option.bind
          wire.raw_input
          (first_non_empty_json_string
             [ "ServerName"; "serverName"; "server_name"; "mcp_server" ])
      in
      let tool =
        Option.bind
          wire.raw_input
          (first_non_empty_json_string [ "ToolName"; "toolName"; "tool_name"; "name" ])
      in
      match server, tool with
      | Some srv, Some tool_name
        when (not (has_ascii_whitespace srv))
             && not (has_ascii_whitespace tool_name)
             && (match wire.meta_server_name with
                 | None -> true
                 | Some meta_srv -> String.equal meta_srv srv) ->
        Mcp_tool { server = Explicit_server srv; tool_name }
      | _ -> fallback ()))
  else (
    (* 2. Structured [_meta] server identity: whenever [_meta] names a server,
          NEVER fall through to [Implicit_mcp_kind] so a foreign server cannot
          bypass server checks by omitting [_meta.tool_name]. *)
    match wire.meta_server_name with
    | Some srv ->
      let candidate_tool =
        let pick_non_empty = function
          | Some s ->
            let t = String.trim s in
            if t <> "" && not (has_ascii_whitespace t) then Some t else None
          | None -> None
        in
        match
          pick_non_empty wire.meta_tool_name, pick_non_empty wire.name, pick_non_empty wire.title
        with
        | Some tool, _, _ | None, Some tool, _ -> Some (Host_tool_name tool)
        | None, None, Some tool -> Some (Display_title tool)
        | None, None, None -> None
      in
      (* Admits [_meta.server_name]'s server for any
         driver. No recorded host sends that field. *)
      (match candidate_tool with
       | Some field when kind_admits_mcp_identifier ~kind:wire.kind field ->
         Mcp_tool { server = Explicit_server srv; tool_name = identifier_text field }
       | Some _ | None -> fallback ())
    | None ->
      (* 3. Read-only lazy MCP schema read strictly targeting a single direct
            child file inside this client's MASC-owned
            [<gemini_dir>/antigravity-cli/mcp/<server>] folder. *)
      let schema_read =
        match managed_schema_root with
        | Some (srv, schema_dir) when is_file_read wire ->
          (match extract_schema_read_paths wire with
           | None -> None
           | Some paths ->
             let canonicalized =
               List.map (canonical_managed_schema_file ~schema_dir) paths
             in
             (match canonicalized with
              | Some first :: rest
                when List.for_all
                       (function
                         | Some p -> String.equal p first
                         | None -> false)
                       rest ->
                Some (Managed_mcp_schema_read { mcp_server_name = srv; path = first })
              | Some _ :: _ | None :: _ | [] -> None))
        | Some _ | None -> None
      in
      (match schema_read with
       | Some id -> id
       | None ->
         (* 4. Driver-scoped protocol-qualified MCP tool identifiers:
               4a. Explicit [mcp(<srv>/<tool>)] / [mcp(<srv>:<tool>)] wrapper
                   (Antigravity only, permitted across None/mcp/other/execute).
               4b. Driver-declared qualified identifiers gated strictly on
                   [kind_admits_mcp_identifier] and
                   [driver_profile.mcp_identifier_syntaxes]. *)
         let field =
           match wire.meta_tool_name, wire.name, wire.title with
           | Some text, _, _ | None, Some text, _ -> Some (Host_tool_name text)
           | None, None, Some text -> Some (Display_title text)
           | None, None, None -> None
         in
         let candidate = Option.map identifier_text field in
         (match Option.bind candidate parse_explicit_mcp_wrapper with
          | Some id ->
            if is_allowed_explicit_mcp_wrapper_kind wire.kind
            then (
              let cand_str = Option.value candidate ~default:"" in
              match accept_syntax_or_warn ~driver ~syntax:Mcp_paren_wrapper ~candidate:cand_str id with
              | Some accepted -> accepted
              | None -> fallback ())
            else fallback ()
          | None ->
            (* A driver-qualified name becomes an MCP
               call here. *)
            (match field with
             | Some field when kind_admits_mcp_identifier ~kind:wire.kind field ->
               (match
                  parse_qualified_mcp_identifier
                    ~driver
                    ?mcp_server_name
                    ~kind:wire.kind
                    (identifier_text field)
                with
                | Some id -> id
                | None -> fallback ())
             | Some _ | None -> fallback ()))))
;;

let classify_tool_call_json
      ~driver
      ?managed_schema_root
      ?saved_results_root
      ?mcp_server_name
      json
  =
  parse_tool_call_wire json
  |> classify_tool_call ~driver ?managed_schema_root ?saved_results_root ?mcp_server_name
;;

let is_acp_image_generation_tool_name raw =
  match String.lowercase_ascii (String.trim raw) with
  | "image_generation"
  | "generate_image"
  | "image_gen"
  | "create_image"
  | "dall_e"
  | "imagen" -> true
  | _ -> false
;;

let acp_tool_identity_emits_generated_media = function
  | Mcp_tool _ | Managed_mcp_schema_read _ | Host_session_tool _ -> false
  | Native_tool { name = Some name; _ } -> is_acp_image_generation_tool_name name
  | Native_tool { name = None; _ } -> false
;;

(* A host's own image tool under [Allow_host_image_generation]: a native tool
   named as one ({!is_acp_image_generation_tool_name}) whose frames carry no
   kind or [other]. Grok Build 1.0.92 asked for [image_gen] with kind
   [other] (2026-11-30). A kind that reads, edits, deletes, moves, runs or
   fetches, or the conflict mark [Tool_unknown], is not an image call. *)
let is_host_image_generation_call = function
  | Native_tool { name = Some name; kind = None | Some Tool_other; _ } ->
    is_acp_image_generation_tool_name name
  | Native_tool
      { name = Some _
      ; kind =
          Some
            ( Tool_read
            | Tool_edit
            | Tool_delete
            | Tool_move
            | Tool_search
            | Tool_execute
            | Tool_think
            | Tool_fetch
            | Tool_switch_mode
            | Tool_vendor_mcp
            | Tool_unknown _ )
      ; _
      }
  | Native_tool { name = None; _ }
  | Mcp_tool _
  | Managed_mcp_schema_read _
  | Host_session_tool _ -> false
;;

(* A [think] call reads nothing. A read or search call is allowed when it
   names at least one path and every path it names is inside; one that
   names none, or whose input carries a path key MASC cannot read, is
   refused. *)
let native_read_allowed ~read_roots ~kind read_paths =
  match kind with
  | Some Tool_think -> true
  | Some (Tool_read | Tool_search) ->
    (match read_paths with
     | Some (_ :: _ as paths) -> List.for_all (read_path_within ~read_roots) paths
     | Some [] | None -> false)
  | Some
      ( Tool_edit
      | Tool_delete
      | Tool_move
      | Tool_execute
      | Tool_fetch
      | Tool_switch_mode
      | Tool_other
      | Tool_vendor_mcp
      | Tool_unknown _ )
  | None -> false
;;

let should_allow_tool_call
      ?(server_isolation = Shared_or_multi_server)
      ~policy
      identity
  =
  let matches_pinned ~mcp_server_name ~allowed_tool_names = function
    | Mcp_tool { server = Explicit_server srv; tool_name } ->
      String.equal srv mcp_server_name && List.mem tool_name allowed_tool_names
    | Mcp_tool { server = Implicit_mcp_kind; tool_name } ->
      (match server_isolation with
       | Single_pinned_server pinned_srv ->
         String.equal pinned_srv mcp_server_name && List.mem tool_name allowed_tool_names
       | Shared_or_multi_server -> false)
    | Managed_mcp_schema_read { mcp_server_name = srv; path } ->
      String.equal srv mcp_server_name
      && allowed_tool_names <> []
      &&
      let base = Filename.basename path in
      if String.equal base "instructions.md"
      then true
      else if Filename.check_suffix base ".json"
      then List.mem (Filename.chop_suffix base ".json") allowed_tool_names
      else false
    | Host_session_tool _ | Native_tool _ -> false
  in
  (* A policy that admits MASC's MCP tools also admits
     the host's session tools, which a Grok turn needs before any MCP call. *)
  let is_host_session_tool = function
    | Host_session_tool
        { tool =
            Plan_list | Mcp_tool_search | Session_wait | Saved_result_read | Context_compaction
        ; name = _
        } -> true
    | Mcp_tool _ | Managed_mcp_schema_read _ | Native_tool _ -> false
  in
  match policy with
  | Allow_all -> true
  | Deny_all -> false
  (* Admits a native tool by its name and kind. *)
  | Allow_host_image_generation -> is_host_image_generation_call identity
  | Allow_masc_mcp_only { mcp_server_name; allowed_tool_names } ->
    matches_pinned ~mcp_server_name ~allowed_tool_names identity
    || is_host_session_tool identity
  | Allow_read_and_masc_mcp { mcp_server_name; allowed_tool_names; read_roots } ->
    matches_pinned ~mcp_server_name ~allowed_tool_names identity
    || is_host_session_tool identity
    ||
    (match identity with
     | Native_tool { kind; read_paths; _ } -> native_read_allowed ~read_roots ~kind read_paths
     | Mcp_tool _ | Managed_mcp_schema_read _ | Host_session_tool _ -> false)
;;

let should_allow_permission ~driver ~policy ~title ~kind =
  let mcp_server_name =
    match policy with
    | Allow_masc_mcp_only { mcp_server_name; _ }
    | Allow_read_and_masc_mcp { mcp_server_name; _ } -> Some mcp_server_name
    | Allow_all | Allow_host_image_generation | Deny_all -> None
  in
  let wire =
    { tool_call_id = ""
    ; title = trim_nonempty_opt (Some title)
    ; name = None
    ; kind
    ; meta_server_name = None
    ; meta_tool_name = None
    ; checkpoint = None
    ; raw_input = None
    ; locations = []
    }
  in
  let identity = classify_tool_call ~driver ?mcp_server_name wire in
  should_allow_tool_call ~policy identity
;;

let tool_call_wire_has_identity_fields (w : tool_call_wire) =
  Option.is_some w.title
  || Option.is_some w.name
  || Option.is_some w.kind
  || Option.is_some w.meta_server_name
  || Option.is_some w.meta_tool_name
  || Option.is_some w.checkpoint
  || Option.is_some w.raw_input
  || w.locations <> []
;;

(* A tool call names its saved file once in the prompt's result, however
   many updates repeat it; a file named with no tool call id counts by its
   path. *)
type host_saved_key =
  | By_tool_call of string
  | By_path of string

let parse_session_update_with
      ~driver
      ?managed_schema_root
      ?saved_results_root
      ?mcp_server_name
      ?merged_wire
      params
  =
  let update =
    match json_field "update" params with
    | Some u -> u
    | None -> params
  in
  match json_string_opt "sessionUpdate" update with
  | Some "agent_message_chunk" ->
    let message_id = json_string_opt "messageId" update in
    let image_opt =
      match json_field "content" update with
      | Some content ->
        (match extract_acp_image_blocks ?message_id content with
         | img :: _ -> Some (Media_output img)
         | [] -> None)
      | None -> None
    in
    (match image_opt with
     | Some _ as media -> media
     | None ->
       let text =
         match json_field "content" update with
         | Some content -> json_string_opt "text" content
         | None -> json_string_opt "text" update
       in
       Option.map (fun text -> Text_delta { text; message_id }) text)
  | Some "agent_thought_chunk" ->
    let text =
      match json_field "content" update with
      | Some content -> json_string_opt "text" content
      | None -> json_string_opt "text" update
    in
    Option.map (fun s -> Thought_delta s) text
  | Some "tool_call" ->
    let wire = Option.value merged_wire ~default:(parse_tool_call_wire update) in
    let title = Option.value wire.title ~default:"tool_call" in
    let status =
      json_string_opt "status" update
      |> Option.map parse_tool_status
      |> Option.value ~default:Tool_pending
    in
    let identity =
      classify_tool_call ~driver ?managed_schema_root ?saved_results_root ?mcp_server_name wire
    in
    Some
      (Tool_call_started
         { tool_call_id = wire.tool_call_id
         ; title
         ; kind = wire.kind
         ; status
         ; raw_input = wire.raw_input
         ; identity
         })
  | Some "tool_call_update" ->
    let wire = Option.value merged_wire ~default:(parse_tool_call_wire update) in
    let tool_call_id = wire.tool_call_id in
    let title = json_string_opt "title" update in
    let status = Option.map parse_tool_status (json_string_opt "status" update) in
    let raw_output = json_field "rawOutput" update in
    let identity =
      if tool_call_wire_has_identity_fields wire
      then
        Some
          (classify_tool_call
             ~driver
             ?managed_schema_root
             ?saved_results_root
             ?mcp_server_name
             wire)
      else None
    in
    (* Only collect generated images from native image-generation tools; never
       collect echoed images from MCP tools (e.g. keeper_image_read) or file/screen
       read tools, and prefer [content] over [rawOutput] without duplicating both. *)
    let media_outputs =
      match identity with
      | Some id when acp_tool_identity_emits_generated_media id ->
        let tc_id = if tool_call_id = "" then None else Some tool_call_id in
        let from_content =
          match json_field "content" update with
          | Some c -> extract_acp_image_blocks ?tool_call_id:tc_id c
          | None -> []
        in
        let raw_items =
          if from_content <> [] then from_content
          else
            match raw_output with
            | Some r -> extract_acp_image_blocks ?tool_call_id:tc_id r
            | None -> []
        in
        dedupe_media_outputs raw_items
      | Some _ | None -> []
    in
    Some
      (Tool_call_updated
         { tool_call_id
         ; title
         ; kind = wire.kind
         ; status
         ; raw_input = wire.raw_input
         ; raw_output
         ; identity
         ; media_outputs
         })
  | Some "usage_update" ->
    let nonneg_opt = Option.map nonneg in
    let used = json_int_opt "used" update |> nonneg_opt in
    let size = json_int_opt "size" update |> nonneg_opt in
    let meta = json_field "_meta" update in
    let meta_value keys =
      Option.bind meta (fun m -> List.find_map (fun k -> json_int_opt k m) keys)
    in
    let span = (profile_of_driver driver).usage_count_span in
    let primary_count keys = Runtime_acp_usage.stream_primary_count ~span (meta_value keys) in
    let meta_first keys = nonneg_opt (meta_value keys) in
    Some
      (Usage_updated
         { used
         ; size
         ; prompt_tokens = primary_count [ "promptTokens"; "inputTokens" ]
         ; completion_tokens = primary_count [ "completionTokens"; "outputTokens" ]
         ; cached_tokens = meta_first [ "cachedTokens"; "cachedReadTokens" ]
         ; cached_write_tokens = meta_first [ "cachedWriteTokens" ]
         ; thought_tokens = meta_first [ "thoughtTokens" ]
         ; total_tokens = meta_first [ "totalTokens" ]
         })
  | Some "current_mode_update" ->
    Option.map (fun m -> Mode_updated m) (json_string_opt "currentModeId" update)
  | Some "config_option_update" ->
    Option.map (fun options -> Config_options_updated options) (config_snapshot update)
  | _ -> None
;;

let parse_session_update ~driver params =
  parse_session_update_with ~driver params
;;

let parse_prompt_usage_for ~channel ~span result_json =
  let payload =
    match channel with
    | Usage_over_acp | Usage_in_muse_session_journal -> json_field "usage" result_json
    | Usage_in_grok_prompt_meta ->
      Option.bind (json_field "_meta" result_json) (json_field "usage")
  in
  match payload with
  | None -> empty_usage
  | Some fields -> Runtime_acp_usage.decode_payload ~channel ~span fields
;;

let parse_prompt_usage_of_profile profile result_json =
  parse_prompt_usage_for ~channel:profile.usage_channel ~span:profile.usage_count_span result_json
;;

let capability_present key json =
  match json_field key json with
  | Some (`Bool true | `Assoc _) -> true
  | Some _ | None -> false
;;

let parse_capabilities result_json =
  let caps = Option.value (json_field "agentCapabilities" result_json) ~default:(`Assoc []) in
  let prompt_caps = Option.value (json_field "promptCapabilities" caps) ~default:(`Assoc []) in
  let session_caps = Option.value (json_field "sessionCapabilities" caps) ~default:(`Assoc []) in
  let mcp_caps = Option.value (json_field "mcpCapabilities" caps) ~default:(`Assoc []) in
  let meta_agy =
    json_field "_meta" caps
    |> Option.value ~default:(`Assoc [])
    |> json_field "antigravity"
    |> Option.value ~default:(`Assoc [])
  in
  let agy_sp_append =
    json_field "systemPrompt" meta_agy
    |> Option.value ~default:(`Assoc [])
    |> json_bool_or ~default:false "append"
  in
  let agy_tier =
    json_field "_meta" result_json
    |> Option.value ~default:(`Assoc [])
    |> json_field "antigravity"
    |> Option.value ~default:(`Assoc [])
    |> json_string_opt "tier"
  in
  { load_session = json_bool_or ~default:false "loadSession" caps
  ; resume_session = capability_present "resume" session_caps
  ; close_session = capability_present "close" session_caps
  ; additional_directories = capability_present "additionalDirectories" session_caps
  ; image_prompt = json_bool_or ~default:false "image" prompt_caps
  ; embedded_context = json_bool_or ~default:false "embeddedContext" prompt_caps
  ; mcp_http = json_bool_or ~default:false "http" mcp_caps
  ; antigravity_system_prompt_append = agy_sp_append
  ; antigravity_tier = agy_tier
  }
;;

let parse_initialize_result = function
  | `Assoc fields as result_json ->
    (match List.filter (fun (key, _) -> String.equal key "protocolVersion") fields with
     | [ _, `Int selected ] when Int.equal selected protocol_version ->
       Ok (parse_capabilities result_json)
     | [ _, `Int selected ] ->
       Error (Printf.sprintf "agent selected ACP version %d (client supports %d)"
                selected protocol_version)
     | [] -> Error "initialize result is missing protocolVersion"
     | [ _ ] -> Error "protocolVersion must be a supported integer"
     | _ :: _ :: _ -> Error "initialize result contains duplicate protocolVersion fields")
  | _ -> Error "initialize result must be an object"
;;

let parse_session_modes result_json =
  let modes_obj = json_field "modes" result_json in
  let current_mode_id = Option.bind modes_obj (json_string_opt "currentModeId") in
  let available_modes =
    match Option.bind modes_obj (json_list_opt "availableModes") with
    | None -> []
    | Some entries -> List.filter_map (json_string_opt "id") entries
  in
  current_mode_id, available_modes
;;

let parse_session_models result_json =
  let models_obj = json_field "models" result_json in
  let current_model_id = Option.bind models_obj (json_string_opt "currentModelId") in
  let available_models =
    match Option.bind models_obj (json_list_opt "availableModels") with
    | None -> []
    | Some entries -> List.filter_map (json_string_opt "modelId") entries
  in
  current_model_id, available_models
;;

let parse_antigravity_tier result_json =
  json_field "_meta" result_json
  |> Option.value ~default:(`Assoc [])
  |> json_field "antigravity"
  |> Option.value ~default:(`Assoc [])
  |> json_string_opt "tier"
;;

let session_fields ~session_id json =
  let current_mode_id, available_modes = parse_session_modes json in
  let current_model_id, available_models = parse_session_models json in
  { session_id
  ; current_mode_id
  ; available_modes
  ; current_model_id
  ; reported_model_id = trim_nonempty_opt current_model_id
  ; reported_effort = None
  ; available_models
  ; config_options = parse_config_options json
  ; antigravity_tier = parse_antigravity_tier json
  ; replayed_context_used = None
  ; replayed_context_size = None
  }
;;

let parse_session_info result_json =
  match json_string_opt "sessionId" result_json with
  | None -> Error "session/new response missing sessionId"
  | Some session_id -> Ok (session_fields ~session_id result_json)
;;

let mcp_server_to_acp_json (srv : mcp_http_server) : Yojson.Safe.t =
  `Assoc
    [ "type", `String "http"
    ; "name", `String srv.name
    ; "url", `String srv.url
    ; ( "headers"
      , `List
          (List.map
             (fun (name, value) ->
                `Assoc [ "name", `String name; "value", `String value ])
             srv.headers) )
    ]
;;

let prompt_block_to_json = function
  | Text_block text -> `Assoc [ "type", `String "text"; "text", `String text ]
  | Image_block { mime_type; base64_data } ->
    `Assoc
      [ "type", `String "image"
      ; "mimeType", `String mime_type
      ; "data", `String base64_data
      ]
;;

(* ── Environment & managed Antigravity --gemini-dir preparation ───────────── *)

let env_key_of_entry entry =
  match String.index_opt entry '=' with
  | Some idx -> String.sub entry 0 idx
  | None -> entry
;;

let build_environment ~base_env ~driver ~extra_strip_env =
  let profile = profile_of_driver driver in
  let stripped =
    List.map String.trim (profile.default_strip_env @ extra_strip_env)
    |> List.filter (fun s -> s <> "")
  in
  let override_keys = List.map fst profile.env_set in
  let stripped_by_prefix key =
    List.exists (fun prefix -> String.starts_with ~prefix key) profile.default_strip_env_prefixes
  in
  let filtered =
    Array.to_list base_env
    |> List.filter (fun entry ->
      let key = env_key_of_entry entry in
      (not (List.mem key stripped))
      && (not (stripped_by_prefix key))
      && not (List.mem key override_keys))
  in
  let additions =
    List.map (fun (k, v) -> k ^ "=" ^ v) profile.env_set
  in
  Array.of_list (filtered @ additions)
;;

let official_client_environment ~driver ~extra_strip_env =
  build_environment ~base_env:(Unix.environment ()) ~driver ~extra_strip_env
;;

(* Vibe takes the native posture as its own tool allowlist, [enabled_tools]
   through {!vibe_enabled_tools_env}
   (RFC-vibe-holds-the-native-posture-with-its-own-tool-allowlist). Checked
   offline on 2026-11-26 against vibe-acp 3.1.0 and 3.1.5 with a stand-in
   model and MCP server. A builtin left off the list is refused inside Vibe
   with [tool_denied] and no permission request, from [run_typescript] too.
   A tool Vibe provides itself leaves the catalog: [cron], [todo],
   [unified_harness_scratchpad], and the goal tools 3.1.5 added. An MCP tool
   matches by its display name [<server>_<tool>]. Without a list, Vibe ran an
   allowlisted [echo] on the host without asking the client, so refusing the
   permission requests alone did not hold [Native_none].
   [todo] is the session's own plan and acts on nothing outside it, so every
   restricted posture keeps it. [Native_full] sends no list, and Vibe enables
   tools from its own settings. *)
let vibe_enabled_tools ?mcp_server posture =
  let restricted native_tools =
    let mcp_tools =
      match mcp_server with
      | Some (server : mcp_http_server) -> [ server.name ^ "_*" ]
      | None -> []
    in
    Some (mcp_tools @ ("todo" :: native_tools))
  in
  match posture with
  | Some Runtime_native_tools.Native_full -> None
  | Some Runtime_native_tools.Native_read -> restricted [ "read_file" ]
  | Some Runtime_native_tools.Native_none | None -> restricted []
;;

(* The variables a host takes its native posture through. Only Vibe takes
   one. Muse takes it in its argv ({!build_argv}); Antigravity and Kimi Code
   take it only through the session mode and MASC's permission answers. *)
let posture_environment ?mcp_server ~driver posture =
  match driver with
  | Mistral_vibe ->
    (match vibe_enabled_tools ?mcp_server posture with
     | Some tools ->
       [ ( vibe_enabled_tools_env
         , Yojson.Safe.to_string (`List (List.map (fun tool -> `String tool) tools)) )
       ]
     | None -> [])
  | Antigravity | Kimi_code | Muse_code | Grok_build -> []
;;

(* The environment [start] spawns the host with. *)
let host_environment ~base_env ~driver ~extra_strip_env ~git_author_environment ?mcp_server
    native_posture =
  let posture =
    posture_environment ?mcp_server ~driver native_posture
    |> List.map (fun (key, value) -> key ^ "=" ^ value)
  in
  Array.append (build_environment ~base_env ~driver ~extra_strip_env) (Array.of_list posture)
  |> Runtime_child_environment.set git_author_environment
;;

(* Grok Build reads the operator's Claude and Cursor configuration from
   [$HOME]: skills, rules, MCP servers, installed plugins with their hooks,
   and the permission settings of [~/.claude/settings.json]. Measured on
   grok 1.0.92 (2026-11-30) with the operator's [$HOME]: a Claude plugin's
   hooks ran at session start and at every stop, and a native write, an
   image_gen call and an MCP [use_tool] call each ran with no
   session/request_permission frame, under that file's [defaultMode]. The
   ten [GROK_{CLAUDE,CURSOR}_*_ENABLED=false] switches left the plugins, the
   hook and the unasked write in place. With [HOME] an empty folder and
   [GROK_HOME] the operator's Grok home, the sign-in held, no hook ran, only
   the host's own 29 commands loaded, and the write and the MCP call each
   sent a permission frame; the folder stayed empty. So the host gets a
   [HOME] of its own.
   The operator's [GROK_HOME] holds Grok's own configuration, whose
   [[ui] permission_mode = "always-approve"] made the host read a file with
   no permission frame ({!Runtime_grok_home}). So the host's [GROK_HOME] is
   [<HOME>/.grok] too, and [GROK_AUTH_PATH] (Grok Build docs, configuration
   reference) names the operator's sign-in file, the one file the two
   homes share: [GROK_AUTH_PATH] from the server's environment, else
   [$GROK_HOME/auth.json], else [$HOME/.grok/auth.json]. Measured on grok
   1.0.92 (2026-11-30): the sign-in held and the read asked. The host's
   sessions and saved pictures live in its own home and are removed with it.
   A shell command the host runs sees the empty [HOME] for settings found
   through [HOME]. OpenSSH finds its settings and keys through the password
   database instead, [SSH_AUTH_SOCK] passes through, and an
   [XDG_CONFIG_HOME] or [GH_CONFIG_DIR] in the server's environment still
   applies. *)
let grok_home_env = "GROK_HOME"
let grok_auth_path_env = "GROK_AUTH_PATH"
let grok_auth_file = "auth.json"

let environment_value ~env name =
  Array.find_map
    (fun entry ->
       match String.index_opt entry '=' with
       | Some idx when String.equal (String.sub entry 0 idx) name ->
         Some (String.sub entry (idx + 1) (String.length entry - idx - 1))
       | Some _ | None -> None)
    env
;;

let operator_grok_auth_path ~env =
  let absolute_or_error ~source path =
    if Filename.is_relative path
    then
      Error
        (Printf.sprintf
           "ACP driver grok_build needs an absolute path to the operator's sign-in; %s gives %S"
           source
           path)
    else Ok path
  in
  let non_blank name =
    match environment_value ~env name with
    | Some value when String.trim value <> "" -> Some value
    | Some _ | None -> None
  in
  match non_blank grok_auth_path_env, non_blank grok_home_env, non_blank "HOME" with
  | Some path, (Some _ | None), (Some _ | None) ->
    absolute_or_error ~source:grok_auth_path_env path
  | None, Some grok_home, (Some _ | None) ->
    absolute_or_error ~source:grok_home_env (Filename.concat grok_home grok_auth_file)
  | None, None, Some home ->
    absolute_or_error
      ~source:"HOME"
      (Filename.concat (Filename.concat home Runtime_grok_home.grok_home_directory) grok_auth_file)
  | None, None, None ->
    Error
      "ACP driver grok_build needs GROK_AUTH_PATH, GROK_HOME or HOME to find the operator's sign-in"
;;

(* Grok Build keeps each session under [$GROK_HOME/sessions/<cwd>/<id>]. *)
let grok_sessions_dir = "sessions"

let grok_home_environment ~env ~isolated_home =
  Result.map
    (fun auth_path ->
       [ "HOME", isolated_home
       ; grok_home_env, Filename.concat isolated_home Runtime_grok_home.grok_home_directory
       ; grok_auth_path_env, auth_path
       ])
    (operator_grok_auth_path ~env)
;;

(* [grok agent] takes [--no-leader] and [--agent-profile] after its own
   name and before [stdio]. Many of Grok's flags change what the host asks
   about: [--always-approve], [--yolo], [--trust] (project permission
   settings), [--leader] (another process's sessions), [--agent-profile].
   So the operator's [args] may hold only the words of the default command.
   [--no-leader] forces a local agent (Grok Build docs, agent mode): a
   leader turned on by a remote setting would run the tools in a process
   that has neither this [HOME]'s rules nor the profile. Measured on grok
   1.0.92 (2026-11-30): the host started, asked before a read, and made no
   leader socket. *)
let grok_agent_subcommand = "agent"
let grok_allowed_args = [ "--no-auto-update"; grok_agent_subcommand; "stdio" ]

let grok_agent_args ~profile_path args =
  let rec insert = function
    | [] -> None
    | arg :: rest when String.equal arg grok_agent_subcommand ->
      Some (arg :: "--no-leader" :: "--agent-profile" :: profile_path :: rest)
    | arg :: rest -> Option.map (List.cons arg) (insert rest)
  in
  match List.find_opt (fun arg -> not (List.mem arg grok_allowed_args)) args with
  | Some arg ->
    Error
      (Printf.sprintf
         "ACP driver grok_build takes only %s in args; got %S"
         (String.concat ", " grok_allowed_args)
         arg)
  | None ->
    (match insert args with
     | Some args -> Ok args
     | None ->
       Error
         (Printf.sprintf
            "ACP driver grok_build args must name the %S subcommand; got [%s]"
            grok_agent_subcommand
            (String.concat " " args)))
;;

let write_private_file_0600 path content =
  let fd =
    Unix.openfile path [ Unix.O_WRONLY; Unix.O_CREAT; Unix.O_EXCL; Unix.O_CLOEXEC ] 0o600
  in
  Fs_compat.write_all_and_close fd content
;;

let read_private_oauth_file ~strict_mode source_path =
  let unusable fmt = Printf.ksprintf (fun detail -> Error (Invalid_config detail)) fmt in
  if String.trim source_path = ""
     || Filename.is_relative source_path
     || String.contains source_path '\000'
  then unusable "oauth_source %S must be a non-empty absolute path" source_path
  else (
    try
      let euid = Unix.geteuid () in
      let lstat = Unix.lstat source_path in
      if lstat.Unix.st_kind <> Unix.S_REG
      then
        unusable
          "oauth_source %S must be a regular file (not symlink or special file)"
          source_path
      else if lstat.Unix.st_uid <> euid
      then
        unusable
          "oauth_source %S is owned by uid %d, expected %d"
          source_path
          lstat.Unix.st_uid
          euid
      else if strict_mode && (lstat.Unix.st_perm land 0o077) <> 0
      then
        unusable
          "oauth_source %S has unsafe permissions %04o (expected 0600/0400)"
          source_path
          (lstat.Unix.st_perm land 0o7777)
      else (
        let fd =
          Unix.openfile source_path [ Unix.O_RDONLY; Unix.O_CLOEXEC; Unix.O_NONBLOCK ] 0
        in
        Fun.protect
          ~finally:(fun () -> try Unix.close fd with Unix.Unix_error _ -> ())
          (fun () ->
             let fstat = Unix.fstat fd in
             if fstat.Unix.st_kind <> Unix.S_REG
                || fstat.Unix.st_dev <> lstat.Unix.st_dev
                || fstat.Unix.st_ino <> lstat.Unix.st_ino
                || fstat.Unix.st_uid <> euid
                || (strict_mode && (fstat.Unix.st_perm land 0o077) <> 0)
             then unusable "oauth_source %S changed or became unsafe during open" source_path
             else (
               let buf = Buffer.create (min (max fstat.Unix.st_size 64) 65536) in
               let tmp = Bytes.create 4096 in
               let rec read_chunk () =
                 try Unix.read fd tmp 0 (Bytes.length tmp) with
                 | Unix.Unix_error (Unix.EINTR, _, _) -> read_chunk ()
               in
               let rec loop total =
                 let n = read_chunk () in
                 if n = 0
                 then Ok (Buffer.contents buf)
                 else if total + n > 1024 * 1024
                 then unusable "oauth_source %S exceeds 1 MiB limit" source_path
                 else (
                   Buffer.add_subbytes buf tmp 0 n;
                   loop (total + n))
               in
               loop 0)))
    with
    | Unix.Unix_error (Unix.ENOENT, _, _) -> Error Login_missing
    | Unix.Unix_error (err, fn, arg) ->
      unusable
        "oauth_source %S unreadable (%s: %s %s)"
        source_path
        (Unix.error_message err)
        fn
        arg)
;;

let sanitize_temp_prefix raw =
  let cleaned =
    String.to_seq raw
    |> Seq.filter (function
      | 'a' .. 'z' | 'A' .. 'Z' | '0' .. '9' | '-' | '_' -> true
      | _ -> false)
    |> String.of_seq
  in
  if cleaned = "" then "acp" else cleaned
;;

type folder_left =
  { path : string
  ; detail : string
  }

type host_folders = (unit, folder_left * folder_left list) result

type close_outcome =
  | Closed
  | Child_not_reaped
  | Host_folders_left of folder_left * folder_left list

type host_event =
  | Host_began
  | Host_ended of host_folders

let folder_left_to_string { path; detail } = Printf.sprintf "%s: %s" path detail

let close_outcome_of_host_folders = function
  | Ok () -> Closed
  | Error (first, rest) -> Host_folders_left (first, rest)
;;

(* What removing the folders of one host did: the folders that stayed, and
   the first exception a removal raised that is not a file system error. *)
type host_folders_removal =
  { folders : host_folders
  ; raised : (exn * Printexc.raw_backtrace) option
  }

(* Removes each folder made for one host, by [lstat]. A folder that stays
   is logged here, where it happened, and returned. A removal that raises
   anything else also leaves its folder, with the exception as its detail,
   and the folders after it are still removed; the caller raises that
   exception again once it has reported the folders. *)
let remove_host_folders paths =
  let left, raised =
    List.fold_left
      (fun (left, raised) path ->
         let stayed detail =
           Log.Runtime_agent.warn "ACP host folder %s left: %s" path detail;
           { path; detail } :: left
         in
         match Fs_compat.remove_tree path with
         | () -> left, raised
         | exception Unix.Unix_error (error, operation, failed) ->
           stayed (Printf.sprintf "%s %s: %s" operation failed (Unix.error_message error)), raised
         | exception (Sys_error detail | Invalid_argument detail) -> stayed detail, raised
         | exception exn ->
           let backtrace = Printexc.get_raw_backtrace () in
           ( stayed (Printexc.to_string exn)
           , match raised with
             | Some _ -> raised
             | None -> Some (exn, backtrace) ))
      ([], None)
      paths
  in
  { folders =
      (match List.rev left with
       | [] -> Ok ()
       | first :: rest -> Error (first, rest))
  ; raised
  }
;;

let raise_removal_exception = function
  | None -> ()
  | Some (exn, backtrace) -> Printexc.raise_with_backtrace exn backtrace
;;

(* For a folder removed with the switch that made it: a folder left is
   logged where it stayed, and an exception that is not a file system error
   goes on. *)
let remove_host_folders_at_release paths =
  let { folders = _; raised } = remove_host_folders paths in
  raise_removal_exception raised
;;

let create_isolated_workspace ~sw ?(prefix = "acp") () =
  let safe = sanitize_temp_prefix prefix in
  let* dir =
    try
      let raw_dir = Runtime_process_folder.create ~purpose:safe in
      try Ok (Unix.realpath raw_dir) with
      | Unix.Unix_error (err, fn, arg) ->
        (try Fs_compat.remove_tree raw_dir with Sys_error _ | Unix.Unix_error _ -> ());
        Error
          (Invalid_config
             (Printf.sprintf
                "failed to canonicalize isolated ACP workspace (%s: %s %s)"
                (Unix.error_message err)
                fn
                arg))
    with
    | Sys_error detail ->
      Error (Invalid_config ("failed to create isolated ACP workspace: " ^ detail))
    | Unix.Unix_error (err, fn, arg) ->
      Error
        (Invalid_config
           (Printf.sprintf
              "failed to create isolated ACP workspace (%s: %s %s)"
              (Unix.error_message err)
              fn
              arg))
  in
  let cleaned = Atomic.make false in
  Eio.Switch.on_release sw (fun () ->
    if Atomic.compare_and_set cleaned false true
    then remove_host_folders_at_release [ dir ]);
  Ok dir
;;

(* The [--gemini-dir] of one Antigravity host: a folder made for it, or its
   Keeper's own, whose conversations a later host resumes. *)
type gemini_dir =
  | Made_gemini_dir of string
  | Kept_gemini_dir of Runtime_antigravity_kept_dir.t

let gemini_dir_path = function
  | Made_gemini_dir dir -> dir
  | Kept_gemini_dir kept -> Runtime_antigravity_kept_dir.dir kept
;;

(* Calls [remove] once with the paths that go with the host. *)
let with_gemini_dir_leftovers gemini_dir remove =
  match gemini_dir with
  | None -> remove []
  | Some (Made_gemini_dir dir) -> remove [ dir ]
  | Some (Kept_gemini_dir kept) -> Runtime_antigravity_kept_dir.leave kept remove
;;

(* PID-tag temp dir so Orphan_hygiene_sweep reaps dead-PID leftovers on boot
   while never deleting a live persistent ACP session's --gemini-dir (>24h).
   Canonicalize via [Unix.realpath] so macOS [/var] vs [/private/var] aliases
   match Antigravity's own canonicalized paths in settings and locations. *)
let make_gemini_dir () =
  try
    let raw_dir = Runtime_process_folder.create ~purpose:"agy-acp" in
    try Ok (Unix.realpath raw_dir) with
    | Unix.Unix_error (err, fn, arg) ->
      (try Fs_compat.remove_tree raw_dir with Sys_error _ | Unix.Unix_error _ -> ());
      Error
        (Invalid_config
           (Printf.sprintf
              "failed to canonicalize Antigravity --gemini-dir (%s: %s %s)"
              (Unix.error_message err)
              fn
              arg))
  with
  | Sys_error detail ->
    Error (Invalid_config ("failed to create Antigravity --gemini-dir: " ^ detail))
  | Unix.Unix_error (err, fn, arg) ->
    Error
      (Invalid_config
         (Printf.sprintf
            "failed to create Antigravity --gemini-dir (%s: %s %s)"
            (Unix.error_message err)
            fn
            arg))
;;

let take_gemini_dir dir =
  match Runtime_antigravity_kept_dir.take dir with
  | kept -> Ok (Kept_gemini_dir kept)
  | exception Sys_error detail ->
    Error (Invalid_config (Printf.sprintf "Antigravity folder %s: %s" dir detail))
  | exception Unix.Unix_error (err, fn, arg) ->
    Error
      (Invalid_config
         (Printf.sprintf
            "Antigravity folder %s (%s: %s %s)"
            dir
            (Unix.error_message err)
            fn
            arg))
;;

(* [kept_dir] is the Keeper's own folder. Without one the host gets a folder
   made for it. *)
let prepare_antigravity_gemini_dir ~kept_dir ~oauth_source ~mcp_server ~cwd ~native_posture =
  let* gemini_dir =
    match kept_dir with
    | Some dir -> take_gemini_dir dir
    | None -> Result.map (fun dir -> Made_gemini_dir dir) (make_gemini_dir ())
  in
  let dir = gemini_dir_path gemini_dir in
  let remove_dir_best_effort () =
    with_gemini_dir_leftovers
      (Some gemini_dir)
      (List.iter (fun path ->
         try Fs_compat.remove_tree path with
         | Sys_error _ | Unix.Unix_error _ -> ()))
  in
  try
    let mcp_server_name = Option.map (fun (srv : mcp_http_server) -> srv.name) mcp_server in
    let* deny_read_roots, deny_writes_and_commands =
      match native_posture with
      | Some Runtime_native_tools.Native_none ->
        (try
           let canonical_cwd = Unix.realpath cwd in
           let stat = Unix.lstat canonical_cwd in
           if stat.Unix.st_kind <> Unix.S_DIR
           then (
             remove_dir_best_effort ();
             Error
               (Invalid_config
                  (Printf.sprintf "Native_none ACP cwd %S is not a directory" canonical_cwd)))
           else Ok ([ canonical_cwd ], true)
         with
         | Unix.Unix_error (err, fn, arg) ->
           remove_dir_best_effort ();
           Error
             (Invalid_config
                (Printf.sprintf
                   "Native_none ACP cwd %S could not be canonicalized (%s: %s %s)"
                   cwd
                   (Unix.error_message err)
                   fn
                   arg)))
      | Some Runtime_native_tools.Native_read -> Ok ([], true)
      | Some Runtime_native_tools.Native_full | None -> Ok ([], false)
    in
    (* Validate [gemini_dir], [mcp_server.name], and [deny_read_roots]
       BEFORE creating any subdirectories or writing config files. *)
    let* settings_json =
      Runtime_antigravity_policy.acp_settings_json
        ?mcp_server_name
        ~deny_read_roots
        ~deny_writes_and_commands
        ~gemini_dir:dir
        ()
      |> Result.map_error (fun err ->
        remove_dir_best_effort ();
        Invalid_config (Runtime_antigravity_policy.error_to_string err))
    in
    (* Validate and read explicit oauth_source BEFORE materializing files.
       Never silently fall back to $HOME when an explicit oauth_source is missing or unsafe. *)
    let* oauth_bytes_opt =
      match oauth_source with
      | Some source_path ->
        (match read_private_oauth_file ~strict_mode:true source_path with
         | Ok bytes -> Ok (Some bytes)
         | Error fault ->
           remove_dir_best_effort ();
           Error fault)
      | None ->
        (* Keep antigravity-cli/ isolated per child so Keeper runs never mutate
           the operator's writable ~/.gemini/antigravity-cli sessions/settings
           or inherit unrelated MCP configs. Copy only the single OAuth token
           file if present on disk (macOS agy authenticates via OS Keychain). *)
        (match Sys.getenv_opt "HOME" with
         | None -> Ok None
         | Some home ->
           let token_file = Runtime_acp_profile.antigravity_host_credential ~home in
           (match Unix.lstat token_file with
            | _ ->
              (match read_private_oauth_file ~strict_mode:false token_file with
               | Ok bytes -> Ok (Some bytes)
               | Error fault ->
                 remove_dir_best_effort ();
                 Error fault)
            | exception Unix.Unix_error (Unix.ENOENT, _, _) -> Ok None
            | exception Unix.Unix_error (err, fn, arg) ->
              remove_dir_best_effort ();
              Error
                (Invalid_config
                   (Printf.sprintf
                      "failed to inspect default Antigravity OAuth token (%s: %s %s)"
                      (Unix.error_message err)
                      fn
                      arg))))
    in
    let config_dir = Filename.concat dir "config" in
    Unix.mkdir config_dir 0o700;
    let agy_cli_dir = Filename.concat dir "antigravity-cli" in
    (match gemini_dir with
     | Made_gemini_dir _ -> Unix.mkdir agy_cli_dir 0o700
     | Kept_gemini_dir _ -> ());
    let settings_path = Filename.concat agy_cli_dir "settings.json" in
    write_private_file_0600 settings_path (Yojson.Safe.pretty_to_string settings_json);
    let managed_schema_root =
      match mcp_server with
      | None -> None
      | Some (srv : mcp_http_server) ->
        let mcp_json =
          Runtime_official_client_mcp_http.mcp_config_json
            ~server_name:srv.name
            { Runtime_official_client_mcp_http.url = srv.url; headers = srv.headers }
        in
        let cfg_path = Filename.concat config_dir "mcp_config.json" in
        write_private_file_0600 cfg_path (Yojson.Safe.to_string mcp_json);
        let mcp_root = Filename.concat agy_cli_dir "mcp" in
        Unix.mkdir mcp_root 0o700;
        let schema_dir = Filename.concat mcp_root srv.name in
        Unix.mkdir schema_dir 0o700;
        Some (srv.name, schema_dir)
    in
    Option.iter
      (fun content ->
         let dest = Filename.concat agy_cli_dir "antigravity-oauth-token" in
         write_private_file_0600 dest content)
      oauth_bytes_opt;
    Ok (gemini_dir, managed_schema_root)
  with
  | Eio.Cancel.Cancelled _ as exn ->
    Eio.Cancel.protect remove_dir_best_effort;
    raise exn
  | exn ->
    remove_dir_best_effort ();
    Error (Invalid_config ("failed to prepare Antigravity --gemini-dir: " ^ Printexc.to_string exn))
;;

(* ── Permission policy evaluation for session/request_permission ──────────── *)

type permission_option_kind =
  | Allow_once
  | Allow_always
  | Reject_once
  | Reject_always
  | Other_option_kind of string

let parse_permission_option_kind = function
  | "allow_once" -> Allow_once
  | "allow_always" -> Allow_always
  | "reject_once" -> Reject_once
  | "reject_always" -> Reject_always
  | other -> Other_option_kind other
;;

let choose_permission_option ~allow options_json =
  let parsed =
    List.filter_map
      (fun opt ->
         match json_string_opt "optionId" opt with
         | None -> None
         | Some option_id ->
           let kind =
             json_string_opt "kind" opt
             |> Option.map parse_permission_option_kind
             |> Option.value ~default:(Other_option_kind "")
           in
           Some (option_id, kind))
      options_json
  in
  let find_kind target =
    List.find_map (fun (id, kind) -> if kind = target then Some id else None) parsed
  in
  if allow
  then find_kind Allow_once
  else (
    match find_kind Reject_once with
    | Some id -> Some id
    | None -> find_kind Reject_always)
;;

(* ── Persistent client handle & JSON-RPC multiplexing ─────────────────────── *)

type session_context =
  { held_tokens : int
  ; window_tokens : int option
  }

type active_turn_hooks =
  { session_id : string
  ; permission_policy : permission_policy
  ; mcp_server_name : string option
  ; tool_calls_by_id : (string, tool_call_wire) Hashtbl.t
  ; on_event : stream_event -> unit
  }

type rpc_response =
  | Rpc_ok of Yojson.Safe.t
  | Rpc_err of int * string * Yojson.Safe.t option
  | Rpc_closed of string

(* A refresh received with session/new contributes to the initial menu.
   Once the caller takes it, selection RPCs handle deliberate changes.
   Between them an unexpected switch must prevent a prompt. *)
type selection_phase =
  | Initial_menu of session_info * (string * string option) option
  | Awaiting_prompt
  | Selection_changed

type selection_watch =
  { advance : selection_phase -> config_option list -> selection_phase
  ; mutable phase : selection_phase
  ; refuse : unit -> unit
  }

(* Where a host that reports no token counts over ACP writes them, resolved
   once from the environment the host was started with. *)
type usage_journal =
  | No_usage_journal
  | Muse_usage_journal of
      (Runtime_muse_session_log.root, Runtime_muse_session_log.error) result

type kimi_prompt_cursor =
  { since : Runtime_kimi_session_log.mark
  ; carried_compactions : int
  }

(* Where a host that counts usage too rarely to show its compactions records
   them, resolved once from the environment the host was started with, and
   for each session the mark its next prompt counts from. *)
type compaction_journal =
  | No_compaction_journal
  | Kimi_compaction_journal of
      { root : (Runtime_kimi_session_log.root, Runtime_kimi_session_log.error) result
      ; counted_to : (string, kimi_prompt_cursor) Hashtbl.t
      }

(* What a prompt's answer leaves to read in the host's own record. *)
type host_record_count =
  | No_host_record  (** The host keeps no record, or the prompt answered with an error. *)
  | Host_record_read of { compactions : int }
  | Host_record_unreadable of Runtime_kimi_session_log.error

type host_record_reading =
  | Host_record_counted of host_record_count
  | Host_recorded_failure of Runtime_kimi_session_log.turn_failure

type activity_mark =
  { seen : agent_activity
  ; seen_at_ns : int64
  }

type t =
  { driver : driver
  ; start_effort : Llm_provider.Reasoning_effort.t option
  ; mutable capabilities : agent_capabilities
  ; mutable init_latency_ms : int
  ; managed_schema_root : (string * string) option
  ; saved_results_root : string option
    (* Where the host keeps the tool results it shows the model as a path
       ({!Runtime_antigravity_kept_dir.brain}). *)
  ; mcp_server_name : string option
  ; mcp_server_isolation : mcp_server_isolation
  ; host_saved_media_root : string option
    (* Where the host saves the files its image tool makes, for a host that
       returns only their path ({!read_host_saved_image}). *)
  ; usage_journal : usage_journal
  ; compaction_journal : compaction_journal
  ; mutable stderr_secrets : string list
  ; clock : float Eio.Time.clock_ty Eio.Resource.t
  ; signal_term : unit -> unit
  ; signal_close : unit -> unit
  ; await_reaped : unit -> close_outcome
  ; to_stdin : Process_eio.stdin_writer
  ; write_mutex : Eio.Mutex.t
  ; outbound_queue : Yojson.Safe.t Eio.Stream.t
  ; outbound_queued : int Atomic.t
  ; state_mutex : Stdlib.Mutex.t
  ; mutable next_id : int
  ; pending : (int, rpc_response Eio.Promise.u * (Yojson.Safe.t -> unit) option) Hashtbl.t
  ; selection_watches : (string, selection_watch) Hashtbl.t
  ; mutable active_turn : active_turn_hooks option
  ; session_observers : (string, stream_event -> unit) Hashtbl.t
  ; session_context : (string, session_context) Hashtbl.t
    (* The newest [usage_update] of each session, kept whether or not a prompt
       is waiting: Kimi Code sends it after the prompt's response. *)
  ; mutable cached_available_modes : string list
  ; mutable cached_available_models : string list
  ; mutable cached_config_options : config_option list
  ; activity : activity_mark Atomic.t
  ; in_flight_external_work : int Atomic.t
  ; alive : bool Atomic.t
  ; closed : bool Atomic.t
  ; stderr_buf : Buffer.t
  ; stderr_mutex : Stdlib.Mutex.t
  }

let with_state_lock t f =
  Stdlib.Mutex.lock t.state_mutex;
  match f () with
  | v ->
    Stdlib.Mutex.unlock t.state_mutex;
    v
  | exception exn ->
    Stdlib.Mutex.unlock t.state_mutex;
    raise exn
;;

let monotonic_now_ns () = Mtime_clock.now_ns ()

let note_activity t seen =
  Atomic.set t.activity { seen; seen_at_ns = monotonic_now_ns () }
;;

let activity_trace t =
  let { seen; seen_at_ns } = Atomic.get t.activity in
  let age_ns = Int64.max 0L (Int64.sub (monotonic_now_ns ()) seen_at_ns) in
  { last = seen
  ; age_s = Int64.to_float age_ns /. 1e9
  ; masc_tools_in_flight = Atomic.get t.in_flight_external_work
  }
;;

let with_external_activity t f =
  note_activity t Masc_tool_started;
  Atomic.incr t.in_flight_external_work;
  Fun.protect
    ~finally:(fun () ->
      note_activity t Masc_tool_finished;
      Atomic.decr t.in_flight_external_work)
    f
;;

let last_activity = activity_trace
let driver t = t.driver
let mcp_server_isolation t = t.mcp_server_isolation
let capabilities t = t.capabilities
let init_latency_ms t = t.init_latency_ms
let is_alive t = Atomic.get t.alive && not (Atomic.get t.closed)

let latest_session_context t ~session_id =
  with_state_lock t (fun () -> Hashtbl.find_opt t.session_context session_id)
;;

let utf8_safe_suffix ~max_bytes s =
  let len = String.length s in
  if max_bytes <= 0
  then ""
  else if len <= max_bytes
  then s
  else (
    let i = ref (len - max_bytes) in
    while !i < len && (Char.code s.[!i] land 0xC0) = 0x80 do
      incr i
    done;
    String.sub s !i (len - !i))
;;

let replace_exact_substring ~needle ~replacement haystack =
  let n_len = String.length needle in
  let h_len = String.length haystack in
  if n_len = 0 || n_len > h_len
  then haystack
  else (
    let buf = Buffer.create h_len in
    let rec loop pos =
      if pos > h_len - n_len
      then Buffer.add_substring buf haystack pos (h_len - pos)
      else if String.sub haystack pos n_len = needle
      then (
        Buffer.add_string buf replacement;
        loop (pos + n_len))
      else (
        Buffer.add_char buf haystack.[pos];
        loop (pos + 1))
    in
    loop 0;
    Buffer.contents buf)
;;

let redact_stderr_text ?(extra_secrets = []) text =
  let scrubbed =
    List.fold_left
      (fun acc secret ->
         if String.length secret >= 8
         then replace_exact_substring ~needle:secret ~replacement:"[REDACTED]" acc
         else acc)
      text
      extra_secrets
  in
  Secret_patterns.redact_text scrubbed
;;

let stderr_secrets_of_mcp_server = function
  | None -> []
  | Some (srv : mcp_http_server) ->
    let url_secrets =
      let u = String.trim srv.url in
      if String.length u >= 8 then [ u ] else []
    in
    let header_secrets =
      List.concat_map
        (fun (_k, raw_v) ->
           let v = String.trim raw_v in
           let stripped =
             if String.length v > 7
                && String.equal (String.lowercase_ascii (String.sub v 0 7)) "bearer "
             then String.trim (String.sub v 7 (String.length v - 7))
             else ""
           in
           List.filter (fun s -> String.length s >= 8) [ v; stripped ])
        srv.headers
    in
    List.sort_uniq String.compare (url_secrets @ header_secrets)
;;

let register_stderr_secrets t mcp_server =
  let fresh = stderr_secrets_of_mcp_server mcp_server in
  if fresh <> []
  then
    Stdlib.Mutex.protect t.stderr_mutex (fun () ->
      let merged =
        List.fold_left
          (fun acc s -> if List.mem s acc then acc else s :: acc)
          t.stderr_secrets
          fresh
      in
      t.stderr_secrets <- merged)
;;

let stderr_tail t =
  let s, secrets =
    Stdlib.Mutex.protect t.stderr_mutex (fun () ->
      Buffer.contents t.stderr_buf, t.stderr_secrets)
  in
  redact_stderr_text ~extra_secrets:secrets s
;;

let append_stderr t chunk =
  Stdlib.Mutex.protect t.stderr_mutex (fun () ->
    let current_len = Buffer.length t.stderr_buf in
    let chunk_len = String.length chunk in
    if current_len + chunk_len <= max_stderr_tail_bytes
    then Buffer.add_string t.stderr_buf chunk
    else (
      let combined = Buffer.contents t.stderr_buf ^ chunk in
      (* Redact BEFORE slicing so a secret straddling the ring-buffer boundary
         cannot lose its prefix and leak an unrecognized suffix. *)
      let redacted = redact_stderr_text ~extra_secrets:t.stderr_secrets combined in
      let keep = utf8_safe_suffix ~max_bytes:max_stderr_tail_bytes redacted in
      Buffer.clear t.stderr_buf;
      Buffer.add_string t.stderr_buf keep))
;;

let wire_line json = wire_text (Yojson.Safe.to_string json)

let send_json ?before_send ?request_method t json =
  let line = wire_line json in
  let write () =
    if Atomic.get t.closed
    then Error Client_closed
    else (
      Option.iter (fun name -> note_activity t (Request_sent name)) request_method;
      try
        Process_eio.write_line t.to_stdin line;
        Ok ()
      with
      | (Out_of_memory | Stack_overflow | Sys.Break | Eio.Cancel.Cancelled _) as exn -> raise exn
      | exn ->
        Atomic.set t.alive false;
        Error
          (Process_exited
             { detail = "stdin write failed: " ^ Printexc.to_string exn
             ; stderr_tail = stderr_tail t
             ; last_activity = None
             })) in
  match before_send with
  | None -> Eio.Mutex.use_rw ~protect:true t.write_mutex write
  | Some check ->
    (* Waiting for permission is cancellable. Only a failure inside the
       frame write can leave a partial line and disable the writer. *)
    let admit () =
      if Atomic.get t.closed then Error Client_closed
      else
        let* () = check () |> Result.map_error (fun detail -> Invalid_config detail) in
        Eio.Fiber.check ();
        Ok () in
    match Eio.Mutex.use_rw ~protect:false t.write_mutex (fun () ->
      match admit () with
      | exception exn -> Error (exn, Printexc.get_raw_backtrace ())
      | Error _ as denied -> Ok denied
      | Ok () -> Ok (Eio.Cancel.protect write)) with
    | Ok outcome -> outcome
    | Error (exn, bt) -> Printexc.raise_with_backtrace exn bt
;;

let end_all_pending t response =
  let waiters =
    with_state_lock t (fun () ->
      let list = Hashtbl.fold (fun _ (u, _) acc -> u :: acc) t.pending [] in
      Hashtbl.clear t.pending;
      list)
  in
  List.iter (fun u -> Eio.Promise.resolve u response) waiters
;;

let fail_all_pending t reason = end_all_pending t (Rpc_closed reason)

(* Closes stdin and signals the child; does not wait for it. *)
let close_internal t =
  if Atomic.compare_and_set t.closed false true
  then (
    Atomic.set t.alive false;
    Eio.Cancel.protect (fun () ->
      (try Process_eio.close_stdin t.to_stdin with
       | Eio.Io _ | Unix.Unix_error _ | Invalid_argument _ -> ());
      (try t.signal_term () with
       | Eio.Io _ | Unix.Unix_error _ -> ());
      fail_all_pending t "client closed";
      t.signal_close ()))
;;

let close_awaiting_reap t =
  close_internal t;
  t.await_reaped ()
;;

(* A folder left is logged where its removal failed. *)
let close t =
  match close_awaiting_reap t with
  | Closed | Host_folders_left _ -> ()
  | Child_not_reaped ->
    Log.Runtime_agent.warn
      "ACP client %s closed; its child was not reaped within %.1fs"
      (driver_to_string t.driver)
      reap_wait_seconds
;;

(* Non-blocking bounded enqueue so the stdout reader daemon never blocks on
   [write_mutex]/[to_stdin] while a large [session/prompt] is writing to stdin. *)
let enqueue_outbound t json =
  if not (Atomic.get t.closed)
  then (
    let rec try_reserve () =
      let cur = Atomic.get t.outbound_queued in
      if cur >= max_outbound_queue
      then false
      else if Atomic.compare_and_set t.outbound_queued cur (cur + 1)
      then true
      else try_reserve ()
    in
    if try_reserve ()
    then Eio.Stream.add t.outbound_queue json
    else (
      Log.Runtime_agent.warn
        "ACP outbound queue saturated (%d); closing client"
        max_outbound_queue;
      close_internal t))
;;

let record_turn_tool_call_wire (turn : active_turn_hooks) (incoming : tool_call_wire) =
  if incoming.tool_call_id = ""
  then incoming
  else (
    match Hashtbl.find_opt turn.tool_calls_by_id incoming.tool_call_id with
    | Some prior ->
      let merged = merge_tool_call_wire ~prior ~incoming in
      Hashtbl.replace turn.tool_calls_by_id incoming.tool_call_id merged;
      merged
    | None ->
      if Hashtbl.length turn.tool_calls_by_id < max_tracked_tool_calls
      then Hashtbl.replace turn.tool_calls_by_id incoming.tool_call_id incoming;
      incoming)
;;

let agent_activity_of_update ~update_kind = function
  | Some (Text_delta _) -> Agent_message
  | Some (Media_output _) -> Agent_media_output
  | Some (Thought_delta _) -> Agent_thought
  | Some (Tool_call_started { title; status; _ }) -> Agent_tool_call_started { title; status }
  | Some (Tool_call_updated { title; status; _ }) -> Agent_tool_call_updated { title; status }
  | Some (Usage_updated _) -> Agent_usage
  | Some (Mode_updated mode) -> Agent_mode mode
  | Some (Config_options_updated _) -> Agent_config_options
  | None -> Agent_session_update update_kind
;;

let handle_permission_request t ~id ~params =
  let req_session_id = json_string_opt "sessionId" params in
  let tool_call = Option.value (json_field "toolCall" params) ~default:(`Assoc []) in
  let incoming_wire = parse_tool_call_wire tool_call in
  let allow, effective_wire, denied_implicit_mcp =
    let matched_turn =
      with_state_lock t (fun () ->
        match t.active_turn, req_session_id with
        | Some turn, Some sid when String.equal sid turn.session_id ->
          let effective_wire = record_turn_tool_call_wire turn incoming_wire in
          Some (turn.permission_policy, turn.mcp_server_name, effective_wire)
        | _ -> None)
    in
    match matched_turn with
    | None -> false, incoming_wire, false
    | Some (policy, mcp_server_name, effective_wire) ->
      note_activity t (Agent_permission_request effective_wire.title);
      let identity =
        classify_tool_call
          ~driver:t.driver
          ?managed_schema_root:t.managed_schema_root
          ?saved_results_root:t.saved_results_root
          ?mcp_server_name
          effective_wire
      in
      let allowed =
        should_allow_tool_call
          ~server_isolation:t.mcp_server_isolation
          ~policy
          identity
      in
      let denied_implicit =
        (not allowed)
        &&
        match identity, t.mcp_server_isolation with
        | Mcp_tool { server = Implicit_mcp_kind; _ }, Shared_or_multi_server -> true
        | Mcp_tool { server = Implicit_mcp_kind; _ }, Single_pinned_server _
        | Mcp_tool { server = Explicit_server _; _ }, (Single_pinned_server _ | Shared_or_multi_server)
        | ( (Managed_mcp_schema_read _ | Host_session_tool _ | Native_tool _)
          , (Single_pinned_server _ | Shared_or_multi_server) ) ->
          false
      in
      allowed, effective_wire, denied_implicit
  in
  if not allow
  then
    Log.Runtime_agent.warn
      "ACP permission denied: driver=%s isolation=%s%s tool_call_id=%s meta_tool=%s name=%s title=%S kind=%s session_id=%s"
      (driver_to_string t.driver)
      (show_mcp_server_isolation t.mcp_server_isolation)
      (if denied_implicit_mcp then " reason=implicit_mcp_kind_unisolated" else "")
      (if effective_wire.tool_call_id <> "" then effective_wire.tool_call_id else "<none>")
      (Option.value effective_wire.meta_tool_name ~default:"<none>")
      (Option.value effective_wire.name ~default:"<none>")
      (Option.value effective_wire.title ~default:"")
      (Option.fold ~none:"<none>" ~some:tool_kind_to_string effective_wire.kind)
      (Option.value req_session_id ~default:"<none>");
  let options = Option.value (json_list_opt "options" params) ~default:[] in
  let outcome =
    match choose_permission_option ~allow options with
    | Some option_id ->
      `Assoc [ "outcome", `String "selected"; "optionId", `String option_id ]
    | None -> `Assoc [ "outcome", `String "cancelled" ]
  in
  let response =
    `Assoc [ "jsonrpc", `String "2.0"; "id", id; "result", `Assoc [ "outcome", outcome ] ]
  in
  enqueue_outbound t response
;;

let rpc_err_of_object err_obj =
  let code = Option.value (json_int_opt "code" err_obj) ~default:(-32603) in
  let message =
    Option.value (json_string_opt "message" err_obj) ~default:"unknown RPC error"
  in
  let data =
    match json_field "data" err_obj with
    | Some `Null | None -> None
    | Some _ as d -> d
  in
  Rpc_err (code, message, data)
;;

(* A listener that fails does not end the turn it listens to. *)
let tell_listener listener event =
  try listener event with
  | (Out_of_memory | Stack_overflow | Sys.Break | Eio.Cancel.Cancelled _) as exn ->
    raise exn
  | _ -> ()
;;

let dispatch_incoming_message t msg =
  let has_method = json_string_opt "method" msg in
  let id_field = json_field "id" msg in
  match has_method, id_field with
  | None, Some (`Int id) ->
    let resolver =
      with_state_lock t (fun () ->
        let r = Hashtbl.find_opt t.pending id in
        Hashtbl.remove t.pending id;
        r)
    in
    (match resolver with
     | None -> ()
     | Some (u, on_result) ->
       (match json_field "error" msg with
        | Some err_obj -> Eio.Promise.resolve u (rpc_err_of_object err_obj)
        | None ->
          let result = Option.value (json_field "result" msg) ~default:`Null in
          (* The next line can already be buffered. Record protocol state
             in wire order before letting the caller or reader continue. *)
          (match Option.iter (fun record -> record result) on_result with
           | () -> Eio.Promise.resolve u (Rpc_ok result)
           | exception exn ->
             let bt = Printexc.get_raw_backtrace () in
             Eio.Promise.resolve u (Rpc_closed "could not record session state");
             Printexc.raise_with_backtrace exn bt)))
  (* JSON-RPC 2.0 section 5: the id is null when the host could not read the
     request it refuses. The answer does not say which one that was, and that
     one would wait for good, so every request that waits ends with it. *)
  | None, Some `Null ->
    (match json_field "error" msg with
     | Some (`Assoc _ as err_obj) -> end_all_pending t (rpc_err_of_object err_obj)
     | Some _ | None -> ())
  | Some "session/update", None ->
    let params = Option.value (json_field "params" msg) ~default:(`Assoc []) in
    let req_session_id = json_string_opt "sessionId" params in
    let update =
      match json_field "update" params with
      | Some u -> u
      | None -> params
    in
    let update_kind = json_string_opt "sessionUpdate" update in
    let active, session_observer, merged_wire =
      with_state_lock t (fun () ->
        let merged =
          match t.active_turn, req_session_id, update_kind with
          | Some turn, Some sid, Some "tool_call"
            when String.equal sid turn.session_id ->
            Some (record_turn_tool_call_wire turn (parse_tool_call_wire update))
          | Some turn, Some sid, Some "tool_call_update"
            when String.equal sid turn.session_id ->
            Some (record_turn_tool_call_wire turn (parse_tool_call_wire update))
          | _ -> None
        in
        let observer =
          Option.bind req_session_id (fun sid -> Hashtbl.find_opt t.session_observers sid)
        in
        t.active_turn, observer, merged)
    in
    let mcp_server_name =
      match active with
      | Some turn -> turn.mcp_server_name
      | None -> t.mcp_server_name
    in
    let matches_observer = Option.is_some session_observer in
    let matches_active =
      match active, req_session_id with
      | Some turn, Some sid -> String.equal sid turn.session_id
      | _ -> false
    in
    let event_opt =
      parse_session_update_with
        ~driver:t.driver
        ?managed_schema_root:t.managed_schema_root
        ?saved_results_root:t.saved_results_root
        ?mcp_server_name
        ?merged_wire
        params
    in
    (* Stamp ANY session-matched [session/update] frame, including non-event
       replay frames such as [user_message_chunk], [plan], and
       [available_commands_update]: session/load reads the stamp as liveness,
       and a prompt that ends without an answer reports its kind. *)
    if matches_observer || matches_active
    then note_activity t (agent_activity_of_update ~update_kind event_opt);
    (match event_opt, req_session_id with
     | Some (Usage_updated { used = Some used; size; _ }), Some sid when used > 0 ->
       with_state_lock t (fun () ->
         Hashtbl.replace t.session_context sid { held_tokens = used; window_tokens = size })
     | ( Some
           ( Usage_updated _
           | Text_delta _
           | Thought_delta _
           | Media_output _
           | Tool_call_started _
           | Tool_call_updated _
           | Mode_updated _
           | Config_options_updated _ )
       | None )
     , (Some _ | None) -> ());
    (match event_opt with
     | Some (Config_options_updated opts) ->
       with_state_lock t (fun () ->
         if matches_observer || matches_active then t.cached_config_options <- opts
         else
           match Option.bind req_session_id (Hashtbl.find_opt t.selection_watches) with
           | Some watch -> watch.phase <- watch.advance watch.phase opts
           | None -> ())
     | Some
         ( Text_delta _
         | Thought_delta _
         | Media_output _
         | Tool_call_started _
         | Tool_call_updated _
         | Usage_updated _
         | Mode_updated _ )
     | None -> ());
    (match session_observer, event_opt with
     | Some obs_fn, Some event -> tell_listener obs_fn event
     | Some _, None | None, (Some _ | None) -> ());
    (match event_opt, active with
     | Some event, Some turn when matches_active -> tell_listener turn.on_event event
     | _ -> ())
  | Some "session/request_permission", Some id ->
    let params = Option.value (json_field "params" msg) ~default:(`Assoc []) in
    handle_permission_request t ~id ~params
  | Some method_name, Some id ->
    (* Unknown client-bound request: answer cleanly with JSON-RPC Method Not Found. *)
    let response =
      `Assoc
        [ "jsonrpc", `String "2.0"
        ; "id", id
        ; ( "error"
          , `Assoc
              [ "code", `Int (-32601)
              ; "message", `String ("ACP client method not supported: " ^ method_name)
              ] )
        ]
    in
    enqueue_outbound t response
  | _ -> ()
;;

(* The server log is the one place a host's error message is kept whole. A
   host relays whatever its upstream answered, an HTML error page that names
   the caller's address included, so a Keeper row keeps only the error's code
   and the message's length (#57370). *)
let log_host_error t err =
  Log.Runtime_agent.warn "ACP %s: %s" (driver_to_string t.driver) (error_to_string err)
;;

let rpc_call_with_wait
      (type a)
      ?before_send
      ?on_sent
      ?on_result
      t
      ~(method_name : string)
      ~(params : Yojson.Safe.t)
      ~(decoder : a json_decoder)
      ~(wait : rpc_response Eio.Promise.t -> (rpc_response, error) result)
  : (a, error) result
  =
  if not (is_alive t)
  then Error Client_closed
  else (
    let promise, resolver = Eio.Promise.create () in
    let id =
      with_state_lock t (fun () ->
        let id = t.next_id in
        t.next_id <- id + 1;
        Hashtbl.replace t.pending id (resolver, on_result);
        id)
    in
    let request =
      `Assoc
        [ "jsonrpc", `String "2.0"
        ; "id", `Int id
        ; "method", `String method_name
        ; "params", params
        ]
    in
    (* What the agent was asked last is part of every failure that follows:
       there is no silence deadline, so a request ends on an answer, a refusal
       that names no request, a closed stdout, or the caller's cancel. *)
    let ended_without_answer ~detail ~stderr_tail =
      Error
        (Process_exited
           { detail = method_name ^ ": " ^ detail
           ; stderr_tail
           ; last_activity = Some (activity_trace t)
           })
    in
    let remove_pending () = with_state_lock t (fun () -> Hashtbl.remove t.pending id) in
    match send_json ?before_send ~request_method:method_name t request with
    | exception exn ->
      let bt = Printexc.get_raw_backtrace () in
      remove_pending ();
      Printexc.raise_with_backtrace exn bt
    | Error err ->
      remove_pending ();
      (match err with
       | Process_exited { detail; stderr_tail; last_activity = _ } ->
         ended_without_answer ~detail ~stderr_tail
       | Invalid_config _ | Login_missing | Spawn_refused _ | Protocol_error _
       | Rpc_error _ | Timeout _ | Host_turn_failed _ | Client_closed
       | Message_over_client_limit _ -> Error err)
    | Ok () ->
      let* resp = Fun.protect ~finally:remove_pending (fun () ->
        Option.iter (fun sent -> sent ()) on_sent;
        wait promise) in
      (match resp with
       | Rpc_ok json ->
         decoder.decode json
         |> Result.map_error (fun detail -> Protocol_error { stage = method_name; detail })
       | Rpc_err (code, message, data) ->
         let err = rpc_error ~method_name ~code ~message ~data in
         log_host_error t err;
         Error err
       | Rpc_closed reason -> ended_without_answer ~detail:reason ~stderr_tail:(stderr_tail t)))
;;

let rpc_call_decoded
      (type a)
      ?before_send
      ?on_result
      t
      ~(method_name : string)
      ~(params : Yojson.Safe.t)
      ~(decoder : a json_decoder)
  : (a, error) result
  =
  rpc_call_with_wait ?before_send ?on_result t ~method_name ~params ~decoder ~wait:(fun promise ->
    Ok (Eio.Promise.await promise))
;;

let send_json_bounded t ~timeout_s json =
  let line = wire_line json in
  let write_result =
    Eio.Time.with_timeout t.clock timeout_s (fun () ->
      Eio.Mutex.use_rw ~protect:true t.write_mutex (fun () ->
        if Atomic.get t.closed
        then Ok (Error Client_closed)
        else (
          match
            Eio.Time.with_timeout t.clock timeout_s (fun () ->
              try
                Process_eio.write_line t.to_stdin line;
                Ok (Ok ())
              with
              | (Out_of_memory | Stack_overflow | Sys.Break | Eio.Cancel.Cancelled _) as exn ->
                raise exn
              | exn ->
                Atomic.set t.alive false;
                Ok
                  (Error
                     (Process_exited
                        { detail = "stdin write failed: " ^ Printexc.to_string exn
                        ; stderr_tail = stderr_tail t
                        ; last_activity = None
                        })))
          with
          | Ok res -> Ok res
          | Error `Timeout -> Error `Timeout)))
  in
  match write_result with
  | Ok res -> res
  | Error `Timeout ->
    close_internal t;
    Error (Timeout (Runtime_timeout_payload.of_acp ~stage:"stdin_write" ~timeout_s))
;;

(* Send [session/cancel] synchronously under [write_mutex] with a strict write
   bound so it is strictly ordered on stdin before any subsequent
   [session/prompt] or [close], yet cannot hang indefinitely if a wedged child
   stops draining stdin (closing the wedged client on timeout). *)
let cancel t ~session_id =
  if is_alive t
  then (
    let notif =
      `Assoc
        [ "jsonrpc", `String "2.0"
        ; "method", `String "session/cancel"
        ; "params", `Assoc [ "sessionId", `String session_id ]
        ]
    in
    ignore (send_json_bounded t ~timeout_s:cancel_write_timeout_s notif : (unit, error) result))
;;

(* ── Lifecycle: spawn + initialize ────────────────────────────────────────── *)

(* muse acp 1.4.25 ends a turn with one more model run for its bundled
   reminder observers (the run's one tool is [submit_reminder_decision]). A
   Keeper already carries its own memory, goals and verification, so the host
   runs with every observer off. Measured 2026-11-24 on turns with one tool
   call (two main model requests): all 5 sessions without the six switches
   below had the run (one of the 5 named a non-existent id instead), and
   none of the 12 sessions with them did (9 passed them as [-c], 3 set them
   in settings.json, which the host reads the same way). The host estimated
   the run's prompt at 5.8 to 5.9k tokens, and 1.2 to 2.9 s passed from that
   prompt to the run's tool call. Which id matters was measured with the
   echo provider only, one
   id at a time: the run's one-tool surface appeared with the goal reminder
   on and the other five off, and did not appear with only the goal reminder
   off; the other five changed nothing there. No live session switched one id
   at a time, so the other five switches stay on that basis: no measurement
   shows they are unneeded.
   [-c runtime_capabilities.<id>] accepts any id without checking it: the
   session that named an id the host does not have kept the run and logged no
   warning, so a renamed id fails silently and the observer stays on. *)
let muse_observer_capability_ids =
  List.map
    (fun name -> "plugin:tbh-reminders:reminder:" ^ name)
    [ "memory"
    ; "skill-reminder"
    ; "verify-reminder"
    ; "goal-reminder"
    ; "todo-reminder"
    ; "scope-reminder"
    ]
;;

(* [--trust-workspace] is what makes the host connect the MCP servers that
   session/new carries; without it the session starts with none (muse acp
   1.4.25, live-verified). It also loads the workspace's own skills, rules and
   MCP servers ([.mcp.json]), which is the Keeper workspace's content: [read]
   and [full] run in the Keeper's repository, [none] in a fresh empty
   temporary directory (the host also walks up to an ancestor that has a VCS
   marker, so a temporary directory under a repository would load that
   ancestor's [.mcp.json]). The host's HOME is its own
   ({!Runtime_muse_home}), so the operator's muse settings ([mcpServers]) do
   not load; those [.mcp.json] files do. A server named [masc] there does
   not conflict with the
   bridge (see [bridge_naming] in the Muse profile); under [none] and
   [read] the toolset below leaves its tools out, under [full] the host
   offers them. A repeated [-c] key makes the host refuse to run ("one
   setting, one occurrence"), so an operator [args] must not repeat the
   observer keys below. *)
let muse_required_args =
  "--trust-workspace"
  :: List.concat_map
       (fun id -> [ "-c"; Printf.sprintf "runtime_capabilities.%s.enabled=false" id ])
       muse_observer_capability_ids
;;

(* muse acp 1.4.25 reads [contributor_mode_enabled] from the operator's
   settings.json. With it on, the host sends the model as [<model>-contributor]
   (MUSE_TRANSPORT_TRACE=1, 2026-11-25: a model [muse-ember-1.0] taken from the
   settings went out as [muse-ember-1.0-contributor]). Ember has no contributor
   variant, so the provider answered "does not exist or you lack access" and
   the turn failed with modelError, retryable false (3 of 3 sessions). The same
   argv plus [--contributor-mode off] sent [muse-ember-1.0] and the turn ended
   with end_turn. The Model API docs list contributor variants for Spark only
   (dev.meta.ai/docs/choose-a-model). In contributor mode the plan grants more
   usage and Meta may train on the content; the docs advise setting the mode
   with the flag on every headless run, and the flag wins over the
   MUSE_CONTRIBUTOR_MODE variable (dev.meta.ai/docs/muse-code/subscriptions).
   The host therefore gets the mode the runtime declares on every start, never
   the operator's own choice.
   A second [--contributor-mode] makes the host exit with status 2 ("cannot be
   used multiple times", 2026-11-25), so an operator [args] must not set it. *)
let muse_contributor_args mode = [ "--contributor-mode"; contributor_mode_to_string mode ]

(* The value of [-c] is JSON. muse acp 1.5.1 exits with status 2 on a second
   [-c reasoning_effort], even one with the same level ("refusing run: one
   setting, one occurrence", 2026-12-22), so an operator [args] that sets it
   beside a declared effort stops the host with that message.
   [-c model_reasoning_efforts], which gives an effort per model, is another
   setting: the host starts with both. Which of the two a model then runs at
   was not measured. The echo provider, the only one tried, has no model for
   that setting to name. So one in [args] may win over the declared effort
   without a word, and the runtime.toml reference has the operator remove both
   settings from [args] before declaring an effort. *)
let muse_effort_args = function
  | None -> []
  | Some effort ->
    [ "-c"
    ; "reasoning_effort="
      ^ Yojson.Safe.to_string (`String (Llm_provider.Reasoning_effort.to_string effort))
    ]
;;

(* muse acp 1.4.25 runs its read tool in every mode tried, and workspace
   writes and sandboxed shell commands in the modes tried, without a
   session/request_permission frame, so refusing permission requests cannot
   keep its native tools off. The setting [run.toolset], a JSON array of
   names, names the tools the main conversation is offered; anything not
   named is not offered (echo provider, 2026-11-24, with the six observer
   switches: 28 native tools by default, 0 with an empty array, 2 with the two
   names below; 29 by default without the switches).
   - [none]: the MCP server's tools only.
   - [read]: [read_file] and [search] (workspace file search with ripgrep
     semantics), plus the MCP server's tools. [read_file] is not confined to
     the workspace: a live session read [/etc/hosts]. No live session called
     [search]; a kind other than read, search or think in its tool_call frame
     would make the Keeper treat the call as outside [read].
   - [full]: no setting, so the host keeps its default native tools, among
     them shell, file writes, memory, cron, sub-agents, web fetch and search.
   An unstated posture takes the [none] side.
   The MCP server's tools are named by the glob [mcp__<server>__*], which
   matched every tool of a stub server whose tool names contain underscores.
   The bridge's name is made from its Keeper's name (see [bridge_naming]), so
   no entry matches the glob by accident. A server named [masc] is not
   matched (echo provider, 2026-11-25: its 7 tools from a workspace
   [.mcp.json] or its 4 from the muse settings were registered and none was
   offered; with the [read] list 5 were, 2 native and the bridge's 3). Exact
   names would not over-match. The host registers a tool under its name with
   every character outside [A-Za-z0-9_] replaced by [_] (measured with a
   server named [masc]: a tool [a-b] is [mcp__masc__a_b], and
   [mcp__masc__a-b] is unknown), and a listed name
   that matches no registered tool fails every turn. The names in
   config/tools use only [A-Za-z0-9_] and are at most 48 characters
   (2026-11-24), so the glob matches all of them; dynamic tools from other
   sources were not checked. The host skips a tool with an empty name. It
   rejects a tool whose whole [mcp__<server>__<name>] is longer than 256
   characters: one such tool fails the whole turn with -32603 "final
   registered tool surface is invalid", even beside valid tools. The longest
   tool name is therefore 256 minus the length of [mcp__<server>__]: 245
   characters for a server named [masc], 236 for one named like
   [masc_1f3a9c2e] (echo provider, 2026-11-25). The glob stays.
   The host refuses an unknown plain name when the session starts. A name
   that matches no tool fails the first turn with "invalid run
   configuration: unknown tool"; the message gives the name, not the cause.
   The glob of a server that lists no tool, of one session/new did not carry
   and of one the host could not connect to all end this way, so a server
   that lists no tool is left out of the list. A repeated [-c run.toolset]
   makes the host refuse to run, so an operator [args] must not set it. *)
let muse_toolset_args ?mcp_server posture =
  let restricted native_tools =
    let mcp_tools =
      match mcp_server with
      | Some { name; tool_names = _ :: _; _ } -> [ Printf.sprintf "mcp__%s__*" name ]
      | Some { tool_names = []; _ } | None -> []
    in
    let names = List.map (fun tool -> `String tool) (native_tools @ mcp_tools) in
    [ "-c"; "run.toolset=" ^ Yojson.Safe.to_string (`List names) ]
  in
  match posture with
  | Some Runtime_native_tools.Native_full -> []
  | Some Runtime_native_tools.Native_read -> restricted [ "read_file"; "search" ]
  | Some Runtime_native_tools.Native_none | None -> restricted []
;;

let build_argv
      ?native_posture
      ?mcp_server
      (config : config)
      ~gemini_dir
  =
  let profile = profile_of_driver config.driver in
  let base_args = if config.args <> [] then config.args else profile.default_args in
  match config.driver with
  | Antigravity ->
    let gemini_args =
      match gemini_dir with
      | Some dir -> [ "--gemini-dir"; dir ]
      | None -> []
    in
    let allow_skip_perm =
      match native_posture with
      | Some (Runtime_native_tools.Native_none | Runtime_native_tools.Native_read) -> false
      | Some Runtime_native_tools.Native_full | None -> config.dangerously_skip_permissions
    in
    let skip_perm =
      if allow_skip_perm then [ "--dangerously-skip-permissions" ] else []
    in
    (config.cli_path :: base_args) @ gemini_args @ skip_perm
  | Kimi_code ->
    (* kimi requires global options such as --skills-dir BEFORE the `acp` subcommand.
       Under [Native_none], suppress --skills-dir so no host filesystem paths are exposed. *)
    let suppress_skills_dir =
      match native_posture with
      | Some Runtime_native_tools.Native_none -> true
      | Some (Runtime_native_tools.Native_read | Runtime_native_tools.Native_full) | None ->
        false
    in
    let pre_args =
      if profile.supports_skills_dir_flag && not suppress_skills_dir
      then
        List.concat_map
          (fun dir -> if Sys.file_exists dir then [ "--skills-dir"; dir ] else [])
          config.skills_dirs
      else []
    in
    (config.cli_path :: pre_args) @ base_args
  | Mistral_vibe | Grok_build -> config.cli_path :: base_args
  | Muse_code ->
    (config.cli_path :: base_args)
    @ muse_required_args
    @ muse_contributor_args config.contributor_mode
    @ muse_effort_args config.start_effort
    @ compaction_point_args profile config.agent_compaction
    @ muse_toolset_args ?mcp_server native_posture
;;

let foreground_process_mgr ~clock ?(grace_seconds = default_reap_grace_seconds) () =
  Posix_spawn_process_mgr.foreground_mgr ~clock ~grace_seconds
;;

type ndjson_read =
  | Ndjson_line of string
  | Ndjson_eof
  | Ndjson_line_too_long of { max_bytes : int }

let ndjson_line_too_long_detail ~max_bytes =
  Printf.sprintf "stdout NDJSON frame exceeded %d-byte ceiling" max_bytes
;;

let read_ndjson_line ~max_bytes reader =
  match Eio.Buf_read.line reader with
  | line -> Ndjson_line line
  | exception End_of_file -> Ndjson_eof
  | exception Eio.Buf_read.Buffer_limit_exceeded ->
    Ndjson_line_too_long { max_bytes }
;;

let start ?(on_initialize_error = ignore) ~sw ~proc_mgr ~clock ?fs ~(config : config) ?mcp_server ?native_posture ?grok_host_use
    ?kept_home ?(keeps_session = false) ?(remove_with_host = []) ?(on_host_event = ignore) () =
  let profile = profile_of_driver config.driver in
  if String.trim config.cli_path = ""
  then Error (Invalid_config "cli_path must be non-empty")
  else if String.trim config.cwd = ""
  then Error (Invalid_config "cwd must be non-empty")
  else if config.driver = Muse_code && Option.is_some config.oauth_source
  then Error (Invalid_config "ACP driver muse_code requires host sign-in with the credential file binding unset")
  else if config.driver = Grok_build && Option.is_some config.oauth_source
  then
    Error
      (Invalid_config
         "ACP driver grok_build signs in through the operator's grok login; unset the credential file binding")
  else if Option.is_some config.agent_compaction && not (takes_compaction_point config.driver)
  then
    Error
      (Invalid_config
         (Printf.sprintf
            "ACP driver %s takes no compaction point; leave agent-compaction-threshold unset"
            (driver_to_string config.driver)))
  else (
    let* gemini_dir, managed_schema_root =
      match profile.mcp_wiring with
      | Gemini_dir_mcp_config ->
        Result.map
          (fun (folder, schema_root) -> Some folder, schema_root)
          (prepare_antigravity_gemini_dir
             ~kept_dir:kept_home
             ~oauth_source:config.oauth_source
             ~mcp_server
             ~cwd:config.cwd
             ~native_posture)
      | Session_new_http_mcp -> Ok (None, None)
    in
    let mcp_server_name = Option.map (fun (srv : mcp_http_server) -> srv.name) mcp_server in
    let stderr_secrets = stderr_secrets_of_mcp_server mcp_server in
    let gemini_dir_cleaned = Atomic.make false in
    (* For a start that ends before its host is spawned, and at [sw]'s end;
       once a host was spawned, its reaper removes what goes with it first. *)
    let cleanup_gemini_dir () =
      if Atomic.compare_and_set gemini_dir_cleaned false true
      then with_gemini_dir_leftovers gemini_dir remove_host_folders_at_release
    in
    Eio.Switch.on_release sw cleanup_gemini_dir;
    let server_env = Unix.environment () in
    let env =
      host_environment
        ~base_env:server_env
        ~driver:config.driver
        ~extra_strip_env:config.strip_env
        ~git_author_environment:config.git_author_environment
        ?mcp_server
        native_posture
    in
    let own_home client =
      if keeps_session
      then Ok (env, None, None, None)
      else
        let* home = create_isolated_workspace ~sw ~prefix:"client-home" () in
        match
          Eio_guard.run_in_systhread ~label:"acp-client-home" @@ fun () ->
          Runtime_acp_home.prepare_private ~env ~home client
        with
        | Ok env -> Ok (env, None, None, Some home)
        | Error detail ->
          cleanup_gemini_dir ();
          Error (Invalid_config detail)
    in
    (* [made_home]: a home made for this host alone, removed with it. *)
    let* env, grok_agent_profile, host_saved_media_root, made_home =
      match config.driver with
      | Grok_build ->
        let* isolated_home = create_isolated_workspace ~sw ~prefix:"grok-home" () in
        (match
           ( Runtime_grok_home.prepare
               ~home:isolated_home
               ~use:
                 (match grok_host_use with
                  | Some use -> use
                  | None -> Runtime_grok_home.Keeper_turn native_posture)
           , grok_home_environment ~env:server_env ~isolated_home )
         with
         | Ok profile_path, Ok entries ->
           Ok
             ( Runtime_child_environment.set entries env
             , Some profile_path
             , Option.map
                 (fun grok_home -> Filename.concat grok_home grok_sessions_dir)
                 (List.assoc_opt grok_home_env entries)
             , Some isolated_home )
         | Error detail, (Ok _ | Error _) | Ok _, Error detail ->
           cleanup_gemini_dir ();
           Error (Invalid_config detail))
      | Muse_code ->
        (* A Keeper's host gets its Keeper's HOME, kept across starts; any
           other host an empty one that goes with it. *)
        let* home, made_home =
          match kept_home with
          | Some home -> Ok (home, None)
          | None ->
            Result.map
              (fun home -> home, Some home)
              (create_isolated_workspace ~sw ~prefix:"muse-home" ())
        in
        (* A made HOME would have muse unpack its own skills and plugins again.
           With the links it reads the skills an earlier host left in a shared
           folder, which a host with no tool that writes may read, and does
           without the plugins ({!Runtime_muse_home.share_unpacked}). Sharing
           only makes the start faster: without it the host unpacks its own
           copy. *)
        let share () =
          match made_home, native_posture with
          | None, (None | Some _) | Some _, Some Runtime_native_tools.Native_full -> Ok ()
          | Some home, (None | Some (Runtime_native_tools.Native_none | Native_read)) ->
            (match Env_config_core.masc_config_dir_opt () with
             | Some config_dir -> Runtime_muse_home.share_unpacked ~home ~config_dir
             | None -> Error "no user config directory is known (no absolute XDG_CONFIG_HOME and no HOME)")
        in
        let prepared =
          Eio_guard.run_in_systhread ~label:"muse-host-home" @@ fun () ->
          let* sign_in = Runtime_muse_home.operator_sign_in ~env:server_env in
          let* () = Runtime_muse_home.prepare ~home sign_in in
          Ok (share ())
        in
        (match prepared with
         | Ok shared ->
           Result.iter_error
             (Log.Runtime_agent.warn "this Muse host unpacks its own copy of what muse carries: %s")
             shared;
           Ok (Runtime_muse_home.host_environment ~home env, None, None, made_home)
         | Error detail ->
           cleanup_gemini_dir ();
           Error (Invalid_config detail))
      | Kimi_code -> own_home Runtime_acp_home.Kimi_code
      | Mistral_vibe -> own_home Runtime_acp_home.Mistral_vibe
      | Antigravity -> Ok (env, None, None, None)
    in
    let* host_args =
      match grok_agent_profile with
      | None -> Ok config.args
      | Some profile_path ->
        let base_args = if config.args <> [] then config.args else profile.default_args in
        grok_agent_args ~profile_path base_args
        |> Result.map_error (fun detail ->
          cleanup_gemini_dir ();
          Invalid_config detail)
    in
    let usage_journal =
      match profile.usage_channel with
      | Usage_over_acp | Usage_in_grok_prompt_meta -> No_usage_journal
      | Usage_in_muse_session_journal ->
        Muse_usage_journal (Runtime_muse_session_log.root_of_environment env)
    in
    let compaction_journal =
      match profile.compaction_record with
      | Compaction_in_usage -> No_compaction_journal
      | Compaction_in_kimi_session_record ->
        Kimi_compaction_journal
          { root = Runtime_kimi_session_log.root_of_environment env
          ; counted_to = Hashtbl.create 4
          }
    in
    let* resolved_cli_path =
      match Runtime_official_cli_install.spawn_path
              (install_client_of_driver config.driver) ~command:config.cli_path with
      | Ok path -> Ok path
      | Error error ->
        cleanup_gemini_dir ();
        Error (Invalid_config (Runtime_official_cli_install.path_error_message error))
    in
    let* cwd_path =
      let resolved =
        match fs with
        | Some fs_root -> Some Eio.Path.(fs_root / config.cwd)
        | None ->
          (match Eio_context.get_env_opt () with
           | Some eio_env -> Some Eio.Path.(Eio.Stdenv.fs eio_env / config.cwd)
           | None ->
             Option.map (fun fs_root -> Eio.Path.(fs_root / config.cwd)) (Fs_compat.get_fs_opt ()))
      in
      match resolved, native_posture with
      | None, Some Runtime_native_tools.Native_none ->
        cleanup_gemini_dir ();
        Error
          (Invalid_config
             "Native_none ACP isolation requires ~fs or an initialized Eio filesystem to bind child cwd")
      | None, (Some (Runtime_native_tools.Native_read | Runtime_native_tools.Native_full) | None)
      | Some _, (Some _ | None) -> Ok resolved
    in
    (* A Kimi [none] host loads the MASC tools alone. A profile that could
       not be written refuses the start, since starting anyway would load
       what it leaves out; the next spawn gets a new empty folder. *)
    let* () =
      match config.driver, native_posture with
      | Kimi_code, Some Runtime_native_tools.Native_none ->
        Runtime_kimi_agent_profile.write_masc_only ~cwd:config.cwd ~mcp_server_name
        |> Result.map_error (fun detail ->
          cleanup_gemini_dir ();
          Invalid_config detail)
      | Kimi_code, (Some (Runtime_native_tools.Native_read | Runtime_native_tools.Native_full) | None)
      | (Antigravity | Mistral_vibe | Muse_code | Grok_build), (Some _ | None) -> Ok ()
    in
    let argv =
      build_argv
        ?native_posture
        ?mcp_server
        { config with cli_path = resolved_cli_path; args = host_args }
        ~gemini_dir:(Option.map gemini_dir_path gemini_dir)
    in
    let started_at = Time_compat.now () in
    let close_promise, resolve_close = Eio.Promise.create () in
    let close_signalled = Atomic.make false in
    let signal_close () =
      if Atomic.compare_and_set close_signalled false true
      then Eio.Promise.resolve resolve_close ()
    in
    (* What goes with this host is removed once its child is reaped, before
       the host is told ended, so a caller that waits for the reap also
       learns what stayed. *)
    let host_folders = Option.to_list made_home @ remove_with_host in
    let reaped_promise, resolve_reaped = Eio.Promise.create () in
    (* The reap is resolved even when [on_host_event] raises, so no close
       waits out [reap_wait_seconds] for a host that ended. A removal that
       raised is in [Host_ended] as a folder left; its exception is returned
       for the host's fiber to raise once this is done. *)
    let end_host () =
      let { folders = removed; raised } =
        Eio.Cancel.protect (fun () ->
          Atomic.set gemini_dir_cleaned true;
          with_gemini_dir_leftovers gemini_dir (fun leftovers ->
            remove_host_folders (leftovers @ host_folders)))
      in
      Fun.protect
        ~finally:(fun () -> ignore (Eio.Promise.try_resolve resolve_reaped removed : bool))
        (fun () -> on_host_event (Host_ended removed));
      raised
    in
    let await_reaped () =
      match Eio.Promise.peek reaped_promise with
      | Some removed -> close_outcome_of_host_folders removed
      | None ->
        Eio.Cancel.protect (fun () ->
          match
            Eio.Time.with_timeout clock reap_wait_seconds (fun () ->
              Ok (Eio.Promise.await reaped_promise))
          with
          | Ok removed -> close_outcome_of_host_folders removed
          | Error `Timeout -> Child_not_reaped)
    in
    let spawned_promise, resolve_spawned = Eio.Promise.create () in
    (* [fork_daemon] starts nothing on a switch cancelled while the host was
       being prepared, and then nobody would answer the promise below. *)
    Eio.Switch.check sw;
    Eio.Fiber.fork_daemon ~sw (fun () ->
      on_host_event Host_began;
      (* What the host itself raised goes on first; the removal's exception
         is then only in the log and in [Host_ended]. *)
      let removal_raised = ref None in
      Fun.protect ~finally:(fun () -> removal_raised := end_host ()) (fun () ->
        try
          Eio.Switch.run (fun child_sw ->
            if Atomic.get close_signalled
            then (
              match Eio.Promise.peek spawned_promise with
              | None -> Eio.Promise.resolve resolve_spawned (Error Client_closed)
              | Some _ -> ())
            else (
              match Process_eio.spawn_streaming_child ~sw:child_sw proc_mgr ?cwd:cwd_path ~env argv with
              | Error refusal ->
                Eio.Promise.resolve resolve_spawned (Error (Spawn_refused refusal))
              | Ok { Process_eio.process; to_stdin; from_stdout; from_stderr } ->
                let signal_term () =
                  try Eio.Process.signal process Sys.sigterm with
                  | Eio.Io _ | Unix.Unix_error _ -> ()
                in
                let mcp_server_isolation =
                  match (profile_of_driver config.driver).mcp_wiring, managed_schema_root with
                  | Gemini_dir_mcp_config, Some (pinned_srv, _) -> Single_pinned_server pinned_srv
                  | Gemini_dir_mcp_config, None | Session_new_http_mcp, _ -> Shared_or_multi_server
                in
                let t =
                  { driver = config.driver
                  ; start_effort = config.start_effort
                  ; capabilities =
                      { load_session = false
                      ; resume_session = false
                      ; close_session = false
                      ; additional_directories = false
                      ; image_prompt = false
                      ; embedded_context = false
                      ; mcp_http = false
                      ; antigravity_system_prompt_append = false
                      ; antigravity_tier = None
                      }
                  ; init_latency_ms = 0
                  ; managed_schema_root
                  ; saved_results_root =
                      Option.map
                        (fun folder -> Runtime_antigravity_kept_dir.brain (gemini_dir_path folder))
                        gemini_dir
                  ; mcp_server_name
                  ; mcp_server_isolation
                  ; host_saved_media_root
                  ; usage_journal
                  ; compaction_journal
                  ; stderr_secrets
                  ; clock = (clock :> float Eio.Time.clock_ty Eio.Resource.t)
                  ; signal_term
                  ; signal_close
                  ; await_reaped
                  ; to_stdin
                  ; write_mutex = Eio.Mutex.create ()
                  ; outbound_queue = Eio.Stream.create max_int
                  ; outbound_queued = Atomic.make 0
                  ; state_mutex = Stdlib.Mutex.create ()
                  ; next_id = 1
                  ; pending = Hashtbl.create 16
                  ; active_turn = None
                  ; session_observers = Hashtbl.create 4
                  ; selection_watches = Hashtbl.create 1
                  ; session_context = Hashtbl.create 4
                  ; cached_available_modes = []
                  ; cached_available_models = []
                  ; cached_config_options = []
                  ; activity = Atomic.make
                      { seen = Request_sent "initialize"; seen_at_ns = monotonic_now_ns () }
                  ; in_flight_external_work = Atomic.make 0
                  ; alive = Atomic.make true
                  ; closed = Atomic.make false
                  ; stderr_buf = Buffer.create 512
                  ; stderr_mutex = Stdlib.Mutex.create ()
                  }
                in
                Eio.Switch.on_release child_sw (fun () -> close_internal t);
                (* Dedicated outbound writer daemon decouples stdout-reader replies
                   (permission responses, unknown-method errors, cancel) from stdin writes. *)
                Eio.Fiber.fork_daemon ~sw:child_sw (fun () ->
                  (try
                     let rec loop () =
                       let json = Eio.Stream.take t.outbound_queue in
                       Atomic.decr t.outbound_queued;
                       match send_json t json with
                       | Ok () -> loop ()
                       | Error _ -> ()
                     in
                     loop ()
                   with
                   | Eio.Cancel.Cancelled _ as exn -> raise exn);
                  `Stop_daemon);
                (* Background stderr drain daemon *)
                Eio.Fiber.fork_daemon ~sw:child_sw (fun () ->
                  (try
                     let buf = Cstruct.create 4096 in
                     let rec loop () =
                       match Eio.Flow.single_read from_stderr buf with
                       | n when n > 0 ->
                         append_stderr t (Cstruct.to_string ~len:n buf);
                         loop ()
                       | _ -> ()
                       | exception End_of_file -> ()
                     in
                     loop ()
                   with
                   | Eio.Cancel.Cancelled _ as exn -> raise exn
                   | Eio.Io _ | Unix.Unix_error _ -> ());
                  `Stop_daemon);
                (* Background NDJSON stdout reader daemon *)
                Eio.Fiber.fork_daemon ~sw:child_sw (fun () ->
                  (try
                     let reader = Eio.Buf_read.of_flow ~max_size:max_ndjson_line_bytes from_stdout in
                     let rec loop () =
                       match read_ndjson_line ~max_bytes:max_ndjson_line_bytes reader with
                       | Ndjson_line line ->
                         let trimmed = String.trim line in
                         if trimmed <> ""
                         then (
                           match
                             Runtime_official_client_json.decode_line ~name:__FUNCTION__
                               Yojson.Safe.from_string trimmed
                           with
                           | msg -> dispatch_incoming_message t msg
                           | exception (Yojson.Json_error _ | Failure _) -> ());
                         loop ()
                       | Ndjson_eof ->
                         Atomic.set t.alive false;
                         fail_all_pending t "stdout EOF";
                         signal_close ()
                       | Ndjson_line_too_long { max_bytes } ->
                         Atomic.set t.alive false;
                         fail_all_pending t (ndjson_line_too_long_detail ~max_bytes);
                         signal_close ()
                     in
                     loop ()
                   with
                   | (Out_of_memory | Stack_overflow | Sys.Break | Eio.Cancel.Cancelled _) as exn ->
                     raise exn
                   | exn ->
                     Atomic.set t.alive false;
                     fail_all_pending t ("stdout reader failed: " ^ Printexc.to_string exn);
                     signal_close ());
                  `Stop_daemon);
                Eio.Promise.resolve resolve_spawned (Ok t);
                Eio.Promise.await close_promise))
        with
        | (Out_of_memory | Stack_overflow | Sys.Break | Eio.Cancel.Cancelled _) as exn ->
          (match Eio.Promise.peek spawned_promise with
           | None -> Eio.Promise.resolve resolve_spawned (Error Client_closed)
           | Some _ -> ());
          raise exn
        | exn ->
          (match Eio.Promise.peek spawned_promise with
           | None ->
             Eio.Promise.resolve
               resolve_spawned
               (Error (Protocol_error { stage = "spawn"; detail = Printexc.to_string exn }))
           | Some _ -> ()));
      raise_removal_exception !removal_raised;
      `Stop_daemon);
    let* t =
      try Eio.Promise.await spawned_promise with
      | Eio.Cancel.Cancelled _ as exn ->
        Eio.Cancel.protect (fun () ->
          signal_close ();
          match Eio.Promise.peek spawned_promise with
          | Some (Ok t) -> close t
          | Some (Error _) | None ->
            (match await_reaped () with
             | Closed | Host_folders_left _ -> ()
             | Child_not_reaped ->
               Log.Runtime_agent.warn
                 "ACP client %s start cancelled; its child was not reaped within %.1fs"
                 (driver_to_string config.driver)
                 reap_wait_seconds));
        raise exn
    in
    let init_params =
      `Assoc
        [ "protocolVersion", `Int protocol_version
        ; "clientCapabilities", `Assoc []
        ; ( "clientInfo"
          , `Assoc
              [ "name", `String (Env_config_runtime.Official_clients.client_name ())
              ; "version", `String Build_version.current
              ] )
        ]
    in
    let init_result =
      try
        rpc_call_decoded
          t
          ~method_name:"initialize"
          ~params:init_params
          ~decoder:{ decode = parse_initialize_result }
      with
      | Eio.Cancel.Cancelled _ as exn ->
        Eio.Cancel.protect (fun () -> close t);
        raise exn
    in
    match init_result with
    | Error cause as err ->
      Fun.protect ~finally:(fun () -> close t) (fun () -> on_initialize_error cause);
      err
    | Ok caps ->
      let init_ms =
        Int.of_float (Float.max 0.0 ((Time_compat.now () -. started_at) *. 1000.0))
      in
      t.capabilities <- caps;
      t.init_latency_ms <- init_ms;
      record_observed_image_prompt ~driver:config.driver ~cli_path:config.cli_path caps.image_prompt;
      Ok t)
;;

(* ── Session lifecycle RPCs ───────────────────────────────────────────────── *)

let set_mode t ~session_id ~mode_id =
  let params = `Assoc [ "sessionId", `String session_id; "modeId", `String mode_id ] in
  rpc_call_decoded
    t
    ~method_name:"session/set_mode"
    ~params
    ~decoder:{ decode = (fun _ -> Ok ()) }
;;

let set_model t ~session_id ~model_id =
  let params = `Assoc [ "sessionId", `String session_id; "modelId", `String model_id ] in
  rpc_call_decoded
    t
    ~method_name:"session/set_model"
    ~params
    ~decoder:{ decode = (fun _ -> Ok ()) }
;;

let send_config_option ?on_result t ~session_id ~config_id ~value =
  let params =
    `Assoc
      [ "sessionId", `String session_id
      ; "configId", `String config_id
      ; "value", `String value
      ]
  in
  rpc_call_decoded
    ?on_result
    t
    ~method_name:"session/set_config_option"
    ~params
    ~decoder:{ decode = (fun json -> Ok (config_snapshot json)) }
;;

let set_config_option t ~session_id ~config_id ~value =
  send_config_option t ~session_id ~config_id ~value
  |> Result.map (Option.value ~default:[])
;;

(* A close is best effort on a session the caller is leaving, so the caller
   bounds how long it waits for the agent to confirm. *)
let close_session ~timeout_s t ~session_id =
  with_state_lock t (fun () ->
    Hashtbl.remove t.selection_watches session_id;
    Hashtbl.remove t.session_context session_id);
  let method_name = "session/close" in
  let params = `Assoc [ "sessionId", `String session_id ] in
  rpc_call_with_wait
    t
    ~method_name
    ~params
    ~decoder:{ decode = (fun _ -> Ok ()) }
    ~wait:(fun promise ->
      match Eio.Time.with_timeout t.clock timeout_s (fun () -> Ok (Eio.Promise.await promise)) with
      | Ok resp -> Ok resp
      | Error `Timeout ->
        (match Eio.Promise.peek promise with
         | Some resp -> Ok resp
         | None -> Error (Timeout (Runtime_timeout_payload.of_acp ~stage:method_name ~timeout_s))))
;;

let with_session_observer t ~session_id ~on_event f =
  with_state_lock t (fun () -> Hashtbl.replace t.session_observers session_id on_event);
  Fun.protect
    ~finally:(fun () -> with_state_lock t (fun () -> Hashtbl.remove t.session_observers session_id))
    f
;;

(* Keep advertised choices for the next request without answering a
   current-value comparison from an earlier selection or session. *)
let option_menu options =
  List.map (fun (opt : config_option) -> { opt with current_value = "" }) options
;;

(* Some hosts reply to load/resume with just [{}]. Only an omitted
   field on such a reply can reuse a menu. An explicit empty menu revokes
   the choices, and cached options cannot attest to an active value. *)
let session_catalog t ?reattached ?replayed_options (info : session_info) =
  let omitted field =
    match reattached with
    | None -> false
    | Some json -> Option.is_none (json_field field json)
  in
  with_state_lock t (fun () ->
    let available_modes =
      if omitted "modes" then t.cached_available_modes else info.available_modes
    and available_models =
      if omitted "models" then t.cached_available_models else info.available_models
    and config_options =
      if not (omitted "configOptions") then info.config_options
      else match replayed_options with
        | Some options -> options
        | None -> option_menu t.cached_config_options
    in
    t.cached_available_modes <- available_modes;
    t.cached_available_models <- available_models;
    t.cached_config_options <- config_options;
    { info with available_modes; available_models; config_options })
;;

let is_effort_category = function
  | Some ("thought_level" | "thinking") -> true
  | Some _ | None -> false
;;

let parse_wire_effort ~driver (raw : string) : Llm_provider.Reasoning_effort.t option =
  effort_of_driver_string ~driver raw
;;

let preferred_wire_value_of_effort ~driver (effort : Llm_provider.Reasoning_effort.t) : string =
  let module E = Llm_provider.Reasoning_effort in
  match driver with
  | Antigravity | Kimi_code | Muse_code | Grok_build -> E.to_string effort
  | Mistral_vibe ->
    (match effort with
     | E.None_ -> "off"
     | E.Minimal | E.Low | E.Medium | E.High | E.XHigh | E.Max | E.Ultra ->
       E.to_string effort)
;;

let resolve_model_option_value ~driver ~(requested : model_selection) ~(option : config_option) =
  match requested with
  | Keep_cli_default -> None
  | Explicit_model raw ->
    let trimmed = String.trim raw in
    if trimmed = ""
    then None
    else (
      let candidate =
        match option.available_values with
        | [] -> Some trimmed
        | available when List.mem trimmed available -> Some trimmed
        | available ->
          Log.Runtime_agent.warn
            "skipping unsupported ACP config option %s=%S for %s (available: [%s])"
            option.id
            trimmed
            (driver_to_string driver)
            (String.concat ", " available);
          None
      in
      match candidate with
      | Some value when not (String.equal value option.current_value) -> Some value
      | Some _ | None -> None)
;;

(* Clamp a typed {!Llm_provider.Reasoning_effort.t} against the CLI's advertised
   [available_values] using {!Llm_provider.Reasoning_effort.compare} / [rank].
   Never silently upgrades upward (e.g. Low -> Medium/High) and never silently
   disables thinking (positive effort -> None_/off); if no matching effort <=
   requested exists, logs a warning and returns [None] so the CLI keeps its
   active default. *)
let resolve_effort_option_value
      ~driver
      ~(requested : Llm_provider.Reasoning_effort.t)
      ~(option : config_option)
  =
  let module E = Llm_provider.Reasoning_effort in
  let candidate =
    match option.available_values with
    | [] -> Some (preferred_wire_value_of_effort ~driver requested)
    | available ->
      let parsed_rev, unrecognized_rev =
        List.fold_left
          (fun (ok_acc, bad_acc) wire ->
             match parse_wire_effort ~driver wire with
             | Some eff -> (eff, wire) :: ok_acc, bad_acc
             | None -> ok_acc, wire :: bad_acc)
          ([], [])
          available
      in
      let parsed = List.rev parsed_rev in
      let unrecognized = List.rev unrecognized_rev in
      if unrecognized <> []
      then
        Log.Runtime_agent.warn
          "ignoring unrecognized advertised ACP effort values [%s] on %s option %s"
          (String.concat ", " unrecognized)
          (driver_to_string driver)
          option.id;
      let exact_matches =
        List.filter_map
          (fun (eff, wire) -> if E.equal eff requested then Some wire else None)
          parsed
      in
      (match exact_matches with
       | first :: _ ->
         if List.mem option.current_value exact_matches
         then Some option.current_value
         else (
           let preferred = preferred_wire_value_of_effort ~driver requested in
           if List.mem preferred exact_matches then Some preferred else Some first)
       | [] ->
         if E.rank requested = 0
         then (
           Log.Runtime_agent.warn
             "skipping ACP effort %s on %s option %s (no %S value advertised in [%s])"
             (E.to_string requested)
             (driver_to_string driver)
             option.id
             (preferred_wire_value_of_effort ~driver requested)
             (String.concat ", " available);
           None)
         else (
           let below_positive =
             List.filter
               (fun (eff, _) -> E.rank eff > 0 && E.compare eff requested <= 0)
               parsed
           in
           match below_positive with
           | [] ->
             Log.Runtime_agent.warn
               "skipping ACP effort %s on %s option %s (no advertised positive effort <= requested in [%s]; keeping CLI default)"
               (E.to_string requested)
               (driver_to_string driver)
               option.id
               (String.concat ", " available);
             None
           | first :: rest ->
             let _, wire =
               List.fold_left
                 (fun ((best_eff, _) as best) ((cand_eff, _) as cand) ->
                    if E.compare cand_eff best_eff > 0 then cand else best)
                 first
                 rest
             in
             Some wire))
  in
  match candidate with
  | Some value when not (String.equal value option.current_value) -> Some value
  | Some _ | None -> None
;;

let find_option options id =
  List.find_opt (fun (opt : config_option) -> String.equal opt.id id) options
;;

let find_effort_option options config_id =
  match find_option options config_id with
  | Some _ as found -> found
  | None -> List.find_opt (fun (opt : config_option) -> is_effort_category opt.category) options
;;

let find_model_option ~driver options =
  match find_option options (profile_of_driver driver).model_config_id with
  | Some _ as found -> found
  | None ->
    List.find_opt (fun (opt : config_option) ->
        Option.equal String.equal opt.category (Some "model")) options
;;

let option_model (option : config_option) =
  trim_nonempty_opt (Some option.current_value)
;;

(* No model entry leaves the observation alone. A model entry with
   no value explicitly withdraws it. A snapshot always replaces the menu. *)
let model_report ~driver options =
  Option.map option_model (find_model_option ~driver options)
;;

(* A partial refresh can retire a model option without withdrawing the
   selection. Retain only the observed ID and value, never its old menu. *)
let model_choice ~driver ?previous options =
  match find_model_option ~driver options with
  | Some option -> Some (option.id, option_model option)
  | None -> previous
;;

(* An ACP host can report the family and the effort separately, in either
   order. Track the value without restoring expired options to the menu. *)
let effort_report ~driver options =
  match (profile_of_driver driver).effort_channel with
  | Effort_at_start -> None
  | Effort_in_session { config_id } ->
    Option.map (fun (opt : config_option) -> String.trim opt.current_value)
      (find_effort_option options config_id)
;;

let session_after_event ~driver (info : session_info) = function
  | Mode_updated id -> { info with current_mode_id = Some id }
  | Config_options_updated config_options ->
    let reported_effort = match effort_report ~driver config_options with
      | Some _ as value -> value
      | None -> info.reported_effort
    in
    let info = { info with config_options; reported_effort } in
    (match model_report ~driver config_options with
     | None -> info
     | Some model ->
       { info with current_model_id = model; reported_model_id = model })
  | Text_delta _ | Thought_delta _ | Media_output _ | Tool_call_started _
  | Tool_call_updated _ | Usage_updated _ -> info
;;

(* Antigravity exposes a full ID in models and can use a base name and
   separate thought level in configOptions. A different explicit
   level must never count for the requested one. *)
let model_components ~driver expected =
  match driver, String.rindex_opt expected '-' with
  | Antigravity, Some i when i > 0 ->
    let suffix = String.sub expected (i + 1) (String.length expected - i - 1) in
    Option.map (fun level -> String.sub expected 0 i, level)
      (effort_of_driver_string ~driver suffix)
  | (Antigravity | Kimi_code | Mistral_vibe | Muse_code | Grok_build), (Some _ | None) ->
    None
;;

let names_model ~driver ~available_models expected value =
  String.equal expected value ||
  Option.fold ~none:false ~some:(fun (short, _) ->
    String.equal short value && List.mem expected available_models)
    (model_components ~driver expected)
;;

let agrees_with_model_effort ~driver expected value =
  match model_components ~driver expected with
  | None -> true
  | Some (_, level) -> effort_of_driver_string ~driver value = Some level
;;

let initial_session ~driver ?replayed_model (info : session_info) =
  let model = match info.current_model_id with
    | Some _ -> info.reported_model_id
    | None ->
      Option.value (model_report ~driver info.config_options) ~default:replayed_model in
  { info with current_model_id = model; reported_model_id = model
            ; reported_effort = effort_report ~driver info.config_options }
;;

let watch_until_prompt t ~expected ~refuse result =
  match parse_session_info result with
  | Error _ -> () (* The RPC decoder reports the malformed response. *)
  | Ok info ->
    let driver = t.driver in
    let available_models = info.available_models in
    let accepts options =
      let model_ok = match model_report ~driver options with
        | None -> true
        | Some None -> false
        | Some (Some id) -> names_model ~driver ~available_models expected id
      in
      model_ok && Option.fold ~none:true ~some:(agrees_with_model_effort ~driver expected)
        (effort_report ~driver options)
    in
    let advance phase options =
      match phase with
      | Initial_menu (state, previous) ->
        let state = session_after_event ~driver state (Config_options_updated options) in
        Initial_menu (state, model_choice ~driver ?previous options)
      | Awaiting_prompt -> if accepts options then Awaiting_prompt else Selection_changed
      | Selection_changed -> Selection_changed
    in
    let phase = Initial_menu (initial_session ~driver info, model_choice ~driver info.config_options) in
    with_state_lock t (fun () ->
      Hashtbl.replace t.selection_watches info.session_id { advance; phase; refuse })
;;

let keeps_named_model ~driver ~model (info : session_info) =
  match model with
  | Keep_cli_default -> false
  | Explicit_model expected ->
    let matches = names_model ~driver ~available_models:info.available_models expected in
    (* session/new can report both currentModelId and a model config
       option. They must agree. After a set_model acknowledgement without
       a report the old menu is retained with its values cleared. *)
    let menu_matches = match model_report ~driver info.config_options with
      | None -> true
      | Some (Some value) -> matches value
      | Some None -> Option.is_none info.reported_model_id
    in
    let effort_matches =
      match model_components ~driver expected, (profile_of_driver driver).effort_channel with
      | Some _, Effort_in_session { config_id } ->
        let agrees = agrees_with_model_effort ~driver expected in
        let current = Option.bind (find_effort_option info.config_options config_id) option_model in
        Option.fold ~none:true ~some:agrees current
        && Option.fold ~none:true ~some:agrees info.reported_effort
      | None, (Effort_at_start | Effort_in_session _) | Some _, Effort_at_start -> true
    in
    Option.fold ~none:false ~some:matches info.current_model_id &&
    Option.fold ~none:true ~some:matches info.reported_model_id &&
    menu_matches && effort_matches
;;

(* Keep the latest option list for the next request, and independently
   track the last actual report of the model. Some drivers follow a model
   notification with only the effort options. An explicitly blank model
   clears the observation. The reply, if present, follows the notifications. *)
let observe_options_during ?required_choice ?(on_model_unavailable = Fun.id) t (info : session_info) f =
  (* An option can disappear between mode selection and the effort reply.
     Preserve its last explicit setting separately from the current menu.
     When checking a named option, only that ID can resolve the choice. *)
  let observed = Atomic.make (None, None) in
  let update options =
    let previous, choice = Atomic.get observed in
    let next = session_after_event ~driver:t.driver (Option.value previous ~default:info)
        (Config_options_updated options) in
    let latest = match required_choice with
      | None -> find_model_option ~driver:t.driver options
      | Some (id, _) -> find_option options id
    in
    let choice = match latest with
      | Some option -> Some (option.id, option_model option)
      | None -> choice
    in
    Atomic.set observed (Some next, choice)
  in
  let* () =
    with_session_observer t ~session_id:info.session_id
      ~on_event:(function
        | Config_options_updated options -> update options
        | Text_delta _ | Thought_delta _ | Media_output _ | Tool_call_started _
        | Tool_call_updated _ | Usage_updated _ | Mode_updated _ -> ())
      (fun () -> f update)
  in
  let latest, choice = Atomic.get observed in
  match required_choice, choice with
  | Some (_, expected), Some (_, actual) when actual <> Some expected ->
    on_model_unavailable ();
    Error (Protocol_error
      { stage = "session/set_config_option"
      ; detail = "the session did not keep the requested model option" })
  | Some _, Some _ | Some _, None | None, _ -> Ok (latest, choice)
;;

let apply_session_options
      ?(require_model = false)
      ?on_model_unavailable
      ?opening_choice
      t
      (info : session_info)
      ~mode
      ~(model : model_selection option)
      ~(effort : (string * Llm_provider.Reasoning_effort.t) option)
  =
  let guarded = require_model && Option.is_some on_model_unavailable in
  let on_model_unavailable = Option.value on_model_unavailable ~default:Fun.id in
  let initial_choice = model_choice ~driver:t.driver ?previous:opening_choice info.config_options in
  let* info, active_choice =
    match Option.map String.trim mode with
    | None | Some "" -> Ok (info, initial_choice)
    | Some desired when info.current_mode_id = Some desired -> Ok (info, initial_choice)
    | Some desired when info.available_modes = [] || List.mem desired info.available_modes ->
      let* updated, choice =
        observe_options_during t info (fun _ ->
          set_mode t ~session_id:info.session_id ~mode_id:desired) in
      let info = Option.value updated ~default:info in
      let active = match choice with Some _ -> choice | None -> initial_choice in
      Ok ({ info with current_mode_id = Some desired }, active)
    | Some desired ->
      Error
        (Protocol_error
           { stage = "session/set_mode"
           ; detail = Printf.sprintf
               "requested ACP mode %S is not advertised by %s (available: [%s])"
               desired (driver_to_string t.driver) (String.concat ", " info.available_modes)
           })
  in
  let send_option ~config_id ~value update =
    (* A refresh after the acknowledgement supersedes the reply, including
       when both arrived in the same read from stdout. *)
    let on_result json = Option.iter update (config_snapshot json) in
    let* _ = send_config_option ~on_result t ~session_id:info.session_id ~config_id ~value in
    Ok ()
  in
  let require_choice id value =
    if require_model then Some (id, value) else None in
  let select_model ?option_id id send =
    (* The requested protocol ID may include effort while the host reports
       a shorter alias. Only a new snapshot can attest to the new identity. *)
    let selected =
      { info with current_model_id = Some id; reported_model_id = None; reported_effort = None }
    in
    let required_choice = Option.bind option_id (fun key -> require_choice key id) in
    let* update, _ = observe_options_during ?required_choice ~on_model_unavailable t selected send in
    let next = match update, option_id with
      | None, _ -> { selected with config_options = option_menu info.config_options }
      | Some state, Some _ -> state
      | Some state, None ->
        (* Only a protocol ID can differ from the accompanying option.
           An explicit clear still withdraws the selection. *)
        { state with current_model_id = Option.map (fun _ -> id) state.current_model_id }
    in
    Ok (next, required_choice)
  in
  let* selected, required_choice =
    let unchanged = Ok (info, None) in
    let unavailable requested =
      if require_model then (
        on_model_unavailable ();
        Error
          (Protocol_error
             { stage = "session/set_model"
             ; detail = Printf.sprintf "cannot select requested ACP model %S for %s"
                 requested (driver_to_string t.driver) }))
      else unchanged
    in
    match model with
    | None | Some Keep_cli_default -> unchanged
    | Some (Explicit_model m) when info.current_model_id = Some m ->
      (match active_choice with
       | Some (id, Some value) when String.equal m value -> Ok (info, require_choice id m)
       (* A mode switch may send only effort settings. The model entry
          from session/new still describes the active choice. *)
       | Some (_, value) when guarded &&
           not (Option.fold ~none:false
             ~some:(names_model ~driver:t.driver ~available_models:info.available_models m) value) ->
         unavailable m
       | Some _ | None -> unchanged)
    | Some (Explicit_model m) when List.mem m info.available_models ->
      select_model m (fun _ -> set_model t ~session_id:info.session_id ~model_id:m)
    | Some (Explicit_model m as requested) ->
      (match active_choice with
       | Some (id, Some value) when String.equal m value ->
         Ok ({ info with current_model_id = Some m }, require_choice id m)
       | None | Some _ ->
         (* A retired option can describe the current selection, but only
            a live menu can authorize a different selection. *)
         match find_model_option ~driver:t.driver info.config_options with
         | Some option ->
           (match resolve_model_option_value ~driver:t.driver ~requested ~option with
            | Some value ->
              select_model ~option_id:option.id value (send_option ~config_id:option.id ~value)
            | None -> unavailable m)
         | None ->
           if info.available_models <> [] && not require_model then
             Log.Runtime_agent.warn
               "skipping unsupported ACP model %S for %s (availableModels: [%s])"
               m (driver_to_string t.driver) (String.concat ", " info.available_models);
           unavailable m)
  in
  let* session =
    match effort with
    | None -> Ok selected
    | Some (config_id, requested) ->
      let options = selected.config_options in
      let option = find_effort_option options config_id in
      (match option with
       | None -> Ok selected
       | Some option ->
         (match resolve_effort_option_value ~driver:t.driver ~requested ~option with
          | None -> Ok selected
          | Some value when guarded && (match model with
              | Some (Explicit_model expected) ->
                not (agrees_with_model_effort ~driver:t.driver expected value)
              | Some Keep_cli_default | None -> false) ->
            (* A host may acknowledge the selection without reporting its
               value. Do not ask it to lower a pinned effort in the first place. *)
            on_model_unavailable ();
            Error (Protocol_error { stage = "session/set_config_option"
                                  ; detail = "the offered effort differs from the named model" })
          | Some value ->
            let* update, _ =
              observe_options_during ?required_choice ~on_model_unavailable t
                { selected with reported_effort = None }
                (send_option ~config_id:option.id ~value)
            in
            match update with
            | Some state -> Ok state
            | None ->
              let config_options = List.map (fun (item : config_option) ->
                  if String.equal item.id option.id then { item with current_value = value }
                  else item) options in
              Ok { selected with config_options; reported_effort = None }))
  in
  with_state_lock t (fun () -> t.cached_config_options <- session.config_options);
  Ok session
;;

(* What a session call has to set for [effort], with the id of the option it
   goes to. A host that took its effort at its start runs every session at that
   one: the same effort leaves nothing to set, and another is refused here,
   before the call sends its request. *)
let session_effort t effort =
  match (profile_of_driver t.driver).effort_channel, effort with
  | (Effort_in_session _ | Effort_at_start), None -> Ok None
  | Effort_in_session { config_id }, Some requested -> Ok (Some (config_id, requested))
  | Effort_at_start, Some requested ->
    let module Effort = Llm_provider.Reasoning_effort in
    if Option.equal Effort.equal t.start_effort (Some requested)
    then Ok None
    else
      Error
        (Invalid_config
           (Printf.sprintf
              "%s takes reasoning effort only when its process starts; this one started %s and cannot run a session at %s"
              (driver_to_string t.driver)
              (match t.start_effort with
               | Some started -> "at " ^ Effort.to_string started
               | None -> "without a declared effort")
              (Effort.to_string requested)))
;;

let reconfigure_session t info ?mode ?model ?effort () =
  let* effort = session_effort t effort in
  apply_session_options t info ~mode ~model ~effort
;;

let mcp_servers_param_for_driver driver mcp_server =
  let profile = profile_of_driver driver in
  match profile.mcp_wiring, mcp_server with
  | Session_new_http_mcp, Some srv -> `List [ mcp_server_to_acp_json srv ]
  | Session_new_http_mcp, None -> `List []
  | Gemini_dir_mcp_config, _ -> `List []
;;

let extra_dir_fields_for_client t additional_directories =
  match additional_directories with
  | _ :: _ as dirs when t.capabilities.additional_directories || t.driver = Mistral_vibe ->
    let existing = List.filter (fun d -> String.trim d <> "" && Sys.file_exists d) dirs in
    if existing = []
    then []
    else [ "additionalDirectories", `List (List.map (fun d -> `String d) existing) ]
  | _ -> []
;;

let new_session
      t
      ~cwd
      ?system_prompt_append
      ?before_send
      ?mcp_server
      ?(additional_directories = [])
      ?mode
      ?model
      ?(require_model = false)
      ?on_model_unavailable
      ?effort
      ()
  =
  let* effort = session_effort t effort in
  register_stderr_secrets t mcp_server;
  let profile = profile_of_driver t.driver in
  let meta_fields =
    match profile.system_prompt_channel, system_prompt_append with
    | Meta_antigravity_append, Some sp when String.trim sp <> "" ->
      [ ( "_meta"
        , `Assoc
            [ ( "antigravity"
              , `Assoc [ "systemPrompt", `Assoc [ "append", `String sp ] ] )
            ] )
      ]
    | Meta_antigravity_append, (Some _ | None)
    | Framed_in_first_prompt, (Some _ | None) -> []
  in
  let extra_dir_fields = extra_dir_fields_for_client t additional_directories in
  let params =
    `Assoc
      ([ "cwd", `String cwd
       ; "mcpServers", mcp_servers_param_for_driver t.driver mcp_server
       ]
       @ extra_dir_fields
       @ meta_fields)
  in
  let on_result = match require_model, model, on_model_unavailable with
    | true, Some (Explicit_model expected), Some refuse ->
      Some (watch_until_prompt t ~expected ~refuse)
    | false, _, _ | true, (None | Some Keep_cli_default), _
    | true, Some (Explicit_model _), None -> None
  in
  let* info =
    rpc_call_decoded
      ?before_send
      ?on_result
      t
      ~method_name:"session/new"
      ~params
        ~decoder:{ decode = parse_session_info }
  in
  let opened, opening_choice = with_state_lock t (fun () ->
    match Hashtbl.find_opt t.selection_watches info.session_id with
    | Some ({ phase = Initial_menu (state, choice); _ } as watch) ->
      watch.phase <- Awaiting_prompt;
      state, choice
    | None | Some { phase = Awaiting_prompt | Selection_changed; _ } ->
      initial_session ~driver:t.driver info, None) in
  let merged = session_catalog t opened in
  match apply_session_options ~require_model ?on_model_unavailable ?opening_choice
          t merged ~mode ~model ~effort with
  | Ok _ as ok -> ok
  | Error _ as error ->
    with_state_lock t (fun () -> Hashtbl.remove t.selection_watches info.session_id);
    error
;;

(* What a Muse session holds after a model request, as the provider counted
   it: that request's input plus its output, the number the other drivers send
   as [usage_update.used]. *)
let muse_held_tokens (request : Runtime_muse_session_log.counts) =
  request.Runtime_muse_session_log.input_tokens
  + request.Runtime_muse_session_log.output_tokens
;;

let attach_existing_session
      t
      ~method_name
      ~session_id
      ~cwd
      ?mcp_server
      ?(additional_directories = [])
      ?mode
      ?model
      ?effort
      ()
  =
  let* effort = session_effort t effort in
  register_stderr_secrets t mcp_server;
  let extra_dir_fields = extra_dir_fields_for_client t additional_directories in
  let params =
    `Assoc
      ([ "sessionId", `String session_id
       ; "cwd", `String cwd
       ; "mcpServers", mcp_servers_param_for_driver t.driver mcp_server
       ]
       @ extra_dir_fields)
  in
  let replayed_mode = Atomic.make None in
  let replayed_config = Atomic.make (None, None) in
  let replayed_used = Atomic.make None in
  let replayed_size = Atomic.make None in
  let on_replay_event = function
    | Mode_updated m -> Atomic.set replayed_mode (Some m)
    | Config_options_updated options ->
      let _, previous = Atomic.get replayed_config in
      let model = Option.value (model_report ~driver:t.driver options) ~default:previous in
      Atomic.set replayed_config (Some options, model)
    | Usage_updated { used; size; _ } ->
      (match used with Some _ as u -> Atomic.set replayed_used u | None -> ());
      (match size with Some _ as s -> Atomic.set replayed_size s | None -> ())
    | Text_delta _
    | Thought_delta _
    | Media_output _
    | Tool_call_started _
    | Tool_call_updated _ -> ()
  in
  let decoder =
    { decode =
        (fun json ->
           let id = Option.value (json_string_opt "sessionId" json) ~default:session_id in
           Ok (json, session_fields ~session_id:id json))
    }
  in
  let* reattached, raw_info =
    with_session_observer t ~session_id ~on_event:on_replay_event (fun () ->
      rpc_call_decoded t ~method_name ~params ~decoder)
  in
  let replayed_options, replayed_model = Atomic.get replayed_config in
  (* The reply may supersede a replayed model without sending a menu.
     Its own options, if present, still describe the same selection. *)
  let replayed_options = match raw_info.current_model_id with
    | None -> replayed_options
    | Some _ -> Option.map option_menu replayed_options in
  let with_replay =
    { raw_info with
      current_mode_id =
        (match raw_info.current_mode_id with
         | Some _ as m -> m
         | None -> Atomic.get replayed_mode)
    ; replayed_context_used =
        (match t.usage_journal with
         | No_usage_journal -> Atomic.get replayed_used
         (* Muse replays its estimate: what the session holds is its newest
            request's count, at the end of its journal. *)
         | Muse_usage_journal root ->
           (match
              Result.bind root (fun root ->
                Domain_pool_ref.submit_io_or_inline ~name:__FUNCTION__ (fun () ->
                  Runtime_muse_session_log.last_request
                    ~between_reads:Eio_guard.fair_yield root ~session_id))
            with
            | Ok newest -> Option.map muse_held_tokens newest
            | Error err ->
              Log.Runtime_agent.warn
                "Muse session %s: no count of what it holds, its journal is unreadable: %s"
                session_id
                (Runtime_muse_session_log.error_to_string err);
              None))
    ; replayed_context_size = Atomic.get replayed_size
    }
  in
  let selected = initial_session ~driver:t.driver ?replayed_model with_replay in
  let merged = session_catalog t ~reattached ?replayed_options selected in
  apply_session_options t merged ~mode ~model ~effort
;;

let load_session
      t
      ~session_id
      ~cwd
      ?mcp_server
      ?(additional_directories = [])
      ?mode
      ?model
      ?effort
      ()
  =
  attach_existing_session
    t
    ~method_name:"session/load"
    ~session_id
    ~cwd
    ?mcp_server
    ~additional_directories
    ?mode
    ?model
    ?effort
    ()
;;

let resume_session
      t
      ~session_id
      ~cwd
      ?mcp_server
      ?(additional_directories = [])
      ?mode
      ?model
      ?effort
      ()
  =
  attach_existing_session
    t
    ~method_name:"session/resume"
    ~session_id
    ~cwd
    ?mcp_server
    ~additional_directories
    ?mode
    ?model
    ?effort
    ()
;;

(* ── Prompt execution with streaming & cancellation ───────────────────────── *)

(* A host that keeps one session and only adds to it never counts less than it
   held before. A count below the one before it means the host shrank the
   session on its own: it compacted or reset it. The first count of a prompt
   is compared with the session's last count before the prompt. *)
let occupancy_fell ~prior_context_used readings =
  let rec fell last = function
    | [] -> false
    | used :: rest ->
      (match last with
       | Some last when used < last -> true
       | Some _ | None -> fell (Some used) rest)
  in
  fell prior_context_used readings
;;

(* The tokens of a prompt whose host reports none over ACP: its model requests,
   its approval reviews and its observers' requests, read from the host's
   journals. [acp_usage] keeps the context window the host does report. What
   the session holds is the newest request's counted input plus output, the
   number the other drivers send as [usage_update.used]; the host's own
   [used] is its estimate of that request's prompt and is not kept, and the
   input of the whole prompt adds up the context of every request and is no
   occupancy. *)
let usage_of_muse_turn (acp_usage : usage) (turn : Runtime_muse_session_log.turn) : usage =
  let total = Runtime_muse_session_log.total turn in
  let input_tokens = total.Runtime_muse_session_log.input_tokens in
  let output_tokens = total.Runtime_muse_session_log.output_tokens in
  { input_tokens
  ; output_tokens
  ; cached_read_tokens = Some total.Runtime_muse_session_log.cache_read_tokens
  ; cached_write_tokens = Some (Runtime_muse_session_log.total_cache_write_tokens turn)
  ; thought_tokens = total.Runtime_muse_session_log.reasoning_tokens
  ; total_tokens = input_tokens + output_tokens
  ; context_used = Option.map muse_held_tokens turn.Runtime_muse_session_log.last_request
  ; context_size = acp_usage.context_size
  }
;;

(* Some hosts write down what a prompt cost, or how it ended, in a file of
   their own. The functions below find, read and decode it on the pool: one
   prompt can add tens of megabytes to it, and the domain that waits here runs
   every other session of this process. *)

(* [read] runs on the pool after the host has answered. A caller that stops
   the turn keeps the session only if the prompt returns, so a cancellation
   waits for the read. *)
let read_after_answer ~name read =
  Eio.Cancel.protect (fun () -> Domain_pool_ref.submit_cpu_or_inline ~name read)
;;

(* Kimi Code 2.7.3 answers a prompt before it writes the prompt's [turn.ended]
   record. In four prompts measured on 2026-11-27 the record was missing at the
   answer and 20 ms later in all four, and present after 100 ms in one, after
   300 ms in three and after 1 s in all four (#55292). The record is read again
   until it holds the prompt's ending. A record that has none when the wait
   ends gives the prompt no ending, as a prompt the host never closed: 11 of
   187 prompts in three days of records had no [turn.ended], all of them
   cancelled or with no record at all. *)
let kimi_turn_end_wait_s = 3.0
let kimi_turn_end_poll_s = 0.05

let read_kimi_prompt_until_it_ends ~clock { since; carried_compactions } =
  let deadline = Eio.Time.now clock +. kimi_turn_end_wait_s in
  let rec read mark counted =
    (* The host can write the ending while a read waits for a worker or
       decodes, so the last read is one that began after the wait. *)
    let began = Eio.Time.now clock in
    let* record, next =
      read_after_answer ~name:__FUNCTION__ (fun () ->
        Runtime_kimi_session_log.read_prompt mark)
    in
    let compactions = counted + record.compactions in
    match record.turn_end with
    | None when Runtime_kimi_session_log.can_still_end next && began < deadline ->
      Eio.Time.sleep clock kimi_turn_end_poll_s;
      read next compactions
    | turn_end ->
      if Option.is_none turn_end then
        Log.Runtime_agent.warn "ACP Kimi: no attributable ending for this prompt";
      (* A known failure leaves its compactions for the next call. Advance
         the file mark so the next call never needs to parse its input again. *)
      let carried_compactions =
        match turn_end with
        | Some (Runtime_kimi_session_log.Turn_failed _) -> compactions
        | Some (Turn_completed | Turn_cancelled) | None -> 0
      in
      Ok (turn_end, compactions, { since = next; carried_compactions })
  in
  read since carried_compactions
;;

(* The journal's length before the prompt is sent: what it gains after that
   is the prompt's. A journal that cannot be found never stops the prompt. *)
let mark_usage_journal t ~session_id =
  match t.usage_journal with
  | No_usage_journal -> None
  | Muse_usage_journal root ->
    Some
      (Domain_pool_ref.submit_io_or_inline ~name:__FUNCTION__ (fun () ->
         let* root = root in
         Runtime_muse_session_log.mark root ~session_id))
;;

(* The same for a host that records its compactions in its own file. A
   prompt counts from where the session's last count stopped, so a prompt
   that failed or was cancelled leaves its compactions to this one. *)
let mark_compaction_journal t ~session_id ~blocks =
  match t.compaction_journal with
  | No_compaction_journal -> None
  | Kimi_compaction_journal { root; counted_to } ->
    let text =
      match blocks with
      | [ Text_block text ] -> Some (wire_text text)
      | [] | [ Image_block _ ] | _ :: _ :: _ -> None
    in
    let last = Hashtbl.find_opt counted_to session_id in
    let marked =
      let* since =
        Domain_pool_ref.submit_io_or_inline ~name:__FUNCTION__ (fun () ->
          let* since =
            match last with
            | Some cursor -> Runtime_kimi_session_log.mark_next_prompt cursor.since
            | None ->
              let* root = root in
              Runtime_kimi_session_log.mark root ~session_id
          in
          Ok (Runtime_kimi_session_log.expect_prompt since ~text))
      in
      let carried_compactions =
        match last with
        | Some cursor -> cursor.carried_compactions
        | None -> 0
      in
      let cursor = { since; carried_compactions } in
      Hashtbl.replace counted_to session_id cursor;
      Ok cursor
    in
    Some (counted_to, marked)
;;

(* What an answered prompt cost, and where the count came from. Without its
   journal a Muse prompt has no count of the session: the [used] its frames
   carried is the host's estimate. *)
let usage_of_answered_prompt ~journal_mark (acp_usage : usage) =
  let unreadable err = { acp_usage with context_used = None }, Usage_unreadable err in
  match journal_mark with
  | None -> acp_usage, Usage_from_acp
  | Some (Error err) -> unreadable err
  | Some (Ok mark) ->
    (match
       read_after_answer ~name:__FUNCTION__ (fun () ->
         Runtime_muse_session_log.read_turn mark)
     with
     | Ok turn -> usage_of_muse_turn acp_usage turn, Usage_from_muse_journal turn
     | Error err -> unreadable err)
;;

(* Muse Code reports its own compaction as a tool call that nothing but the
   title explains, and writes that call's id in its journal. So the calls the
   frames left unexplained are looked up there once the prompt is over, answered
   or refused, and each one that was a compaction is told to the listener again
   with what it was. A journal that cannot be read explains nothing, and the
   calls stay unexplained. *)
let report_muse_compactions ~journal_mark ~unexplained_calls ~on_event =
  let compactions_since mark =
    read_after_answer ~name:__FUNCTION__ (fun () ->
      Runtime_muse_session_log.compaction_calls mark)
  in
  match journal_mark with
  | Some marked when Hashtbl.length unexplained_calls > 0 ->
    (match Result.bind marked compactions_since with
     | Error err ->
       Log.Runtime_agent.warn
         "ACP Muse: the journal cannot say whether %d tool calls of this prompt were \
          compactions: %s"
         (Hashtbl.length unexplained_calls)
         (Runtime_muse_session_log.error_to_string err)
     | Ok calls ->
       (* An answered prompt still returns when its caller stops the turn. *)
       Eio.Cancel.protect (fun () ->
         List.iter
           (fun tool_call_id ->
              if Hashtbl.mem unexplained_calls tool_call_id
              then
                tell_listener
                  on_event
                  (Tool_call_updated
                     { tool_call_id
                     ; title = None
                     ; kind = None
                     ; status = None
                     ; raw_input = None
                     ; raw_output = None
                     ; identity =
                         Some (Host_session_tool { tool = Context_compaction; name = None })
                     ; media_outputs = []
                     }))
           calls))
  | Some _ | None -> ()
;;

let prompt
      t
      ~session_id
      ~blocks
      ?before_send
      ?on_prompt_sent
      ?(permission_policy = Allow_all)
      ?(on_event = ignore)
      ?prior_context_used
      ()
  =
  let* () = validate_prompt_blocks ~driver:t.driver ~capabilities:t.capabilities blocks in
  let started_at = Time_compat.now () in
  let text_buf = Buffer.create 1024 in
  let final_message_buf = Buffer.create 1024 in
  let final_message_id = ref None in
  let thought_buf = Buffer.create 512 in
  let agent_media_rev = ref [] in
  let tool_media_by_id : (string, media_output list) Hashtbl.t = Hashtbl.create 4 in
  let tool_media_order_rev = ref [] in
  let host_saved_by_key = Hashtbl.create 4 in
  let host_saved_order_rev = ref [] in
  let tool_calls = ref 0 in
  let unexplained_calls = Hashtbl.create 4 in
  let last_context_used = ref None in
  let last_context_size = ref None in
  let context_readings = ref [] in
  let streamed_usage = ref empty_usage in
  let profile = profile_of_driver t.driver in
  let note_call tool_call_id = function
    | Some (Native_tool _) | None -> Hashtbl.replace unexplained_calls tool_call_id ()
    | Some (Mcp_tool _ | Managed_mcp_schema_read _ | Host_session_tool _) ->
      Hashtbl.remove unexplained_calls tool_call_id
  in
  let append_bounded buf s =
    let remaining = max_prompt_stream_bytes - Buffer.length buf in
    if remaining > 0
    then (
      let len = min (String.length s) remaining in
      if len > 0 then Buffer.add_substring buf s 0 len)
  in
  let handle_event event =
    (match event with
     | Text_delta { text; message_id } ->
       append_bounded text_buf text;
       (match message_id with
        | Some id
          when text <> "" && not (Option.equal String.equal !final_message_id message_id) ->
          Buffer.clear final_message_buf;
          final_message_id := Some id
        | Some _ | None -> ());
       append_bounded final_message_buf text
     | Media_output media -> agent_media_rev := media :: !agent_media_rev
     | Thought_delta s -> append_bounded thought_buf s
     | Tool_call_started { tool_call_id; identity; _ } ->
       incr tool_calls;
       note_call tool_call_id (Some identity)
     | Tool_call_updated { tool_call_id; media_outputs; raw_output; identity; _ } ->
       note_call tool_call_id identity;
       if media_outputs <> [] then (
         if String.trim tool_call_id = "" then
           List.iter (fun media -> agent_media_rev := media :: !agent_media_rev) media_outputs
         else (
           if not (Hashtbl.mem tool_media_by_id tool_call_id) then
             tool_media_order_rev := tool_call_id :: !tool_media_order_rev;
           Hashtbl.replace tool_media_by_id tool_call_id media_outputs))
       else (
         (* A host that saves its picture to a file names the file instead;
            it is read when the prompt ends ({!read_host_saved_image}). *)
         match t.host_saved_media_root, identity, raw_output with
         | Some _, Some id, Some raw when acp_tool_identity_emits_generated_media id ->
           Option.iter
             (fun path ->
                let key =
                  if String.trim tool_call_id = "" then By_path path else By_tool_call tool_call_id
                in
                if not (Hashtbl.mem host_saved_by_key key)
                then host_saved_order_rev := key :: !host_saved_order_rev;
                Hashtbl.replace host_saved_by_key key (tool_call_id, path))
             (host_saved_image_path raw)
         | (Some _ | None), (Some _ | None), (Some _ | None) -> ())
     | Mode_updated _ | Config_options_updated _ -> ()
     | Usage_updated
         { used
         ; size
         ; prompt_tokens
         ; completion_tokens
         ; cached_tokens
         ; cached_write_tokens
         ; thought_tokens
         ; total_tokens
         } ->
       (match used with Some _ as u -> last_context_used := u | None -> ());
       (match used with
        | Some u when u > 0 -> context_readings := u :: !context_readings
        | Some _ | None -> ());
       (match size with Some _ as s -> last_context_size := s | None -> ());
       (* A partial session total is not a new baseline. Keep the last complete
          sample and track context occupancy independently. *)
       if valid_usage_counts profile.usage_count_span prompt_tokens completion_tokens
       then (
         let prev = !streamed_usage in
         streamed_usage :=
           { input_tokens = Option.value prompt_tokens ~default:prev.input_tokens
           ; output_tokens = Option.value completion_tokens ~default:prev.output_tokens
           ; cached_read_tokens =
               (match cached_tokens with
                | Some _ -> cached_tokens
                | None -> prev.cached_read_tokens)
           ; cached_write_tokens =
               (match cached_write_tokens with
                | Some _ -> cached_write_tokens
                | None -> prev.cached_write_tokens)
           ; thought_tokens = Option.value thought_tokens ~default:prev.thought_tokens
           ; total_tokens = Option.value total_tokens ~default:prev.total_tokens
           ; context_used = !last_context_used
           ; context_size = !last_context_size
           }));
    on_event event
  in
  let turn_mcp_server_name =
    match permission_policy with
    | Allow_masc_mcp_only { mcp_server_name; _ }
    | Allow_read_and_masc_mcp { mcp_server_name; _ } -> Some mcp_server_name
    | Allow_all | Allow_host_image_generation | Deny_all -> t.mcp_server_name
  in
  (* Both marks wait for the pool, so they come before the turn is registered:
     a prompt cancelled there leaves no turn behind. *)
  let journal_mark = mark_usage_journal t ~session_id in
  let compaction_mark = mark_compaction_journal t ~session_id ~blocks in
  (* Transfer the same session from its selection watch to its active
     observer under one lock. No prompt has been sent when a watch refuses. *)
  let refusal = with_state_lock t (fun () ->
    let watch = Hashtbl.find_opt t.selection_watches session_id in
    Hashtbl.remove t.selection_watches session_id;
    match watch with
    | Some { phase = Selection_changed | Initial_menu _; refuse; _ } -> Some refuse
    | Some { phase = Awaiting_prompt; _ } | None ->
      t.active_turn <-
        Some
          { session_id
          ; permission_policy
          ; mcp_server_name = turn_mcp_server_name
          ; tool_calls_by_id = Hashtbl.create 16
          ; on_event = handle_event
          };
      None) in
  let* () = match refusal with
    | None -> Ok ()
    | Some refuse ->
      refuse ();
      Error (Protocol_error { stage = "session/model"
                            ; detail = "the session changed its selection before the prompt" })
  in
  let clear_active_turn () =
    with_state_lock t (fun () -> t.active_turn <- None)
  in
  let params =
    `Assoc
      [ "sessionId", `String session_id
      ; "prompt", `List (List.map prompt_block_to_json blocks)
      ]
  in
  let decoder =
    { decode =
        (fun json ->
           let stop_reason =
             json_string_opt "stopReason" json
             |> Option.map parse_stop_reason
             |> Option.value ~default:End_turn
           in
           let raw_usage = parse_prompt_usage_of_profile profile json in
           let merged_usage =
             if raw_usage.total_tokens > 0
                || raw_usage.input_tokens > 0
                || raw_usage.output_tokens > 0
             then
               { raw_usage with
                 context_used = !last_context_used
               ; context_size = !last_context_size
               }
             else
               { !streamed_usage with
                 context_used = !last_context_used
               ; context_size = !last_context_size
               }
           in
           Ok (stop_reason, merged_usage))
    }
  in
  (* No silence deadline: an agent that is thinking, running its own tool, or
     waiting on its provider sends nothing, and that is not a failure. The
     prompt ends when the agent answers, when the host refuses a line it could
     not read or its stdout closes (the reader then ends every pending
     request), or when the caller cancels this fiber. *)
  let wait_prompt promise = Ok (Eio.Promise.await promise) in
  let sent = ref false in
  let on_sent () = sent := true; Option.iter (fun f -> f ()) on_prompt_sent in
  let result =
    Fun.protect ~finally:clear_active_turn (fun () ->
      try rpc_call_with_wait ?before_send ~on_sent t
            ~method_name:"session/prompt" ~params ~decoder ~wait:wait_prompt with
      | Eio.Cancel.Cancelled _ as exn ->
        (* A cancelled local authorization has no remote prompt to stop. *)
        if Option.is_some before_send && not !sent then raise exn;
        Log.Runtime_agent.info
          "ACP session/prompt %s cancelled by its caller; %s"
          session_id
          (activity_trace_to_string (activity_trace t));
        Eio.Cancel.protect (fun () -> cancel t ~session_id);
        raise exn)
  in
  report_muse_compactions ~journal_mark ~unexplained_calls ~on_event:handle_event;
  (* A host that keeps its own record of the session writes down how the
     prompt ended, after its answer. *)
  let host_record =
    match result, compaction_mark with
    | Error _, (None | Some _) | Ok _, None -> Host_record_counted No_host_record
    | Ok _, Some (counted_to, marked) ->
      (match Result.bind marked (read_kimi_prompt_until_it_ends ~clock:t.clock) with
       | Ok (turn_end, compactions, cursor) ->
         Hashtbl.replace counted_to session_id cursor;
         (match turn_end with
          | Some (Runtime_kimi_session_log.Turn_failed failure) -> Host_recorded_failure failure
          | Some (Turn_completed | Turn_cancelled) | None ->
            Host_record_counted (Host_record_read { compactions }))
       | Error err ->
         (* A record that could not be read is marked afresh at the next prompt. *)
         Hashtbl.remove counted_to session_id;
         Host_record_counted (Host_record_unreadable err))
  in
  match result, host_record with
  | Error err, _ -> Error err
  | Ok _, Host_recorded_failure { code; message; status; quota_evidence } ->
    (* The answer said [end_turn]; the record says the prompt failed. *)
    let refusal =
      match quota_evidence with
      | Runtime_kimi_session_log.Non_retryable_quota ->
        (* No reset was stated. Leave the duration to the quota policy. *)
        Some
          (Llm_provider.Retry.Signal_hard_quota
             { message; retry_after = None; resets_at = None })
      | Runtime_kimi_session_log.No_quota_evidence ->
        Llm_provider.Retry.classify_structured_json
          ?http_status:status
          ~fallback_message:message
          (`Assoc [ "code", `String code; "message", `String message ])
    in
    let err = Host_turn_failed { code; message; refusal } in
    log_host_error t err;
    Error err
  | Ok (stop_reason, acp_usage), Host_record_counted host_count ->
    let usage, usage_source = usage_of_answered_prompt ~journal_mark acp_usage in
    (* Muse records completed compactions and model usage separately.
       Its [context_compaction_installed] records decide compaction. *)
    let compacted_if compacted = if compacted then Compacted else Not_compacted in
    let usage_compaction =
      match usage_source with
      | Usage_from_acp ->
        compacted_if (occupancy_fell ~prior_context_used (List.rev !context_readings))
      | Usage_from_muse_journal turn ->
        compacted_if (turn.Runtime_muse_session_log.compactions > 0)
      | Usage_unreadable err -> Compaction_unknown (Muse_journal_unreadable err)
    in
    (* Kimi Code counts the session once, after the response, so a compaction
       the prompt then grew past shows only in the host's session record. *)
    let context_compaction =
      match host_count with
      | No_host_record -> usage_compaction
      | Host_record_read { compactions } ->
        either_compaction
          usage_compaction
          (if compactions = 0 then Not_compacted else Compacted)
      | Host_record_unreadable err ->
        either_compaction
          usage_compaction
          (Compaction_unknown (Kimi_session_record_unreadable err))
    in
    Ok
      { session_id
      ; stop_reason
      ; text = Buffer.contents text_buf
      ; final_message = Buffer.contents final_message_buf
      ; thought = Buffer.contents thought_buf
      ; media_outputs =
          (let tool_media =
             List.rev !tool_media_order_rev
             |> List.concat_map (fun id ->
               Option.value (Hashtbl.find_opt tool_media_by_id id) ~default:[])
           in
           let host_saved =
             match t.host_saved_media_root with
             | None -> []
             | Some sessions_root ->
               List.rev !host_saved_order_rev
               |> List.filter_map (Hashtbl.find_opt host_saved_by_key)
               |> List.filter_map (fun (tool_call_id, path) ->
                 match read_host_saved_image ~sessions_root ~session_id ~tool_call_id path with
                 | Ok media -> Some media
                 | Error reason ->
                   Log.Runtime_agent.warn
                     "acp: %s image file not taken: tool_call_id=%s %s"
                     (driver_to_string t.driver)
                     tool_call_id
                     reason;
                   None)
           in
           dedupe_media_outputs (List.rev !agent_media_rev @ tool_media @ host_saved))
      ; usage
      ; usage_source
      ; context_compaction
      ; tool_calls_observed = !tool_calls
      ; wall_duration_s = Float.max 0.0 (Time_compat.now () -. started_at)
      }
;;

module For_testing = struct
  let occupancy_fell = occupancy_fell
  let build_environment = build_environment
  let host_environment = host_environment
  let build_argv = build_argv
  let utf8_safe_suffix = utf8_safe_suffix
  let redact_stderr_text = redact_stderr_text
  let should_allow_permission = should_allow_permission
  let classify_tool_call_json = classify_tool_call_json
  let merge_tool_kind = merge_tool_kind
  let choose_permission_option = choose_permission_option
  let parse_config_options = parse_config_options
  let parse_session_info = parse_session_info
  let resolve_model_option_value = resolve_model_option_value
  let resolve_effort_option_value = resolve_effort_option_value
  let parse_capabilities = parse_capabilities
  let parse_session_update = parse_session_update
  let parse_prompt_usage = parse_prompt_usage_for ~channel:Usage_over_acp ~span:Counts_per_prompt
  let parse_grok_prompt_usage =
    parse_prompt_usage_for ~channel:Usage_in_grok_prompt_meta ~span:Counts_per_prompt
  let grok_home_environment = grok_home_environment
  let grok_agent_args = grok_agent_args
  let host_saved_image_path = host_saved_image_path
  let read_host_saved_image = read_host_saved_image
  let parse_stop_reason = parse_stop_reason
  let max_prompt_stream_bytes = max_prompt_stream_bytes
  let max_ndjson_line_bytes = max_ndjson_line_bytes

  type nonrec ndjson_read = ndjson_read =
    | Ndjson_line of string
    | Ndjson_eof
    | Ndjson_line_too_long of { max_bytes : int }

  let read_ndjson_line = read_ndjson_line
  let ndjson_line_too_long_detail = ndjson_line_too_long_detail
end
