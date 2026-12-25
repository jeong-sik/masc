(** MASC Workspace - Core workspace hub.

    This module ties together all Workspace sub-modules and provides
    cross-cutting functions that depend on multiple sub-modules. *)

(* Foundation: utilities and state management *)
include Workspace_utils
include Workspace_backlog
include Workspace_bootstrap
include Workspace_identity
include Workspace_task_id
include Workspace_state
include Workspace_broadcast

(* Agent session binding lifecycle *)
include Workspace_lifecycle

(* Workspace initialization, reset, pause, resume *)
include Workspace_init

(** Initialize MASC workspace with optional session binding.
    Wraps [Workspace_init.init] and calls [bind_session] when [agent_name] is provided. *)
let init config ~agent_name =
  let result = Workspace_init.init config ~agent_name in
  if result = "MASC already initialized."
  then result
  else (
    match agent_name with
    | Some name -> result ^ "\n" ^ bind_session config ~agent_name:name ~capabilities:[] ()
    | None -> result)
;;

(* Workspace status display *)
include Workspace_status

(* Task lifecycle: add, claim, transition, complete, cancel *)
include Workspace_task

(* Task scheduling: claim_next *)
include Workspace_task_schedule

(* Task/agent/message query and listing *)
include Workspace_query

(* Heartbeat & GC *)
include Workspace_gc

(* Exhaustive on [Masc_domain.task_action]: a new variant becomes a compile
   error here so the audit-log mapping cannot silently fall into the
   [Custom "task_<other>"] catch-all that the prior string-typed
   classifier produced. (#8605 family -- exhaustive-match template) *)


let clear_agent_current_task_cache config ~task_id =
  let agents_path = agents_dir config in
  if path_exists config agents_path
  then (
    (* Backend-aware listing: the guard above already went through
       [path_exists config], but the listing used bare [Sys.readdir], so a
       Memory-backend workspace scanned an empty local mirror and skipped
       the cache invalidation silently. [list_dir] is total —
       missing dir and backend errors read as []. *)
    let agent_files = list_dir config agents_path in
    List.iter
      (fun name ->
         if Filename.check_suffix name ".json"
         then (
           let path = Filename.concat agents_path name in
           if path_exists config path
           then
             with_file_lock config path (fun () ->
               match read_agent config path with
               | Ok agent when agent.current_task = Some task_id ->
                 let status =
                   match agent.status with
                   | Masc_domain.Inactive -> Masc_domain.Inactive
                   | Masc_domain.Active | Masc_domain.Busy | Masc_domain.Listening ->
                     Masc_domain.Active
                 in
                 let updated =
                   { agent with
                     status
                   ; current_task = None
                   ; last_seen = Masc_domain.now_iso ()
                   }
                 in
                 Workspace_agent_record.write config path ~previous:(Some agent) updated;
                 log_event
                   config
                   (`Assoc
                       [ "type", `String "agent_current_task_cache_cleared"
                       ; "agent", `String agent.name
                       ; "ts", `String (Masc_domain.now_iso ())
                       ])
               | Ok _ -> ()
               | Error msg ->
                 Log.Misc.warn "cache desync agent read failed for %s: %s" name msg)))
      agent_files)
;;

(* #13460: fires only after a broadcast replaced a message about a task the
   canonical backlog reports as terminal or absent. A backlog the reader could
   not open never reaches here — it fails the broadcast instead — so every
   call means the task really is over and the workspace-owned current_task
   caches for it can go. *)
let record_cache_desync_cleared config ~module_name:_ ~task_id ~status:_ =
  clear_agent_current_task_cache config ~task_id
;;

let () = Atomic.set Workspace_hooks.cache_desync_cleared_fn record_cache_desync_cleared




(* Hebbian learning — strengthen on task completion.
   Also emits activity events so strengthens appear in the
   activity graph / telemetry surface alongside task events. *)
let () =
  Atomic.set Workspace_hooks.hebbian_on_task_done_fn (fun config ~assignee ~active_agents ->
    List.iter
      (fun peer ->
         if peer <> assignee
         then
           (Atomic.get Workspace_hooks.activity_emit_fn)
             config
             ~actor:Workspace_hooks.{ kind = "agent"; id = assignee }
             ~subject:Workspace_hooks.{ kind = "agent"; id = peer }
             ~kind:"hebbian.strengthen"
             ~payload:
               (`Assoc [ "from_agent", `String assignee; "to_agent", `String peer ])
             ~tags:[ "hebbian"; "strengthen"; "memory" ]
             ())
      active_agents)
;;

(* Hebbian learning — weaken on task cancellation. *)
let () =
  Atomic.set
    Workspace_hooks.hebbian_on_task_cancelled_fn
    (fun config ~agent_name ~active_agents ->
       List.iter
         (fun peer ->
            if peer <> agent_name
            then
              (Atomic.get Workspace_hooks.activity_emit_fn)
                config
                ~actor:Workspace_hooks.{ kind = "agent"; id = agent_name }
                ~subject:Workspace_hooks.{ kind = "agent"; id = peer }
                ~kind:"hebbian.weaken"
                ~payload:
                  (`Assoc [ "from_agent", `String agent_name; "to_agent", `String peer ])
                ~tags:[ "hebbian"; "weaken"; "memory" ]
                ())
         active_agents)
;;
