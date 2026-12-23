(** Native Codex app-server single-turn execution.

    The official CLI owns credential selection and provider routing. MASC
    preserves supported authentication inputs and parses the reported auth mode
    before starting a thread; configured provider auth is verified by the turn. *)

type subscription =
  | Chatgpt of { plan_type : string; email : string option }
  | Api_key
  | Provider_managed
  | Amazon_bedrock

let authentication_to_string = function
  | Chatgpt _ -> "chatgpt" | Api_key -> "api_key"
  | Provider_managed -> "provider_managed" | Amazon_bedrock -> "amazon_bedrock"

type probe_result =
  { subscription : subscription
  ; user_agent : string option
  }

type authorized_account =
  Runtime_official_account.codex Runtime_account_access.authorized

type pre_tool_hook =
  { hook_command : string
  ; hook_timeout_s : int
  }

type trusted_pre_tool_hook =
  { hook : pre_tool_hook
  ; hook_key : string
  ; trusted_hash : string
  }

type probe_mcp_server =
  { probe_command : string
  ; probe_args : string list
  }

let probe_mcp_server_name = "masc_probe"

type full_shell_boundary =
  { refused : string list
  ; reopened : string list
  }

type config =
  { cli_path : string
  ; isolated_home : string option
  ; model : string option
  ; context_window : int option
  ; developer_instructions : string option
  ; native : Runtime_native_tools.posture
  ; pre_tool_hook : trusted_pre_tool_hook option
  ; admission_timeout_s : float
  ; output_schema : Yojson.Safe.t option
  ; git_author_environment : (string * string) list
  ; user_home : string option
  ; full_shell_boundary : full_shell_boundary option
  }

let default_admission_timeout_s = Runtime_timeout_budget.codex_default_admission_timeout_s

let stderr_chunk_bytes = 4096
let stderr_tail_bytes = 4096
let max_wire_line_bytes = 8 * 1024 * 1024
let approval_policy = "never"

let client_version = Build_version.current
let shutting_down = Atomic.make false
let mark_shutting_down () = Atomic.set shutting_down true
let is_shutting_down () = Atomic.get shutting_down

let default_config () =
  { cli_path = "codex"
  ; isolated_home = None
  ; model = None
  ; context_window = None
  ; developer_instructions = None
  ; native = Runtime_native_tools.codex_default
  ; pre_tool_hook = None
  ; admission_timeout_s = default_admission_timeout_s
  ; output_schema = None
  ; git_author_environment = []
  ; user_home = None
  ; full_shell_boundary = None
  }
;;

(* Only admission has a window. Until the complete [turn/start] write the
   client is being admitted, and each read waits under
   [admission_timeout_s]. Once the request is out the turn ends on
   [turn/completed], the client's exit, the owner's cancel or a protocol
   error: Codex owns its provider stream, its idle detection and its
   reconnects. *)
type receive_phase =
  | Awaiting_admission
  | Turn_dispatched

let window_for_phase config = function
  | Awaiting_admission -> Some config.admission_timeout_s
  | Turn_dispatched -> None
;;

type image_input = Runtime_official_client_tool.image_input =
  { media_type : string
  ; base64_data : string
  }

type thread_mode =
  | Start
  | Resume of { thread_id : string }

type thread =
  | Ephemeral
  | Persistent of thread_mode

let thread_is_ephemeral = function
  | Ephemeral -> true
  | Persistent (Start | Resume _) -> false
;;

(* The per-turn counts the app-server reports on thread/tokenUsage/updated,
   its [last] breakdown. OpenAI counting: [input_tokens] already includes the
   cached prefix and [output_tokens] already includes reasoning, the same
   reading Backend_openai_parse makes of the API wire.
   [cache_write_input_tokens] is [None] when the breakdown has no
   [cacheWriteInputTokens]: rust-v0.150.0 and later write it on every
   breakdown, an older app-server does not report cache writes. *)
type token_usage =
  { input_tokens : int
  ; cached_input_tokens : int
  ; cache_write_input_tokens : int option
  ; output_tokens : int
  ; reasoning_output_tokens : int
  ; total_tokens : int
  }

type last_usage =
  | Request_usage of token_usage
  | Context_estimate of { estimated_tokens : int }

type frame_usage =
  | Counted of
      { last : last_usage
      ; thread_total : token_usage
      }
  | Context_window_filled of { context_window : int }

type turn_usage =
  | Thread_count of
      { last : last_usage
      ; thread_total : token_usage
      }
  | Thread_count_replaced

(* Both zero-count shapes are the whole breakdown Codex writes by name
   (rust-v0.156.1): [TokenUsage { total_tokens: n, ..TokenUsage::default() }]
   in recompute_token_usage for [last] and in fill_to_context_window for
   [total]. A response's counts always carry input, so a breakdown with no
   counts but a total is one of those two and never a request. Measured
   2026-09-25 over 29,088 Keeper and interactive frames: 266 estimates and
   332 fills, each fill its thread's final frame. *)
let only_total_tokens (usage : token_usage) =
  usage.input_tokens = 0
  && usage.cached_input_tokens = 0
  && (match usage.cache_write_input_tokens with
      | None | Some 0 -> true
      | Some _ -> false)
  && usage.output_tokens = 0
  && usage.reasoning_output_tokens = 0
  && usage.total_tokens > 0
;;

let frame_usage_of_breakdowns ~last ~thread_total =
  if only_total_tokens thread_total
  then Context_window_filled { context_window = thread_total.total_tokens }
  else
    let last =
      if only_total_tokens last
      then Context_estimate { estimated_tokens = last.total_tokens }
      else Request_usage last
    in
    Counted { last; thread_total }
;;

(* A fill replaces the running count for the rest of the turn: a count read
   after it starts from zero again, so it cannot stand for the turn. *)
let fold_turn_usage seen frame =
  match seen, frame with
  | Some Thread_count_replaced, (Counted _ | Context_window_filled _)
  | (None | Some (Thread_count _)), Context_window_filled _ -> Thread_count_replaced
  | (None | Some (Thread_count _)), Counted { last; thread_total } ->
    Thread_count { last; thread_total }
;;

type media_output =
  { item_id : string
  ; mime_type : string
  ; data_bytes : string
  ; revised_prompt : string option
  }

type turn_result =
  { thread_id : string
  ; turn_id : string
  ; model : string
  ; text : string
  ; media_outputs : media_output list
  ; dynamic_tool_calls : int
  ; subscription : subscription
  ; user_agent : string option
  ; resumed : bool
  ; usage : turn_usage option
    (* The turn's thread/tokenUsage/updated frames, folded; [None] when none
       arrived before turn/completed. *)
  ; model_context_window : int option
  }

type terminal_boundary_outcome = Runtime_official_client_tool.terminal_boundary_outcome =
  | Terminal_completed
  | Durable_stimulus_deferred
  | Terminal_failed of
      { failure_class : Tool_result.tool_failure_class
      ; effect_disposition : Tool_result.failure_effect_disposition
      ; detail : Keeper_terminal_effect_detail.t
      }

type host_stop = Runtime_official_client_tool.host_stop =
  | Terminal_tool_boundary of
      { tool_name : string
      ; outcome : terminal_boundary_outcome
      }

type dynamic_tool_result = Runtime_official_client_tool.dynamic_tool_result =
  { success : bool
  ; content : string
  ; content_blocks : Llm_provider.Types.content_block list option
  ; abort_turn : host_stop option
  ; on_response_sent : (unit -> unit) option
  }

type dynamic_tool = Runtime_official_client_tool.dynamic_tool =
  { name : string
  ; description : string
  ; input_schema : Yojson.Safe.t
  ; loading : Runtime_official_client_tool.loading
  ; result_bound : Runtime_official_client_tool.result_bound
  ; execution_mode : Yojson.Safe.t -> Agent_core.Tool_contract.execution_mode
  ; call_effect : Agent_core.Tool.effect_contract
  ; call : call_id:string -> Yojson.Safe.t -> dynamic_tool_result
  }

type elicitation_mode = Form | Openai_form | Url

type elicitation_cancel_reason = Host_input_unavailable

type reasoning_part = Summary of int | Content of int

type text_completion_source = Item_content | Adopted_anonymous_content

type undelivered_tool_result =
  { thread_id : string
  ; turn_id : string
  ; call_id : string
  ; tool_name : string
  ; arguments : Yojson.Safe.t
  ; response : Yojson.Safe.t
  }

type hook_run_end =
  | Hook_run_completed
  | Hook_run_blocked
  | Hook_run_failed
  | Hook_run_stopped
  | Hook_run_end_unrecognized of string

type stream_event =
  | Turn_started of
      { turn_id : string
      ; model : string
      }
  | Text_delta of
      { item_id : string option
      ; delta : string
      }
  | Thinking_delta of
      { item_id : string
      ; part : reasoning_part
      ; delta : string
      }
  | Text_completed of { item_id : string option; source : text_completion_source }
  | Thinking_completed of { item_id : string; part : reasoning_part }
  | Media_output of media_output
  | Dynamic_tool_started of
      { call_id : string
      ; tool_name : string
      ; arguments : Yojson.Safe.t
      }
  | Dynamic_tool_finished of { call_id : string }
  | Tool_delivery_closed of { pending_tool_calls : int }
  | Native_tool_started of Runtime_native_tools.observation
  | Native_tool_finished of Runtime_native_tools.finished
  | Native_tool_progress of { item_id : string; progress : Runtime_native_tools.progress }
  | Compaction_observed
  | Pre_tool_hook_run_finished of hook_run_end
  | Elicitation_cancelled of
      { server_name : string
      ; mode : elicitation_mode
      ; reason : elicitation_cancel_reason
      }
  | Usage_windows_reported of Runtime_provider_usage_window.report
  | Usage_reported of
      { thread_id : string
      ; turn_id : string
      ; model : string
      ; frame : frame_usage
      }
  | Turn_finished of { text : string }

let emit_stream_event on_stream_event event =
  match on_stream_event with
  | None -> ()
  | Some callback ->
    (try callback event with
     | exn when Keeper_operator_interrupt.is_operator_interrupt exn -> raise exn
     | Eio.Cancel.Cancelled _ as exn -> raise exn
     | exn ->
       Log.Runtime_agent.warn
         "Codex app-server stream callback raised: %s"
         (Printexc.to_string exn))

type history_role =
  | User
  | Assistant
  | Developer

type history_message =
  { role : history_role
  ; text : string
  }

let history_bytes messages =
  List.fold_left (fun acc message -> acc + String.length message.text) 0 messages
;;

let dynamic_tool_bytes = Runtime_official_client_tool.dynamic_tool_bytes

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

type hook_distrust =
  | Hook_untrusted
  | Hook_modified
  | Hook_managed
  | Hook_trust_unrecognized of string

(* Why a [hooks/list] answer does not hold a client's pre-tool hook as the
   one hook before its tool calls. An event, source or handler name is the
   one Codex gave, carried whole. *)
type pre_tool_hook_refusal =
  | Hook_problems_reported of string list
  | No_hook_listed
  | Several_hooks_listed
  | Hook_on_another_event of string
  | Hook_from_another_source of string
  | Hook_with_another_handler of string
  | Hook_command_differs
  | Hook_runs_async
  | Hook_disabled
  | Hook_has_matcher
  | Hook_time_limit_differs
  | Hook_key_differs
  | Hook_hash_differs
  | Hook_not_trusted of hook_distrust

type error =
  | Invalid_config of string
  | Spawn_refused of Process_eio.spawn_refusal
  | Reasoning_effort_admission_failed of { model : string; detail : string }
  | Pre_tool_hook_not_in_force of pre_tool_hook_refusal
      (* [hooks/list] was read and does not hold the client's hook as the one
         hook before its tool calls. Found before thread/start: no thread
         exists and nothing of the turn was sent. *)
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
  | Stopped_by_host of host_stop
  | Turn_interrupted
  | Runtime_shutting_down
  | Process_exited of
      { detail : string
      ; turn_accepted : bool
      }
  | Timeout of Runtime_timeout_payload.t

(* These are named permissions profile ids, which the app-server keeps in a
   different value space from sandbox modes. [ThreadStartParams] carries both
   and admits only one: [permissions] is "Named profile id for this thread.
   Cannot be combined with `sandbox`." The field list below writes
   [permissions], so a [SandboxMode] value here names nothing.

   The two ids are MASC's own profiles, defined on the command line
   ([permission_profile_overrides]) rather than the vendor's [:read-only] and
   [:workspace]: under [:read-only] [view_image] reads a file anywhere on
   disk, and under [:workspace] the shell does
   (RFC-a-keeper-built-in-tool-reads-only-its-own-folder §1.2). Measured on
   codex-cli 0.179.0 app-server: a profile defined with [-c] and named in
   [thread/start] is the one the OS sandbox holds the tools to.

   Codex has no switch that removes every built-in tool. [Native_none] is
   kept by where the client runs: a private home that turns off each tool a
   switch can remove and declares no server ([with_spawned_client] checks
   it), under the read profile, whose OS sandbox holds what is left to the
   working folder. [Native_full] names its profile only with the folders its
   shell may not read. *)
let read_profile_id = "masc-keeper-read"
let full_profile_id = "masc-keeper-full"
let full_shell_boundary_missing = "Codex native full needs the folders its shell may not read"

let permissions_profile_of_posture ~full_shell_boundary posture =
  match posture, full_shell_boundary with
  | (Runtime_native_tools.Native_read | Runtime_native_tools.Native_none), (Some _ | None) ->
    Ok read_profile_id
  | Runtime_native_tools.Native_full, Some (_ : full_shell_boundary) -> Ok full_profile_id
  | Runtime_native_tools.Native_full, None -> Error (Invalid_config full_shell_boundary_missing)
;;

(* Match Codex UserInput::Text.text.chars().count(), not UTF-8 bytes or
   grapheme clusters. Source: openai/codex 8f2c15c39871c0698cd76a22ae239d36f7e8c9b8,
   codex-rs/app-server-protocol/src/protocol/v2/turn.rs, text_char_count.
   Our turn/start sends one text input containing exactly [prompt]. *)
let prompt_char_count prompt =
  let length = String.length prompt in
  let rec count offset chars =
    if offset = length then Ok chars
    else
      let decoded = String.get_utf_8_uchar prompt offset in
      if Uchar.utf_decode_is_valid decoded then
        count (offset + Uchar.utf_decode_length decoded) (chars + 1)
      else Error "Codex prompt contains malformed UTF-8"
  in
  count 0 0
;;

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
  | Pre_tool_hook_not_in_force _
  | Turn_input_write_failed _ | Protocol_error _ | Rpc_error _ | Subscription_required _
  | Unsupported_server_request _ | Context_window_exceeded _ | Turn_failed _
  | Stopped_by_host _ | Turn_interrupted | Runtime_shutting_down | Process_exited _
  | Timeout _ -> None
;;

let hook_distrust_to_string = function
  | Hook_untrusted -> "untrusted"
  | Hook_modified -> "modified since its hash was recorded"
  | Hook_managed -> "managed"
  | Hook_trust_unrecognized status -> Printf.sprintf "in trust state %S" status
;;

let pre_tool_hook_refusal_to_string = function
  | Hook_problems_reported problems ->
    "Codex reported a problem with its hooks: " ^ String.concat "; " problems
  | No_hook_listed -> "Codex lists no hook"
  | Several_hooks_listed -> "Codex lists more than one hook"
  | Hook_on_another_event event ->
    Printf.sprintf "the listed hook runs on %S, not before a tool call" event
  | Hook_from_another_source source ->
    Printf.sprintf "the listed hook comes from %S, not from this client's own flags" source
  | Hook_with_another_handler handler ->
    Printf.sprintf "the listed hook is handled by %S, not by a command" handler
  | Hook_command_differs -> "the listed hook runs another command"
  | Hook_runs_async -> "the listed hook does not hold the call until it answers"
  | Hook_disabled -> "the listed hook is disabled"
  | Hook_has_matcher -> "the listed hook has a matcher"
  | Hook_time_limit_differs -> "the listed hook has another time limit"
  | Hook_key_differs -> "the listed hook has another key"
  | Hook_hash_differs -> "the listed hook has another hash"
  | Hook_not_trusted distrust -> "the listed hook is " ^ hook_distrust_to_string distrust
;;

let error_to_string = function
  | Invalid_config detail -> "invalid Codex app-server config: " ^ detail
  | Spawn_refused refusal ->
    "failed to start Codex app-server: " ^ Process_eio.spawn_refusal_to_string refusal
  | Turn_input_write_failed detail -> "Codex turn/start input write failed: " ^ detail
  | Reasoning_effort_admission_failed { model; detail } ->
    Printf.sprintf "Codex reasoning effort admission failed for %s: %s" model detail
  | Pre_tool_hook_not_in_force refusal ->
    "Codex does not hold the pre-tool hook in force: "
    ^ pre_tool_hook_refusal_to_string refusal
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
  | Stopped_by_host (Terminal_tool_boundary { tool_name; _ }) ->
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
  | Pre_tool_hook_not_in_force _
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
  | Pre_tool_hook_not_in_force _ -> "pre_tool_hook_not_in_force"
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
let ( let* ) result f = Result.bind result f

(* The three official-client runtimes speak the same line-delimited JSON
   protocol and differ only in the error constructor they fail with. The shape
   checks live once in {!Runtime_official_client_json}; this instantiates them
   against this runtime's own [error]. *)
module Shared_json = Runtime_official_client_json.Make (struct
  type t = error

  let protocol ~stage ~detail = Protocol_error { stage; detail }
end)

open Shared_json

module Stderr = Runtime_official_client_json.Stderr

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

type wire_message =
  | Response of
      { id : int
      ; result : Yojson.Safe.t
      }
  | Response_error of
      { id : int
      ; code : int option
      ; message : string
      ; data : Yojson.Safe.t option
      }
  | Notification of
      { method_ : string
      ; params : Yojson.Safe.t
      }
  | Server_request of
      { id : Yojson.Safe.t
      ; method_ : string
      ; params : Yojson.Safe.t
      }

let parse_rpc_error id fields =
  let stage = "JSON-RPC error" in
  let* error_json = required_member stage "error" fields in
  let* error_fields = assoc_at stage error_json in
  let* message = required_string stage "message" error_fields in
  let* code = required_int stage "code" error_fields in
  let data = List.assoc_opt "data" error_fields in
  Ok (Response_error { id; code = Some code; message; data })
;;

let parse_wire_line line =
  let stage = "JSON-RPC message" in
  let json_result =
    try Ok (Yojson.Safe.from_string line) with
    | Yojson.Json_error detail -> protocol_error stage ("invalid JSON: " ^ detail)
  in
  let* json = json_result in
  let* () = validate_unique_object_keys ~stage ~path:"$" json in
  let* fields = assoc_at stage json in
  match List.assoc_opt "id" fields, List.assoc_opt "method" fields with
  | Some id, Some (`String method_) ->
    let* params = required_member stage "params" fields in
    Ok (Server_request { id; method_; params })
  | Some (`Int id), None ->
    (match List.assoc_opt "error" fields with
     | Some _ -> parse_rpc_error id fields
     | None ->
       let* result = required_member stage "result" fields in
       Ok (Response { id; result }))
  | Some _, None -> protocol_error stage "response id must be an integer"
  | None, Some (`String method_) ->
    (* Malformed notifications are still errors for ordinary clients.
       A guarded turn also needs to know which method was malformed. *)
    let stage = if String.equal method_ "model/rerouted" then method_ else stage in
    let* params = required_member stage "params" fields in
    Ok (Notification { method_; params })
  | Some _, Some _ | None, Some _ -> protocol_error stage "method must be a string"
  | None, None -> protocol_error stage "message has neither id nor method"
;;

(* The context-bearing frames MASC writes to Codex stdin. The site that builds
   a frame names it here; nothing re-reads the serialized JSON to decide. A
   [Dynamic_tool_response] answers the app-server's [item/tool/call] with the
   tool's content items. *)
type context_submission_method =
  | Thread_start
  | Thread_resume
  | Thread_inject_items
  | Turn_start
  | Dynamic_tool_response

let context_submission_method_label = function
  | Thread_start -> "thread/start"
  | Thread_resume -> "thread/resume"
  | Thread_inject_items -> "thread/inject_items"
  | Turn_start -> "turn/start"
  | Dynamic_tool_response -> "item/tool/call"
;;

type outbound_frame =
  | Control
  | Context of context_submission_method

type io =
  { send : ?on_response_sent:(unit -> unit) -> outbound_frame -> Yojson.Safe.t -> unit
  ; receive : unit -> (wire_message, error) result
  ; set_receive_phase : receive_phase -> unit
  }

(* Requests that carry model context. The wire method comes from the
   constructor, so a frame and its callback cannot name different methods. *)
type context_request = Start_thread | Resume_thread | Inject_items | Start_turn

let context_request_method = function
  | Start_thread -> Thread_start
  | Resume_thread -> Thread_resume
  | Inject_items -> Thread_inject_items
  | Start_turn -> Turn_start
;;

let send_control_request io ~id ~method_ ~params =
  io.send Control (`Assoc [ "id", `Int id; "method", `String method_; "params", params ])
;;

let send_context_request io request ~id ~params =
  let method_ = context_request_method request in
  io.send
    (Context method_)
    (`Assoc
       [ "id", `Int id
       ; "method", `String (context_submission_method_label method_)
       ; "params", params
       ])
;;

let send_notification io method_ = io.send Control (`Assoc [ "method", `String method_ ])

let reject_server_request io id =
  io.send
    Control
    (`Assoc
       [ "id", id
       ; ( "error"
         , `Assoc
             [ "code", `Int (-32601)
             ; "message", `String "MASC does not support this app-server host request"
             ] )
       ])
;;

(* Every Keeper tool is declared once, deferred unless its declaration
   loads it upfront ([tool.loading]; the server's own default for an absent
   [deferLoading] is false -- openai/codex codex-rs/protocol/src/dynamic_tools.rs).

   The app-server takes two encodings of [dynamicTools] and refuses a mix
   ("dynamic tools must use either canonical or legacy format consistently").
   The legacy one is tagged ["type": "function"] and cannot defer, so the
   canonical one -- no type tag -- is written here.

   Deferring means the app-server holds the schema until the model reaches
   for that tool, instead of every schema riding in the model's context from
   the first token of every turn. Measured 2026-09-16 by driving this
   protocol with 203 probe tools of about 2.7 KB each, reading one request's
   input count (the [total] in thread/tokenUsage/updated sums a turn's
   requests, so reading that inflates every figure by the request count):
   120,205 tokens undeferred against 24,829 deferred, and a tool the model
   calls brings its own schema and nothing else -- +625 for one, +1,680 for
   three.

   The server will not defer a tool whose [namespace] is missing or empty
   ("deferred dynamic tool must include a namespace", "dynamic tool namespace
   must not be empty"), so the word below is written to satisfy that and for
   no other reason. Nothing reads it: dispatch is the tool table in
   [handle_dynamic_tool_call], and giving every tool its own word was
   measured to change nothing. It is not a grouping axis, and masc keeps no
   concept behind it. *)
let dynamic_tool_spec (tool : dynamic_tool) =
  `Assoc
    [ "name", `String tool.name
    ; "description", `String tool.description
    ; "inputSchema", tool.input_schema
    ; "namespace", `String "masc"
    ; ( "deferLoading"
      , `Bool
          (match tool.loading with
           | Runtime_official_client_tool.On_demand -> true
           | Runtime_official_client_tool.Upfront -> false) )
    ]
;;
let find_dynamic_tool tools name =
  List.find_opt (fun (tool : dynamic_tool) -> String.equal tool.name name) tools
;;

let send_dynamic_tool_response io ~id (result : dynamic_tool_result) =
  let success, content_items =
    match Runtime_official_client_tool.codex_content_items
      ~content:result.content ~content_blocks:result.content_blocks with
    | Ok items -> result.success, items
    | Error detail -> false,
        [ `Assoc [ "type", `String "inputText"; "text", `String detail ]
        ; `Assoc [ "type", `String "inputText"; "text",
            `String (Llm_provider.Utf8_sanitize.sanitize result.content) ] ]
  in
  io.send
    ?on_response_sent:(Runtime_official_client_tool.response_observer Codex result)
    (Context Dynamic_tool_response)
    (`Assoc
       [ "id", id
       ; "result", `Assoc
           [ "success", `Bool success; "contentItems", `List content_items ]
       ])
;;

let handle_dynamic_tool_call io ~tools ~terminal_tools_closed ~thread_id ~turn_id ~tool_call_count ~tool_effect_attempted
    ~on_stream_event ~id params =
  let stage = "item/tool/call" in
  let* fields = assoc_at stage params in
  let* request_thread_id = required_string stage "threadId" fields in
  let* request_turn_id = required_string stage "turnId" fields in
  let* call_id = required_string stage "callId" fields in
  let* tool_name = required_string stage "tool" fields in
  let* arguments = required_member stage "arguments" fields in
  (* The call's [namespace] field is read by nothing here. What decides
     whether this host answers is the tool table below: a name it does not
     hold is refused, and a name it holds is one it declared itself. The
     namespace could only ever repeat that answer, because this host declares
     one namespace and every call names it back. *)
  if request_thread_id <> thread_id || request_turn_id <> turn_id
  then protocol_error stage "tool call identity does not match the active turn"
  else if !terminal_tools_closed then (
    (* A terminal tool already completed in this turn. Refuse the call
       without admitting another host effect, so the completed result stays
       the turn's terminal outcome. *)
    send_dynamic_tool_response io ~id
      { success = false; content = Tool_guidance.to_string Tool_guidance.Terminal_tool_completed;
        content_blocks = None; abort_turn = None; on_response_sent = None };
    Ok ())
  else
    match find_dynamic_tool tools tool_name with
    | None -> protocol_error stage (Printf.sprintf "unknown dynamic tool %S" tool_name)
    | Some tool ->
      emit_stream_event
        on_stream_event
        (Dynamic_tool_started { call_id; tool_name; arguments });
      (match Agent_core.Tool.effect_of tool.call_effect arguments with
       | Agent_core.Tool.Read_only -> ()
       | Agent_core.Tool.Effect_possible -> tool_effect_attempted := true);
      let result =
        try tool.call ~call_id arguments with
        | exn when Keeper_operator_interrupt.is_operator_interrupt exn -> raise exn
        | Eio.Cancel.Cancelled _ as exn -> raise exn
        | exn ->
          Log.Runtime_agent.warn
            "Codex dynamic tool handler raised (tool=%s error=%s)"
            tool_name
            (Printexc.to_string exn);
          { success = false
          ; content = "dynamic tool handler raised"
          ; content_blocks = None; abort_turn = None; on_response_sent = None
          }
      in
      incr tool_call_count;
      emit_stream_event on_stream_event (Dynamic_tool_finished { call_id });
      send_dynamic_tool_response io ~id result;
      (match result.abort_turn with
       | None -> Ok ()
       | Some stop -> Error (Stopped_by_host stop))
;;

let rec await_response io ~id ~method_ =
  let* message = io.receive () in
  match message with
  | Response { id = response_id; result } when response_id = id -> Ok result
  | Response { id = response_id; _ } ->
    protocol_error method_
      (Printf.sprintf "received response id %d while waiting for %d" response_id id)
  | Response_error { id = response_id; code; message; data } when response_id = id ->
    Error (Rpc_error { method_; code; message; data })
  | Response_error { id = response_id; _ } ->
    protocol_error method_
      (Printf.sprintf "received error response id %d while waiting for %d" response_id id)
  | Notification _ -> await_response io ~id ~method_
  | Server_request { id; method_ = requested_method; _ } ->
    reject_server_request io id;
    Error (Unsupported_server_request requested_method)
;;

let parse_initialize result =
  let stage = "initialize" in
  let* fields = assoc_at stage result in
  optional_string stage "userAgent" fields
;;

let parse_subscription result =
  let stage = "account/read" in
  let* fields = assoc_at stage result in
  match List.assoc_opt "requiresOpenaiAuth" fields with
  | Some (`Bool false) -> Ok Provider_managed
  | _ ->
    let* account = required_member stage "account" fields in
    match account with
    | `Null -> Error (Subscription_required "the official CLI has no active account")
    | `Assoc account_fields ->
      let* account_type = required_string stage "type" account_fields in
      (match account_type with
       | "apiKey" -> Ok Api_key
       | "amazonBedrock" -> Ok Amazon_bedrock
       | "chatgpt" ->
         let* plan_type = required_string stage "planType" account_fields in
         let* email = optional_string stage "email" account_fields in
         Ok (Chatgpt { plan_type; email })
       | _ -> protocol_error stage "unsupported account type reported by Codex")
    | _ -> protocol_error stage "account must be an object or null"
;;

let initialize_protocol io =
  send_control_request
    io
    ~id:1
    ~method_:"initialize"
    ~params:
      (`Assoc
         [ ( "clientInfo"
           , `Assoc
               [ "name", `String (Env_config_runtime.Official_clients.client_name ())
               ; "title", `String (Env_config_runtime.Official_clients.client_title ())
               ; "version", `String Build_version.current
               ] )
         ; "capabilities", `Assoc [ "experimentalApi", `Bool true ]
         ]);
  let* initialize = await_response io ~id:1 ~method_:"initialize" in
  let* user_agent = parse_initialize initialize in
  send_notification io "initialized";
  Ok user_agent
;;

(* thread/delete removes a persisted thread's rollout and its state rows; it
   needs no account, so no account/read is sent. Each id gets its own answer:
   one refusal does not stop the rest. *)
let thread_delete_protocol thread_ids io =
  let* _user_agent = initialize_protocol io in
  Ok
    (List.mapi
       (fun index thread_id ->
          let id = 2 + index in
          let stage = "thread/delete" in
          send_control_request io ~id ~method_:stage
            ~params:(`Assoc [ "threadId", `String thread_id ]);
          thread_id, Result.map ignore (await_response io ~id ~method_:stage))
       thread_ids)
;;

let probe_protocol io =
  let* user_agent = initialize_protocol io in
  send_control_request
    io
    ~id:2
    ~method_:"account/read"
    ~params:(`Assoc [ "refreshToken", `Bool false ]);
  let* account = await_response io ~id:2 ~method_:"account/read" in
  let* subscription = parse_subscription account in
  Ok { subscription; user_agent }
;;

type listed_model = {
  id : string; model : string; is_default : bool;
  supported_reasoning_efforts : string list;
}

let read_model_pages io ~request_id =
  let stage = "model/list" in
  let parse_model json =
    let* fields = assoc_at stage json in
    let* id = required_string stage "id" fields in
    let* model = required_string stage "model" fields in
    let* supported_reasoning_efforts =
      match List.assoc_opt "supportedReasoningEfforts" fields with
      | Some (`List items) ->
        let* reversed = List.fold_left (fun acc item ->
          let* efforts = acc in
          let* fields = assoc_at stage item in
          let* effort = required_string stage "reasoningEffort" fields in
          if List.mem effort efforts then protocol_error stage "duplicate reasoning effort"
          else Ok (effort :: efforts)) (Ok []) items in
        Ok (List.rev reversed)
      | _ -> protocol_error stage "missing or invalid reasoning efforts"
    in
    match List.assoc_opt "isDefault" fields with
    | Some (`Bool is_default) ->
      Ok {id; model; is_default; supported_reasoning_efforts}
    | _ -> protocol_error stage "invalid default marker"
  in
  let rec page request_id cursor seen rows =
    let params = ["includeHidden", `Bool true] @
      (match cursor with None -> [] | Some value -> ["cursor", `String value]) in
    send_control_request io ~id:request_id ~method_:stage ~params:(`Assoc params);
    let* response = await_response io ~id:request_id ~method_:stage in
    let* fields = assoc_at stage response in
    let* items = match List.assoc_opt "data" fields with
      | Some (`List items) -> Ok items | _ -> protocol_error stage "missing model data" in
    let* rows = List.fold_left (fun acc item ->
      let* rows = acc in let* row = parse_model item in
      if List.exists (fun existing -> existing.id = row.id || existing.model = row.model) rows
      then protocol_error stage "duplicate model identity" else Ok (row :: rows)) (Ok rows) items in
    match List.assoc_opt "nextCursor" fields with
    | None | Some `Null -> Ok (List.rev rows, request_id + 1)
    | Some (`String next) when next <> "" && not (List.mem next seen) ->
      page (request_id + 1) (Some next) (next :: seen) rows
    | _ -> protocol_error stage "invalid or repeated model cursor"
  in
  page request_id None [] []
