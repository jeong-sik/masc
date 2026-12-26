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

val process_config_sha256 : native_posture:Runtime_native_tools.posture -> skills_dirs:string list -> agent_compaction:Runtime_acp_protocol.agent_compaction option -> Runtime_execution.acp_client -> Agent_core_sha256.t

val tool_spec : Keeper_official_client_host.dynamic_tool -> Yojson.Safe.t

type active_turn_binding =
  { client : Runtime_acp_connection.t
  ; tools : Keeper_official_client_host.dynamic_tool list
  ; on_tool_started :
      call_id:string -> tool_name:string -> arguments:Yojson.Safe.t -> bool
  ; on_tool_finished : call_id:string -> unit
  }

type pool_entry =
  { key : Keeper_acp_pool.key
  ; client : Runtime_acp_connection.t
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

val run_serialized_turn : mutex:Eio.Mutex.t -> on_holder_exception:(exn -> unit) -> (unit -> ('a, Agent_core.Error.t) result) -> ('a, Agent_core.Error.t) result

val kill_abandoned_client : exn -> Runtime_acp_connection.t -> unit
(** SIGKILL to the host when the exception that ended its turn is server
    shutdown's. Any other turn leaves the host its TERM grace. *)

val answer_call
  :  active_turn_binding
  -> Keeper_official_client_host.dynamic_tool
  -> call_id:string
  -> arguments:Yojson.Safe.t
  -> Runtime_official_client_mcp_http.tool_response
(** Answers one call of the turn, which shows it from its start to its end. A call
    that its client had withdrawn by then is not shown. *)

val start_mcp_bridge : driver:Runtime_acp_driver.driver -> keeper_name:string -> sw:Eio.Switch.t -> env:< net : [ `Generic | `Unix ] Eio.Net.ty Eio.Net.t; secure_random : Eio.Flow.source_ty Eio.Flow.source; .. > -> pinned_tool_specs:Yojson.Safe.t list -> turn_slot:active_turn_binding option ref -> turn_slot_mutex:Mutex.t -> Runtime_official_client_mcp_http.t

val declared_skills_dirs : config_dir:string option -> base_path:string -> Runtime_execution.acp_client -> (String.t list, Agent_core.Error.t) result

val start_unless_stopped : stop:unit Eio.Promise.t -> (unit -> ('a, Runtime_acp_error.error) result) -> ('a, Runtime_acp_error.error) result

type launch =
  { keeper_name : string
  ; base_path : string  (** Holds the Keeper's stored session bindings. *)
  ; runtime_id : string
  ; tool_surface_sha256 : Agent_core_sha256.t
  ; cwd : Keeper_acp_pool.host_cwd
  ; config : Runtime_execution.acp_client
  ; native_posture : Runtime_native_tools.posture
  ; skills_dirs : string list
  ; pinned_tool_specs : Yojson.Safe.t list
  ; agent_compaction : Runtime_acp_protocol.agent_compaction option
  ; git_author_environment : (string * string) list
  ; kept_home : string option
  ; keeps_session : bool
  ; resumed_session : string option  (** The session this turn will try to resume. *)
  }
(** What a Keeper's host is started as. A running host serves another turn
    only when that turn's launch has the same {!Keeper_acp_pool.key}. *)

val acquire_persistent_entry
  :  on_initialize_error:(Runtime_acp_error.error -> unit)
  -> root_sw:Eio.Switch.t
  -> env:
       < fs : Eio.Fs.dir_ty Eio.Path.t
       ; net : [ `Generic | `Unix ] Eio.Net.ty Eio.Net.t
       ; secure_random : Eio.Flow.source_ty Eio.Flow.source
       ; .. >
  -> proc_mgr:[> [> `Generic ] Eio.Process.mgr_ty ] Eio.Resource.t
  -> clock:[> float Eio.Time.clock_ty ] Eio.Resource.t
  -> launch
  -> (pool_entry, Runtime_acp_error.error) result
(** The Keeper's live pooled host for this launch, or a new one. Before a host
    starts in [kept_home], the Keeper's pooled host of the same driver is closed,
    and a [kept_home] of Muse Code loses the saved sessions that no binding
    stored under [base_path] names ({!Runtime_muse_home.remove_unnamed_sessions}).
    All stay when the folder of [resumed_session] is missing, a binding cannot
    be read, or a host closed earlier is still in the home.
    Call it with the turn's session claim stored: the claim
    names the session the new host may resume. *)

(** The host one turn runs on. *)
type host =
  { entry : pool_entry
  ; pooled : bool  (** It stays for the Keeper's next turn. *)
  ; leave : unit -> unit
      (** Ends it, for a turn after which nobody can go on with it. No call of a pooled
          host runs once this returns. The calls of another end with the turn's switch. *)
  }

val with_host
  :  env:
       < fs : Eio.Fs.dir_ty Eio.Path.t
       ; net : [ `Generic | `Unix ] Eio.Net.ty Eio.Net.t
       ; secure_random : Eio.Flow.source_ty Eio.Flow.source
       ; .. >
  -> proc_mgr:[> [> `Generic ] Eio.Process.mgr_ty ] Eio.Resource.t
  -> clock:[> float Eio.Time.clock_ty ] Eio.Resource.t
  -> not_started:(answered_at:float option -> Runtime_acp_error.error -> 'e)
  -> launch
  -> (host -> ('a, 'e) result)
  -> ('a, 'e) result
(** The Keeper's running host, or one started for it. Without a root switch on
    this domain the host lives for this call alone. [answered_at] is when the
    host itself answered with the error that ended its start. *)

val run_turn
  :  host
  -> (unit -> ('a, Agent_core.Error.t) result)
  -> ('a, Agent_core.Error.t) result
(** Runs one turn at a time on the host. An exception out of the turn ends the
    host before it goes on, through {!kill_abandoned_client}. *)

val serve_tools
  :  pool_entry
  -> tools:Keeper_official_client_host.dynamic_tool list
  -> on_tool_started:
       (call_id:string -> tool_name:string -> arguments:Yojson.Safe.t -> bool)
  -> on_tool_finished:(call_id:string -> unit)
  -> (withdraw:(unit -> unit) -> 'a)
  -> 'a
(** Answers the agent's tool calls with this turn's tools until the body ends
    or calls [withdraw]. *)

val native_cwd_of_posture : config_dir:string option -> temp_dir:string -> base_path:string -> keeper_name:string -> sandbox_profile:Keeper_types_profile_sandbox.sandbox_profile option -> driver:Runtime_acp_driver.driver -> posture_source:Runtime_native_tools.posture_source -> Runtime_native_tools.posture -> (Keeper_acp_pool.host_cwd, Agent_core.Error.t) result

val kept_home_of_driver : base_path:string -> keeper_name:string -> Runtime_acp_driver.driver -> (string option, Agent_core.Error.t) result
