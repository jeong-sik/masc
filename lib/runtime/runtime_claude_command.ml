open Result.Syntax

(* The flag takes a window of 100,000 tokens or more
   (code.claude.com/docs/en/model-config#set-the-auto-compact-window, read
   2026-11-21; `claude --help` of 2.1.330: "at least 100k tokens"). The docs
   do not say what the flag does with less. *)
let autocompact_window_floor_tokens = 100_000

type autocompact_window = int

let autocompact_window tokens =
  if tokens >= autocompact_window_floor_tokens
  then Ok tokens
  else
    Error
      (Printf.sprintf
         "a window of %d tokens is below the %d tokens Claude Code's --autocompact takes"
         tokens
         autocompact_window_floor_tokens)
;;

type system_prompt =
  | Replace_for_session of string
  | Append_for_turn of string

type config =
  { cli_path : string
  ; cwd : string
  ; model : string option
  ; system_prompt : system_prompt option
  ; admission_timeout_s : float
  ; native : Runtime_native_tools.posture
  ; output_schema : Yojson.Safe.t option
  ; autocompact_window : autocompact_window option
  ; git_author_environment : (string * string) list
  ; mcp_servers : Runtime_external_mcp_server.t list
  }

let default_config ~cwd =
  { cli_path = "claude"
  ; cwd
  ; model = None
  ; system_prompt = None
  ; native = Runtime_native_tools.claude_code_default
  ; admission_timeout_s = Env_config_runtime.Official_clients.admission_timeout_sec ()
  ; output_schema = None
  ; autocompact_window = None
  ; git_author_environment = []
  ; mcp_servers = []
  }
;;

type prompt_notations =
  | Mentions_and_commands
  | Commands_only
  | Plain_text

(* Deferred MCP loading is part of how masc drives this client, not an
   operator preference: every posture names [ToolSearch] in [--tools]
   ([Runtime_native_tools.claude_code_tools_arg]) so masc's tool schemas are
   sent by name. Left unset, the client turns tool search off whenever
   [ANTHROPIC_BASE_URL] names a non-first-party host, and every masc schema
   rides inline on every request of a routed turn. [true] keeps it on there
   too; on the first-party API it is the client's own default. A gateway that
   does not forward [tool_reference] blocks then fails the request rather than
   silently paying for the whole surface -- a runtime failure the lane can
   fail over from. Documented at https://code.claude.com/docs/en/mcp
   ("Configure tool search"). *)
let client_environment account =
  Runtime_official_account.environment (Runtime_account_access.account account)
;;