;;

type hook_event =
  | Pre_tool_use
  | Other_hook_event of string

type hook_source =
  | Session_flags
  | Other_hook_source of string

type hook_handler =
  | Command_handler of string
  | Other_hook_handler of string

type hook_trust_status =
  | Hook_trusted
  | Hook_distrusted of hook_distrust

type listed_hook =
  { listed_key : string
  ; listed_event : hook_event
  ; listed_source : hook_source
  ; listed_handler : hook_handler
  ; listed_async : bool
  ; listed_trust : hook_trust_status
  ; listed_enabled : bool
  ; listed_timeout_s : int
  ; listed_hash : string
  ; listed_matcher : string option
  }

type hook_listing =
  { hooks : listed_hook list
  ; hook_problems : string list
  }

let hooks_list_method = "hooks/list"

let hook_event_of_name = function
  | "preToolUse" -> Pre_tool_use
  | other -> Other_hook_event other
;;

(* [hooks/list] as codex-cli 0.179.0 answers it: [data] holds one entry per
   asked cwd, each with [hooks], [errors] ([path], [message]) and [warnings]
   (strings). A hook says how it is handled ([handlerType], and [command]
   for a command), whether the call waits for it ([async]), and its key,
   hash and trust. Event, source, handler and trust names this client does
   not act on are carried whole, never read as one it knows. *)
let parse_listed_hook stage json =
  let* fields = assoc_at stage json in
  let* listed_key = required_string stage "key" fields in
  let* event = required_string stage "eventName" fields in
  let* source = required_string stage "source" fields in
  let* trust = required_string stage "trustStatus" fields in
  let* handler = required_string stage "handlerType" fields in
  let* listed_handler =
    match handler with
    | "command" ->
      let* command = required_string_any stage "command" fields in
      Ok (Command_handler command)
    | other -> Ok (Other_hook_handler other)
  in
  let* listed_async = required_bool stage "async" fields in
  let* listed_enabled = required_bool stage "enabled" fields in
  let* listed_timeout_s = required_int stage "timeoutSec" fields in
  let* listed_hash = required_string stage "currentHash" fields in
  let* listed_matcher = optional_string stage "matcher" fields in
  Ok
    { listed_key
    ; listed_event = hook_event_of_name event
    ; listed_source =
        (match source with
         | "sessionFlags" -> Session_flags
         | other -> Other_hook_source other)
    ; listed_handler
    ; listed_async
    ; listed_trust =
        (match trust with
         | "trusted" -> Hook_trusted
         | "untrusted" -> Hook_distrusted Hook_untrusted
         | "modified" -> Hook_distrusted Hook_modified
         | "managed" -> Hook_distrusted Hook_managed
         | other -> Hook_distrusted (Hook_trust_unrecognized other))
    ; listed_enabled
    ; listed_timeout_s
    ; listed_hash
    ; listed_matcher
    }
;;

let hook_listing_of_json result =
  let stage = hooks_list_method in
  let list_member name fields =
    match List.assoc_opt name fields with
    | Some (`List items) -> Ok items
    | Some _ -> protocol_error stage (Printf.sprintf "field %S must be an array" name)
    | None -> protocol_error stage (Printf.sprintf "missing field %S" name)
  in
  let collect parse items =
    List.fold_left
      (fun acc item ->
         let* parsed = acc in
         let* value = parse item in
         Ok (value :: parsed))
      (Ok [])
      items
    |> Result.map List.rev
  in
  let* fields = assoc_at stage result in
  let* entries = list_member "data" fields in
  match entries with
  | [ entry ] ->
    let* entry_fields = assoc_at stage entry in
    let* hook_items = list_member "hooks" entry_fields in
    let* error_items = list_member "errors" entry_fields in
    let* warning_items = list_member "warnings" entry_fields in
    let* hooks = collect (parse_listed_hook stage) hook_items in
    let* errors =
      collect
        (fun item ->
           let* error_fields = assoc_at stage item in
           let* path = required_string_any stage "path" error_fields in
           let* message = required_string_any stage "message" error_fields in
           Ok (path ^ ": " ^ message))
        error_items
    in
    let* warnings =
      collect
        (function
          | `String warning -> Ok warning
          | _ -> protocol_error stage "a warning must be a string")
        warning_items
    in
    Ok { hooks; hook_problems = errors @ warnings }
  | [] | _ :: _ :: _ ->
    (* One cwd was asked, so one entry answers it. *)
    protocol_error stage "expected exactly one entry for the one cwd asked"
;;

