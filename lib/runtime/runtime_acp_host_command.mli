(** The command line and the environment each host is started with. *)

val takes_compaction_point : Runtime_acp_protocol.driver -> bool
(** The driver's host takes a compaction point when it starts. *)

val official_client_environment : driver:Runtime_acp_protocol.driver -> extra_strip_env:string list -> string array
(** The environment a host of [driver] starts from: the server's environment
    without the names the driver and [extra_strip_env] strip, plus the
    driver's fixed settings, before the native posture and the git identity
    a turn adds. A run of the same CLI outside a turn, such as a usage read,
    starts with it, so it signs in and updates as the host does. *)

val build_environment : base_env:string array -> driver:Runtime_acp_driver.driver -> extra_strip_env:string list -> string array

val host_environment : base_env:string array -> driver:Runtime_acp_protocol.driver -> extra_strip_env:string list -> git_author_environment:(string * string) list -> ?mcp_server:Runtime_acp_protocol.mcp_http_server -> Runtime_native_tools.posture option -> string array

val grok_home_env : string

val grok_sessions_dir : string

val grok_home_environment : env:string array -> isolated_home:string -> ((string * string) list, string) result

val grok_agent_args : profile_path:String.t -> String.t list -> (String.t list, string) result

val build_argv : ?native_posture:Runtime_native_tools.posture -> ?mcp_server:Runtime_acp_protocol.mcp_http_server -> Runtime_acp_protocol.config -> temp_gemini_dir:string option -> string list
