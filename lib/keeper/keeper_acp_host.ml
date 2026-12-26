open Result.Syntax
module Host = Keeper_official_client_host
module Acp = Runtime_acp_client
module Session = Keeper_acp_session

let process_config_sha256
      ~(native_posture : Runtime_native_tools.posture)
      ~(skills_dirs : string list)
      ~(agent_compaction : Runtime_acp_protocol.agent_compaction option)
      (config : Runtime_execution.acp_client)
  =
  let strings xs = `List (List.map (fun s -> `String s) xs) in
  (* A host started with a compaction point is another process. One started
     without keeps the hash it had before the point could be declared. *)
  let compaction =
    match agent_compaction with
    | None -> []
    | Some { Runtime_acp_protocol.limit_tokens; threshold } ->
      [ ( "agent_compaction"
        , `Assoc [ "limit_tokens", `Int limit_tokens; "threshold", `Float threshold ] )
      ]
  in
  (* The same goes for a host that starts at an effort. One that takes effort
     per session serves them all. *)
  let effort =
    match (Runtime_acp_profile.profile_of_driver config.driver).effort_channel, config.effort with
    | Runtime_acp_driver.Effort_at_start, Some effort ->
      [ "reasoning_effort", `String (Llm_provider.Reasoning_effort.to_string effort) ]
    | Runtime_acp_driver.Effort_at_start, None | Runtime_acp_driver.Effort_in_session _, (Some _ | None) -> []
  in
  let payload =
    `Assoc
      ([ "driver", `String (Runtime_acp_driver.driver_to_string config.driver)
      ; "cli_path", `String config.cli_path
      ; "args", strings config.args
      ; "strip_env", strings config.strip_env
      ; "skills_dirs", strings skills_dirs
      ; "contributor_mode", `String (Runtime_acp_driver.contributor_mode_to_string config.contributor_mode)
      ; "oauth_source_present", `Bool (Option.is_some config.oauth_source)
      ; "oauth_source", `String (Option.value config.oauth_source ~default:"")
      ; "native_posture", `String (Runtime_native_tools.to_string native_posture)
      ]
      @ compaction
      @ effort)
    |> Yojson.Safe.to_string
  in
  Agent_core_sha256.digest_string payload
;;

let tool_spec (tool : Host.dynamic_tool) : Yojson.Safe.t =
  `Assoc
    [ "name", `String tool.name
    ; "description", `String tool.description
    ; "inputSchema", tool.input_schema
    ]
;;

let find_tool (tools : Host.dynamic_tool list) name =
  List.find_opt (fun (tool : Host.dynamic_tool) -> String.equal tool.name name) tools
;;

let tool_result (result : Host.dynamic_tool_result) : Runtime_official_client_mcp.tool_result =
  { Runtime_official_client_mcp.success = result.success
  ; content = result.content
  ; content_blocks = result.content_blocks
  }
;;

(* ── Per-Keeper persistent ACP process & MCP bridge pool ──────────────────── *)

type active_turn_binding =
  { client : Runtime_acp_connection.t
  ; tools : Host.dynamic_tool list
  ; on_tool_started :
      call_id:string -> tool_name:string -> arguments:Yojson.Safe.t -> bool
  ; on_tool_finished : call_id:string -> unit
  }

(* The owner's switch keeps the ACP child and its MCP bridge alive between turns. *)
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
  ; session : Session.slot
  ; stop_owner : unit -> unit
  }

let pool : pool_entry Keeper_acp_pool.t = Keeper_acp_pool.create ()
let root_switch_mu = Stdlib.Mutex.create ()
let registered_root_switch : Eio.Switch.t option ref = ref None

let close_pool_entry (entry : pool_entry) =
  Eio.Cancel.protect (fun () ->
    Keeper_acp_pool.close_owned_client
      ~close_client:(fun () -> Runtime_acp_connection.close_awaiting_reap entry.client)
      ~stop_owner:entry.stop_owner)
;;

(* For a pool path that only frees the slot. The host's own end reaches
   {!observe_host} whoever closed it, and a folder left is logged where its
   removal failed, so only a child that outlived the reap wait is logged
   here. *)
let release_pool_entry (entry : pool_entry) =
  match close_pool_entry entry with
  | Runtime_acp_host_folders.Closed | Runtime_acp_host_folders.Host_folders_left _ -> ()
  | Runtime_acp_host_folders.Child_not_reaped ->
    Log.Keeper.warn
      "persistent ACP host in %s closed; its child was not reaped in time"
      entry.acp_cwd
;;

(* The ACP hosts started under each Keeper name since {!evict_keeper} last
   took them: how many have not ended, and the first folder removal that
   left something among those that ended. A name whose hosts all ended with
   their folders removed has no entry, so the table holds at most one entry
   per name that has a host running or a removal to report. *)
type hosts_of_name =
  { running : int
  ; folders : Runtime_acp_host_folders.host_folders
  }

let hosts_by_name : (string, hosts_of_name) Hashtbl.t = Hashtbl.create 16
let hosts_by_name_mutex = Stdlib.Mutex.create ()

(* Every host a Keeper lane starts reports here, whoever closes it later: a
   turn error, a rollover, a pool slot taken over, a turn switch that ends. *)
let observe_host ~keeper_name (event : Runtime_acp_host_folders.host_event) =
  Stdlib.Mutex.protect hosts_by_name_mutex (fun () ->
    let held =
      match Hashtbl.find_opt hosts_by_name keeper_name with
      | Some held -> held
      | None -> { running = 0; folders = Ok () }
    in
    let next =
      match event, held.folders with
      | Runtime_acp_host_folders.Host_began, (Ok () | Error _) -> { held with running = held.running + 1 }
      | Runtime_acp_host_folders.Host_ended folders, Ok () -> { running = held.running - 1; folders }
      | Runtime_acp_host_folders.Host_ended (Ok () | Error _), Error _ -> { held with running = held.running - 1 }
    in
    match next with
    | { running = 0; folders = Ok () } -> Hashtbl.remove hosts_by_name keeper_name
    | { running = _; folders = Ok () | Error _ } -> Hashtbl.replace hosts_by_name keeper_name next)
;;

(* A host still running may write in its folders, which outweighs a folder
   another host left. That folder stays recorded until a take reports it. *)
let take_hosts ~keeper_name =
  Stdlib.Mutex.protect hosts_by_name_mutex (fun () ->
    match Hashtbl.find_opt hosts_by_name keeper_name with
    | None -> Runtime_acp_host_folders.Closed
    | Some { running = 0; folders } ->
      Hashtbl.remove hosts_by_name keeper_name;
      (match folders with
       | Ok () -> Runtime_acp_host_folders.Closed
       | Error (first, rest) -> Runtime_acp_host_folders.Host_folders_left (first, rest))
    | Some { running = _; folders = Ok () | Error _ } -> Runtime_acp_host_folders.Child_not_reaped)
;;

let with_slot_lock mutex f =
  Stdlib.Mutex.lock mutex;
  match f () with
  | v ->
    Stdlib.Mutex.unlock mutex;
    v
  | exception exn ->
    Stdlib.Mutex.unlock mutex;
    raise exn
;;

let evict_entry_if_same (target : pool_entry) =
  Keeper_acp_pool.evict_if_same pool ~key:target.key ~target ~close:release_pool_entry
;;

(* The host record answers for every host of the name, the evicted one
   included, so this close logs nothing and the caller says what is left. *)
let close_for_eviction (entry : pool_entry) =
  match close_pool_entry entry with
  | Runtime_acp_host_folders.Closed | Runtime_acp_host_folders.Child_not_reaped | Runtime_acp_host_folders.Host_folders_left _ -> ()
;;

let evict_keeper ~keeper_name =
  Keeper_acp_pool.evict_keeper pool ~keeper_name ~close:close_for_eviction;
  take_hosts ~keeper_name
;;

let evict_keeper_for_workspace ~base_path ~keeper_name =
  (match evict_keeper ~keeper_name with
   | Runtime_acp_host_folders.Closed | Runtime_acp_host_folders.Host_folders_left _ -> ()
   | Runtime_acp_host_folders.Child_not_reaped ->
     Log.Keeper.warn ~keeper_name "an ACP host of this Keeper has not ended yet");
  Keeper_acp_rollover.clear_rollover_marker ~base_path ~keeper_id:keeper_name
;;

let evict_all () =
  Keeper_acp_pool.evict_all pool ~close:release_pool_entry
;;

let ensure_root_switch_cleanup root_sw =
  let needs_register =
    Stdlib.Mutex.protect root_switch_mu (fun () ->
      match !registered_root_switch with
      | Some existing when existing == root_sw -> false
      | Some _ | None ->
        registered_root_switch := Some root_sw;
        true)
  in
  if needs_register
  then
    Eio.Switch.on_release root_sw (fun () ->
      Stdlib.Mutex.protect root_switch_mu (fun () ->
        match !registered_root_switch with
        | Some existing when existing == root_sw -> registered_root_switch := None
        | Some _ | None -> ());
      evict_all ())
;;

(* Serialize turns on a pooled entry's [Eio.Mutex.t].
   Because [Eio.Mutex.use_rw] permanently poisons the mutex whenever its body
   raises (including [Eio.Cancel.Cancelled]), the holder MUST evict the pooled
   entry BEFORE unwinding out of [use_rw] so no subsequent turn can inherit a
   poisoned mutex or a half-cancelled vendor session. A waiter cancelled before
   acquiring the mutex unwinds without entering the body and leaves the active
   holder untouched; a waiter observing [Eio.Mutex.Poisoned] from a failing
   holder receives a typed [Client_closed] error rather than an uncaught
   exception. *)
let run_serialized_turn
      ~(mutex : Eio.Mutex.t)
      ~(on_holder_exception : exn -> unit)
      (f : unit -> ('a, Agent_core.Error.t) result)
  : ('a, Agent_core.Error.t) result
  =
  try
    Eio.Mutex.use_rw ~protect:false mutex (fun () ->
      try f ()
      with
      | exn ->
        let bt = Printexc.get_raw_backtrace () in
        on_holder_exception exn;
        Printexc.raise_with_backtrace exn bt)
  with
  | Eio.Mutex.Poisoned _ -> Error (Keeper_acp_error.acp_error_to_core_error Runtime_acp_error.Client_closed)
;;

(* A pooled host lives in the server's switch, so its reaper never sees why a
   turn ended and would give every host the TERM grace. Server shutdown
   abandons the turn, and nothing waits on its host. *)
let kill_abandoned_client exn client =
  if Posix_spawn_process_mgr.ends_without_grace exn then Runtime_acp_connection.kill client
;;

let inactive_turn_closed_response () : Runtime_official_client_mcp_http.tool_response =
  { Runtime_official_client_mcp_http.outcome = Runtime_official_client_mcp.turn_closed_result
  ; stop = None
  ; delivery_observer = (fun () -> ignore)
  }
;;

let answer_call (b : active_turn_binding) (tool : Host.dynamic_tool) ~call_id ~arguments =
  let answer () =
    let result = tool.call ~call_id arguments in
    { Runtime_official_client_mcp_http.outcome = tool_result result
    ; stop = result.abort_turn
    ; delivery_observer =
        (* Not prepared here: it waits for the pool, and [stop]
           must reach the bridge without a wait. *)
        (fun () ->
          let observer = Runtime_official_client_tool.response_observer Mcp result in
          fun () -> Runtime_official_client_tool.notify_response_sent observer)
    }
  in
  match
    Runtime_tool_withdrawal.start (fun () ->
      b.on_tool_started ~call_id ~tool_name:tool.name ~arguments)
  with
  | None ->
    (* The host does not start it. A block would show it as running, and no
       result would come to close it. *)
    answer ()
  | Some false ->
    { Runtime_official_client_mcp_http.outcome =
        { Runtime_official_client_mcp.success = false
        ; content =
            "ACP turn has already closed or call_id is already active; tool call was not dispatched"
        ; content_blocks = None
        }
    ; stop = None
    ; delivery_observer = (fun () -> ignore)
    }
  | Some true ->
    Fun.protect
      ~finally:(fun () -> Eio.Cancel.protect (fun () -> b.on_tool_finished ~call_id))
      (fun () -> Runtime_acp_connection.with_external_activity b.client answer)
;;

let start_mcp_bridge ~driver ~keeper_name ~sw ~env ~pinned_tool_specs ~turn_slot ~turn_slot_mutex =
  let pinned_tool_names = Hashtbl.create (List.length pinned_tool_specs) in
  List.iter
    (function
      | `Assoc fields ->
        (match List.assoc_opt "name" fields with
         | Some (`String name) -> Hashtbl.replace pinned_tool_names name ()
         | Some
             ( `Null | `Bool _ | `Int _ | `Intlit _ | `Float _
             | `Assoc _ | `List _ )
         | None -> ())
      | `Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `String _ | `List _ -> ())
    pinned_tool_specs;
  Runtime_official_client_mcp_http.start
    ~sw
    ~net:(Eio.Stdenv.net env)
    ~secure_random:(Eio.Stdenv.secure_random env)
    (* The bridge is named for its Keeper here, once. The policy and the
       stream projection read the name back from the started bridge, never
       from the driver. *)
    ~server_name:(Runtime_acp_profile.bridge_server_name driver ~owner:keeper_name)
    (* The pool key pins tool_surface_sha256, so returning the pinned tool schemas
       unconditionally ensures tools/list serves the full MASC tool catalog
       during Acp.start and session/new before any turn_slot is bound. *)
    ~tool_specs:(fun () -> pinned_tool_specs)
    ~tool_execution_mode:(fun ~name ~arguments ->
      let binding = with_slot_lock turn_slot_mutex (fun () -> !turn_slot) in
      match binding with
      | None ->
        if Hashtbl.mem pinned_tool_names name
        then Some Agent_core.Tool_contract.Serial
        else None
      | Some b ->
        find_tool b.tools name
        |> Option.map (fun (tool : Host.dynamic_tool) -> tool.execution_mode arguments))
    ~call_tool:(fun ~name ~call_id ~arguments ->
      let binding = with_slot_lock turn_slot_mutex (fun () -> !turn_slot) in
      match binding with
      | None ->
        if Hashtbl.mem pinned_tool_names name
        then Some (inactive_turn_closed_response ())
        else None
      | Some b ->
        find_tool b.tools name
        |> Option.map (fun (tool : Host.dynamic_tool) ->
          answer_call b tool ~call_id ~arguments))
    ()
;;

(* The folders a [Native_read] or [Native_full] host gets beside its cwd: the
   ones the operator declared in [skills-dirs]. Vibe takes them as workspace
   roots, so it reads them and, at [Native_full], writes in them without
   asking (RFC-vibe-holds-the-native-posture-with-its-own-tool-allowlist);
   Kimi takes them as [--skills-dir]. base_path holds the operator's own
   skills, so it adds no folder here, as on the Codex path (#39444). Keepers
   get MASC's skill catalog through [keeper_skill] at every posture.
   A declared folder that sits inside [<base-path>/.masc] or the MASC user
   folder, or holds one of them, is refused: the host would read MASC's
   records through it. *)
let declared_skills_dirs ~config_dir ~base_path (config : Runtime_execution.acp_client) =
  let dirs =
    List.filter (fun dir -> String.trim dir <> "" && Sys.file_exists dir) config.skills_dirs
    |> List.sort_uniq String.compare
  in
  let private_folders =
    List.map Fs_compat.realpath_lenient
      (Common.masc_dir_from_base_path ~base_path :: Option.to_list config_dir)
  in
  let overlaps dir =
    let dir = Fs_compat.realpath_lenient dir in
    List.exists
      (fun folder ->
         Runtime_antigravity_policy.path_is_within ~root:folder dir
         || Runtime_antigravity_policy.path_is_within ~root:dir folder)
      private_folders
  in
  match List.filter overlaps dirs with
  | [] -> Ok dirs
  | refused ->
    Error
      (Keeper_acp_error.config_error ~field:"acp.skills-dirs"
         (Printf.sprintf
            "a declared skills folder must not hold or sit inside a MASC private folder: %s"
            (String.concat ", " refused)))
;;

(* [Acp.start] waits for the agent's [initialize] answer with no deadline, so
   a stop request must be able to end that wait. Racing the start against
   [stop] cancels it when the stop comes first, and [Acp.start] closes the
   half-started client and reaps its process when it is cancelled. When both
   finish together the started client wins; the caller sees the stop through
   its own flag and closes that client. *)
let start_unless_stopped ~(stop : unit Eio.Promise.t) start =
  Eio.Fiber.first
    ~combine:(fun _stopped started -> started)
    (fun () ->
      Eio.Promise.await stop;
      Error Runtime_acp_error.Client_closed)
    start
;;

(* An [Isolated_per_spawn] cwd is an empty folder made for its host alone, so
   it goes with the host, after its child is reaped. *)
let folders_made_for_host (cwd : Keeper_acp_pool.host_cwd) acp_cwd =
  match cwd with
  | Keeper_acp_pool.Isolated_per_spawn -> [ acp_cwd ]
  | Keeper_acp_pool.Keeper_folder _ -> []
;;

type launch =
  { keeper_name : string
  ; base_path : string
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
  ; resumed_session : string option
  }

let skips_permissions : Runtime_native_tools.posture -> bool = function
  | Native_full -> true
  | Native_none | Native_read -> false
;;

let key_of_launch
      { keeper_name; runtime_id; tool_surface_sha256; cwd; config; native_posture; skills_dirs
      ; agent_compaction; _
      }
  : Keeper_acp_pool.key
  =
  { keeper_name
  ; runtime_id
  ; tool_surface_sha256
  ; process_config_sha256 =
      process_config_sha256 ~native_posture ~skills_dirs ~agent_compaction config
  ; cwd
  ; dangerously_skip_permissions = skips_permissions native_posture
  }
;;

let start_host ~on_initialize_error ~on_host_event ~sw ~env ~proc_mgr ~clock ~key ~stop_owner launch =
  let { keeper_name; config; native_posture; skills_dirs; pinned_tool_specs; agent_compaction
      ; git_author_environment; kept_home; keeps_session; _
      }
    =
    launch
  in
  let* acp_cwd =
    match launch.cwd with
    | Keeper_acp_pool.Isolated_per_spawn ->
      Runtime_acp_host_folders.create_isolated_workspace ~sw ~prefix:("keeper-" ^ keeper_name) ()
    | Keeper_acp_pool.Keeper_folder dir -> Ok dir
  in
  let turn_slot = ref None in
  let turn_slot_mutex = Stdlib.Mutex.create () in
  let bridge =
    start_mcp_bridge
      ~driver:config.driver
      ~keeper_name
      ~sw
      ~env
      ~pinned_tool_specs
      ~turn_slot
      ~turn_slot_mutex
  in
  let mcp_server = Runtime_acp_protocol.mcp_http_server_of_bridge bridge in
  let acp_config : Runtime_acp_protocol.config =
    { driver = config.driver
    ; cli_path = config.cli_path
    ; args = config.args
    ; strip_env = config.strip_env
    ; skills_dirs
    ; contributor_mode = config.contributor_mode
    ; start_effort = config.effort
    ; cwd = acp_cwd
    ; oauth_source = config.oauth_source
    ; dangerously_skip_permissions = skips_permissions native_posture
    ; agent_compaction
    ; git_author_environment
    }
  in
  let+ client =
    Acp.start
      ~on_initialize_error
      ~sw
      ~proc_mgr
      ~clock
      ~fs:(Eio.Stdenv.fs env)
      ~config:acp_config
      ~mcp_server
      ~native_posture
      ?kept_home
      ~keeps_session
      ~remove_with_host:(folders_made_for_host launch.cwd acp_cwd)
      ~on_host_event
      ()
  in
  { key
  ; client
  ; bridge
  ; mcp_server
  ; acp_cwd
  ; turn_slot
  ; turn_slot_mutex
  ; turn_mutex = Eio.Mutex.create ()
  ; in_flight = Atomic.make false
  ; last_used_at = Time_compat.now ()
  ; session = Session.create ()
  ; stop_owner
  }
;;

(* The kept homes a pooled host is in, with one binding for each host. A host
   can be out of the pool and still in its home: its child outlived the reap
   wait, or its turn was cancelled while it was starting. Only the root switch's
   domain reads and writes this. *)
let occupied_homes : (string, unit) Hashtbl.t = Hashtbl.create 16
let enter_home home = Hashtbl.add occupied_homes home ()
let leave_home home = Hashtbl.remove occupied_homes home

(* [Acp.start] works in the home before the host reports that it began, so the
   home is held for the whole start. *)
let start_in_home kept_home start =
  Option.iter enter_home kept_home;
  Fun.protect ~finally:(fun () -> Option.iter leave_home kept_home) start
;;

let observe_pooled_host { keeper_name; kept_home; _ } (event : Runtime_acp_host_folders.host_event) =
  Option.iter
    (match event with
     | Runtime_acp_host_folders.Host_began -> enter_home
     | Runtime_acp_host_folders.Host_ended _ -> leave_home)
    kept_home;
  observe_host ~keeper_name event
;;

let spawn_persistent_entry ~on_initialize_error ~root_sw ~env ~proc_mgr ~clock ~key launch
  : (pool_entry, Runtime_acp_error.error) result
  =
  let ready_promise, resolve_ready = Eio.Promise.create () in
  let shutdown_promise, resolve_shutdown = Eio.Promise.create () in
  let stop_flag = Atomic.make false in
  let stop_owner () =
    if Atomic.compare_and_set stop_flag false true
    then Eio.Promise.resolve resolve_shutdown ()
  in
  Eio.Fiber.fork_daemon ~sw:root_sw (fun () ->
    (try
       Eio.Switch.run (fun sw ->
         let started =
           if Atomic.get stop_flag
           then Error Runtime_acp_error.Client_closed
           else
             start_in_home launch.kept_home @@ fun () ->
             start_unless_stopped ~stop:shutdown_promise (fun () ->
               start_host ~on_initialize_error ~on_host_event:(observe_pooled_host launch) ~sw ~env
                 ~proc_mgr ~clock ~key ~stop_owner launch)
         in
         match started with
         | Error _ -> Eio.Promise.resolve resolve_ready started
         | Ok entry when Atomic.get stop_flag ->
           Runtime_acp_connection.close entry.client;
           Eio.Promise.resolve resolve_ready (Error Runtime_acp_error.Client_closed)
         | Ok entry ->
           Eio.Switch.on_release sw (fun () ->
             Keeper_acp_pool.evict_if_same pool ~key ~target:entry ~close:ignore);
           Eio.Promise.resolve resolve_ready started;
           Eio.Promise.await shutdown_promise)
     with
     | Eio.Cancel.Cancelled _ as exn ->
       (match Eio.Promise.peek ready_promise with
        | None -> Eio.Promise.resolve resolve_ready (Error Runtime_acp_error.Client_closed)
        | Some _ -> ());
       raise exn
     | exn ->
       (match Eio.Promise.peek ready_promise with
        | None ->
          Eio.Promise.resolve
            resolve_ready
            (Error (Runtime_acp_error.Protocol_error { stage = "persistent_spawn"; detail = Printexc.to_string exn }))
        | Some _ -> ()));
    `Stop_daemon);
  try Eio.Promise.await ready_promise with
  | Eio.Cancel.Cancelled _ as exn ->
    Eio.Cancel.protect (fun () ->
      stop_owner ();
      match Eio.Promise.peek ready_promise with
      | Some (Ok entry) -> release_pool_entry entry
      | Some (Error _) | None -> ());
    raise exn
;;

(* muse keeps every session it saved, and a Keeper resumes only one that a
   stored binding names. The claim of the turn that starts this host is stored by
   now: it names the session the turn may resume, and it keeps every other turn
   of the Keeper from starting a host in the home. *)
let remove_unnamed_muse_sessions ~base_path ~keeper_name ~home ~resumed_session =
  if Hashtbl.mem occupied_homes home
  then
    Log.Keeper.info
      ~keeper_name
      "the sessions saved in %s stay: a host closed earlier has not left it yet"
      home
  else (
    match
      Keeper_official_client_session_store.named_sessions
        ~base_path
        ~keeper_name
        ~client_kind:Keeper_semantic_execution.Acp
    with
    | Error error ->
      Log.Keeper.warn
        ~keeper_name
        "the sessions saved in %s stay: %s"
        home
        (Keeper_official_client_session_store.read_error_to_string error)
    | Ok named ->
      (match
         Eio_guard.run_in_systhread ~label:"muse-unnamed-sessions" (fun () ->
           Runtime_muse_home.remove_unnamed_sessions ~home ~named ~resumed_session)
       with
       | Runtime_muse_home.Resume_folder_missing ->
         Log.Keeper.warn ~keeper_name
           "keeping all Muse sessions in %s: the session to resume has no matching folder" home
       | Listing_failed (path, reason) ->
         Log.Keeper.warn ~keeper_name "keeping all Muse sessions: cannot list %s: %s" path reason
       | Cleaned { removed; kept; failures = [] } ->
         Log.Keeper.info ~keeper_name "Muse session folders: removed %d, kept %d" removed kept
       | Cleaned { removed; kept; failures = (path, reason) :: rest } ->
         Log.Keeper.warn
           ~keeper_name
           "Muse session folders: removed %d, kept %d. Failed to remove %d paths, first %s: %s"
           removed
           kept
           (1 + List.length rest)
           path
           reason))
;;

let acquire_persistent_entry ~on_initialize_error ~root_sw ~env ~proc_mgr ~clock launch
  : (pool_entry, Runtime_acp_error.error) result
  =
  let key = key_of_launch launch in
  ensure_root_switch_cleanup root_sw;
  Keeper_acp_pool.evict_idle
    pool
    ~now:(Time_compat.now ())
    ~idle_ttl_s:(Env_config_runtime.Official_clients.session_idle_sec ())
    ~last_used_at:(fun entry -> entry.last_used_at)
    ~is_busy:(fun entry -> Atomic.get entry.in_flight)
    ~close:release_pool_entry;
  match Keeper_acp_pool.find_opt pool key with
  | Some entry when Runtime_acp_connection.is_alive entry.client -> Ok entry
  | previous ->
    Option.iter evict_entry_if_same previous;
    Option.iter
      (fun home ->
         (* The next host starts in the folder an earlier host of its driver
            runs in, and files there are replaced or removed before it does, so
            that one is closed first. The session to resume stays there.
            Another client's host stays until the next one has started. *)
         Keeper_acp_pool.evict_keeper_if
           pool
           ~keeper_name:launch.keeper_name
           ~matches:(fun (entry : pool_entry) -> Runtime_acp_connection.driver entry.client = launch.config.driver)
           ~close:release_pool_entry;
         match launch.config.driver with
         | Runtime_acp_driver.Muse_code ->
           remove_unnamed_muse_sessions ~base_path:launch.base_path
             ~keeper_name:launch.keeper_name ~home ~resumed_session:launch.resumed_session
         | Runtime_acp_driver.Antigravity | Runtime_acp_driver.Kimi_code | Runtime_acp_driver.Mistral_vibe | Runtime_acp_driver.Grok_build -> ())
      launch.kept_home;
    let+ fresh =
      spawn_persistent_entry ~on_initialize_error ~root_sw ~env ~proc_mgr ~clock ~key launch
    in
    Keeper_acp_pool.install_for_keeper
      pool
      ~key
      ~fresh
      ~is_alive:(fun entry -> Runtime_acp_connection.is_alive entry.client)
      ~close:release_pool_entry
;;

type host =
  { entry : pool_entry
  ; pooled : bool
  ; leave : unit -> unit
  }

let with_host ~env ~proc_mgr ~clock ~not_started launch run =
  (* A start can lose to a stop. The error its initialization answered with is
     seen before the child is reaped, and dates the failure only when that
     start's own error is the one returned. *)
  let answered = Atomic.make None in
  let on_initialize_error error = Atomic.set answered (Some (error, Time_compat.now ())) in
  let not_started error =
    let answered_at =
      match Atomic.get answered with
      | Some (seen, at) when seen == error -> Some at
      | Some _ | None -> None
    in
    not_started ~answered_at error
  in
  match Eio_context.get_root_switch_opt () with
  | Some root_sw when Eio_context.root_switch_on_current_domain () ->
    let* entry =
      acquire_persistent_entry ~on_initialize_error ~root_sw ~env ~proc_mgr ~clock launch
      |> Result.map_error not_started
    in
    (* A call that still runs does so in the host's switch, which ends now and does not
       hold the turn. The turn waits for it, so what the call leaves for the next turn is
       there when this one is over. *)
    let leave () =
      evict_entry_if_same entry;
      Eio.Cancel.protect (fun () -> Runtime_official_client_mcp_http.await_calls entry.bridge)
    in
    run { entry; pooled = true; leave }
  | Some _ | None ->
    Eio.Switch.run (fun sw ->
      let* entry =
        start_host ~on_initialize_error ~on_host_event:(observe_host ~keeper_name:launch.keeper_name)
          ~sw ~env ~proc_mgr ~clock ~key:(key_of_launch launch) ~stop_owner:ignore launch
        |> Result.map_error not_started
      in
      let leave () = Runtime_acp_connection.close entry.client in
      (* Close stdin before the switch cancels the process daemon, also when
         the turn ends early. Some ends have already closed it. *)
      Fun.protect
        ~finally:(fun () -> if Runtime_acp_connection.is_alive entry.client then leave ())
        (fun () -> run { entry; pooled = false; leave }))
;;

let run_turn { entry; leave; pooled = _ } turn =
  let idle () = Atomic.set entry.in_flight false in
  run_serialized_turn
    ~mutex:entry.turn_mutex
    ~on_holder_exception:(fun exn ->
      idle ();
      kill_abandoned_client exn entry.client;
      leave ())
    (fun () ->
      Atomic.set entry.in_flight true;
      Fun.protect
        ~finally:(fun () ->
          entry.last_used_at <- Time_compat.now ();
          idle ())
        turn)
;;

let serve_tools (entry : pool_entry) ~tools ~on_tool_started ~on_tool_finished run =
  let bind binding =
    with_slot_lock entry.turn_slot_mutex (fun () -> entry.turn_slot := binding)
  in
  let withdraw () = bind None in
  Runtime_official_client_mcp_http.begin_turn entry.bridge;
  bind (Some { client = entry.client; tools; on_tool_started; on_tool_finished });
  Fun.protect ~finally:withdraw (fun () -> run ~withdraw)
;;

(* Where a Keeper's host runs. A [Native_none] host gets an empty folder each
   time it spawns, except the one a Keeper's own turns run on Muse Code: muse
   refuses to resume a session whose first cwd is gone, so that host has one
   empty folder per Keeper. A host whose posture a program requires, such as a
   Slack guest walk's, may be a throwaway one, and its folder goes with it. A
   [Native_read] or [Native_full] host runs in the Keeper's own folder, by the
   rule Codex follows ({!Keeper_native_cwd}): never base_path. A posture the
   caller required has no Keeper file to read a sandbox from, as on the Codex
   path. *)
let native_cwd_of_posture ~config_dir ~temp_dir ~base_path ~keeper_name ~sandbox_profile
    ~(driver : Runtime_acp_driver.driver) ~(posture_source : Runtime_native_tools.posture_source)
    native_posture =
  let keeper_folder resolved =
    resolved
    |> Result.map (fun dir -> Keeper_acp_pool.Keeper_folder dir)
    |> Result.map_error (Keeper_acp_error.config_error ~field:"acp.native_workspace")
  in
  match (native_posture : Runtime_native_tools.posture) with
  | Native_none ->
    (match driver, posture_source with
     | Runtime_acp_driver.Muse_code, Declared_on_disk ->
       keeper_folder (Keeper_native_cwd.muse_empty_workspace ~temp_dir ~base_path ~keeper_name)
     | Runtime_acp_driver.Muse_code, Program_defined _
     | ( (Runtime_acp_driver.Antigravity | Runtime_acp_driver.Kimi_code | Runtime_acp_driver.Mistral_vibe | Runtime_acp_driver.Grok_build)
       , (Declared_on_disk | Program_defined _) ) -> Ok Keeper_acp_pool.Isolated_per_spawn)
  | Native_read | Native_full ->
    keeper_folder
      (Keeper_native_cwd.resolve ~config_dir ~base_path ~keeper_name ~sandbox_profile
         Keeper_native_cwd.Acp)
;;

(* A Muse Code or Antigravity Keeper's host starts with the Keeper's own
   folder, kept across starts so the sessions it resumes are still there
   ({!Keeper_native_cwd}). Other drivers take none. *)
let kept_home_of_driver ~base_path ~keeper_name (driver : Runtime_acp_driver.driver) =
  let kept ~field make =
    make ~config_dir:(Env_config_core.masc_config_dir_opt ()) ~base_path ~keeper_name
    |> Result.map Option.some
    |> Result.map_error (Keeper_acp_error.config_error ~field)
  in
  match driver with
  | Runtime_acp_driver.Muse_code -> kept ~field:"acp.muse_home" Keeper_native_cwd.muse_home
  | Runtime_acp_driver.Antigravity -> kept ~field:"acp.antigravity_dir" Keeper_native_cwd.antigravity_dir
  | Runtime_acp_driver.Kimi_code | Runtime_acp_driver.Mistral_vibe | Runtime_acp_driver.Grok_build -> Ok None
;;