let request_hook_listing io ~id ~cwd =
  send_control_request io ~id ~method_:hooks_list_method
    ~params:(`Assoc [ "cwds", `List [ `String cwd ] ]);
  let* result = await_response io ~id ~method_:hooks_list_method in
  hook_listing_of_json result
;;

(* The one hook a client started with [hook] lists: nothing else is listed,
   Codex reported no problem, and the listed hook is the command given, run
   before a tool call, holding the call until it answers, under the time
   limit given. *)
let own_listed_hook hook listing =
  match listing.hook_problems, listing.hooks with
  | (_ :: _ as problems), ([] | _ :: _) -> Error (Hook_problems_reported problems)
  | [], [] -> Error No_hook_listed
  | [], _ :: _ :: _ -> Error Several_hooks_listed
  | [], [ listed ] ->
    (match listed.listed_event, listed.listed_source, listed.listed_handler with
     | Other_hook_event event, (Session_flags | Other_hook_source _),
       (Command_handler _ | Other_hook_handler _) -> Error (Hook_on_another_event event)
     | Pre_tool_use, Other_hook_source source, (Command_handler _ | Other_hook_handler _) ->
       Error (Hook_from_another_source source)
     | Pre_tool_use, Session_flags, Other_hook_handler handler ->
       Error (Hook_with_another_handler handler)
     | Pre_tool_use, Session_flags, Command_handler command ->
       if not (String.equal command hook.hook_command)
       then Error Hook_command_differs
       else if listed.listed_async
       then Error Hook_runs_async
       else if not listed.listed_enabled
       then Error Hook_disabled
       else if Option.is_some listed.listed_matcher
       then Error Hook_has_matcher
       else if listed.listed_timeout_s <> hook.hook_timeout_s
       then Error Hook_time_limit_differs
       else Ok listed)
;;

let trust_pre_tool_hook hook listing =
  let* listed = own_listed_hook hook listing in
  Ok { hook; hook_key = listed.listed_key; trusted_hash = listed.listed_hash }
;;

let pre_tool_hook_in_force trusted listing =
  let* listed = own_listed_hook trusted.hook listing in
  if not (String.equal listed.listed_key trusted.hook_key)
  then Error Hook_key_differs
  else if not (String.equal listed.listed_hash trusted.trusted_hash)
  then Error Hook_hash_differs
  else (
    match listed.listed_trust with
    | Hook_trusted -> Ok ()
    | Hook_distrusted distrust -> Error (Hook_not_trusted distrust))
;;

(* [hooks/list] needs no account and no thread: codex-cli 0.177.4 and 0.179.0
   answer it right after [initialize] with the hooks of the cwd, a hook given
   by a session flag included, and each hook's key and current hash. *)
let read_hook_protocol ~cwd hook io =
  let* _user_agent = initialize_protocol io in
  let* listing = request_hook_listing io ~id:2 ~cwd in
  Result.map_error
    (fun refusal -> Pre_tool_hook_not_in_force refusal)
    (trust_pre_tool_hook hook listing)
;;

let resolve_reasoning_effort row effort =
  let accepted = List.filter_map (fun wire ->
    match Llm_provider.Reasoning_effort.of_string wire with
    | Some effort when String.equal wire (Llm_provider.Reasoning_effort.to_string effort) -> Some effort
    | Some _ | None -> None) row.supported_reasoning_efforts in
  match accepted with
  | [] -> protocol_error "model/list" "selected model advertises no known reasoning effort"
  | first :: rest ->
    let compare = Llm_provider.Reasoning_effort.compare in
    let below = List.filter (fun candidate -> compare candidate effort <= 0) accepted in
    let minimum a b = if compare a b <= 0 then a else b in
    let maximum a b = if compare a b >= 0 then a else b in
    Ok (match below with
      | [] -> List.fold_left minimum first rest
      | first :: rest -> List.fold_left maximum first rest)
;;

let admit_reasoning_effort io ~model ~requested ~request_id =
  match requested with
  | None -> Ok (None, request_id)
  | Some effort ->
    let* rows, next_request_id = read_model_pages io ~request_id in
    let* row = match List.find_opt (fun row -> String.equal row.model model) rows with
      | Some row -> Ok row
      | None -> protocol_error "model/list" "selected model has no advertised reasoning metadata" in
    let* effective = resolve_reasoning_effort row effort in
    Ok (Some effective, next_request_id)
;;

(* [account/rateLimits/read] after account admission: the account's usage
   windows without a thread or a turn, so an account the router no longer
   picks (because it is spent) can still say when it resets. Reset-credit
   details are a separate backend lookup this read has no use for. *)
let rate_limits_read_protocol io =
  let* _ = probe_protocol io in
  let stage = "account/rateLimits/read" in
  send_control_request
    io
    ~id:3
    ~method_:stage
    ~params:(`Assoc [ "excludeResetCreditDetails", `Bool true ]);
  let* response = await_response io ~id:3 ~method_:stage in
  match Runtime_provider_usage_window.decode_codex_rate_limits_read response with
  | Ok report -> Ok report
  | Error error ->
    protocol_error stage (Runtime_provider_usage_window.decode_error_to_string error)
;;

let parse_thread_response ~stage result =
  let* fields = assoc_at stage result in
  let* thread_json = required_member stage "thread" fields in
  let* thread_fields = assoc_at stage thread_json in
  let* thread_id = required_string stage "id" thread_fields in
  let* model = required_string stage "model" fields in
  Ok (thread_id, model)
;;

let parse_turn_start result =
  let stage = "turn/start" in
  let* fields = assoc_at stage result in
  let* turn_json = required_member stage "turn" fields in
  let* turn_fields = assoc_at stage turn_json in
  required_string stage "id" turn_fields
;;

(* [MessagePhase] of an agentMessage item (codex-cli 0.163.0,
   [codex app-server generate-json-schema], v2/ItemCompletedNotification.json):
   [commentary] is mid-turn narration that tools or more output may follow,
   [partial_answer] is answer text that more output may follow, and
   [final_answer] is the turn's declared answer. The member is optional and
   nullable; the schema says providers do not send it consistently, so an
   absent or null phase reads as phase unknown and keeps the reading from
   before the member existed. A value the schema does not name is kept whole. *)
type message_phase =
  | Commentary
  | Partial_answer
  | Final_answer
  | Unrecognized_phase of string

let message_phase_of_string = function
  | "commentary" -> Commentary
  | "partial_answer" -> Partial_answer
  | "final_answer" -> Final_answer
  | other -> Unrecognized_phase other
;;

(* What a message can be for the turn's reply. A final answer is the reply.
   Commentary still streams but is never the reply, so a turn whose only
   messages are commentary has none. A partial answer, an absent or null
   phase and an unrecognized one are fallbacks, as every message was before
   the member existed: {!terminal_result} takes the newest fallback when no
   final answer came. *)
type reply_candidacy =
  | Final_reply
  | Fallback_reply
  | Not_a_reply

let reply_candidacy = function
  | Some Final_answer -> Final_reply
  | Some Commentary -> Not_a_reply
  | Some (Partial_answer | Unrecognized_phase _) | None -> Fallback_reply
;;

(* The id and declared phase of an agentMessage item. [item/started] reads
   only these: the message's text is not final until it completes. *)
let agent_message_phase_of_item ~stage item =
  let* fields = assoc_at stage item in
  match List.assoc_opt "type" fields with
  | Some (`String "agentMessage") ->
    let* item_id = optional_string stage "id" fields in
    let* phase = optional_string stage "phase" fields in
    Ok (Some (item_id, Option.map message_phase_of_string phase))
  | Some (`String _) -> Ok None
  | Some _ -> protocol_error stage "item type must be a string"
  | None -> protocol_error stage "item is missing type"
;;

type agent_message =
  { message_id : string option
  ; declared_phase : message_phase option
  ; message_text : string
  }

let agent_message_content_of_item ~stage item =
  let* identity = agent_message_phase_of_item ~stage item in
  match identity with
  | None -> Ok None
  | Some (message_id, declared_phase) ->
    let* fields = assoc_at stage item in
    (* The app-server schema requires [text] to be a string, not a non-empty
       string. In particular, a tool-only turn may complete an agent-message
       item with empty text after the tool result has been committed. Such an
       item is valid protocol but is not a visible assistant-message candidate. *)
    let* message_text = required_string_any stage "text" fields in
    Ok (Some { message_id; declared_phase; message_text })
;;

(* Model items and host-owned dynamic calls do not prove a native effect.
   Every other item remains effect-possible, including protocol additions.
   The installed 0.156.1 ThreadItem schema also names collabAgentToolCall and
   imageGeneration: treating an unmodelled type as model text would authorize
   replay after those actions. Unknown items are observed, not rejected. *)
type item_kind =
  | Command_execution
  | File_change
  | Mcp_tool_call
  | Image_generation_item
  | Sleep
  | Model_item
  | Reasoning_item
  | Compaction_item
  | Dynamic_tool_item
  | Unclassified_item of string

let item_kind_of_item ~stage item =
  let* fields = assoc_at stage item in
  match List.assoc_opt "type" fields with
  | Some (`String "commandExecution") -> Ok Command_execution
  | Some (`String "fileChange") -> Ok File_change
  | Some (`String "mcpToolCall") -> Ok Mcp_tool_call
  | Some (`String "imageGeneration") -> Ok Image_generation_item
  | Some (`String "sleep") -> Ok Sleep
  | Some (`String "contextCompaction") -> Ok Compaction_item
  | Some (`String ("userMessage" | "agentMessage" | "plan")) -> Ok Model_item
  | Some (`String "reasoning") -> Ok Reasoning_item
  | Some (`String "dynamicToolCall") -> Ok Dynamic_tool_item
  | Some (`String kind) -> Ok (Unclassified_item kind)
  | Some _ -> protocol_error stage "item type must be a string"
  | None -> protocol_error stage "item is missing type"
;;

let sniff_codex_image_mime bytes =
  let len = String.length bytes in
  if len >= 8
     && bytes.[0] = '\x89'
     && bytes.[1] = 'P'
     && bytes.[2] = 'N'
     && bytes.[3] = 'G'
     && bytes.[4] = '\r'
     && bytes.[5] = '\n'
     && bytes.[6] = '\x1a'
     && bytes.[7] = '\n'
  then Some "image/png"
  else if len >= 3 && bytes.[0] = '\xff' && bytes.[1] = '\xd8' && bytes.[2] = '\xff'
  then Some "image/jpeg"
  else if len >= 12
          && String.sub bytes 0 4 = "RIFF"
          && String.sub bytes 8 4 = "WEBP"
  then Some "image/webp"
  else if len >= 6
          && (String.sub bytes 0 6 = "GIF87a" || String.sub bytes 0 6 = "GIF89a")
  then Some "image/gif"
  else None
;;

let decode_codex_image_payload ?declared_mime raw =
  let trimmed = String.trim raw in
  if trimmed = "" then None
  else
    let mime_from_uri, b64 =
      if String.starts_with ~prefix:"data:" trimmed then
        match String.index_opt trimmed ',' with
        | None -> None, trimmed
        | Some comma ->
          let header = String.sub trimmed 5 (comma - 5) in
          let mime_part =
            match String.index_opt header ';' with
            | Some semi -> String.trim (String.sub header 0 semi)
            | None -> String.trim header
          in
          let payload =
            String.sub trimmed (comma + 1) (String.length trimmed - comma - 1)
          in
          let mime_opt = if mime_part = "" then None else Some mime_part in
          mime_opt, payload
      else None, trimmed
    in
    let compact =
      let buf = Buffer.create (String.length b64) in
      String.iter
        (fun c ->
           match c with
           | ' ' | '\t' | '\n' | '\r' -> ()
           | _ -> Buffer.add_char buf c)
        b64;
      Buffer.contents buf
    in
    match Base64.decode ~pad:false compact with
    | Error (`Msg msg) ->
      Log.Runtime_agent.warn
        "codex app-server: ignoring imageGeneration item with invalid base64 payload: %s"
        msg;
      None
    | Ok data_bytes when String.length data_bytes = 0 -> None
    | Ok data_bytes ->
      let mime_type =
        match sniff_codex_image_mime data_bytes with
        | Some sniffed -> sniffed
        | None ->
          (match mime_from_uri, declared_mime with
           | Some m, _ when String.trim m <> "" -> String.trim m
           | _, Some m when String.trim m <> "" -> String.trim m
           | _ -> "image/png")
      in
      Some (mime_type, data_bytes)
;;

let decode_image_generation_item ?(fallback_idx = 0) (item : Yojson.Safe.t) : media_output option =
  match item with
  | `Assoc fields ->
    (match List.assoc_opt "type" fields with
     | Some (`String "imageGeneration") ->
       let item_id =
         match List.assoc_opt "id" fields with
         | Some (`String s) when String.trim s <> "" -> String.trim s
         | _ -> Printf.sprintf "image_generation_%d" fallback_idx
       in
       let declared_mime =
         match
           List.find_map
             (fun k ->
                match List.assoc_opt k fields with
                | Some (`String s) when String.trim s <> "" -> Some (String.trim s)
                | _ -> None)
             [ "mimeType"; "mime_type"; "mediaType"; "media_type" ]
         with
         | Some m -> Some m
         | None ->
           (match List.assoc_opt "outputFormat" fields with
            | Some (`String ("png" | "PNG")) -> Some "image/png"
            | Some (`String ("jpeg" | "jpg" | "JPEG" | "JPG")) -> Some "image/jpeg"
            | Some (`String ("webp" | "WEBP")) -> Some "image/webp"
            | _ -> None)
       in
       let revised_prompt =
         List.find_map
           (fun k ->
              match List.assoc_opt k fields with
              | Some (`String s) when String.trim s <> "" -> Some (String.trim s)
              | _ -> None)
           [ "revisedPrompt"; "revised_prompt" ]
       in
       let raw_payload =
         List.find_map
           (fun k ->
              match List.assoc_opt k fields with
              | Some (`String s) when String.trim s <> "" -> Some s
              | _ -> None)
           [ "result"; "data"; "imageBase64"; "image_base64"; "b64_json" ]
       in
       Option.bind raw_payload (fun raw ->
         Option.map
           (fun (mime_type, data_bytes) ->
              { item_id; mime_type; data_bytes; revised_prompt })
           (decode_codex_image_payload ?declared_mime raw))
     | _ -> None)
  | _ -> None
;;

let decode_image_generation_item_for_tests item = decode_image_generation_item item

(* An item the app-server executes outside the model stream: it opens with
   [item/started], may write nothing while it runs, and closes with
   [item/completed] carrying the same [id]. [observation] is [None] for a
   wait the model asked for (the interruptible [clock.sleep] tool, up to
   twelve hours upstream): not a tool effect, so nothing is projected, but the
   wire is silent for the declared duration all the same. *)
type tool_item =
  { call_id : string
  ; observation : Runtime_native_tools.observation option
  }

let tool_item_of_item ~stage item =
  let* kind = item_kind_of_item ~stage item in
  let* fields = assoc_at stage item in
  let tool_item ~observation =
    let* call_id = required_string stage "id" fields in
    Ok (Some { call_id; observation = observation call_id })
  in
  let built_in tool_name call_id =
    Some
      { Runtime_native_tools.identity = Some (Call_id call_id)
      ; tool_name = Some tool_name
      ; origin = Runtime_native_tools.Built_in
      }
  in
  match kind with
  | Command_execution -> tool_item ~observation:(built_in "commandExecution")
  | File_change -> tool_item ~observation:(built_in "fileChange")
  | Mcp_tool_call ->
    (* The item names the server and the tool; the observation keeps both,
       as the Claude Code runtime keeps an MCP tool's own name. *)
    let* server = required_string stage "server" fields in
    let* tool = required_string stage "tool" fields in
    tool_item ~observation:(fun call_id ->
      Some
        { Runtime_native_tools.identity = Some (Call_id call_id)
        ; tool_name = Some (server ^ "/" ^ tool)
        ; origin = Runtime_native_tools.Mcp_wrapper
        })
  | Image_generation_item -> tool_item ~observation:(built_in "imageGeneration")
  | Sleep -> tool_item ~observation:(fun _ -> None)
  | Model_item | Reasoning_item | Compaction_item | Dynamic_tool_item -> Ok None
  | Unclassified_item kind -> tool_item ~observation:(built_in kind)
;;

let active_turn_item ~stage ~thread_id ~turn_id params =
  let* fields = assoc_at stage params in
  let* item_thread_id = required_string stage "threadId" fields in
  let* item_turn_id = required_string stage "turnId" fields in
  if item_thread_id <> thread_id || item_turn_id <> turn_id
  then protocol_error stage "item identity does not match the active turn"
  else required_member stage "item" fields
;;

let native_completion_of_item ~stage ~kind item =
  let* fields = assoc_at stage item in
  let* outcome = match kind with
    (* [tool_item_of_item] projects an unclassified item as a native tool, so
       the status the provider reports for it is read like a modelled one. *)
    | Command_execution | File_change | Mcp_tool_call | Image_generation_item
    | Unclassified_item _ ->
        (match List.assoc_opt "status" fields with
         | None | Some `Null -> Ok Runtime_native_tools.End_observed
         | Some (`String "completed") -> Ok Runtime_native_tools.Completion_reported
         | Some (`String "failed") -> Ok Runtime_native_tools.Error_reported
         | Some (`String "declined") -> Ok Runtime_native_tools.Decline_reported
         (* Codex reports an interrupted collaboration as a terminal status;
            it did not complete, so it is a failure, not a neutral end. *)
         | Some (`String "interrupted") -> Ok Runtime_native_tools.Error_reported
         | Some (`String status) -> Ok (Runtime_native_tools.Unrecognized_status status)
         | Some _ -> protocol_error stage "native item status must be a string")
    | Sleep | Model_item | Reasoning_item | Compaction_item | Dynamic_tool_item ->
        Ok Runtime_native_tools.End_observed
  in
  let* exit_code = match kind, List.assoc_opt "exitCode" fields with
    | Command_execution, Some (`Int code) -> Ok (Some code)
    | Command_execution, (None | Some `Null) -> Ok None
    | Command_execution, Some _ -> protocol_error stage "command exitCode must be an integer or null"
    | (File_change | Mcp_tool_call | Image_generation_item | Sleep | Model_item | Reasoning_item
      | Compaction_item | Dynamic_tool_item | Unclassified_item _), _ -> Ok None
  in
  Ok ({outcome; exit_code} : Runtime_native_tools.completion)
;;

(* The terminal list's newest final answer and newest fallback, whether it
   lists an agent message, and whether it lists one that no [item/completed]
   in [notified] reported: such a message completed at a point this client
   never saw. *)
let messages_of_items ~stage ~notified = function
  | `List items ->
    let rec loop final fallback completed unnotified = function
      | [] -> Ok (final, fallback, completed, unnotified)
      | item :: rest ->
        let* message = agent_message_content_of_item ~stage item in
        (match message with
         | None -> loop final fallback completed unnotified rest
         | Some { message_id; declared_phase; message_text } ->
           let unnotified =
             unnotified
             || (match message_id with
                 | Some item_id -> not (Hashtbl.mem notified item_id)
                 | None -> true)
           in
           if String.trim message_text = ""
           then loop final fallback true unnotified rest
           else (
             match reply_candidacy declared_phase with
             | Final_reply -> loop (Some message_text) fallback true unnotified rest
             | Fallback_reply -> loop final (Some message_text) true unnotified rest
             | Not_a_reply -> loop final fallback true unnotified rest))
    in
    loop None None false false items
  | _ -> protocol_error stage "turn items must be an array"
;;

(* Human prose and ad-hoc scalar fields are observational detail only. *)
let turn_error_detail ~message error_fields =
  let annotation (name, value) =
    if String.equal name "message"
    then None
    else (
      match value with
      | `String value when String.trim value <> "" ->
        Some (name ^ "=" ^ String.trim value)
      | `Int value -> Some (name ^ "=" ^ string_of_int value)
      | `Intlit value -> Some (name ^ "=" ^ value)
      | `Bool value -> Some (name ^ "=" ^ string_of_bool value)
      | `Float value -> Some (name ^ "=" ^ Printf.sprintf "%g" value)
      | `String _ | `Null | `Assoc _ | `List _ -> None)
  in
  match List.filter_map annotation error_fields with
  | [] -> message
  | annotations -> message ^ " (" ^ String.concat " " annotations ^ ")"
;;

type codex_error_info_reading =
  | Context_window
  | Turn_failure of Codex_error_info.t

(* Codex can carry a Responses WebSocket error as a JSON-encoded [message]
   with [codexErrorInfo=other]. Decode that provider envelope, not its prose,
   so its context refusal reaches the same effect-aware recovery as the
   official enum. An explicit classification other than [other] still wins. *)
let wrapped_context_window_error message =
  try
    let json = Yojson.Safe.from_string message in
    match validate_unique_object_keys ~stage:"Responses error" ~path:"$" json with
    | Error _ -> false
    | Ok () ->
      (match json with
       | `Assoc fields ->
         (match List.assoc_opt "type" fields, List.assoc_opt "status" fields,
                List.assoc_opt "error" fields with
          | Some (`String "error"), Some (`Int 400), Some (`Assoc error) ->
            (match List.assoc_opt "type" error, List.assoc_opt "param" error,
                   List.assoc_opt "code" error with
             | Some (`String "invalid_request_error"), Some (`String "input"),
               Some (`String "context_length_exceeded") -> true
             | _ -> false)
          | _ -> false)
       | _ -> false)
  with Yojson.Json_error _ -> false
;;

let codex_error_info_of_json ~message json =
  let open Codex_error_info in
  let unrecognized = Turn_failure (Unrecognized json) in
  let http_status_code fields =
    match List.assoc_opt "httpStatusCode" fields with
    | None | Some `Null -> Some None
    | Some (`Int code) -> Some (Some code)
    | Some _ -> None
  in
  let with_status constructor = function
    | `Assoc fields ->
      (match http_status_code fields with
       | Some http_status_code -> Turn_failure (constructor http_status_code)
       | None -> unrecognized)
    | _ -> unrecognized
  in
  match json with
  | `String "contextWindowExceeded" -> Context_window
  | `String "sessionBudgetExceeded" -> Turn_failure Session_budget_exceeded
  | `String "usageLimitExceeded" -> Turn_failure Usage_limit_exceeded
  | `String "rateLimitExceeded" -> Turn_failure Rate_limit_exceeded
  | `String "serverOverloaded" -> Turn_failure Server_overloaded
  | `String "cyberPolicy" -> Turn_failure Cyber_policy
  | `String "misalignmentPolicyViolation" ->
    Turn_failure Misalignment_policy_violation
  | `String "internalServerError" -> Turn_failure Internal_server_error
  | `String "unauthorized" -> Turn_failure Unauthorized
  | `String "badRequest" -> Turn_failure Bad_request
  | `String "threadRollbackFailed" -> Turn_failure Thread_rollback_failed
  | `String "sandboxError" -> Turn_failure Sandbox_error
  | `String "other" ->
    if wrapped_context_window_error message then Context_window else Turn_failure Other
  | `Assoc [ ("httpConnectionFailed", payload) ] ->
    with_status
      (fun http_status_code ->
        Http_connection_failed { http_status_code })
      payload
  | `Assoc [ ("responseStreamConnectionFailed", payload) ] ->
    with_status
      (fun http_status_code ->
        Response_stream_connection_failed { http_status_code })
      payload
  | `Assoc [ ("responseStreamDisconnected", payload) ] ->
    with_status
      (fun http_status_code ->
        Response_stream_disconnected { http_status_code })
      payload
  | `Assoc [ ("responseTooManyFailedAttempts", payload) ] ->
    with_status
      (fun http_status_code ->
        Response_too_many_failed_attempts { http_status_code })
      payload
  | `Assoc [ ("activeTurnNotSteerable", `Assoc fields) ] ->
    (match List.assoc_opt "turnKind" fields with
     | Some (`String "review") ->
       Turn_failure (Active_turn_not_steerable { turn_kind = Review })
     | Some (`String "compact") ->
       Turn_failure (Active_turn_not_steerable { turn_kind = Compact })
     | Some _ | None -> unrecognized)
  | `String _ | `Assoc _ | `Null | `Bool _ | `Int _ | `Intlit _ | `Float _
  | `List _ ->
    unrecognized
;;

let terminal_http_status ~message fields =
  match List.assoc_opt "codexErrorInfo" fields with
  | None -> None
  | Some json ->
      (match codex_error_info_of_json ~message json with
       | Turn_failure
           (Http_connection_failed { http_status_code }
           | Response_stream_connection_failed { http_status_code }
           | Response_stream_disconnected { http_status_code }
           | Response_too_many_failed_attempts { http_status_code }) ->
           (match http_status_code with
            | Some status when status >= 400 && status <= 599 -> Some status
            | Some _ | None -> None)
       | Context_window
       | Turn_failure
           (Session_budget_exceeded | Usage_limit_exceeded | Rate_limit_exceeded
           | Server_overloaded | Cyber_policy | Misalignment_policy_violation
           | Internal_server_error | Unauthorized | Bad_request | Thread_rollback_failed
           | Sandbox_error | Other | Active_turn_not_steerable _ | Unrecognized _) ->
           None)
;;

