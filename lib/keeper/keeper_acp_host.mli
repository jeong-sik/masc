(** The persistent ACP children of the Keepers: where each runs, the MCP bridge it is given, the turn that holds it, and its end. *)

val evict_keeper : keeper_name:string -> Runtime_acp_host_folders.close_outcome
(** Stop and remove the persistent ACP child owned by [keeper_name], then say
    how every ACP host started under [keeper_name] since the last call ended,
    whoever closed it: a turn error, a rollover, a pool slot taken by another
    host, a turn switch that ended, or this eviction.

    - [Child_not_reaped]: one of them has not ended, here a child that
      outlived the eviction's reap wait. It may still write in its folders.
      A folder another of them left is said by a later call. Nothing is
      logged here; the caller says what is left.
    - [Host_folders_left]: they all ended, and these folders made for them
      ({!Runtime_acp_client.start}) stayed; the first host that left any
      names them.
    - [Closed]: they all ended with their folders removed, or none was
      started. *)

val evict_keeper_for_workspace : base_path:string -> keeper_name:string -> unit
(** Stop and remove any persistent ACP child processes owned by [keeper_name]
    and clear any armed ACP rollover marker under [base_path] so no marker
    lingers after keeper teardown/purge. A host of the Keeper that has not
    ended is logged. *)

val evict_all : unit -> unit
(** Stop and remove every persistent ACP child process in the pool (used during
    server shutdown and root-switch teardown). Safe to call multiple times. *)

val process_config_sha256 : native_posture:Runtime_native_tools.posture -> skills_dirs:string list -> agent_compaction:Runtime_acp_protocol.agent_compaction option -> Runtime_execution.acp_client -> string

val tool_spec : Keeper_official_client_host.dynamic_tool -> Yojson.Safe.t

type active_turn_binding =
  { client : Runtime_acp_connection.t
  ; tools : Keeper_official_client_host.dynamic_tool list
  ; on_tool_started :
      call_id:string -> tool_name:string -> arguments:Yojson.Safe.t -> bool
  ; on_tool_finished : call_id:string -> unit
  }

type pool_entry =
  { client : Runtime_acp_connection.t
  ; bridge : Runtime_official_client_mcp_http.t
  ; mcp_server : Runtime_acp_protocol.mcp_http_server
  ; acp_cwd : string
  ; turn_slot : active_turn_binding option ref
  ; turn_slot_mutex : Stdlib.Mutex.t
  ; turn_mutex : Eio.Mutex.t
  ; in_flight : bool Atomic.t
  ; mutable last_used_at : float
  ; session : Keeper_acp_session.slot
  ; stop_owner : unit -> unit
  }

val observe_host : keeper_name:string -> Runtime_acp_host_folders.host_event -> unit

val with_slot_lock : Mutex.t -> (unit -> 'a) -> 'a

val evict_entry_if_same : Keeper_acp_pool.key -> pool_entry -> unit

val run_serialized_turn : mutex:Eio.Mutex.t -> on_holder_exception:(unit -> unit) -> (unit -> ('a, Agent_core.Error.t) result) -> ('a, Agent_core.Error.t) result

val start_mcp_bridge : driver:Runtime_acp_protocol.driver -> keeper_name:string -> sw:Eio.Switch.t -> env:< net : [ `Generic | `Unix ] Eio.Net.ty Eio.Net.t; secure_random : Eio.Flow.source_ty Eio.Flow.source; .. > -> pinned_tool_specs:Yojson.Safe.t list -> turn_slot:active_turn_binding option ref -> turn_slot_mutex:Mutex.t -> Runtime_official_client_mcp_http.t

val declared_skills_dirs : config_dir:string option -> base_path:string -> Runtime_execution.acp_client -> (String.t list, Agent_core.Error.t) result

val start_unless_stopped : stop:unit Eio.Promise.t -> (unit -> ('a, Runtime_acp_error.error) result) -> ('a, Runtime_acp_error.error) result

val folders_made_for_host : Keeper_acp_pool.host_cwd -> 'a -> 'a list

val acquire_persistent_entry : on_initialize_error:(Runtime_acp_error.error -> unit) -> root_sw:Eio.Switch.t -> env:< fs : Eio.Fs.dir_ty Eio.Path.t; net : [ `Generic | `Unix ] Eio.Net.ty Eio.Net.t; secure_random : Eio.Flow.source_ty Eio.Flow.source; .. > -> proc_mgr:[> [> `Generic ] Eio.Process.mgr_ty ] Eio.Resource.t -> clock:[> float Eio.Time.clock_ty ] Eio.Resource.t -> key:Keeper_acp_pool.key -> native_posture:Runtime_native_tools.posture -> skills_dirs:string list -> pinned_tool_specs:Yojson.Safe.t list -> agent_compaction:Runtime_acp_protocol.agent_compaction option -> git_author_environment:(string * string) list -> muse_home:string option -> keeps_session:bool -> config:Runtime_execution.acp_client -> (pool_entry, Runtime_acp_error.error) result

val native_cwd_of_posture : config_dir:string option -> temp_dir:string -> base_path:string -> keeper_name:string -> sandbox_profile:Keeper_types_profile_sandbox.sandbox_profile option -> driver:Runtime_acp_protocol.driver -> posture_source:Runtime_native_tools.posture_source -> Runtime_native_tools.posture -> (Keeper_acp_pool.host_cwd, Agent_core.Error.t) result

val muse_home_of_driver : base_path:string -> keeper_name:string -> Runtime_acp_protocol.driver -> (string option, Agent_core.Error.t) result
