(** The command line and the environment each host is started with. *)

val takes_compaction_point : Runtime_acp_driver.driver -> bool
(** The driver's host takes a compaction point when it starts. *)

val official_client_environment :
  driver:Runtime_acp_driver.driver -> extra_strip_env:string list -> string array
(** The environment a host of [driver] starts from: the server's environment
    projected onto {!Runtime_child_environment.base_allowlist} plus the
    driver's declared [allowed_inherited_env], without the names the driver
    and [extra_strip_env] strip, plus the driver's fixed settings, before the
    native posture and the git identity a turn adds. A run of the same CLI
    outside a turn, such as a usage read, starts with it, so it signs in and
    updates as the host does without inheriting server secrets. *)

val build_environment :
  base_env:string array -> driver:Runtime_acp_driver.driver -> extra_strip_env:string list ->
  string array
(** Project [base_env] through {!Runtime_child_environment.project_allowlist}
    using the profile of [driver] and [extra_strip_env]. *)

val host_environment :
  base_env:string array -> driver:Runtime_acp_driver.driver -> extra_strip_env:string list ->
  git_author_environment:(string * string) list ->
  ?mcp_server:Runtime_acp_protocol.mcp_http_server -> Runtime_native_tools.posture option ->
  string array
(** {!build_environment} plus the variables the host takes its native
    posture through: Vibe's [VIBE_ENABLED_TOOLS] tool allowlist for
    [Native_none] and [Native_read] (and for no posture), none for
    [Native_full] or for another driver. [git_author_environment] is set
    last, over any entry of the same name. {!Runtime_acp_client.start} spawns the host with it. *)

val grok_home_env : string

val grok_sessions_dir : string

val operator_grok_auth_path : env:string array -> (string, string) result
(** The operator's Grok sign-in file: [GROK_AUTH_PATH], else
    [$GROK_HOME/auth.json], else [$HOME/.grok/auth.json]. [Error] when none is
    set or the path is relative. *)

val grok_home_environment :
  env:string array -> isolated_home:string -> ((string * string) list, string) result
(** The [HOME], [GROK_HOME] and [GROK_AUTH_PATH] a Grok Build host is
    spawned with: [isolated_home], [isolated_home/.grok], and
    {!operator_grok_auth_path} of [env]. *)

val grok_agent_args : profile_path:string -> string list -> (string list, string) result
(** [args] with [--no-leader --agent-profile profile_path] right after the
    [agent] subcommand. [Error] when [args] has no [agent], or carries any word
    but [--no-auto-update], [agent] and [stdio]. *)

val build_argv :
  ?native_posture:Runtime_native_tools.posture ->
  ?mcp_server:Runtime_acp_protocol.mcp_http_server -> Runtime_acp_protocol.config ->
  gemini_dir:string option -> string list