let turn_error_of_fields ~tool_effect_attempted ~response_emitted ~message error_fields =
  let detail = turn_error_detail ~message error_fields in
  match List.assoc_opt "codexErrorInfo" error_fields with
  | None | Some `Null ->
    if wrapped_context_window_error message
    then Context_window_exceeded { message; tool_effect_attempted; response_emitted }
    else Turn_failed { detail; codex_error_info = None; tool_effect_attempted; response_emitted }
  | Some json ->
    (match codex_error_info_of_json ~message json with
     | Context_window -> Context_window_exceeded { message; tool_effect_attempted; response_emitted }
     | Turn_failure info -> Turn_failed { detail; codex_error_info = Some info; tool_effect_attempted; response_emitted })
;;

let turn_error ~tool_effect_attempted ~response_emitted fields =
  match List.assoc_opt "error" fields with
  | Some (`Assoc error_fields) ->
    let message =
      match List.assoc_opt "message" error_fields with
      | Some (`String message) when String.trim message <> "" ->
        String.trim message
      | _ -> "turn failed without a typed error message"
    in
    turn_error_of_fields ~tool_effect_attempted ~response_emitted ~message error_fields
  | Some _ | None ->
    Turn_failed
      { detail = "turn failed without an error object"; codex_error_info = None
      ; tool_effect_attempted; response_emitted }
;;

type streamed_texts =
  { buffers : (string option, Buffer.t) Hashtbl.t
  ; reasoning_buffers : (string * reasoning_part, Buffer.t) Hashtbl.t
  ; completed_texts : (string, unit) Hashtbl.t
  ; completed_reasoning : (string * reasoning_part, unit) Hashtbl.t
  ; completed_reasoning_items : (string, unit) Hashtbl.t
  ; native_items : (string, item_kind) Hashtbl.t
      (* Native start/completion lifetime. *)
  ; declared_phases : (string, message_phase) Hashtbl.t
      (* The phase [item/started] declared for an agent message, read while
         the message has not completed. *)
  ; mutable current_item : string option
  ; mutable unfinished_messages : string option list
      (* Agent messages that streamed since the last completed agent message,
         newest delta first. A completed message empties it, so a message
         that streamed before a later completion and never completed itself
         is not read as the reply. *)
  ; mutable assistant_message_completed : bool
  ; seen_media_item_ids : (string, unit) Hashtbl.t
  ; mutable next_synth_media_idx : int
  ; mutable media_outputs_rev : media_output list
  }

let record_media_output ~on_stream_event streamed_texts (media : media_output) =
  if not (Hashtbl.mem streamed_texts.seen_media_item_ids media.item_id) then begin
    Hashtbl.add streamed_texts.seen_media_item_ids media.item_id ();
    streamed_texts.media_outputs_rev <- media :: streamed_texts.media_outputs_rev;
    emit_stream_event on_stream_event (Media_output media)
  end
;;

(* What an unfinished message offers as the reply: its streamed text, unless
   [item/started] declared it commentary. It never completed, so it is a
   fallback even when it was declared the final answer. *)
let unfinished_message_text streamed_texts key =
  let declared =
    match key with
    | Some item_id -> Hashtbl.find_opt streamed_texts.declared_phases item_id
    | None -> None
  in
  match reply_candidacy declared with
  | Not_a_reply -> None
  | Final_reply | Fallback_reply ->
    Option.map Buffer.contents (Hashtbl.find_opt streamed_texts.buffers key)
;;

(* The [response_emitted] axis for [Context_window_exceeded], derived from
   state already observed on this turn: a non-blank final text, any streamed
   visible text, or a completed assistant message. Not a new guess. *)
let response_emitted_of ~seen_final streamed_texts =
  (match seen_final with
   | Some text when String.trim text <> "" -> true
   | Some _ | None -> false)
  || streamed_texts.assistant_message_completed
  || streamed_texts.media_outputs_rev <> []
  || (Hashtbl.to_seq_values streamed_texts.buffers
      |> Seq.exists (fun buffer -> String.trim (Buffer.contents buffer) <> ""))
;;

(* The reply. A final answer comes first: the terminal list's newest, then
   [seen_final], the newest [item/completed] one. Otherwise the newest message
   that is not commentary and not blank is the reply, completed or not:
   - an unfinished message, the newest delta first: it streamed after every
     completion this turn saw;
   - then the terminal list's newest fallback, which repeats or extends the
     notified completions;
   - then [seen_fallback], the newest notified one.
   Two messages are never joined into one reply. A terminal list that names
   a message no [item/completed] reported completed it at a point this client
   never saw, which ends every unfinished message.

   With no reply, a turn that ran a MASC tool, completed an agent message or
   streamed visible text completes with empty text, and the Keeper's
   acceptance decides it. A turn with none of them carried no assistant
   message. *)
let terminal_result ~thread_id ~turn_id ~seen_final ~seen_fallback ~streamed_texts
    ~on_stream_event ~tool_calls_observed ~tool_effect_attempted params =
  let stage = "turn/completed" in
  let* fields = assoc_at stage params in
  let* terminal_thread_id = required_string stage "threadId" fields in
  if terminal_thread_id <> thread_id
  then protocol_error stage "terminal threadId does not match thread/start"
  else
    let* turn_json = required_member stage "turn" fields in
    let* turn_fields = assoc_at stage turn_json in
    let* terminal_turn_id = required_string stage "id" turn_fields in
    if terminal_turn_id <> turn_id
    then protocol_error stage "terminal turn id does not match turn/start"
    else
      let* status = required_string stage "status" turn_fields in
      match status with
      | "failed" ->
        Error
          (turn_error
             ~tool_effect_attempted
             ~response_emitted:(response_emitted_of ~seen_final streamed_texts)
             turn_fields)
      | "interrupted" -> Error Turn_interrupted
      | "inProgress" -> protocol_error stage "terminal notification carried inProgress status"
      | "completed" ->
        let* items = required_member stage "items" turn_fields in
        (match items with
         | `List item_list ->
           let synth_idx = ref 0 in
           List.iter
             (fun item ->
                let has_explicit_id =
                  match item with
                  | `Assoc fields ->
                    (match List.assoc_opt "id" fields with
                     | Some (`String s) when String.trim s <> "" -> true
                     | _ -> false)
                  | _ -> false
                in
                let fallback_idx = !synth_idx in
                match decode_image_generation_item ~fallback_idx item with
                | Some media ->
                  if not has_explicit_id then incr synth_idx;
                  record_media_output ~on_stream_event streamed_texts media
                | None -> ())
             item_list
         | _ -> ());
        let* terminal_final, terminal_fallback, terminal_message_completed,
             terminal_completion_unnotified =
          messages_of_items ~stage ~notified:streamed_texts.completed_texts items in
        let visible_text = function
          | Some text when String.trim text <> "" -> Some text
          | Some _ | None -> None
        in
        let unfinished =
          if terminal_completion_unnotified then None
          else
            List.find_map
              (fun key -> visible_text (unfinished_message_text streamed_texts key))
              streamed_texts.unfinished_messages
        in
        let text =
          match
            visible_text terminal_final,
            visible_text seen_final,
            unfinished,
            visible_text terminal_fallback,
            visible_text seen_fallback
          with
          | Some text, _, _, _, _ | None, Some text, _, _, _
          | None, None, Some text, _, _ | None, None, None, Some text, _
          | None, None, None, None, Some text -> Some text
          | None, None, None, None, None -> None
        in
        let streamed_visible_text () =
          Hashtbl.to_seq_values streamed_texts.buffers
          |> Seq.exists (fun buffer -> String.trim (Buffer.contents buffer) <> "")
        in
        (match text with
         | Some text -> Ok text
         | None when tool_calls_observed || streamed_texts.assistant_message_completed
                     || terminal_message_completed || streamed_visible_text ()
                     || streamed_texts.media_outputs_rev <> [] -> Ok ""
         | None -> protocol_error stage "completed turn has no assistant message")
      | other -> protocol_error stage (Printf.sprintf "unknown turn status %S" other)
;;

