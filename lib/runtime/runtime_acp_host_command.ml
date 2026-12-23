open Runtime_acp_driver
open Runtime_acp_profile

let takes_compaction_point driver =
  match (profile_of_driver driver).compaction_point with
  | Muse_compaction_settings -> true
  | No_compaction_point -> false
;;

(* [-c] values are JSON. *)
let compaction_point_args (profile : Runtime_acp_driver.driver_profile) agent_compaction =
  match profile.compaction_point, agent_compaction with
  | Muse_compaction_settings, Some { Runtime_acp_protocol.limit_tokens; threshold } ->
    [ "-c"
    ; Printf.sprintf "context_compaction.provider_context_limit_tokens=%d" limit_tokens
    ; "-c"
    ; "context_compaction.soft_threshold=" ^ Yojson.Safe.to_string (`Float threshold)
    ; "-c"
    ; "context_compaction.hard_threshold=1.0"
    ]
  | Muse_compaction_settings, None | No_compaction_point, (Some _ | None) -> []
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
      | Some (server : Runtime_acp_protocol.mcp_http_server) -> [ server.Runtime_acp_protocol.name ^ "_*" ]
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
  | Runtime_acp_driver.Mistral_vibe ->
    (match vibe_enabled_tools ?mcp_server posture with
     | Some tools ->
       [ ( vibe_enabled_tools_env
         , Yojson.Safe.to_string (`List (List.map (fun tool -> `String tool) tools)) )
       ]
     | None -> [])
  | Runtime_acp_driver.Antigravity | Runtime_acp_driver.Kimi_code | Runtime_acp_driver.Muse_code | Runtime_acp_driver.Grok_build -> []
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
      | Some { name; Runtime_acp_protocol.tool_names = _ :: _; _ } -> [ Printf.sprintf "mcp__%s__*" name ]
      | Some { Runtime_acp_protocol.tool_names = []; _ } | None -> []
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
      (config : Runtime_acp_protocol.config)
      ~temp_gemini_dir
  =
  let profile = profile_of_driver config.Runtime_acp_protocol.driver in
  let base_args = if config.Runtime_acp_protocol.args <> [] then config.Runtime_acp_protocol.args else profile.default_args in
  match config.Runtime_acp_protocol.driver with
  | Runtime_acp_driver.Antigravity ->
    let gemini_args =
      match temp_gemini_dir with
      | Some dir -> [ "--gemini-dir"; dir ]
      | None -> []
    in
    let allow_skip_perm =
      match native_posture with
      | Some (Runtime_native_tools.Native_none | Runtime_native_tools.Native_read) -> false
      | Some Runtime_native_tools.Native_full | None -> config.Runtime_acp_protocol.dangerously_skip_permissions
    in
    let skip_perm =
      if allow_skip_perm then [ "--dangerously-skip-permissions" ] else []
    in
    (config.Runtime_acp_protocol.cli_path :: base_args) @ gemini_args @ skip_perm
  | Runtime_acp_driver.Kimi_code ->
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
          config.Runtime_acp_protocol.skills_dirs
      else []
    in
    (config.Runtime_acp_protocol.cli_path :: pre_args) @ base_args
  | Runtime_acp_driver.Mistral_vibe | Runtime_acp_driver.Grok_build -> config.Runtime_acp_protocol.cli_path :: base_args
  | Runtime_acp_driver.Muse_code ->
    (config.Runtime_acp_protocol.cli_path :: base_args)
    @ muse_required_args
    @ muse_contributor_args config.Runtime_acp_protocol.contributor_mode
    @ muse_effort_args config.Runtime_acp_protocol.start_effort
    @ compaction_point_args profile config.Runtime_acp_protocol.agent_compaction
    @ muse_toolset_args ?mcp_server native_posture
;;