(* The client reads two notations of a prompt by itself before it makes the
   request, whatever [--tools] grants. An [@path] attaches the file, or the
   listing of a directory, as the user of the server process can read it.
   A leading [/name] runs a command or a skill of the client. Measured on
   2026-12-07 with Claude Code 2.1.337, in the argv [command] builds for
   [Native_none], against a local stand-in endpoint: an absolute path, a [../]
   path and a directory outside the working directory all reached the
   request, and 44 commands were open.

   A mention is a read that no MASC tool makes, so a [Native_none] turn
   ("reads go through MASC tools only") starts the client with mentions off,
   and the model gets the path and a note instead. An account a native read
   is refused to (a person's, or an operator's while persons left files under
   .masc/accounts) gets the commands off too. Measured the same day: with
   [CLAUDE_CODE_DISABLE_FILE_MENTIONS=1] none of the three paths reached the
   request, and with [--disable-slash-commands] the init frame listed no
   command and [/context] made no request. A client older than 2.1.299 does
   not read the mention switch and still attaches
   (https://code.claude.com/docs/en/common-workflows, "Reference files and
   directories"). *)
let prompt_notations account (native : Runtime_native_tools.posture) =
  match
    ( Runtime_account_access.authorize_native_for_account account Runtime_native_tools.Native_read
    , native )
  with
  | ( Error (_ : Runtime_account_access.native_refusal)
    , (Runtime_native_tools.Native_none | Native_read | Native_full) ) -> Plain_text
  | Ok (), Runtime_native_tools.Native_none -> Commands_only
  | Ok (), (Runtime_native_tools.Native_read | Native_full) -> Mentions_and_commands
;;

let file_mentions_switch = "CLAUDE_CODE_DISABLE_FILE_MENTIONS"

let prompt_notation_environment = function
  | Mentions_and_commands -> []
  | Commands_only | Plain_text -> [ file_mentions_switch, "1" ]
;;

let prompt_notation_args = function
  | Mentions_and_commands | Commands_only -> []
  | Plain_text -> [ "--disable-slash-commands" ]
;;

(* Claude Code waits for a still-pending MCP server before the first turn of a
   print-mode launch, up to [MCP_TIMEOUT] milliseconds, 30 s by default
   (https://code.claude.com/docs/en/cli-reference, [--mcp-config]). A server
   still pending then is marked failed and the turn runs without its tools:
   the transcript records [TOOLS_LIST_FAILED] and this host hears nothing
   (#59455). This process answers the masc server, and gives the client
   [admission_timeout_s] for each start-up step; the client gets that window
   for the masc server in place of its default. Measured on 2026-12-14
   against Claude Code 2.1.346 with a stand-in host that read nothing for
   35 s after the prompt: with the default the server failed, and with
   [MCP_TIMEOUT=60000] tools/list was answered at 35.9 s and the server
   connected. *)
let mcp_startup_timeout_variable = "MCP_TIMEOUT"

let mcp_startup_environment config =
  [ ( mcp_startup_timeout_variable
    , Printf.sprintf "%.0f" (config.admission_timeout_s *. 1000.0) )
  ]
;;

(* The whole MCP server set of a launch, passed with [--strict-mcp-config] on
   every launch. Without that flag the client also loads the MCP servers and
   claude.ai connectors registered on the account the Runtime spends (for a
   person's Keeper, the Keeper owner's own account): [dontAsk] may refuse
   their calls, but their tool names and server instructions still enter the
   model's context. [--tools] closes only the built-ins and
   [--setting-sources=] only the settings files, so a launch masc gives no
   tool passes the set too, empty. Measured 2026-12-14
   on Claude Code 2.1.346 signed in to claude.ai, sending only initialize and
   [mcp_status]: without the two flags (and with [--setting-sources=])
   [mcp_status] listed the account's claude.ai connectors, and with
   [{"mcpServers":{}}] and [--strict-mcp-config] it listed none. *)
let mcp_config ~declared tools =
  let masc =
    match tools with
    | [] -> []
    | _ :: _ ->
      [ ( Runtime_claude_turn.mcp_server_name
        , `Assoc [ "type", `String "sdk"; "name", `String Runtime_claude_turn.mcp_server_name ] )
      ]
  in
  let remote server =
    ( Runtime_external_mcp_server.name server
    , `Assoc
        [ "type", `String "http"
        ; "url", `String (Runtime_external_mcp_server.url server)
        ] )
  in
  Yojson.Safe.to_string
    (`Assoc [ "mcpServers", `Assoc (masc @ List.map remote declared) ])
;;

(* Every tool of one declared server. [dontAsk] refuses anything unlisted. *)
let declared_server_tools server =
  Printf.sprintf "mcp__%s__*" (Runtime_external_mcp_server.name server)
;;


(* Claude Code's CLI ladder is low/medium/high/xhigh/max. The canonical
   vocabulary also serves other runtimes, so its unsupported endpoints must
   be admitted here even when the selected model has no catalog row.
   https://code.claude.com/docs/en/cli-reference#cli-flags *)
let cli_admitted_reasoning_effort = function
  | Llm_provider.Reasoning_effort.Minimal -> Llm_provider.Reasoning_effort.Low
  | Llm_provider.Reasoning_effort.Ultra -> Llm_provider.Reasoning_effort.Max
  | (Llm_provider.Reasoning_effort.None_
    | Llm_provider.Reasoning_effort.Low
    | Llm_provider.Reasoning_effort.Medium
    | Llm_provider.Reasoning_effort.High
    | Llm_provider.Reasoning_effort.XHigh
    | Llm_provider.Reasoning_effort.Max) as effort -> effort
;;

let reasoning_args = function
  | None -> Ok []
  | Some Llm_provider.Reasoning_effort.None_ ->
    Ok [ "--thinking"; "disabled" ]
  | Some Llm_provider.Reasoning_effort.Minimal ->
    Error
      (Runtime_claude_error.Invalid_config
         "Claude Code does not admit reasoning effort minimal; use low, medium, high, xhigh, max, or none")
  | Some Llm_provider.Reasoning_effort.Ultra ->
    Error
      (Runtime_claude_error.Invalid_config
         "Claude Code does not admit reasoning effort ultra; use low, medium, high, xhigh, max, or none")
  | Some ((Llm_provider.Reasoning_effort.Low
          | Llm_provider.Reasoning_effort.Medium
          | Llm_provider.Reasoning_effort.High
          | Llm_provider.Reasoning_effort.XHigh
          | Llm_provider.Reasoning_effort.Max) as effort) ->
    Ok [ "--effort"; Llm_provider.Reasoning_effort.to_string effort ]
;;

let takes_effort effort = Result.is_ok (reasoning_args (Some effort))

let command ~system_prompt_file ~prompt_notations config ~dynamic_tools ~reasoning_effort ~session_mode ~session_id =
  let* reasoning_args = reasoning_args reasoning_effort in
  let* system_prompt_args, snapshot = match config.system_prompt, system_prompt_file with
    | None, None -> Ok ([], "on")
    | Some prompt, Some path when String.trim path <> "" ->
      (match prompt with
       (* The Keeper engine's resume omits context held in the session. *)
       | Replace_for_session _ -> Ok ([ "--system-prompt-file"; path ], "on")
       (* Even a conversation begun without instructions must read them on resume. *)
       | Append_for_turn _ -> Ok ([ "--append-system-prompt-file"; path ], "off"))
    | Some _, None -> Error (Runtime_claude_error.Invalid_config "configured system prompt requires a prepared system_prompt_file")
    | None, Some _ -> Error (Runtime_claude_error.Invalid_config "system_prompt_file requires a configured system prompt")
    | Some _, Some _ -> Error (Runtime_claude_error.Invalid_config "system_prompt_file must not be empty")
  in
  let args =
    [ config.cli_path; "--output-format"; "stream-json"; "--verbose"; "--include-partial-messages" ]
    (* System context is prepared before spawn; no prompt bytes enter argv. *)
    @ system_prompt_args
    @ [ "--system-prompt-snapshot"; snapshot ]
    @ [ "--tools"
      ; Runtime_native_tools.claude_code_tools_arg
          ~mcp_resources:(config.mcp_servers <> [])
          config.native
      ]
    @ ((* No built-in is pre-approved. A bare [Read] allow reads any path;
          without one, [dontAsk] lets a read tool read inside the cwd and
          refuses it outside. [Native_full] enables the whole built-in set via
          [--tools default], which cannot be enumerated here; execution is
          governed by [--permission-mode dontAsk] and admitted only for Yolo
          keepers. RFC-a-keeper-built-in-tool-reads-only-its-own-folder §1.1. *)
       let declared_allowed =
         match config.mcp_servers with
         | [] -> []
         | servers ->
           Runtime_native_tools.claude_code_resource_read_tool_name
           :: List.map declared_server_tools servers
       in
       match List.map Runtime_claude_turn.allowed_tool_name dynamic_tools @ declared_allowed with
       | [] -> []
       | allowed -> [ "--allowedTools"; String.concat "," allowed ])
    @ (match config.model with
       | None -> []
       | Some model -> [ "--model"; model ])
    (* On every launch, start and resume alike: the flag holds for one
       launch only, and a resumed session would otherwise compact near the
       model's full window instead of the runtime's declared one. *)
    @ (match config.autocompact_window with
       | None -> []
       | Some tokens -> [ "--autocompact"; string_of_int tokens ])
    @ [ "--permission-mode"; "dontAsk" ]
    @ (match session_mode with
       | Runtime_claude_turn.Start -> [ "--session-id=" ^ session_id ]
       (* Claude Code 2.1.346 [--help]: "Don't save sessions to disk; they
          can't be resumed (only works with --print)". This launch is print
          mode, as [--input-format stream-json] below needs. The session id
          still names the launch: the result frames carry it. *)
       | Runtime_claude_turn.Start_unsaved -> [ "--session-id=" ^ session_id; "--no-session-persistence" ]
       | Runtime_claude_turn.Resume { session_id } -> [ "--resume=" ^ session_id ])
    @ [ "--mcp-config"
      ; mcp_config ~declared:config.mcp_servers dynamic_tools
      ; "--strict-mcp-config"
      ]
    @ [ Runtime_native_tools.claude_setting_sources_arg ]
    @ Runtime_native_tools.claude_code_read_boundary_settings_args
    @ prompt_notation_args prompt_notations
    @ reasoning_args
    @ (match config.output_schema with
       | None -> []
       (* --json-schema is documented as print-mode only, and this invocation
          is print mode: --input-format stream-json only works with --print.
          Measured 2026-08-30 in exactly this argv shape -- a prompt asking for
          a key the schema forbids came back without it, and the result frame
          carried structured_output. *)
       | Some schema -> [ "--json-schema"; Yojson.Safe.to_string schema ])
    @ [ "--input-format"; "stream-json" ]
  in
  Ok args
;;

let validate_process_config config =
  if String.trim config.cli_path = ""
  then Error (Runtime_claude_error.Invalid_config "cli_path must not be empty")
  else if String.trim config.cwd = "" || Filename.is_relative config.cwd
  then Error (Runtime_claude_error.Invalid_config "cwd must be an absolute path")
  else if
    not (Float.is_finite config.admission_timeout_s)
    || config.admission_timeout_s <= 0.0
  then Error (Runtime_claude_error.Invalid_config "admission_timeout_s must be positive and finite")
  else Ok ()
;;

(* A person can install the client or move it while the server runs, so it is
   looked for at each start and not when the settings are read. A name that is
   found nowhere stays as it is, and the start refuses it. The search stats
   the name in each folder of PATH, on a worker. *)
let find_program ~command =
  Domain_pool_ref.submit_io_or_inline ~name:__FUNCTION__ (fun () ->
    Runtime_official_cli_install.spawn_path Runtime_official_cli_install.Claude ~command)
;;

let with_program ~clock config =
  match
    Runtime_claude_error.Shared_json.with_idle_timeout clock config.admission_timeout_s (fun () ->
      find_program ~command:config.cli_path)
  with
  | exception Runtime_claude_error.Shared_json.Idle_timeout seconds ->
    Error (Runtime_claude_error.Timeout (Runtime_timeout_payload.of_seconds seconds))
  | Ok cli_path -> Ok { config with cli_path }
  | Error (Runtime_official_cli_install.Working_directory_unavailable error) ->
    Error (Runtime_claude_error.Spawn_refused (Process_eio.Spawn_failed { executable = config.cli_path; error }))
;;
