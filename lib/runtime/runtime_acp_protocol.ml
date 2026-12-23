(** Unified persistent ACP v1 (Agent Client Protocol) JSON-RPC 2.0 over stdio
    client for Antigravity, Kimi Code, Mistral Vibe, Muse Code and Grok Build. *)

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

let host_session_tool_name = function
  | Plan_list -> Runtime_grok_home.host_tool_name Runtime_grok_home.Todo_write
  | Mcp_tool_search -> Runtime_grok_home.host_tool_name Runtime_grok_home.Search_tool
;;

type tool_call_identity =
  | Mcp_tool of
      { server : mcp_server_qualifier
      ; tool_name : string
      }
  | Managed_mcp_schema_read of
      { mcp_server_name : string
      ; path : string
      }
  | Host_session_tool of host_session_tool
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

(* A host decodes a line as UTF-8 before it parses it, and OCaml strings carry
   no such promise. Muse Code 1.5.1 refuses the whole line for one broken byte
   anywhere in it (-32700), and Mistral Vibe 3.1.0 skips the line and answers
   nothing. Broken bytes are sent as U+FFFD ({!wire_line}). What masc measures,
   and what it looks for in a host's own record, is the text as sent. *)
let wire_text = Llm_provider.Utf8_sanitize.repair_invalid_utf8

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

;;

let first_non_empty_json_string keys json =
  List.find_map
    (fun key -> String_util.option_trim (json_string_opt key json))
    keys
;;