(* What this decides is identity: does this delta belong to the turn we are
   awaiting. threadId, turnId and itemId are identifiers, so emptiness in one
   of them is malformed and stays rejected.

   delta carries stream payload forwarded to the turn's typed stream callback,
   and an empty or whitespace chunk is ordinary in a streaming protocol. Requiring it to be
   non-empty turned such a chunk into a terminal protocol error, which put the
   official-client session into Recovery_required and made every later turn for
   that keeper fail closed on `official_client_session.claim` until an operator
   resolved it by hand. Three such chunks accounted for 3,236 rejected turns
   across three Keepers in one retained log window (#27967). *)
let item_delta_notification ~method_ ~thread_id ~turn_id params =
  let* fields = assoc_at method_ params in
  let* notification_thread_id = required_string method_ "threadId" fields in
  let* notification_turn_id = required_string method_ "turnId" fields in
  (* [delta] stays required: its presence is what makes this frame an item
     delta, and the identity check below is only meaningful on one. Its
     *content* is forwarded without non-empty validation -- #27967 rejected empty chunks a provider
     legitimately sends. [itemId] carries neither role. Nothing here reads it,
     so a frame that omits it or sends it empty changes nothing this function
     decides, while requiring it adds one more way to end a turn (#28010). *)
  let* delta = required_string_any method_ "delta" fields in
  if notification_thread_id <> thread_id || notification_turn_id <> turn_id
  then protocol_error method_ "item delta identity does not match the active turn"
  else Ok delta
;;

(* Optional item correlation at the notification boundary. Assistant deltas
   may still stream without it (#28010); native progress cannot attach to a
   tool without an exact item id and matching active item kind. *)
let notification_item_id params =
  match params with
  | `Assoc fields ->
    (match List.assoc_opt "itemId" fields with
     | Some (`String item_id) when String.trim item_id <> "" -> Some item_id
     | Some _ | None -> None)
  | `Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `String _ | `List _ -> None
;;

(* One [TokenUsageBreakdown] of a [thread/tokenUsage/updated] frame. Codex
   copies the provider's Responses usage into it unchanged (rust-v0.156.1,
   codex-api/src/sse/responses.rs), and masc reads it as an
   [Agent_core.Types.api_usage], whose [input_tokens] includes the cache
   reads and writes. So its counts must nest: cache reads and writes are
   part of the input, reasoning is part of the output, and nothing is output
   without input. Measured 2026-09-25 over 64,410 breakdowns (62,946 with
   cache reads, 60,187 with reasoning, none with cache writes): none broke
   these. A breakdown that breaks them is a shape this reading does not know:
   an estimate or a fill that gained a count besides its total, or a provider
   that counts input apart from its cache. Read on, it would put a count
   nobody sent in the usage ledger. The whole frame is refused: its [total]
   was counted the same way. *)
let token_usage_breakdown stage usage_fields name =
  let* breakdown_json = required_member stage name usage_fields in
  let* breakdown = assoc_at stage breakdown_json in
  let* input_tokens = required_count stage "inputTokens" breakdown in
  let* cached_input_tokens = required_count stage "cachedInputTokens" breakdown in
  let* output_tokens = required_count stage "outputTokens" breakdown in
  let* reasoning_output_tokens = required_count stage "reasoningOutputTokens" breakdown in
  let* total_tokens = required_count stage "totalTokens" breakdown in
  let* cache_write_input_tokens =
    match List.assoc_opt "cacheWriteInputTokens" breakdown with
    | None -> Ok None
    | Some _ ->
      Result.map Option.some (required_count stage "cacheWriteInputTokens" breakdown)
  in
  let* () =
    if cached_input_tokens + Option.value cache_write_input_tokens ~default:0 > input_tokens
    then
      protocol_error
        stage
        (Printf.sprintf "%S counts more cache reads and writes than input" name)
    else if reasoning_output_tokens > output_tokens
    then protocol_error stage (Printf.sprintf "%S counts more reasoning than output" name)
    else if input_tokens = 0 && output_tokens > 0
    then protocol_error stage (Printf.sprintf "%S counts output without input" name)
    else Ok ()
  in
  Ok
    { input_tokens
    ; cached_input_tokens
    ; cache_write_input_tokens
    ; output_tokens
    ; reasoning_output_tokens
    ; total_tokens
    }
;;

(* thread/tokenUsage/updated carries the thread's running totals and the
   [last] breakdown of the turn it names. Identity decides whether the frame
   is about the turn this call awaits: one for another thread or turn is an
   observation about work nobody here is waiting on, so it changes nothing
   rather than ending the turn (#27967 is what a needless identity failure
   costs). A frame that is ours but malformed is a protocol error: these
   counts reach the usage ledger, and a half-read breakdown would be a number
   nobody sent. *)
let token_usage_notification ~thread_id ~turn_id params =
  let stage = "thread/tokenUsage/updated" in
  let* fields = assoc_at stage params in
  let* notification_thread_id = required_string stage "threadId" fields in
  let* notification_turn_id = required_string stage "turnId" fields in
  if notification_thread_id <> thread_id || notification_turn_id <> turn_id
  then Ok None
  else
    let* usage_json = required_member stage "tokenUsage" fields in
    let* usage_fields = assoc_at stage usage_json in
    let* last = token_usage_breakdown stage usage_fields "last" in
    let* thread_total = token_usage_breakdown stage usage_fields "total" in
    let* model_context_window =
      match List.assoc_opt "modelContextWindow" usage_fields with
      | None | Some `Null -> Ok None
      | Some (`Int window) when window > 0 -> Ok (Some window)
      | Some _ ->
        protocol_error stage "field \"modelContextWindow\" must be a positive integer or null"
    in
    Ok (Some (last, thread_total, model_context_window))
;;

(* Codex MCP requests include approvals and forms, independently of shell
   approvalPolicy. This host cannot collect their input. Cancel that request,
   never grant permission or attribute a denial to the user, and let Codex
   continue with the MASC dynamic tools whose own gates remain authoritative.
   Schema: codex app-server generate-json-schema (0.153.4),
   McpServerElicitationRequestParams / McpServerElicitationRequestResponse. *)
let cancel_unhandled_elicitation io ~thread_id ~turn_id ~on_stream_event ~id params =
  let stage = "mcpServer/elicitation/request" in
  let* fields = assoc_at stage params in
  let* request_thread = required_string stage "threadId" fields in
  let* request_turn = optional_string stage "turnId" fields in
  let* server_name = required_string stage "serverName" fields in
  let* _message = required_string_any stage "message" fields in
  let* mode_name = required_string stage "mode" fields in
  let* mode =
    match mode_name with
    | "form" ->
      let* schema = required_member stage "requestedSchema" fields in
      let* schema_fields = assoc_at stage schema in
      let* schema_type = required_string stage "type" schema_fields in
      let* properties = required_member stage "properties" schema_fields in
      let* _properties = assoc_at stage properties in
      if String.equal schema_type "object" then Ok Form
      else protocol_error stage "form requestedSchema.type must be object"
    | "openai/form" | "openaiForm" ->
      let* _schema = required_member stage "requestedSchema" fields in
      Ok Openai_form
    | "url" ->
      let* _url = required_string stage "url" fields in
      let* _elicitation_id = required_string stage "elicitationId" fields in
      Ok Url
    | _ -> protocol_error stage "unknown elicitation mode"
  in
  if not (String.equal request_thread thread_id)
     || (match request_turn with Some value -> not (String.equal value turn_id) | None -> false)
  then protocol_error stage "elicitation identity does not match the active thread/turn"
  else (
    io.send Control (`Assoc [ "id", id; "result", `Assoc ["action", `String "cancel"; "content", `Null] ]);
    Log.Runtime_agent.info
      "Codex MCP elicitation cancelled because host input is unavailable (server=%s)" server_name;
    emit_stream_event on_stream_event
      (Elicitation_cancelled { server_name; mode; reason = Host_input_unavailable });
    Ok ())
;;

type settled_tool_call =
  { call_id : string
  ; tool_name : string
  ; arguments : Yojson.Safe.t
  ; response : (outbound_frame * Yojson.Safe.t * (unit -> unit) option) option
  ; outcome : (unit, error) result
  }

let host_stop_of_error = function
  | Stopped_by_host stop -> Some stop
  | Account_read_failed _
  | Invalid_config _ | Spawn_refused _ | Reasoning_effort_admission_failed _
  | Pre_tool_hook_not_in_force _
  | Turn_input_write_failed _ | Protocol_error _ | Rpc_error _
  | Subscription_required _ | Unsupported_server_request _
  | Context_window_exceeded _ | Turn_failed _ | Turn_interrupted
  | Runtime_shutting_down | Process_exited _ | Timeout _ -> None
;;

let prefer_tool_error ~previous next =
  match host_stop_of_error previous, host_stop_of_error next with
  | None, (None | Some _) -> previous
  | Some previous_stop, Some next_stop ->
    Stopped_by_host
      (Runtime_official_client_tool.prefer_host_stop ~previous:previous_stop next_stop)
  | Some (Terminal_tool_boundary {outcome = Terminal_failed _; _}), None -> previous
  | Some (Terminal_tool_boundary {outcome = Terminal_completed | Durable_stimulus_deferred; _}), None -> next
;;

(* Keep the RPC reader alive while tools execute. Codex's functions.exec can
   yield a cell and issue another dynamic call before the first one returns.
   Running a handler in the reader serialized even Concurrent tools, and a
   turn/completed already written by Codex was read only after its cancelled
   tool calls had finished on the host. *)
let with_turn_dispatch io ~terminal_tools_closed
    ~tools ~tool_call_count ~tool_effect_attempted ~on_stream_event
    ~on_undelivered_tool_result ~on_tool_response_confirmed
    ~on_terminal_http_failure ~thread_id ~turn_id run =
    Eio.Switch.run (fun sw ->
      let overlap = Runtime_tool_overlap.create ~sw ~read:io.receive in
      let pending () = Runtime_tool_overlap.unanswered overlap in
      let calls = Hashtbl.create 8 in
      let written_responses = Hashtbl.create 8 in
      let completed_calls = Hashtbl.create 8 in
      let vendor_terminal = ref None in
      let vendor_closed = ref false in
      let stopped = ref None in
      let close_delivery () =
        if not !vendor_closed then begin
          vendor_closed := true;
          if pending () > 0 then emit_stream_event on_stream_event
            (Tool_delivery_closed {pending_tool_calls = pending ()})
        end in
      let dispatch ~id params =
        let stage = "item/tool/call" in
        let* fields = assoc_at stage params in
        let* request_thread = required_string stage "threadId" fields in
        let* request_turn = required_string stage "turnId" fields in
        let* call_id = required_string stage "callId" fields in
        let* tool_name = required_string stage "tool" fields in
        let* arguments = required_member stage "arguments" fields in
        let* tool = match find_dynamic_tool tools tool_name with
          | Some tool -> Ok tool
          | None -> protocol_error stage (Printf.sprintf "unknown dynamic tool %S" tool_name) in
        if request_thread <> thread_id || request_turn <> turn_id then
          protocol_error stage "tool call identity does not match the active turn"
        else if Hashtbl.mem calls call_id then
          protocol_error stage "duplicate dynamic tool call id"
        else begin
          Hashtbl.add calls call_id ();
          Runtime_tool_overlap.admit overlap (tool.execution_mode arguments) (fun () ->
            Eio.Fiber.yield ();
            let response = ref None in
            (* Only the consumer writes stdin. The
               worker retains the exact response until that consumer can
               decide whether the vendor turn still exists. *)
            let tool_io = { io with send = (fun ?on_response_sent frame json -> response := Some (frame, json, on_response_sent)) } in
            let outcome =
              if !vendor_closed && Agent_core.Tool.effect_of tool.call_effect arguments = Agent_core.Tool.Effect_possible then begin
                send_dynamic_tool_response tool_io ~id
                  {success = false; content = "The vendor turn ended before this call started. No execution was attempted. Reassess the request in the next turn.";
                   content_blocks = None; abort_turn = None; on_response_sent = None};
                Ok ()
              end else
                handle_dynamic_tool_call tool_io ~tools ~terminal_tools_closed
                  ~thread_id ~turn_id ~tool_call_count ~tool_effect_attempted
                  ~on_stream_event ~id params in
            (match outcome with
             | Error error ->
               Option.iter (fun _ -> terminal_tools_closed := true)
                 (host_stop_of_error error)
             | Ok () -> ());
            {call_id; tool_name; arguments; response = !response; outcome});
          Ok ()
        end
      in
      let settle {call_id; tool_name; arguments; response; outcome} =
        let delivery = match response with
         | None -> Ok ()
         | Some (frame, json, on_response_sent) ->
           let retain () =
             on_undelivered_tool_result
               {thread_id; turn_id; call_id; tool_name; arguments; response = json}
             |> Result.map_error (fun detail -> Protocol_error
                  {stage = "undelivered tool result"; detail}) in
           if !vendor_closed then retain ()
           else
             (try
                io.send ?on_response_sent frame json;
                (* A complete stdin write is not provider receipt. Track the
                   written success and wait for the matching server item. *)
                (match json with
                 | `Assoc fields ->
                   (match List.assoc_opt "result" fields with
                    | Some (`Assoc result) ->
                      (match List.assoc_opt "success" result, List.assoc_opt "contentItems" result with
                       | Some (`Bool true), Some (`List _ as content) ->
                         if not (Hashtbl.mem completed_calls call_id) then
                           Hashtbl.replace written_responses call_id (tool_name, arguments, content)
                       | _ -> ())
                    | _ -> ())
                 | _ -> ());
                Ok () with
              | exn when Keeper_operator_interrupt.is_operator_interrupt exn -> raise exn
              | Idle_timeout seconds ->
                close_delivery ();
                stopped :=
                  Some
                    (Timeout
                       (Runtime_timeout_payload.of_codex ~seconds ~turn_accepted:true));
                retain ()
              | exn ->
                Llm_provider.Reserved_exn.reraise_if_reserved exn;
                close_delivery ();
                stopped := Some (Turn_input_write_failed (Printexc.to_string exn));
                retain ()) in
        (match delivery with
         | Ok () -> ()
         | Error error -> stopped := Some error);
        (match outcome with
         | Error error ->
           stopped := Some (match !stopped with
             | None -> error
             | Some previous -> prefer_tool_error ~previous error)
         | Ok () -> ())
      in
      let save_terminal ~http_status terminal =
        let http_failure =
          Option.map (fun status -> status, Mtime_clock.now ()) http_status
        in
        close_delivery ();
        vendor_terminal := Some (terminal, http_failure)
      in
      let rec receive () =
        match !vendor_terminal, pending (), !stopped with
        | Some (terminal, http_failure), 0, _ ->
          vendor_terminal := None;
          (match !stopped with
           | Some error -> Error error
           | None ->
               Option.iter
                 (fun (status, received_at) -> on_terminal_http_failure ~status ~received_at)
                 http_failure;
               Ok terminal)
        | None, 0, Some error -> Error error
        | (Some _ | None), _, (Some _ | None) ->
          match Runtime_tool_overlap.next overlap with
          | Frame (Server_request {id; method_ = "item/tool/call"; params}) ->
            let* () = dispatch ~id params in
            receive ()
          | Frame (Notification {method_ = "turn/completed"; params} as terminal) ->
            (* Only the exact active terminal closes this dispatch scope. A
               foreign or malformed terminal remains the protocol reader's
               responsibility and cannot cancel this Keeper's tools. *)
            let* fields = assoc_at "turn/completed" params in
            let* terminal_thread = required_string "turn/completed" "threadId" fields in
            let* turn = required_member "turn/completed" "turn" fields in
            let* turn_fields = assoc_at "turn/completed.turn" turn in
            let* terminal_turn = required_string "turn/completed.turn" "id" turn_fields in
            if terminal_thread = thread_id && terminal_turn = turn_id then begin
              let http_status =
                match List.assoc_opt "status" turn_fields, List.assoc_opt "error" turn_fields with
                | Some (`String "failed"), Some (`Assoc error) ->
                    let message =
                      match List.assoc_opt "message" error with
                      | Some (`String message) -> String.trim message
                      | Some _ | None -> ""
                    in
                    terminal_http_status ~message error
                | _ -> None
              in
              save_terminal ~http_status terminal;
              receive ()
            end else Ok terminal
          | Frame (Notification {method_ = "error"; params} as terminal) ->
            let* fields = assoc_at "error notification" params in
            let* will_retry = required_bool "error notification" "willRetry" fields in
            if will_retry then Ok terminal
            else begin
              let http_status =
                match List.assoc_opt "error" fields with
                | Some (`Assoc error)
                  when List.assoc_opt "threadId" fields = Some (`String thread_id)
                       && List.assoc_opt "turnId" fields = Some (`String turn_id) ->
                    (match List.assoc_opt "message" error with
                     | Some (`String message) -> terminal_http_status ~message error
                     | Some _ | None -> None)
                | Some _ | None -> None
              in
              save_terminal ~http_status terminal;
              receive ()
            end
          | Frame (Notification {method_ = "item/completed"; params} as message) ->
            let field key fields =
              match List.filter (fun (name, _) -> String.equal name key) fields with
              | [(_, value)] -> Some value
              | [] | _ :: _ -> None in
            (match params with
             | `Assoc fields
               when field "threadId" fields = Some (`String thread_id)
                    && field "turnId" fields = Some (`String turn_id) ->
               (match field "item" fields with
                | Some (`Assoc item) when field "type" item = Some (`String "dynamicToolCall") ->
                  (match field "id" item with
                   | Some (`String call_id) when not (Hashtbl.mem completed_calls call_id) ->
                     Hashtbl.add completed_calls call_id ();
                     (match Hashtbl.find_opt written_responses call_id with
                      | Some (tool_name, arguments, content) ->
                        Hashtbl.remove written_responses call_id;
                        (match field "arguments" item, field "contentItems" item with
                         | Some returned_arguments, Some returned_content
                           when field "tool" item = Some (`String tool_name)
                                && field "status" item = Some (`String "completed")
                                && field "success" item = Some (`Bool true)
                                && Yojson.Safe.equal (Yojson.Safe.sort arguments) (Yojson.Safe.sort returned_arguments)
                                && Yojson.Safe.equal (Yojson.Safe.sort content) (Yojson.Safe.sort returned_content) ->
                           on_tool_response_confirmed ~call_id
                         | _ -> ())
                      | None -> ())
                   | _ -> ())
                | _ -> ())
             | _ -> ());
            Ok message
          | Reading_ended error ->
            if pending () > 0 then begin
              close_delivery ();
              if Option.is_none !vendor_terminal then stopped := Some error;
              receive ()
            end else Error error
          | Frame ((Response _ | Response_error _
              | Notification _ | Server_request _) as message) -> Ok message
          | Answer settled ->
            settle settled;
            receive ()
      in
      let result = run { io with receive } in
      (* An outer protocol error precedes the remaining drain, but an
         already-settled failure may precede that protocol error too. *)
      (match result with
       | Ok _ -> ()
       | Error error ->
         stopped := Some (match !stopped with
           | None -> error
           | Some previous -> prefer_tool_error ~previous error));
      (* Any protocol terminal can return from the outer consumer, including
         a malformed frame or unsupported request. Settle admitted workers
         before releasing their turn scope, retaining results on every such
         exit rather than only on a successful turn/completed. *)
      if pending () > 0 then begin
        close_delivery ();
        let rec drain () =
          Option.iter
            (fun settled -> settle settled; drain ())
            (Runtime_tool_overlap.next_answer overlap) in
        drain ()
      end;
      match !stopped with Some error -> Error error | None -> result)
;;

let complete_reasoning_item ~stage ~on_stream_event streamed_texts item =
  let* fields = assoc_at stage item in
  let* item_id = required_string stage "id" fields in
  let complete_parts field part =
    let* parts = match List.assoc_opt field fields with
      | None -> Ok []
      | Some (`List values) -> Ok values
      | Some _ -> protocol_error stage (field ^ " must be an array") in
    List.fold_left (fun result (index, value) ->
      let* () = result in
      let* text = match value with
        | `String text -> Ok text
        | _ -> protocol_error stage (field ^ " entries must be strings") in
      let part = part index in
      let key = item_id, part in
      let buffer = match Hashtbl.find_opt streamed_texts.reasoning_buffers key with
        | Some buffer -> buffer
        | None -> let buffer = Buffer.create 256 in
            Hashtbl.add streamed_texts.reasoning_buffers key buffer; buffer in
      let prefix = Buffer.contents buffer in
      if String.starts_with ~prefix text then begin
        let delta = String.sub text (String.length prefix) (String.length text - String.length prefix) in
        if (Hashtbl.mem streamed_texts.completed_reasoning key
            || Hashtbl.mem streamed_texts.completed_reasoning_items item_id) && delta <> "" then
          protocol_error stage "completed reasoning changed after its content boundary"
        else begin
        Buffer.add_string buffer delta;
        if delta <> "" then emit_stream_event on_stream_event (Thinking_delta {item_id; part; delta});
        if not (Hashtbl.mem streamed_texts.completed_reasoning key) then begin
          Hashtbl.add streamed_texts.completed_reasoning key ();
          emit_stream_event on_stream_event (Thinking_completed {item_id; part})
        end;
        Ok ()
        end
      end else protocol_error stage "completed reasoning conflicts with streamed content")
      (Ok ()) (List.mapi (fun index value -> index, value) parts)
  in
  let* () = complete_parts "summary" (fun index -> Summary index) in
  let* () = complete_parts "content" (fun index -> Content index) in
  let compare_reasoning_key (id1, p1) (id2, p2) =
    let c = String.compare id1 id2 in
    if c <> 0 then c
    else
      match p1, p2 with
      | Summary a, Summary b | Content a, Content b -> Int.compare a b
      | Summary _, Content _ -> -1
      | Content _, Summary _ -> 1
  in
  (* The item closes every observed part, including one whose full text the
     completion payload does not restate. Sort to keep closure deterministic. *)
  Hashtbl.to_seq_keys streamed_texts.reasoning_buffers |> List.of_seq
  |> List.filter (fun (id, _) -> id = item_id)
  |> List.sort compare_reasoning_key
  |> List.iter (fun ((_, part) as key) ->
       if not (Hashtbl.mem streamed_texts.completed_reasoning key) then begin
         Hashtbl.add streamed_texts.completed_reasoning key ();
         emit_stream_event on_stream_event (Thinking_completed {item_id; part})
       end);
  Hashtbl.replace streamed_texts.completed_reasoning_items item_id ();
  Ok ()
;;

(* [hook/completed] as codex-cli 0.179.0 sends it: [threadId] and a [run] that
   names its event ([eventName]) and how it ended ([status]: [completed] when
   the hook let the call through, [blocked] when it refused the call, exited
   with another status, was missing or ran past its time limit). [None] for a
   run of another thread or of another event. A status this client does not
   know is carried by the name Codex gave it. *)
let pre_tool_hook_run_of_notification ~thread_id params =
  let stage = "hook/completed" in
  let* fields = assoc_at stage params in
  let* notified_thread = required_string stage "threadId" fields in
  let* run = required_member stage "run" fields in
  let* run_fields = assoc_at stage run in
  let* event = required_string stage "eventName" run_fields in
  let* status = required_string stage "status" run_fields in
  if not (String.equal notified_thread thread_id)
  then Ok None
  else (
    match hook_event_of_name event with
    | Other_hook_event _ -> Ok None
    | Pre_tool_use ->
      Ok
        (Some
           (match status with
            | "completed" -> Hook_run_completed
            | "blocked" -> Hook_run_blocked
            | "failed" -> Hook_run_failed
            | "stopped" -> Hook_run_stopped
            | other -> Hook_run_end_unrecognized other)))
;;

let rec await_turn_terminal io ~terminal_tools_closed ~tools ~tool_call_count ~tool_effect_attempted ~model_context_window ~thread_id ~turn_id ~model ~seen_final
    ~seen_fallback ~seen_usage ~streamed_texts ~on_stream_event =
  let continue () = await_turn_terminal io ~terminal_tools_closed ~tools
      ~tool_call_count ~tool_effect_attempted ~model_context_window ~thread_id ~turn_id
      ~model ~seen_final ~seen_fallback ~seen_usage ~streamed_texts ~on_stream_event in
  let* message = io.receive () in
  match message with
  | Response _ | Response_error _ ->
    protocol_error "turn" "received an unsolicited JSON-RPC response"
  | Server_request { id; method_ = "mcpServer/elicitation/request"; params } ->
    let* () = cancel_unhandled_elicitation io ~thread_id ~turn_id ~on_stream_event ~id params in
    await_turn_terminal io ~terminal_tools_closed ~tools ~tool_call_count ~tool_effect_attempted ~model_context_window ~thread_id ~turn_id ~model
      ~seen_final ~seen_fallback ~seen_usage ~streamed_texts ~on_stream_event
  | Server_request { id; method_; _ } ->
    reject_server_request io id;
    Error (Unsupported_server_request method_)
  | Notification { method_ = "item/agentMessage/delta" as method_; params } ->
    let* delta = item_delta_notification ~method_ ~thread_id ~turn_id params in
    let item_id = notification_item_id params in
    let key = match item_id with
      | Some _ -> item_id
      | None -> streamed_texts.current_item in
    let* () = match key with
      | Some id when Hashtbl.mem streamed_texts.completed_texts id ->
          protocol_error method_ "text delta arrived after item completion"
      | Some _ | None -> Ok () in
    let buffer = match Hashtbl.find_opt streamed_texts.buffers key with
      | Some buffer -> buffer
      | None ->
          let buffer = match key, Hashtbl.find_opt streamed_texts.buffers None with
            | Some _, Some unnamed ->
                Hashtbl.remove streamed_texts.buffers None; unnamed
            | _ -> Buffer.create 256 in
          Hashtbl.add streamed_texts.buffers key buffer; buffer in
    streamed_texts.current_item <- key;
    streamed_texts.unfinished_messages <-
      key
      :: List.filter (fun other -> not (Option.equal String.equal other key))
           streamed_texts.unfinished_messages;
    Buffer.add_string buffer delta;
    emit_stream_event on_stream_event (Text_delta {item_id; delta});
    await_turn_terminal
      io ~terminal_tools_closed
      ~tools
      ~tool_call_count ~tool_effect_attempted ~model_context_window
      ~thread_id
      ~turn_id
      ~model
      ~seen_final
      ~seen_fallback
      ~seen_usage
      ~streamed_texts ~on_stream_event
  | Notification
      { method_ = (("item/reasoning/summaryTextDelta" | "item/reasoning/textDelta") as method_)
      ; params
      } ->
    let* delta = item_delta_notification ~method_ ~thread_id ~turn_id params in
    let* fields = assoc_at method_ params in
    let* item_id = required_string method_ "itemId" fields in
    let* part = match method_ with
      | "item/reasoning/summaryTextDelta" ->
          let* index = required_count method_ "summaryIndex" fields in Ok (Summary index)
      | _ -> let* index = required_count method_ "contentIndex" fields in Ok (Content index) in
    let key = item_id, part in
    let* () = if Hashtbl.mem streamed_texts.completed_reasoning_items item_id then
      protocol_error method_ "reasoning delta arrived after item completion"
      else Ok () in
    let buffer = match Hashtbl.find_opt streamed_texts.reasoning_buffers key with
      | Some buffer -> buffer
      | None -> let buffer = Buffer.create 256 in
          Hashtbl.add streamed_texts.reasoning_buffers key buffer; buffer in
    Buffer.add_string buffer delta;
    if delta <> "" then emit_stream_event on_stream_event (Thinking_delta {item_id; part; delta});
    continue ()
  | Notification { method_ = "item/plan/delta" as method_; params } ->
    let* (_ : string) = item_delta_notification ~method_ ~thread_id ~turn_id params in
    await_turn_terminal
      io ~terminal_tools_closed
      ~tools
      ~tool_call_count ~tool_effect_attempted ~model_context_window
      ~thread_id
      ~turn_id
      ~model
      ~seen_final
      ~seen_fallback
      ~seen_usage
      ~streamed_texts ~on_stream_event
  | Notification {method_="item/commandExecution/outputDelta" as method_; params} ->
    let* delta = item_delta_notification ~method_ ~thread_id ~turn_id params in
    (match notification_item_id params with
     | Some item_id when Hashtbl.find_opt streamed_texts.native_items item_id = Some Command_execution
                         && delta <> "" ->
         emit_stream_event on_stream_event (Native_tool_progress
           {item_id; progress=Runtime_native_tools.Output_observed {byte_count=String.length delta}})
     | Some _ | None -> ());
    continue ()
  | Notification {method_="item/mcpToolCall/progress" as method_; params} ->
    let* fields = assoc_at method_ params in
    let* notification_thread = required_string method_ "threadId" fields in
    let* notification_turn = required_string method_ "turnId" fields in
    let* message = required_string_any method_ "message" fields in
    let* () = if notification_thread <> thread_id || notification_turn <> turn_id
      then protocol_error method_ "MCP progress identity does not match the active turn" else Ok () in
    (match notification_item_id params with
     | Some item_id when Hashtbl.find_opt streamed_texts.native_items item_id = Some Mcp_tool_call ->
         emit_stream_event on_stream_event (Native_tool_progress
           {item_id; progress=Runtime_native_tools.Message_reported {message}})
     | Some _ | None -> ());
    continue ()
  | Notification {method_="item/fileChange/outputDelta" as method_; params} ->
    let* (_ : string) = item_delta_notification ~method_ ~thread_id ~turn_id params in
    continue ()
  | Notification { method_ = "item/started"; params } ->
    let stage = "item/started" in
    let* item = active_turn_item ~stage ~thread_id ~turn_id params in
    let* tool_item = tool_item_of_item ~stage item in
    let* kind = item_kind_of_item ~stage item in
    let* message = agent_message_phase_of_item ~stage item in
    (match message with
     | Some (Some item_id, Some phase) ->
       Hashtbl.replace streamed_texts.declared_phases item_id phase
     | Some (Some _, None) | Some (None, (Some _ | None)) | None -> ());
    (match tool_item with
     | None -> ()
     | Some { call_id; observation } ->
       if not (Hashtbl.mem streamed_texts.native_items call_id) then
         Hashtbl.add streamed_texts.native_items call_id kind;
       Option.iter
         (fun observation ->
            tool_effect_attempted := true;
            emit_stream_event on_stream_event (Native_tool_started observation))
         observation);
    await_turn_terminal
      io ~terminal_tools_closed ~tools ~tool_call_count ~tool_effect_attempted ~model_context_window ~thread_id ~turn_id ~model ~seen_final ~seen_fallback
      ~seen_usage ~streamed_texts ~on_stream_event
  | Notification { method_ = "item/completed"; params } ->
    let stage = "item/completed" in
    let* item = active_turn_item ~stage ~thread_id ~turn_id params in
    let* kind = item_kind_of_item ~stage item in
    let* () = match kind with
     | Compaction_item -> emit_stream_event on_stream_event Compaction_observed; Ok ()
     | Reasoning_item -> complete_reasoning_item ~stage ~on_stream_event streamed_texts item
     | Image_generation_item ->
       let has_explicit_id =
         match item with
         | `Assoc fields ->
           (match List.assoc_opt "id" fields with
            | Some (`String s) when String.trim s <> "" -> true
            | _ -> false)
         | _ -> false
       in
       let fallback_idx = streamed_texts.next_synth_media_idx in
       (match decode_image_generation_item ~fallback_idx item with
        | Some media ->
          if not has_explicit_id
          then streamed_texts.next_synth_media_idx <- fallback_idx + 1;
          record_media_output ~on_stream_event streamed_texts media
        | None -> ());
       Ok ()
     | Command_execution | File_change | Mcp_tool_call | Sleep | Model_item
     | Dynamic_tool_item | Unclassified_item _ -> Ok () in
    let* tool_item = tool_item_of_item ~stage item in
    let* completion = native_completion_of_item ~stage ~kind item in
    (match tool_item with
     | None -> ()
     | Some { call_id; observation } ->
       Hashtbl.remove streamed_texts.native_items call_id;
       Option.iter
         (fun observation ->
            tool_effect_attempted := true;
            emit_stream_event on_stream_event (Native_tool_finished {observation; completion}))
         observation);
    (* Blank messages still close their stream identity, even though they
       cannot become the turn's final/fallback answer. *)
    let* message = agent_message_content_of_item ~stage item in
    let* () = match message with
      | None -> Ok ()
      | Some { message_id = item_id; message_text = text; declared_phase = _ } ->
          let key = match item_id with Some _ -> item_id | None -> streamed_texts.current_item in
          let prefix, source = match Hashtbl.find_opt streamed_texts.buffers key with
            | Some buffer -> Buffer.contents buffer, Item_content
            | None ->
                (* A wire delta may omit itemId; the completed item supplies
                   it. Consume that unnamed prefix once at this boundary. *)
                (match Hashtbl.find_opt streamed_texts.buffers None with
                 | Some buffer ->
                     Hashtbl.remove streamed_texts.buffers None;
                     Buffer.contents buffer, Adopted_anonymous_content
                 | None -> "", Item_content) in
          if String.starts_with ~prefix text then begin
            let delta = String.sub text (String.length prefix)
                (String.length text - String.length prefix) in
            let already_completed = match key with
              | Some id -> Hashtbl.mem streamed_texts.completed_texts id
              | None -> false in
            let* () = if already_completed && delta <> "" then
              protocol_error stage "completed text changed after its content boundary"
              else Ok () in
            if delta <> "" then emit_stream_event on_stream_event (Text_delta {item_id; delta});
            if not already_completed then begin
              Option.iter (fun id -> Hashtbl.replace streamed_texts.completed_texts id ()) key;
              emit_stream_event on_stream_event (Text_completed {item_id=key; source})
            end;
            if streamed_texts.current_item = key then streamed_texts.current_item <- None;
            (match key with
             | None -> Hashtbl.remove streamed_texts.buffers None
             | Some _ ->
                 let buffer = Buffer.create (String.length text) in
                 Buffer.add_string buffer text;
                 Hashtbl.replace streamed_texts.buffers key buffer);
            Ok ()
          end else protocol_error stage "completed agent message conflicts with streamed text"
    in
    (* A completed blank message is valid transport evidence, not visible
       progress. Keep it separate from deltas and final-answer selection so
       ordinary Keeper acceptance rejects the turn without discarding its
       resumable provider session. *)
    if Option.is_some message then begin
      streamed_texts.assistant_message_completed <- true;
      streamed_texts.unfinished_messages <- []
    end;
    let message = match message with
      | Some { message_text; _ } when String.trim message_text = "" -> None
      | _ -> message in
    let seen_final, seen_fallback =
      match message with
      | Some { declared_phase; message_text; message_id = _ } ->
        (match reply_candidacy declared_phase with
         | Final_reply -> Some message_text, seen_fallback
         | Fallback_reply -> seen_final, Some message_text
         | Not_a_reply -> seen_final, seen_fallback)
      | None -> seen_final, seen_fallback
    in
    await_turn_terminal
      io ~terminal_tools_closed
      ~tools
      ~tool_call_count ~tool_effect_attempted ~model_context_window
      ~thread_id
      ~turn_id
      ~model
      ~seen_final
      ~seen_fallback
      ~seen_usage
      ~streamed_texts ~on_stream_event
  | Notification { method_ = "error"; params } ->
    (* willRetry:true is a progress signal — the app-server itself is retrying
       upstream, so the turn is alive. Counting these and failing the turn at a
       cap, under one upstream degradation window, drove three keepers into
       Recovery_required twice in two hours. Codex owns its reconnects;
       willRetry:false carries the provider's terminal error. *)
    let stage = "error notification" in
    let* fields = assoc_at stage params in
    let* will_retry = required_bool stage "willRetry" fields in
    if will_retry
    then
      await_turn_terminal
        io ~terminal_tools_closed
        ~tools
        ~tool_call_count ~tool_effect_attempted ~model_context_window
        ~thread_id
        ~turn_id
        ~model
        ~seen_final
        ~seen_fallback
        ~seen_usage
        ~streamed_texts ~on_stream_event
    else
      let* error_json = required_member stage "error" fields in
      let* error_fields = assoc_at stage error_json in
      let* message = required_string stage "message" error_fields in
      Error
        (turn_error_of_fields
           ~tool_effect_attempted:!tool_effect_attempted
           ~response_emitted:(response_emitted_of ~seen_final streamed_texts)
           ~message
           error_fields)
  | Notification { method_ = "turn/completed"; params } ->
    let* text =
      terminal_result
        ~thread_id
        ~turn_id
        ~seen_final
        ~seen_fallback
        ~streamed_texts
        ~on_stream_event
        ~tool_calls_observed:(!tool_call_count > 0)
        ~tool_effect_attempted:!tool_effect_attempted
        params
    in
    Ok (text, seen_usage)
  | Notification { method_ = "thread/tokenUsage/updated"; params } ->
    let* frame = token_usage_notification ~thread_id ~turn_id params in
    (* A frame is not one response. Codex core sends it after a response and
       again on a rate-limit update, a usage-limit refusal, a compaction or a
       retried request, carrying the unchanged [last] (rust-v0.156.1;
       measured 2026-09-25: 211 repeats in 11,815 Keeper frames). [total] is
       the thread's running count, so a repeat reports the same count and
       adds nothing to a spend resolved from it. That count is reported
       here, where it is read, so a turn that later fails still leaves what
       it spent. [seen_usage] folds the turn's frames: the newest [last]
       for the turn result's context occupancy, [total] for its spend. *)
    let frame =
      Option.map
        (fun (last, thread_total, window) ->
           Option.iter (fun window -> model_context_window := Some window) window;
           frame_usage_of_breakdowns ~last ~thread_total)
        frame
    in
    Option.iter
      (fun frame ->
         emit_stream_event on_stream_event (Usage_reported { thread_id; turn_id; model; frame }))
      frame;
    let seen_usage =
      match frame with
      | Some frame -> Some (fold_turn_usage seen_usage frame)
      | None -> seen_usage
    in
    await_turn_terminal
      io ~terminal_tools_closed
      ~tools
      ~tool_call_count ~tool_effect_attempted ~model_context_window
      ~thread_id
      ~turn_id
      ~model
      ~seen_final
      ~seen_fallback
      ~seen_usage
      ~streamed_texts ~on_stream_event
  (* Account-wide usage windows, for the operator projection only. An update
     this client cannot read is logged and does not fail the turn. *)
  | Notification { method_ = "account/rateLimits/updated"; params } ->
    (match Runtime_provider_usage_window.decode_codex_rate_limits_updated params with
     | Ok { Runtime_provider_usage_window.windows = []; _ } -> ()
     | Ok report -> emit_stream_event on_stream_event (Usage_windows_reported report)
     | Error error ->
       Log.Runtime_agent.warn
         "Codex app-server rate-limit update not read: %s"
         (Runtime_provider_usage_window.decode_error_to_string error));
    await_turn_terminal
      io ~terminal_tools_closed
      ~tools
      ~tool_call_count ~tool_effect_attempted ~model_context_window
      ~thread_id
      ~turn_id
      ~model
      ~seen_final
      ~seen_fallback
      ~seen_usage
      ~streamed_texts ~on_stream_event
  (* How one run of the hook before a tool call ended, for a caller that
     counts them. A frame this client cannot read is logged and does not fail
     the turn: a home that holds an operator's own hooks sends these on an
     ordinary turn too. *)
  | Notification { method_ = "hook/completed"; params } ->
    (match pre_tool_hook_run_of_notification ~thread_id params with
     | Ok (Some run_end) ->
       emit_stream_event on_stream_event (Pre_tool_hook_run_finished run_end)
     | Ok None -> ()
     | Error error ->
       Log.Runtime_agent.warn
         "Codex app-server hook run not read: %s"
         (error_to_string error));
    continue ()
  (* App-server progress and account notifications are observational. Protocol
     evolution must not turn them into a computation failure. *)
  | Notification _ ->
    await_turn_terminal
      io ~terminal_tools_closed
      ~tools
      ~tool_call_count ~tool_effect_attempted ~model_context_window
      ~thread_id
      ~turn_id
      ~model
      ~seen_final
      ~seen_fallback
      ~seen_usage
      ~streamed_texts ~on_stream_event
;;

(* The app-server README is explicit: the [image] input variant takes an inline
   data URL and rejects remote HTTP(S) URLs, so the payload is inlined here
   rather than handed over as a link the server would refuse. *)
let image_input_item (image : image_input) =
  `Assoc
    [ "type", `String "image"
    ; ( "url"
      , `String
          (Printf.sprintf "data:%s;base64,%s" image.media_type image.base64_data) )
    ]
;;

let optional_field name = function
  | None -> []
  | Some value -> [ name, `String value ]
;;

let history_item (message : history_message) =
  let role, content_type =
    match message.role with
    | User -> "user", "input_text"
    | Assistant -> "assistant", "output_text"
    | Developer -> "developer", "input_text"
  in
  `Assoc
    [ "type", `String "message"
    ; "role", `String role
    ; ( "content"
      , `List
          [ `Assoc
              [ "type", `String content_type
              ; "text", `String message.text
              ]
          ] )
    ]
;;

type model_refusal = Selection_unavailable | Turn_rerouted

(* Notifications can precede the response that assigns the turn ID.
   Track only IDs on this thread. A turn without an acknowledgement cannot
   disprove that an observed reroute was its own. Never forward the reason,
   the alternate model or the answer as a vote. *)
let await_selected_turn io ~thread_id ~turn_request_id ~on_model_refusal =
  let start io =
    let* turn = await_response io ~id:turn_request_id ~method_:"turn/start" in
    parse_turn_start turn
  in
  match on_model_refusal with
  | None ->
    let* turn_id = start io in
    Ok (turn_id, io)
  | Some notify ->
    let module Ids = Set.Make (String) in
    let pending = ref Ids.empty in
    let refused = ref false in
    let refuse () =
      if not !refused then (refused := true; notify Turn_rerouted)
    in
    let rerouted () =
      refuse ();
      protocol_error "model/rerouted" "the selected turn cannot supply this review"
    in
    let watch observe =
      let receive () =
        let* message = match io.receive () with
          | Error (Protocol_error { stage = "model/rerouted"; _ }) -> rerouted ()
          | (Ok _ | Error
             ( Invalid_config _ | Spawn_refused _ | Reasoning_effort_admission_failed _
             | Pre_tool_hook_not_in_force _ | Turn_input_write_failed _ | Protocol_error _
             | Rpc_error _ | Account_read_failed _ | Subscription_required _
             | Unsupported_server_request _ | Context_window_exceeded _ | Turn_failed _
             | Stopped_by_host _ | Turn_interrupted | Runtime_shutting_down
             | Process_exited _ | Timeout _ )) as result -> result
        in
        match message with
        | Notification {method_ = "model/rerouted" as stage; params} ->
          let target =
            let* fields = assoc_at stage params in
            let* thread = required_string stage "threadId" fields in
            if not (String.equal thread thread_id) then Ok None
            else Result.map Option.some (required_string stage "turnId" fields)
          in
          (match target with
           | Ok None -> Ok message
           | Ok (Some id) -> let* () = observe id in Ok message
           | Error _ -> rerouted ())
        | Response _ | Response_error _ | Server_request _ | Notification _ -> Ok message
      in
      {io with receive}
    in
    Fun.protect
      ~finally:(fun () -> if not (Ids.is_empty !pending) then refuse ())
      (fun () ->
        let remember id = pending := Ids.add id !pending; Ok () in
        let* turn_id = start (watch remember) in
        let matched = Ids.mem turn_id !pending in
        pending := Ids.empty;
        if matched then rerouted ()
        else
          let check id = if String.equal id turn_id then rerouted () else Ok () in
          Ok (turn_id, watch check))
;;

let run_protocol io (config : config) ~on_undelivered_tool_result ~on_tool_response_confirmed ~protocol_cwd ~dynamic_tools ~reasoning_effort
    ~thread ~history ~developer_context ~prompt ~images ~on_thread_ready ~on_turn_starting ~on_turn_dispatched ~on_prompt_sent
    ~on_terminal_http_failure
    ~on_turn_started ~on_stream_event ~on_reasoning_effort_resolved ~on_model_refusal =
  send_control_request io ~id:1 ~method_:"initialize"
    ~params:
      (`Assoc
         [ ( "clientInfo"
           , `Assoc
               [ "name", `String (Env_config_runtime.Official_clients.client_name ())
               ; "title", `String (Env_config_runtime.Official_clients.client_title ())
               ; "version", `String client_version
               ] )
         ; "capabilities", `Assoc [ "experimentalApi", `Bool true ]
         ]);
  let* initialize = await_response io ~id:1 ~method_:"initialize" in
  let* user_agent = parse_initialize initialize in
  send_notification io "initialized";
  send_control_request io ~id:2 ~method_:"account/read"
    ~params:(`Assoc [ "refreshToken", `Bool false ]);
  let* account =
    (* Exhaustive by name, not by a catch-all: a future error variant has
       to say here whether it already means this stage. *)
    Result.map_error
      (function
        | Rpc_error { code; message; data } ->
            Account_read_failed { code; message; data }
        | ( Invalid_config _ | Spawn_refused _
          | Reasoning_effort_admission_failed _ | Account_read_failed _
          | Pre_tool_hook_not_in_force _
          | Turn_input_write_failed _ | Protocol_error _
          | Subscription_required _ | Unsupported_server_request _
          | Context_window_exceeded _ | Turn_failed _
          | Stopped_by_host _ | Turn_interrupted | Runtime_shutting_down
          | Process_exited _ | Timeout _ ) as other -> other)
      (await_response io ~id:2 ~method_:"account/read")
  in
  let* subscription = parse_subscription account in
  let* permissions_profile =
    permissions_profile_of_posture ~full_shell_boundary:config.full_shell_boundary
      config.native
  in
  (* A client with a hook starts no thread until Codex itself lists the hook
     as the one in force. Codex skips a hook it does not trust without saying
     so, and then every tool would run unasked. *)
  let* first_free_request_id =
    match config.pre_tool_hook with
    | None -> Ok 4
    | Some trusted ->
      let* listing = request_hook_listing io ~id:4 ~cwd:protocol_cwd in
      (match pre_tool_hook_in_force trusted listing with
       | Ok () -> Ok 5
       | Error refusal -> Error (Pre_tool_hook_not_in_force refusal))
  in
  let requested = reasoning_effort in
  let admission ~model f =
    (try
       f ()
     with Idle_timeout seconds ->
       Error (Timeout (Runtime_timeout_payload.of_codex ~seconds ~turn_accepted:false)))
    |> Result.map_error (function
      | (Runtime_shutting_down | Turn_interrupted | Stopped_by_host _) as stop -> stop
      | (Invalid_config _ | Spawn_refused _ | Reasoning_effort_admission_failed _ | Pre_tool_hook_not_in_force _ | Turn_input_write_failed _ | Protocol_error _ | Rpc_error _ | Account_read_failed _ | Subscription_required _ | Unsupported_server_request _ | Context_window_exceeded _ | Turn_failed _ | Process_exited _ | Timeout _) as error -> Reasoning_effort_admission_failed {model;detail=error_to_string error}) in
  (* Guarded votes have a fixed API model. The advertised row's [id] can
     name a different [model], and without an effort request the thread
     reply is our first observation of what the client selected. *)
  let require_model stage observed =
    match on_model_refusal, config.model, observed with
    | None, _, _ -> Ok ()
    | Some _, Some expected, Some actual when String.equal expected actual -> Ok ()
    | Some notify, _, _ ->
      notify Selection_unavailable;
      protocol_error stage "the client did not select the required model"
  in
  (* New persistent threads are created only after explicit effort is admitted.
     Pin the advertised default when no model was configured, so thread/start
     and the admitted account metadata name the same model. Resume creates no
     new thread and still admits against the model returned by thread/resume. *)
  let* start_admission = match thread, requested with
    | (Ephemeral | Persistent Start), Some effort ->
        admission ~model:(Option.value ~default:"<account default>" config.model) (fun () ->
          let* rows, next_request_id =
            read_model_pages io ~request_id:first_free_request_id in
          let selected = List.filter (fun row -> match config.model with
            | Some model -> String.equal row.model model || String.equal row.id model
            | None -> row.is_default) rows in
          let* row = match selected with
            | [row] ->
              let* () = require_model "model/list" (Some row.model) in
              Ok row
            | [] ->
              let* () = require_model "model/list" None in
              protocol_error "model/list" "selected model has no unique advertised reasoning metadata"
            | _ :: _ -> protocol_error "model/list" "selected model has no unique advertised reasoning metadata" in
          let* effective = resolve_reasoning_effort row effort in
          Ok (Some (row.model, effective, next_request_id)))
    | (Ephemeral | Persistent Start), None | Persistent (Resume _), _ -> Ok None in
  let selected_model = match start_admission with
    | Some (model,_,_) -> Some model | None -> config.model in
  let thread_request, thread_fields, resumed =
    match thread with
    | Ephemeral | Persistent Start ->
      ( Start_thread
      , ([ "cwd", `String protocol_cwd
         ; "approvalPolicy", `String approval_policy
         ; "permissions", `String permissions_profile
         ; "ephemeral", `Bool (thread_is_ephemeral thread)
         ]
         @ optional_field "model" selected_model
         @ optional_field "developerInstructions" config.developer_instructions
         @
         match dynamic_tools with
         | [] -> []
         | tools -> [ "dynamicTools", `List (List.map dynamic_tool_spec tools) ])
      , false )
    | Persistent (Resume { thread_id }) ->
      ( Resume_thread
      (* [excludeTurns]: the reply is read for the thread id and the model only
         (parse_thread_response). Without it Codex returns every past turn in
         [thread.turns], and a long thread's reply outgrew the 8 MiB line limit
         (masc-pro-builder, 2026-09-20 13:11Z: Buffer_limit_exceeded on
         resume); the next turn started a fresh thread. The flag changes the
         reply, not the history the model sees. *)
      , [ "threadId", `String thread_id
        ; "cwd", `String protocol_cwd
        ; "approvalPolicy", `String approval_policy
        ; "permissions", `String permissions_profile
        ; "excludeTurns", `Bool true
        ]
        @ optional_field "model" selected_model
        @ optional_field "developerInstructions" config.developer_instructions
        @
        (match dynamic_tools with
         | [] -> []
         | tools -> [ "dynamicTools", `List (List.map dynamic_tool_spec tools) ])
      , true )
  in
  let thread_method = context_submission_method_label (context_request_method thread_request) in
  send_context_request io thread_request ~id:3 ~params:(`Assoc thread_fields);
  let* thread_reply = await_response io ~id:3 ~method_:thread_method in
  let* thread_id, model = parse_thread_response ~stage:thread_method thread_reply in
  let* () =
    match thread with
    | Ephemeral | Persistent Start -> Ok ()
    | Persistent (Resume { thread_id = expected }) when String.equal expected thread_id -> Ok ()
    | Persistent (Resume { thread_id = expected }) ->
      protocol_error
        thread_method
        (Printf.sprintf
           "resumed thread id mismatch: requested %S but server returned %S"
           expected
           thread_id)
  in
  (* Record the returned thread before checking server adherence to the
     admitted model or injecting history. Unexpected post-create failures
     must leave a thread identity for protocol recovery. *)
  let* () =
    invoke_state_callback ~stage:"thread ready callback" (fun () ->
      on_thread_ready ~thread_id)
  in
  let* () = require_model thread_method (Some model) in
  let* reasoning_effort, next_request_id = match start_admission with
    | Some (admitted_model,effective,next_request_id) when String.equal admitted_model model ->
        Ok (Some effective,next_request_id)
    | Some _ -> protocol_error thread_method "created thread model differs from admitted account model"
    | None ->
      admission ~model (fun () ->
        admit_reasoning_effort io ~model ~requested ~request_id:first_free_request_id) in
  let* () = invoke_state_callback ~stage:"reasoning effort callback" (fun () ->
    on_reasoning_effort_resolved ~model ~requested ~effective:reasoning_effort;
    Ok ()) in
  let messages_to_inject =
    (match thread with Ephemeral | Persistent Start -> history | Persistent (Resume _) -> [])
    @ List.map (fun text -> { role = Developer; text }) developer_context
  in
  let turn_request_id =
    match messages_to_inject with
    | [] -> Ok next_request_id
    | messages ->
      send_context_request io Inject_items ~id:next_request_id
        ~params:
          (`Assoc
             [ "threadId", `String thread_id
             ; "items", `List (List.map history_item messages)
             ]);
      let* _ = await_response io ~id:next_request_id ~method_:"thread/inject_items" in
      Ok (next_request_id + 1)
  in
  let* turn_request_id = turn_request_id in
  let* () =
    invoke_state_callback ~stage:"turn starting callback" (fun () ->
      on_turn_starting ~thread_id)
  in
  let* () =
    try
      send_context_request io Start_turn ~id:turn_request_id
        ~params:
          (`Assoc
             ([ "threadId", `String thread_id
              ; ( "input"
                , `List
                    (List.map image_input_item images
                     @ [ `Assoc [ "type", `String "text"; "text", `String prompt ] ]) )
              ]
              @ optional_field
                  "effort"
                  (Option.map Llm_provider.Reasoning_effort.to_string reasoning_effort)
              @ (match config.output_schema with
                 | None -> []
                 (* v2 TurnStartParams.outputSchema: "Optional JSON Schema used to
                    constrain the final assistant message for this turn." There is
                    no second field to read -- the schema
                    binds the message itself, so the existing text path already
                    carries the constrained answer. *)
                 | Some schema -> [ "outputSchema", schema ])));
      Ok ()
    with
    | exn when Keeper_operator_interrupt.is_operator_interrupt exn -> raise exn
    | Eio.Cancel.Cancelled _ as exn -> raise exn
    | Eio.Time.Timeout as exn -> raise exn
    | exn ->
      Llm_provider.Reserved_exn.reraise_if_reserved exn;
      Error (Turn_input_write_failed (Printexc.to_string exn))
  in
  on_turn_dispatched ();
  let* () = invoke_state_callback ~stage:"prompt sent callback" (fun () ->
    on_prompt_sent (); Ok ()) in
  (* The complete request is now outside this process, so admission ends
     here. No read after it waits under a window, the [turn/start] reply
     included. *)
  io.set_receive_phase Turn_dispatched;
  let* turn_id, io = await_selected_turn io ~thread_id ~turn_request_id ~on_model_refusal in
  let* () =
    invoke_state_callback ~stage:"turn started callback" (fun () ->
      on_turn_started ~thread_id ~turn_id)
  in
  emit_stream_event on_stream_event (Turn_started { turn_id; model });
  let tool_call_count = ref 0 in
  let tool_effect_attempted = ref false in
  let model_context_window = ref None in
  let terminal_tools_closed = ref false in
  let streamed_texts =
    { buffers = Hashtbl.create 8
    ; reasoning_buffers = Hashtbl.create 8
    ; completed_texts = Hashtbl.create 8
    ; completed_reasoning = Hashtbl.create 8
    ; completed_reasoning_items = Hashtbl.create 8
    ; native_items = Hashtbl.create 8
    ; declared_phases = Hashtbl.create 8
    ; current_item = None
    ; unfinished_messages = []
    ; assistant_message_completed = false
    ; seen_media_item_ids = Hashtbl.create 4
    ; next_synth_media_idx = 0
    ; media_outputs_rev = []
    }
  in
  let* text, turn_usage =
    with_turn_dispatch io ~terminal_tools_closed
      ~tools:dynamic_tools ~tool_call_count ~tool_effect_attempted ~on_stream_event
      ~on_undelivered_tool_result ~on_tool_response_confirmed ~on_terminal_http_failure
      ~thread_id ~turn_id (fun io ->
    await_turn_terminal
      io ~terminal_tools_closed
      ~tools:dynamic_tools
      ~tool_call_count ~tool_effect_attempted ~model_context_window
      ~thread_id
      ~turn_id
      ~model
      ~seen_final:None
      ~seen_fallback:None
      ~seen_usage:None
      ~streamed_texts
      ~on_stream_event)
  in
  let media_outputs = List.rev streamed_texts.media_outputs_rev in
  emit_stream_event on_stream_event (Turn_finished { text });
  Ok
    { thread_id
    ; turn_id
    ; model
    ; text
    ; media_outputs
    ; dynamic_tool_calls = !tool_call_count
    ; subscription
    ; user_agent
    ; resumed
    ; usage = turn_usage
    ; model_context_window = !model_context_window
    }
;;

(* The environment of the app-server comes from the authorized account alone.
   A private verification home keeps that account's environment with the
   private home as its CODEX_HOME. *)
let client_environment ?isolated_home account =
  let selected = Runtime_account_access.account account in
  match isolated_home with
  | None -> Ok (Runtime_official_account.environment selected)
  | Some home ->
    Runtime_official_account.private_codex_environment ~home selected
    |> Result.map_error (fun detail -> Invalid_config detail)
;;

let login_environment ~account_home =
  Runtime_official_account.capture ~client:Codex ~declaration:(Some account_home)
  |> Result.map Runtime_official_account.environment
  |> Result.map_error (fun detail -> Invalid_config detail)
;;

let drain_stderr flow tail =
  let chunk = Cstruct.create stderr_chunk_bytes in
  try
    while true do
      let count = Eio.Flow.single_read flow chunk in
      let text = Cstruct.to_string (Cstruct.sub chunk 0 count) in
      Stderr.append tail text
    done
  with
  | End_of_file -> ()
  | exn when Keeper_operator_interrupt.is_operator_interrupt exn -> raise exn
  | Eio.Cancel.Cancelled _ as exn -> raise exn
  | exn ->
    Log.Runtime_agent.debug
      "Codex app-server stderr drain failed: %s"
      (Printexc.to_string exn)
;;

(* The host is asked to stop and given the shared grace to exit before it is
   killed. A cancelled owner only asks: the switch's release hook kills and
   reaps the host, and [Eio.Process.await] cannot finish once the switch that
   owns the host is cancelled. *)
let terminate_spawned_process ~sw ~clock proc stdin_w =
  let owning_switch_cancelled = Eio.Fiber.is_cancelled () in
  Eio.Cancel.protect (fun () ->
    (try Process_eio.close_stdin stdin_w with
     | exn -> (* cancel-guard-ok: the whole process-termination body runs under Eio.Cancel.protect, so the ambient cancellation cannot fire inside it even where Eio.Process.await suspends. *)
       Log.Runtime_agent.debug
         "Codex app-server stdin close failed: %s"
         (Printexc.to_string exn));
    if owning_switch_cancelled
    then (
      try Eio.Process.signal proc Sys.sigterm with
      | exn -> (* cancel-guard-ok: the whole process-termination body runs under Eio.Cancel.protect, so the ambient cancellation cannot fire inside it even where Eio.Process.await suspends. *)
        Log.Runtime_agent.debug
          "Codex app-server termination signal failed: %s"
          (Printexc.to_string exn))
    else
      Eio_process_capture.reap_proc_with_clock
        ~sw
        (clock :> float Eio.Time.clock_ty Eio.Resource.t)
        proc)
;;

(* A Codex sub-agent is a separate thread. Its item frames reach this
   connection under another threadId, and [active_turn_item] ends the turn on
   the first one. In the 12 rollouts of 2026-09-30 that hold a sub-agent spawn
   matched to a failed turn, the turn ended that way within 20 seconds. MASC
   records none of the child's frames, tool calls or token use, so no client
   this module spawns may create one, whatever the posture.
   Codex picks the version in this order: [features.multi_agent_v2] (V2), then
   [agents] enabled=false (disabled), then the model catalog's own
   multi_agent_version, then [features.multi_agent]. gpt-6.1-sol declares v2 in
   the catalog, so [features.multi_agent=false] alone leaves its sub-agent tools
   on: `codex debug prompt-input` (0.159.1) renders the same prompt with and
   without it, and no sub-agent text once [agents.enabled=false] is set.
   Upstream: codex-rs/core/src/config/mod.rs (multi_agent_version_for_model),
   codex-rs/core/src/tools/spec_plan.rs (collab_tools_enabled). *)
let sub_agent_overrides =
  [ "-c"; "agents.enabled=false"; "-c"; "features.multi_agent_v2=false" ]
;;

(* Codex finds a project root by walking up from the cwd to the first
   [project_root_markers] entry (default [.git]) and reads every AGENTS.md and
   repo [.agents/skills] between that root and the cwd. An empty list keeps
   the walk at the cwd. A Keeper's cwd lies under the base path, and the base
   path can be a checkout whose root holds the operator's own AGENTS.md and
   skills. Codex reads this setting from non-project layers only, so the
   session flag holds.
   Upstream: codex-rs/core/src/agents_md.rs (agents_md_paths),
   codex-rs/config/src/project_root_markers.rs,
   codex-rs/ext/skills/src/host_roots.rs (repo_agents_skill_roots). *)
let project_root_overrides = [ "-c"; "project_root_markers=[]" ]
;;

(* With the [apps] feature on, Codex adds a hosted MCP server named
   [codex_apps]. On a ChatGPT login it carries every app connected to that
   account (GitHub, Slack, ...), and their calls run on the account's own
   connections. They reach neither MASC's tool gates nor the Keeper's GitHub
   login ([keeper_github_identity]). [apps] is a stable feature that defaults
   to on: codex-cli 0.172.0 `features list` prints `apps stable true` on an
   empty CODEX_HOME, and `false` once this override is given. Keeper account
   homes do not set it, so on 2026-11-25 a Keeper read GitHub through
   [codex_apps] 135 times (#55228). Every client this module spawns
   gets the override, so the readiness home leaves [apps] out of its own
   feature list and the flag appears once.
   Upstream (rust-v0.172.0): codex-rs/ext/mcp/src/lib.rs
   (HostedPluginRuntimeExtension removes [codex_apps] when Feature::Apps is
   off), codex-rs/features/src/lib.rs (Feature::Apps default_enabled true;
   apps_enabled_for_auth), codex-rs/codex-mcp/src/mcp/mod.rs
   (CODEX_APPS_MCP_SERVER_NAME). *)
let account_apps_overrides = [ "-c"; "features.apps=false" ]
;;

(* The hook and the record of its hash are session flags, not lines in a
   home's config.toml: nothing is written to the home, and the hook's key
   does not depend on where the home is. On codex-cli 0.177.4,
   [onFailure = "block"] makes a hook that exits with status 1, is missing
   or runs past [timeout] refuse the call; without it a hook that exits with
   status 1 lets the tool run. The time limit key is [timeout], in seconds,
   and [timeoutSec] is ignored. *)
(* A client with a hook turns the hooks feature on itself and does not leave
   it to the other configuration layers. On codex-cli 0.179.0, with the
   feature off [hooks/list] lists no hook and no hook is asked, and this flag
   outranks a home whose config.toml turns the feature off. *)
let hooks_feature_override = "features.hooks=true"

let toml_basic_string value = "\"" ^ Toml_line_editor.escape_string value ^ "\""

let hook_definition_override hook =
  Printf.sprintf
    "hooks.PreToolUse=[{hooks=[{type=\"command\",command=%s,onFailure=\"block\",timeout=%d}]}]"
    (toml_basic_string hook.hook_command)
    hook.hook_timeout_s
;;

let hook_trust_override trusted =
  Printf.sprintf
    "hooks.state={%s={trusted_hash=%s}}"
    (toml_basic_string trusted.hook_key)
    (toml_basic_string trusted.trusted_hash)
;;

(* A dotted path, not a table: the overrides of the home already give
   [mcp_servers] as one inline table that turns its servers off, and a second
   table would replace that one. The CLI splits the path on dots, and the name
   is this client's own and holds none. *)
let probe_mcp_server_override probe =
  Printf.sprintf
    "mcp_servers.%s={command=%s,args=[%s]}"
    probe_mcp_server_name
    (toml_basic_string probe.probe_command)
    (String.concat "," (List.map toml_basic_string probe.probe_args))
;;

(* The vendor's install layouts that {!executable_folder} reads. *)
let standalone_release_manifest = "codex-package.json"
let npm_scope = "@openai"
let npm_package = "codex"
let npm_bin_folder = "bin"
let npm_script = "codex.js"

let executable_folder real_path =
  let up = Filename.dirname in
  let named name path = String.equal (Filename.basename path) name in
  let bin = up real_path in
  let package = up bin in
  let scope = up package in
  if Sys.file_exists (Filename.concat package standalone_release_manifest)
  then package
  else if named npm_script real_path && named npm_bin_folder bin && named npm_package package
          && named npm_scope scope
  then scope
  else bin
;;

(* Which kind of entry of the full profile holds a path. *)
type boundary_entry =
  | Refused_entry
  | Reopened_entry

(* Resolved filesystem lists for the [masc-keeper-full] profile, computed once
   before spawning so validation and argv generation share a single source of
   truth. *)
type resolved_full_boundary =
  { denied : string list
  ; reopened : string list
  }

(* Codex runtime state entries under a Codex home. When a refused Codex home
   is carved into sibling deny entries to keep an install subfolder runnable,
   these names are added as well so state created after startup stays masked. *)
let codex_runtime_state_entries =
  [ "auth.json"
  ; "config.toml"
  ; "sessions"
  ; "archived_sessions"
  ; "history.jsonl"
  ; "log"
  ; "memories"
  ; "sqlite"
  ; "shell_snapshots"
  ]
;;

let same_path a b =
  Runtime_antigravity_policy.path_is_within ~root:a b
  && Runtime_antigravity_policy.path_is_within ~root:b a
;;

let strictly_within ~root path =
  Runtime_antigravity_policy.path_is_within ~root path && not (same_path root path)
;;

let path_segments path =
  String.split_on_char '/' path |> List.filter (fun seg -> not (String.equal seg ""))
;;

let rec drop_segment_prefix prefix full =
  match prefix, full with
  | [], rest -> Some rest
  | p :: ps, f :: fs when String.equal p f -> drop_segment_prefix ps fs
  | _ :: _, _ -> None
;;

let spine_siblings_of_refused ~cli_path ~exec_folder ~reopened ~codex_homes root =
  let cannot_inspect ~what path detail =
    Error
      (Invalid_config
         (Printf.sprintf
            "cannot inspect refused %s %s while carving Codex executable %s: %s"
            what
            path
            cli_path
            detail))
  in
  let sibling_is_denied path =
    (not (Runtime_antigravity_policy.path_is_within ~root:exec_folder path))
    && (not (Runtime_antigravity_policy.path_is_within ~root:path exec_folder))
    && not (List.exists (same_path path) reopened)
  in
  let state_entries =
    if List.exists (same_path root) codex_homes
    then
      List.filter_map
        (fun name ->
          let path = Filename.concat root name in
          if sibling_is_denied path then Some path else None)
        codex_runtime_state_entries
    else []
  in
  let rec walk dir remaining acc =
    match remaining with
    | [] -> Ok acc
    | spine_name :: rest ->
      (match Sys.readdir dir with
       | exception Sys_error detail -> cannot_inspect ~what:"folder" dir detail
       | exception Unix.Unix_error (err, _, _) ->
         cannot_inspect ~what:"folder" dir (Unix.error_message err)
       | entries ->
         let step =
           Array.fold_left
             (fun acc_res name ->
               let* acc = acc_res in
               if String.equal name spine_name
               then Ok acc
               else (
                 let child = Filename.concat dir name in
                 if List.exists (same_path child) reopened
                 then Ok acc
                 else (
                   match Unix.lstat child with
                   | exception Unix.Unix_error ((Unix.ENOENT | Unix.ENOTDIR), _, _) ->
                     Ok acc
                   | exception Unix.Unix_error (err, _, _) ->
                     cannot_inspect ~what:"entry" child (Unix.error_message err)
                   | { Unix.st_kind = Unix.S_LNK; _ } ->
                     (match Unix.realpath child with
                      | exception Unix.Unix_error ((Unix.ENOENT | Unix.ENOTDIR), _, _) ->
                        Ok acc
                      | exception Unix.Unix_error (err, _, _) ->
                        cannot_inspect ~what:"entry" child (Unix.error_message err)
                      | resolved ->
                        if Runtime_antigravity_policy.path_is_within ~root resolved
                           && sibling_is_denied resolved
                        then Ok (resolved :: acc)
                        else Ok acc)
                   | { Unix.st_kind =
                         ( Unix.S_REG | Unix.S_DIR | Unix.S_CHR | Unix.S_BLK
                         | Unix.S_FIFO | Unix.S_SOCK )
                     ; _
                     } ->
                     Ok (child :: acc))))
             (Ok acc)
             entries
         in
         let* acc = step in
         walk (Filename.concat dir spine_name) rest acc)
  in
  match drop_segment_prefix (path_segments root) (path_segments exec_folder) with
  | None | Some [] ->
    cannot_inspect ~what:"folder" root "refused folder does not strictly contain executable folder"
  | Some (_ :: _ as suffix) -> walk root suffix state_entries
;;

(* Resolve [full_shell_boundary] for [cli_path] before spawning (applied
   consistently on Linux and macOS).

   Under [extends = ":workspace"], codex-cli 0.179.0's Linux bubblewrap sandbox
   ignores ["read"] entries under ["deny"] parents and masks any ["deny"]
   directory without a ["write"] descendant. When the nearest boundary entry
   holding [exec_folder] is a refused folder [R]:
   - if [exec_folder] equals [R], fail closed with [Invalid_config] instead of
     reopening [R] and exposing siblings such as [auth.json] or [config.toml];
   - if [exec_folder] lies strictly inside [R], replace every blocking refused
     ancestor (outside any nearer reopened ancestor) with deny entries for its
     siblings along the directory spine down to [exec_folder], plus Codex
     runtime state entries when that ancestor is a Codex home. [exec_folder]
     stays read-only under [:workspace] and is never marked ["write"]. *)
let resolve_full_boundary ~cli_path ~exec_folder ~codex_homes { refused; reopened } =
  let reopened = List.sort_uniq String.compare reopened in
  let refused =
    List.sort_uniq String.compare refused
    |> List.filter (fun path -> not (List.exists (same_path path) reopened))
  in
  let nearest_entry entries =
    List.fold_left
      (fun nearest (path, kind) ->
        if Runtime_antigravity_policy.path_is_within ~root:path exec_folder
        then
          match nearest with
          | Some (held, _)
            when Runtime_antigravity_policy.path_is_within ~root:path held ->
            nearest
          | Some _ | None -> Some (path, kind)
        else nearest)
      None
      entries
  in
  let nearest =
    nearest_entry
      (List.map (fun path -> path, Refused_entry) refused
       @ List.map (fun path -> path, Reopened_entry) reopened)
  in
  match nearest with
  | None | Some (_, Reopened_entry) -> Ok { denied = refused; reopened }
  | Some (r, Refused_entry) when same_path r exec_folder ->
    Error
      (Invalid_config
         (Printf.sprintf
            "Codex executable %s lies directly in refused folder %s; install it in a \
             dedicated subfolder"
            cli_path
            r))
  | Some (_, Refused_entry) ->
    let deepest_reopened =
      nearest_entry (List.map (fun path -> path, Reopened_entry) reopened)
      |> Option.map fst
    in
    let should_carve path =
      Runtime_antigravity_policy.path_is_within ~root:path exec_folder
      &&
      match deepest_reopened with
      | None -> true
      | Some w -> strictly_within ~root:w path
    in
    let to_carve, kept_refused = List.partition should_carve refused in
    let* carved =
      List.fold_left
        (fun acc_res root ->
          let* acc = acc_res in
          let* siblings =
            spine_siblings_of_refused ~cli_path ~exec_folder ~reopened ~codex_homes root
          in
          Ok (siblings @ acc))
        (Ok [])
        to_carve
    in
    Ok { denied = List.sort_uniq String.compare (kept_refused @ carved); reopened }
;;

(* MASC's two permissions profiles (RFC-a-keeper-built-in-tool-reads-only-its-own-folder
   §3.2). The read profile reads the turn's workspace roots and the minimal
   system set and nothing else. The full profile is the vendor's [:workspace]
   with the resolved denied paths masked and the workspace roots and reopened
   folders writable again; the more specific entry wins. A config that
   defines profiles must name a default, or the app-server does not start.
   Each [-c] key is a dotted path whose names hold no dot; a path with dots
   is a quoted key inside the inline table. A key given twice is not TOML and
   the app-server does not start, so each path is given once, and a path both
   refused and reopened is reopened. *)
let permission_profile_overrides full_boundary =
  let entry access path = toml_basic_string path ^ "=" ^ toml_basic_string access in
  [ "-c"
  ; Printf.sprintf "permissions.%s.filesystem={%s}" read_profile_id
      (String.concat "," [ entry "read" ":minimal"; entry "read" ":workspace_roots" ])
  ; "-c"
  ; "default_permissions=" ^ toml_basic_string read_profile_id
  ]
  @
  match full_boundary with
  | None -> []
  | Some { denied; reopened } ->
    [ "-c"
    ; Printf.sprintf "permissions.%s.extends=%s" full_profile_id (toml_basic_string ":workspace")
    ; "-c"
    ; Printf.sprintf "permissions.%s.filesystem={%s}" full_profile_id
        (String.concat ","
           (List.map (entry "deny") denied
            @ [ entry "write" ":workspace_roots" ]
            @ List.map (entry "write") reopened))
    ]
;;

(* The hook a client is started with: none, one whose key and hash are still
   to be read from [hooks/list], or the one a turn runs under. *)
type started_hook =
  | No_hook
  | Hook_to_read of pre_tool_hook
  | Hook_in_force of trusted_pre_tool_hook

let started_hook_of_config (config : config) =
  match config.pre_tool_hook with
  | None -> No_hook
  | Some trusted -> Hook_in_force trusted
;;

(* A read posture keeps Codex's permissions read-only, but shell execution
   would still run in the host cwd rather than the Keeper's Docker sandbox.
   Supported app-server CLI overrides outrank inherited config. ShellTool=false
   suppresses both shell and unified exec registration; disable both explicitly.
   Native_full retains its explicitly selected vendor execution surface.
   Native_none is started only in a home that turns both off itself
   ([with_spawned_client] checks the home), so it adds nothing here.
   Upstream: codex-rs/core/src/tools/spec_plan.rs (register_shell_tools). *)
(* The overrides that come from the client's home. A private home repeats what
   it turns off. A client on the account home turns off each MCP server the
   account's config.toml declares: those servers run outside the OS sandbox,
   so through them a turn could read what its permissions profile refuses
   (RFC-a-keeper-built-in-tool-reads-only-its-own-folder §3.2). On codex-cli
   0.179.0 both a top-level and a code-mode model are offered such a server's
   tools, and the override takes them away. *)
let home_overrides ~account (config : config) =
  match config.isolated_home with
  | Some home -> Ok (Runtime_verification_codex_home.cli_overrides ~home)
  | None ->
    Runtime_verification_codex_home.configured_server_names
      ~home:(Runtime_official_account.home (Runtime_account_access.account account))
    |> Result.map (function
      | [] -> []
      | names -> [ Runtime_verification_codex_home.mcp_servers_off names ])
    |> Result.map_error (fun detail ->
      Invalid_config ("the account's Codex configuration cannot be read: " ^ detail))
;;

let client_argv ~started_hook ~probe_mcp_server ~cli_path ~home_overrides ~full_boundary (config : config) =
  [ cli_path; "app-server"; "--stdio" ]
  @ (match config.context_window with
     | None -> []
     | Some tokens -> [ "-c"; Printf.sprintf "model_context_window=%d" tokens ])
  @ List.concat_map (fun override -> [ "-c"; override ]) home_overrides
  @ (match config.native with
     | Runtime_native_tools.Native_read ->
       [ "-c"; "features.shell_tool=false"; "-c"; "features.unified_exec=false" ]
     | Runtime_native_tools.Native_full | Runtime_native_tools.Native_none -> [])
  @ (match started_hook with
     | No_hook -> []
     | Hook_to_read hook -> [ "-c"; hooks_feature_override; "-c"; hook_definition_override hook ]
     | Hook_in_force trusted ->
       [ "-c"; hooks_feature_override
       ; "-c"; hook_definition_override trusted.hook
       ; "-c"; hook_trust_override trusted ])
  (* After the overrides of the home, whose [mcp_servers] table this adds to. *)
  @ (match probe_mcp_server with
     | None -> []
     | Some probe -> [ "-c"; probe_mcp_server_override probe ])
  @ permission_profile_overrides full_boundary
  @ project_root_overrides
  @ sub_agent_overrides
  (* This closes a path to the GitHub and other app
     connections of the ChatGPT account the client signed in with. It applies
     to every posture and every home, isolated or not
     (#55228). *)
  @ account_apps_overrides
;;

let with_spawned_client ?(on_context_submission = fun _ -> ()) ?started_hook ?probe_mcp_server ~mgr ~clock ~cwd ~account config run =
  let started_hook = Option.value started_hook ~default:(started_hook_of_config config) in
  let* () =
    (* The home decides which features are off, hooks among them. A hook
       given to a home that turns hooks off would never be asked. Without a
       hook, [Native_none] is what the home itself turns off. *)
    match started_hook, config.native, config.isolated_home with
    | No_hook, (Runtime_native_tools.Native_read | Runtime_native_tools.Native_full), (Some _ | None)
      -> Ok ()
    | No_hook, Runtime_native_tools.Native_none, Some home
      when Runtime_verification_codex_home.prepared_as
             Runtime_verification_codex_home.Verification
             ~home -> Ok ()
    | No_hook, Runtime_native_tools.Native_none, (Some _ | None) ->
      Error (Invalid_config "Codex keeps native none only in a private home that turns its tools off")
    | (Hook_to_read _ | Hook_in_force _)
      , ( Runtime_native_tools.Native_none | Runtime_native_tools.Native_read
        | Runtime_native_tools.Native_full )
      , Some home
      when Runtime_verification_codex_home.prepared_as
             Runtime_verification_codex_home.Asks_first
             ~home -> Ok ()
    | (Hook_to_read _ | Hook_in_force _)
      , ( Runtime_native_tools.Native_none | Runtime_native_tools.Native_read
        | Runtime_native_tools.Native_full )
      , (Some _ | None) ->
      Error (Invalid_config "a pre-tool hook needs a private home prepared to ask first")
  in
  (* Under a MASC permissions profile Codex's file-system sandbox helper runs
     the client again by the path it was started with. Started through a link
     (an installer's [~/.local/bin/codex]), the session does not start: "fs
     sandbox helper failed". Started by its real path, or by a script that
     runs the real path, it does (codex-cli 0.179.0,
     RFC-a-keeper-built-in-tool-reads-only-its-own-folder §1.2). A command
     that resolves to no file is refused as a missing executable, as the
     spawn would. *)
  let* cli_path =
    match Runtime_official_cli_install.spawn_path Runtime_official_cli_install.Codex ~command:config.cli_path with
    | Error (Runtime_official_cli_install.Working_directory_unavailable error) ->
      Error (Spawn_refused (Process_eio.Spawn_failed { executable = config.cli_path; error }))
    | Ok path when Filename.is_relative path ->
      (* [spawn_path] anchors every path it finds and returns a bare name it
         did not find unchanged. *)
      Error (Spawn_refused (Process_eio.Executable_not_found config.cli_path))
    | Ok path ->
      (match Unix.realpath path with
       | real_path -> Ok real_path
       | exception Unix.Unix_error (Unix.ENOENT, _, _) ->
         Error (Spawn_refused (Process_eio.Executable_not_found config.cli_path))
       | exception Unix.Unix_error (error, _, _) ->
         Error (Spawn_refused (Process_eio.Spawn_failed { executable = config.cli_path; error })))
  in
  let* full_boundary =
    match config.full_shell_boundary with
    | None -> Ok None
    | Some boundary ->
      let codex_homes =
        Runtime_official_account.home (Runtime_account_access.account account)
        :: Option.to_list config.isolated_home
        |> List.map Fs_compat.realpath_lenient
      in
      let* resolved =
        Eio_guard.run_in_systhread ~label:"codex-full-boundary" (fun () ->
          let exec_folder = executable_folder cli_path in
          resolve_full_boundary ~cli_path ~exec_folder ~codex_homes boundary)
      in
      Ok (Some resolved)
  in
  let* home_overrides = home_overrides ~account config in
  let* environment = client_environment ?isolated_home:config.isolated_home account in
  let environment =
    Runtime_child_environment.set
      (config.git_author_environment
       @ Option.fold ~none:[] ~some:(fun home -> [ "HOME", home ]) config.user_home)
      environment
  in
  Eio.Switch.run (fun sw ->
    let stderr_tail = Stderr.create ~limit:stderr_tail_bytes in
    match
      Process_eio.spawn_streaming_child ~sw mgr ~cwd ~env:environment
        (client_argv ~started_hook ~probe_mcp_server ~cli_path ~home_overrides ~full_boundary config)
    with
    | Error refusal -> Error (Spawn_refused refusal)
    | Ok { Process_eio.process = proc; to_stdin = stdin_w; from_stdout = stdout_r; from_stderr = stderr_r } ->
    (* Diagnostics only, so a daemon: the switch cancels it once the body
       returns. A grandchild the CLI leaves behind (an MCP server orphaned
       when the CLI is reaped) inherits this pipe's write end, so EOF may
       never come, and a joined fiber would hold the switch open after the
       turn was served. *)
    Eio.Fiber.fork_daemon ~sw (fun () ->
      drain_stderr stderr_r stderr_tail;
      `Stop_daemon);
    let reader = Eio.Buf_read.of_flow ~max_size:max_wire_line_bytes stdout_r in
    let receive_phase = ref Awaiting_admission in
    let send ?on_response_sent frame json =
      with_idle_timeout clock
        config.admission_timeout_s
        (fun () ->
          (* Encoding and its worker queue wait share the write's admission
             bound. Await the immutable payload before the
             owner writes, preserving protocol order and callback ownership. *)
          let payload =
            Domain_pool_ref.submit_cpu_or_inline ~name:__FUNCTION__ (fun () ->
              let payload = Yojson.Safe.to_string json in
              (* The child decodes stdin as UTF-8 and exits on an invalid sequence,
                 which loses every in-flight turn and leaves the producer unnamed.
                 Refuse the write instead: the child survives and the field is named. *)
              if not (String_util.is_valid_utf8 payload)
              then
                failwith
                  (Printf.sprintf
                     "codex app-server stdin: refusing invalid UTF-8 payload (field %s)"
                     (match invalid_utf8_field json with
                      | Some field -> field
                      | None -> "<unknown>"));
              payload)
          in
          Process_eio.write_line stdin_w payload);
      Runtime_official_client_tool.notify_response_sent on_response_sent;
      (* Outside the write deadline: a completed frame must not become an
         input-write failure because the callback is slow. *)
      match frame with
      | Control -> ()
      | Context method_ -> on_context_submission method_
    in
    let receive () =
      try
        with_optional_idle_timeout clock
          (window_for_phase config !receive_phase)
          (fun () -> Eio.Buf_read.line reader)
        |> parse_wire_line
      with
      | End_of_file ->
        if is_shutting_down ()
        then Error Runtime_shutting_down
        else
          let detail = String.trim (Stderr.contents stderr_tail) in
          (* Same rule as the timeout above: the transport cannot know
             whether turn/start was accepted, so it reports the conservative
             answer and the entry point rewraps it with what it observed. *)
          Error
            (Process_exited
               { detail = (if detail = "" then "stdout closed" else detail)
               ; turn_accepted = false
               })
      | Idle_timeout seconds ->
        (* Only a read before the complete [turn/start] write waits under a
           window ([window_for_phase]). *)
        Error (Timeout (Runtime_timeout_payload.of_codex ~seconds ~turn_accepted:false))
      | Eio.Cancel.Cancelled _ as exn -> raise exn
      | Eio.Time.Timeout as exn -> raise exn
      | exn when Keeper_operator_interrupt.is_operator_interrupt exn -> raise exn
      | exn -> protocol_error "stdout read" (Printexc.to_string exn)
    in
    (* Terminate inside the body: the child can be waiting for more stdin on
       typed early returns, and only here does it get SIGTERM and a bounded
       reap before the switch's release hook kills whatever is left.
       [Eio.Cancel.protect] inside the finalizer preserves cleanup across
       fiber cancellation. *)
    Fun.protect
      ~finally:(fun () -> terminate_spawned_process ~sw ~clock proc stdin_w)
      (fun () ->
         run
           { send
           ; receive
           ; set_receive_phase = (fun phase -> receive_phase := phase)
           }))
;;

let run_spawned ~on_protocol_result ~mgr ~clock ~cwd ~account ~protocol_cwd config ~on_undelivered_tool_result ~on_tool_response_confirmed ~dynamic_tools ~on_context_submission
    ~reasoning_effort ~thread ~history ~developer_context ~prompt ~images ~on_thread_ready
    ~on_turn_starting ~on_turn_dispatched ~on_prompt_sent ~on_terminal_http_failure
    ~on_turn_started ~on_stream_event
    ~on_reasoning_effort_resolved ~on_model_refusal ~probe_mcp_server =
  with_spawned_client ~on_context_submission ?probe_mcp_server
    ~mgr
    ~clock
    ~cwd
    ~account
    config
    (fun io ->
    let with_admission_timeout callback =
      with_idle_timeout clock config.admission_timeout_s callback
    in
    run_protocol
      io
      config
      ~on_undelivered_tool_result
      ~on_tool_response_confirmed
      ~protocol_cwd
      ~dynamic_tools
      ~reasoning_effort
      ~on_reasoning_effort_resolved
      ~on_model_refusal
      ~thread
      ~history
      ~developer_context
      ~prompt
      ~images
      ~on_thread_ready:(fun ~thread_id ->
        with_admission_timeout (fun () -> on_thread_ready ~thread_id))
      ~on_turn_starting:(fun ~thread_id ->
        with_admission_timeout (fun () -> on_turn_starting ~thread_id))
      ~on_turn_dispatched
      ~on_prompt_sent
      ~on_terminal_http_failure
      ~on_turn_started:(fun ~thread_id ~turn_id ->
        with_admission_timeout (fun () -> on_turn_started ~thread_id ~turn_id))
      ~on_stream_event
    |> fun result ->
      on_protocol_result result;
      result)
;;

let native_cwd cwd =
  try
    let cwd = Eio.Path.native_exn cwd in
    if String.trim cwd = "" || Filename.is_relative cwd
    then Error (Invalid_config "cwd must be an absolute native path")
    else Ok cwd
  with
  | exn when Keeper_operator_interrupt.is_operator_interrupt exn -> raise exn
  | Eio.Cancel.Cancelled _ as exn -> raise exn
  | exn ->
    Error
      (Invalid_config
         ("cwd must be a native filesystem path: " ^ Printexc.to_string exn))
;;

(* A hook belongs to the posture that asks for no built-in tool, in a home of
   its own: an account's own home carries that account's plugins, servers and
   hooks. *)
let validate_asks_first (config : config) hook =
  if String.trim hook.hook_command = ""
  then Error (Invalid_config "pre-tool hook command must not be empty")
  else if hook.hook_timeout_s <= 0
  then Error (Invalid_config "pre-tool hook timeout must be positive")
  else (
    match config.isolated_home, config.native with
    | ( None
      , ( Runtime_native_tools.Native_none | Runtime_native_tools.Native_read
        | Runtime_native_tools.Native_full ) ) ->
      Error (Invalid_config "a pre-tool hook needs a private home")
    | Some _, Runtime_native_tools.Native_none -> Ok ()
    | Some _, (Runtime_native_tools.Native_read | Runtime_native_tools.Native_full) ->
      Error (Invalid_config "a pre-tool hook belongs to the native none posture"))
;;

let validate_process_config config =
  if String.trim config.cli_path = ""
  then Error (Invalid_config "cli_path must not be empty")
  else if Option.fold ~none:false ~some:(fun tokens -> tokens <= 0) config.context_window
  then Error (Invalid_config "context_window must be positive")
  else
  let* () = match config.isolated_home with
    | None -> Ok ()
    | Some home -> Runtime_account_home.of_string home
      |> Result.map (fun _ -> ()) |> Result.map_error (fun detail -> Invalid_config detail) in
  let* () =
    match config.pre_tool_hook with
    | None -> Ok ()
    | Some trusted -> validate_asks_first config trusted.hook
  in
  (* After the hook: a hook on a posture with built-in tools is refused for
     the hook, whatever else that posture lacks. *)
  let* () =
    match config.native, config.full_shell_boundary with
    | Runtime_native_tools.Native_full, None -> Error (Invalid_config full_shell_boundary_missing)
    | Runtime_native_tools.Native_full, Some (_ : full_shell_boundary)
    | (Runtime_native_tools.Native_read | Runtime_native_tools.Native_none), (Some _ | None) ->
      Ok ()
  in
  if
    not (Float.is_finite config.admission_timeout_s)
    || config.admission_timeout_s <= 0.0
  then Error (Invalid_config "admission_timeout_s must be positive and finite")
  else Ok ()
;;

let validate_config config ~cwd ~thread ~prompt =
  let* () = validate_process_config config in
  if String.trim prompt = ""
  then Error (Invalid_config "prompt must not be empty")
  else
    let* cwd = native_cwd cwd in
    match thread, config.pre_tool_hook with
    | Persistent (Resume { thread_id }), (Some _ | None)
      when String.equal (String.trim thread_id) "" ->
      Error (Invalid_config "resume thread_id must not be empty")
    (* What a client that asks first reads and answers is not left in its
       home for a later thread to resume. *)
    | Persistent (Start | Resume _), Some _ ->
      Error (Invalid_config "a client that asks first runs on an ephemeral thread")
    | Ephemeral, (Some _ | None) | Persistent (Start | Resume _), None -> Ok cwd
;;

let validate_dynamic_tools tools =
  let rec loop seen = function
    | [] -> Ok ()
    | (tool : dynamic_tool) :: rest ->
      let name = String.trim tool.name in
      if name = ""
      then Error (Invalid_config "dynamic tool name must not be empty")
      else if List.mem name seen
      then Error (Invalid_config (Printf.sprintf "duplicate dynamic tool name %S" name))
      else loop (name :: seen) rest
  in
  loop [] tools
;;

let validate_turn_input ~dynamic_tools ~thread ~cwd config ~prompt ~images =
  match Runtime_official_client_tool.validate_image_inputs images with
  | Error detail -> Error (Invalid_config detail)
  | Ok () ->
  match validate_config config ~cwd ~thread ~prompt with
  | Error _ as error -> error
  | Ok protocol_cwd ->
    (match validate_dynamic_tools dynamic_tools with
     | Error _ as error -> error
     | Ok () -> Ok protocol_cwd)
;;

let validate_turn ?(dynamic_tools = []) ~thread ~cwd config ~prompt ~images =
  validate_turn_input ~dynamic_tools ~thread ~cwd config ~prompt ~images
  |> Result.map (fun _ -> ())
;;

let subscription_probe_label = "subscription probe"

let probe_metadata ?started_hook ~label ~mgr ~clock ~cwd ~account config protocol =
  let result =
    let* () = validate_process_config config in
    let* _ = native_cwd cwd in
    try
      with_spawned_client
        ?started_hook
        ~mgr
        ~clock
        ~cwd
        ~account
        config
        protocol
    with
    | exn when Keeper_operator_interrupt.is_operator_interrupt exn -> raise exn
    | Eio.Cancel.Cancelled _ as exn -> raise exn
    | Idle_timeout seconds ->
      (* The probe never starts a turn. *)
      Error (Timeout (Runtime_timeout_payload.of_codex ~seconds ~turn_accepted:false))
    | Eio.Time.Timeout as exn -> raise exn
    (* A refusal before the child exists returns [Spawn_refused] from
       [with_spawned_client]; what reaches here came from a running client. *)
    | exn -> Error (Protocol_error { stage = "runtime boundary"; detail = Printexc.to_string exn })
  in
  (match result with
   | Ok _ -> Log.Runtime_agent.info "Codex app-server %s completed" label
   | Error error ->
     Log.Runtime_agent.warn
       "Codex app-server %s failed (kind=%s)"
       label
       (error_kind error));
  result
;;

let delete_threads ~mgr ~clock ~cwd ~account config thread_ids =
  probe_metadata ~label:"thread delete" ~mgr ~clock ~cwd ~account config
    (thread_delete_protocol thread_ids)
;;

let probe_subscription ~mgr ~clock ~cwd ~account config =
  probe_metadata ~label:subscription_probe_label ~mgr ~clock ~cwd ~account config probe_protocol
;;

let read_rate_limits ~mgr ~clock ~cwd ~account config =
  probe_metadata ~label:subscription_probe_label ~mgr ~clock ~cwd ~account config rate_limits_read_protocol
;;

let read_pre_tool_hook ~mgr ~clock ~cwd ~account config hook =
  let config = { config with pre_tool_hook = None } in
  let* () = validate_asks_first config hook in
  let* protocol_cwd = native_cwd cwd in
  probe_metadata
    ~started_hook:(Hook_to_read hook)
    ~label:"pre-tool hook read"
    ~mgr
    ~clock
    ~cwd
    ~account
    config
    (read_hook_protocol ~cwd:protocol_cwd hook)
;;

let run_turn ?(on_protocol_result = ignore) ?(dynamic_tools = []) ?(on_undelivered_tool_result = fun _ -> Error "No durable owner is configured for the undelivered tool result") ?(on_tool_response_confirmed = fun ~call_id:_ -> ()) ?reasoning_effort ~thread ~mgr ~clock ~cwd
    ?(history = [])
    ?(developer_context = [])
    ?(on_context_submission = fun _ -> ())
    ?(on_prompt_sent = fun () -> ())
    ?(on_terminal_http_failure = fun ~status:_ ~received_at:_ -> ())
    ?(on_reasoning_effort_resolved = fun ~model:_ ~requested:_ ~effective:_ -> ())
    ?on_model_refusal
    ?(on_thread_ready = fun ~thread_id:_ -> Ok ())
    ?(on_turn_starting = fun ~thread_id:_ -> Ok ())
    ?(on_turn_started = fun ~thread_id:_ ~turn_id:_ -> Ok ()) ?on_stream_event
    ?probe_mcp_server
    ~account config ~prompt ~images =
  (* A complete [turn/start] write already makes a later timeout ambiguous:
     the upstream may accept and execute it without returning an acknowledgement.
     The legacy [turn_accepted] flag is this conservative dispatch fence, not
     proof of server acceptance. Set it before any post-write observer; the
     separate [on_turn_started] callback witnesses the server's acceptance. *)
  let turn_accepted = ref false in
  let on_context_submission method_ =
    (match method_ with Turn_start -> turn_accepted := true
     | Thread_start | Thread_resume | Thread_inject_items | Dynamic_tool_response -> ());
    on_context_submission method_ in
  let on_turn_started ~thread_id ~turn_id =
    turn_accepted := true;
    on_turn_started ~thread_id ~turn_id
  in
  (* Raw protocol errors cannot know whether the last complete write
     was turn/start. Both observers must apply the same replay fence. *)
  let with_dispatch = function
    | Error (Timeout { seconds; turn_accepted = maybe_ambiguous; _ }) ->
      (* Codex producers always set [Some]; [None] is unreachable and
         maps to [false] to keep the match total. *)
      Error
        (Timeout
           (Runtime_timeout_payload.of_codex
              ~seconds
              ~turn_accepted:(Option.value ~default:false maybe_ambiguous || !turn_accepted)))
    (* A client that dies during initialize, account/read or thread/start
       submitted no turn, so the next candidate may still be tried. Only
       the entry point knows which of the two happened. *)
    | Error (Process_exited { detail; turn_accepted = dispatch_ambiguous }) ->
      Error
        (Process_exited
           { detail
           ; turn_accepted = dispatch_ambiguous || !turn_accepted
           })
    | (Error (Turn_interrupted | (Runtime_shutting_down | (Invalid_config _ | (Spawn_refused _ | (Reasoning_effort_admission_failed _ | (Pre_tool_hook_not_in_force _ | (Account_read_failed _ | (Turn_input_write_failed _ | (Protocol_error _ | (Rpc_error _ | (Subscription_required _ | (Unsupported_server_request _ | (Context_window_exceeded _ | (Turn_failed _ | Stopped_by_host _)))))))))))))) | Ok _) as other -> other
  in
  let on_protocol_result result = on_protocol_result (with_dispatch result) in
  let result =
    (* Without a hook in force nothing is asked before a tool of the attached
       server runs. *)
    match probe_mcp_server, config.pre_tool_hook with
    | Some _, None ->
      Error (Invalid_config "a probe MCP server is attached only under a pre-tool hook")
    | (Some _ | None), Some _ | None, None ->
    (* The native tools of a turn reach what the user of
       the server process can read, and a multi-account process allows none
       (plan D3c). Judged before anything starts. *)
    match Runtime_account_access.authorize_native_for_account account config.native with
    | Error refusal ->
      Error (Invalid_config (Runtime_account_access.native_refusal_to_string refusal))
    | Ok () ->
    match validate_turn_input ~dynamic_tools ~thread ~cwd config ~prompt ~images with
    | Error _ as error -> error
    | Ok protocol_cwd ->
      (* Eight keepers starting a turn in the same second produced eight
         identical lines with nothing to tell them apart (2026-08-22
         01:36:25Z, seven within one second). The thread is the only identity
         this entry point holds before [on_thread_ready] fires. *)
      Log.Runtime_agent.info
        "Codex app-server subscription turn starting thread=%s model=%s"
        (match thread with
         | Ephemeral -> "ephemeral"
         | Persistent Start -> "new"
         | Persistent (Resume { thread_id }) -> thread_id)
        (match config.model with
         | Some model -> model
         | None -> "-");
      with_dispatch
         (try
            run_spawned
              ~on_protocol_result
              ~mgr
              ~clock
              ~cwd
              ~account
              ~protocol_cwd
              config
              ~on_undelivered_tool_result
              ~on_tool_response_confirmed
              ~dynamic_tools
              ~on_context_submission
              ~reasoning_effort
              ~on_reasoning_effort_resolved
              ~on_model_refusal
              ~thread
              ~history
              ~developer_context
              ~prompt
              ~images
              ~on_thread_ready
              ~on_turn_starting
              ~on_turn_dispatched:(fun () -> turn_accepted := true)
              ~on_prompt_sent
              ~on_terminal_http_failure
              ~on_turn_started
              ~on_stream_event
              ~probe_mcp_server
          with
          | exn when Keeper_operator_interrupt.is_operator_interrupt exn -> raise exn
          | Eio.Cancel.Cancelled _ as exn -> raise exn
          | Idle_timeout seconds ->
            Error
              (Timeout
                 (Runtime_timeout_payload.of_codex ~seconds ~turn_accepted:!turn_accepted))
          | Eio.Time.Timeout as exn -> raise exn
          | exn ->
            Llm_provider.Reserved_exn.reraise_if_reserved exn;
            (* Not a spawn refusal: [with_spawned_client] returns those as
               [Spawn_refused]. This exception came from a running client,
               possibly after turn/start was accepted (#28072). *)
            Error (Protocol_error { stage = "runtime boundary"; detail = Printexc.to_string exn }))
  in
  (match result with
   | Ok turn ->
     Log.Runtime_agent.info
       "Codex app-server subscription turn completed (thread_id=%s turn_id=%s model=%s)"
       turn.thread_id
       turn.turn_id
       turn.model
   | Error (Stopped_by_host stop as stopped)
     when not (Runtime_official_client_tool.host_stop_failed stop) ->
     (* The Keeper settles this stop as a completed or yielded turn
        ({!Keeper_official_client_host}). Logged as a failure it made 123
        WARN lines on 2026-09-29 for turns that ended as designed. *)
     Log.Runtime_agent.info
       "Codex app-server turn stopped by host: %s"
       (error_to_string stopped)
   | Error
       (( Invalid_config _ | Spawn_refused _ | Reasoning_effort_admission_failed _
        | Pre_tool_hook_not_in_force _
        | Account_read_failed _
        | Turn_input_write_failed _ | Protocol_error _ | Rpc_error _
        | Subscription_required _ | Unsupported_server_request _
        | Context_window_exceeded _ | Turn_failed _ | Stopped_by_host _
        | Turn_interrupted | Runtime_shutting_down | Process_exited _ | Timeout _ ) as error) ->
     Log.Runtime_agent.warn
       "Codex app-server subscription turn failed (kind=%s): %s"
       (error_kind error)
       (error_to_string error));
  result
;;
