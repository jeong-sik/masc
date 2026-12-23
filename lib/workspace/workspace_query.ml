(** Workspace_query -- Task/agent/message query and listing functions.

    Workspace operations include priority changes, raw list retrieval, orphan auditing,
    message collection, agent-session-bound checks, and formatted listing. *)

open Masc_domain
open! Workspace_utils
open! Workspace_state
open Workspace_backlog
open Workspace_identity

type update_priority_outcome =
  | Updated of
      { task_id : string
      ; old_priority : int
      ; new_priority : int
      }
  | Not_found of { task_id : string }

type update_priority_error =
  | Not_initialized
  | Invalid_priority_target of Masc_domain.masc_error
  | Backlog_read_error of string
  | Backlog_write_error of string
  | Lock_error of Masc_domain.masc_error
  | Unexpected_error of string

let update_priority config ~task_id ~priority =
  if not (is_initialized config)
  then Error Not_initialized
  else
    let operation () =
      try
        match read_backlog_r config with
        | Error message -> Error (Backlog_read_error message)
        | Ok backlog ->
          (match Workspace_task_lifecycle.find_for_update ~task_id backlog.tasks with
           | Error error -> Error (Invalid_priority_target error)
           | Ok None -> Ok (Not_found { task_id })
           | Ok (Some task) ->
             let old_priority = task.priority in
             let new_tasks =
               Workspace_task_lifecycle.replace_task { task with priority } backlog.tasks
             in
             (* [write_backlog] stamps version/last_updated at the commit point. *)
             let new_backlog = { backlog with tasks = new_tasks } in
             write_backlog config new_backlog;
             (* The primary backlog commit is the mutation authority. A
                post-commit event or wake callback failure must be explicit in
                telemetry, but must not be returned as a pre-commit error that
                invites a caller to repeat an already committed update. *)
             (try
                log_event config
                  (`Assoc
                    [ ("type", `String "priority_change")
                    ; ("task", `String task_id)
                    ; ("old", `Int old_priority)
                    ; ("new", `Int priority)
                    ; ("ts", `String (now_iso ()))
                    ])
              with
              | Eio.Cancel.Cancelled _ as e -> raise e
              | exn ->
                Log.Task.error
                  "priority update committed but post-commit notification failed task=%s: %s"
                  task_id
                  (Printexc.to_string exn));
             Ok (Updated { task_id; old_priority; new_priority = priority }))
      with
      | Eio.Cancel.Cancelled _ as e -> raise e
      | Backlog_write_failed message -> Error (Backlog_write_error message)
      | exn -> Error (Unexpected_error (Printexc.to_string exn))
    in
    match with_file_lock_r config (backlog_lock_path config) operation with
    | Ok result -> result
    | Error error -> Error (Lock_error error)

type task_creation_lookup =
  | Creation_unobserved
  | Creation_recorded of string
  | Creation_ambiguous of string list
type task_creation_reading = {
  creation_backlog_version : int;
  creation_lookup : task_creation_lookup;
}
let read_task_creation_r config ~request_id =
  Result.map (fun backlog ->
    let ids = List.filter_map (fun receipt ->
      if Masc_domain.equal_task_creation_request_id receipt.creation_request_id request_id
      then Some receipt.created_task_id else None) backlog.task_creation_receipts in
    let creation_lookup = match ids with
      | [] -> Creation_unobserved
      | [task_id] -> Creation_recorded task_id
      | _ -> Creation_ambiguous ids in
    {creation_backlog_version=backlog.version;creation_lookup}) (read_backlog_r config)

type task_status_location = Task_backlog | Task_archive
type task_status_reading = { location : task_status_location; status : Masc_domain.task_status }

type task_inspection =
  | Inspected_task of { task : Masc_domain.task; location : task_status_location }
  | Task_unobserved
  | Task_deletion_recorded of Masc_domain.task_deletion_receipt

let read_task_inspection_r config ~task_id =
  let open Result.Syntax in
  let primary () =
    let* backlog=read_backlog_r config in
    match List.filter (fun (task : task) -> task.id=task_id) backlog.tasks with
    | [] -> Ok (backlog,None)
    | [task] -> Ok (backlog,Some task)
    | _ -> Error "backlog contains duplicate requested Task identities" in
  if String.trim task_id="" then Error "requested Task identity is blank"
  else
    let* _,found=primary () in
    match found with
    | Some task -> Ok (Inspected_task {task;location=Task_backlog})
    | None ->
      let* archived=Workspace_task_id.read_archived_task_r config ~task_id in
      (match archived with
       | Some task -> Ok (Inspected_task {task;location=Task_archive})
       | None ->
         let* backlog,found=primary () in
         match found with
         | Some task -> Ok (Inspected_task {task;location=Task_backlog})
         | None ->
           match List.filter (fun receipt ->
             String.equal (Masc_domain.task_deletion_task_id_to_string receipt.deleted_task_id) task_id)
             backlog.task_deletion_receipts with
           | [] -> Ok Task_unobserved
           | [receipt] -> Ok (Task_deletion_recorded receipt)
           | _ -> Error "backlog contains duplicate requested Task deletion records")

let read_task_status_r config ~task_id =
  let open Result.Syntax in
  let primary () =
    let* backlog = read_backlog_r config in
    match List.filter (fun (task : task) -> task.id = task_id) backlog.tasks with
    | [] -> Ok None
    | [task] ->
        Task_status_observation.of_yojson (Task_status_observation.to_yojson task.task_status)
        |> Result.map (fun status -> Some { location = Task_backlog; status })
    | _ -> Error "backlog contains duplicate requested Task identities" in
  if String.trim task_id = "" then Error "requested Task identity is blank"
  else
    let* observed = primary () in
    match observed with
    | Some _ -> Ok observed
    | None ->
        let* archived = Workspace_task_id.read_archived_task_status_r config ~task_id in
        match archived with
        | Some status -> Ok (Some { location = Task_archive; status })
        | None -> primary ()

(** Get raw task list (for orchestrator).
    Requires initialization. *)
let get_tasks_raw config =
  ensure_initialized config;
  (read_backlog config).tasks

(** Like [get_tasks_raw] but returns [[]] when MASC is not
    initialized — safe for dashboard and display contexts.
    Replaces the former [get_tasks_raw_in_workspace]. *)
let get_tasks_safe config =
  if not (is_initialized config) then []
  else (read_backlog config).tasks

(* The backlog keeps a rejection from the verdict until its Task is submitted
   again, completed, cancelled, deleted or put back to Todo: first as one
   still to be delivered, then as one written to the producer's Keeper queue. *)
type unanswered_rejection =
  | Rejection_awaiting_delivery of Masc_domain.pending_completion_rejection
  | Rejection_delivered of Masc_domain.pending_completion_rejection

let rejection_of_unanswered = function
  | Rejection_awaiting_delivery rejection | Rejection_delivered rejection -> rejection
;;

let get_tasks_with_unanswered_rejections_safe config =
  if not (is_initialized config)
  then [], []
  else (
    let backlog = read_backlog config in
    ( backlog.tasks
    , List.map
        (fun rejection -> Rejection_awaiting_delivery rejection)
        backlog.pending_completion_rejections
      @ List.map
          (fun rejection -> Rejection_delivered rejection)
          backlog.delivered_completion_rejections ))
;;

let list_leaf_json_names config dir =
  list_dir_result config dir
  |> Result.map (List.filter (fun name -> Filename.check_suffix name ".json"))

let agents_persistence_surface = "workspace_agents"

type query_file_stat_stamp =
  { qfs_dev : int
  ; qfs_ino : int
  ; qfs_size : int
  ; qfs_nlink : int
  ; qfs_mtime : float
  ; qfs_ctime : float
  ; qfs_perm : int
  ; qfs_uid : int
  ; qfs_gid : int
  }

let equal_query_file_stat_stamp a b =
  a.qfs_dev = b.qfs_dev
  && a.qfs_ino = b.qfs_ino
  && a.qfs_size = b.qfs_size
  && a.qfs_nlink = b.qfs_nlink
  && Float.equal a.qfs_mtime b.qfs_mtime
  && Float.equal a.qfs_ctime b.qfs_ctime
  && a.qfs_perm = b.qfs_perm
  && a.qfs_uid = b.qfs_uid
  && a.qfs_gid = b.qfs_gid

let stamp_of_unix_stats (stat : Unix.stats) =
  { qfs_dev = stat.st_dev
  ; qfs_ino = stat.st_ino
  ; qfs_size = stat.st_size
  ; qfs_nlink = stat.st_nlink
  ; qfs_mtime = stat.st_mtime
  ; qfs_ctime = stat.st_ctime
  ; qfs_perm = stat.st_perm
  ; qfs_uid = stat.st_uid
  ; qfs_gid = stat.st_gid
  }

let query_stat_regular_opt path =
  match Unix.lstat path with
  | stat when stat.Unix.st_kind = Unix.S_REG -> Some (stamp_of_unix_stats stat)
  | _ -> None
  | exception Unix.Unix_error _ -> None

type dir_stat_observation =
  | Dir_present of query_file_stat_stamp
  | Dir_missing
  | Dir_non_directory_or_error

let observe_dir_stat path =
  match Unix.lstat path with
  | stat when stat.Unix.st_kind = Unix.S_DIR ->
    Dir_present (stamp_of_unix_stats stat)
  | _ -> Dir_non_directory_or_error
  | exception Unix.Unix_error ((Unix.ENOENT | Unix.ENOTDIR), _, _) ->
    Dir_missing
  | exception Unix.Unix_error _ ->
    Dir_non_directory_or_error

let query_stat_is_settled ~now stamp =
  now -. stamp.qfs_mtime > 0.05 && now -. stamp.qfs_ctime > 0.05

let agent_file_cache_mu = Stdlib.Mutex.create ()
let agent_file_cache : (string, query_file_stat_stamp * Masc_domain.agent) Hashtbl.t =
  Hashtbl.create 64
let agent_file_cache_max = 512

let message_file_cache_mu = Stdlib.Mutex.create ()
let message_file_cache : (string, query_file_stat_stamp * Masc_domain.message) Hashtbl.t =
  Hashtbl.create 256
let message_file_cache_max = 1024

type cached_message_dir =
  { cmd_stamp : query_file_stat_stamp
  ; cmd_entries : (int * string) array
  ; mutable cmd_last_used : int
  }

let message_dir_cache_mu = Stdlib.Mutex.create ()
let message_dir_cache : (string, cached_message_dir) Hashtbl.t =
  Hashtbl.create 16
let message_dir_cache_max = 64
let message_dir_cache_clock = ref 0
let message_dir_cache_hits = Atomic.make 0
let message_dir_cache_misses = Atomic.make 0

let clear_message_dir_cache () =
  Stdlib.Mutex.protect message_dir_cache_mu (fun () ->
    Hashtbl.clear message_dir_cache)

let message_dir_cache_stats () =
  let count =
    Stdlib.Mutex.protect message_dir_cache_mu (fun () ->
      Hashtbl.length message_dir_cache)
  in
  Atomic.get message_dir_cache_hits, Atomic.get message_dir_cache_misses, count

let evict_message_dir_cache path =
  Stdlib.Mutex.protect message_dir_cache_mu (fun () ->
    Hashtbl.remove message_dir_cache path)

let lookup_message_dir_cache path stamp =
  Stdlib.Mutex.protect message_dir_cache_mu (fun () ->
    match Hashtbl.find_opt message_dir_cache path with
    | Some entry when equal_query_file_stat_stamp entry.cmd_stamp stamp ->
      incr message_dir_cache_clock;
      entry.cmd_last_used <- !message_dir_cache_clock;
      Some entry.cmd_entries
    | Some _ ->
      Hashtbl.remove message_dir_cache path;
      None
    | None -> None)

let store_message_dir_cache path stamp entries =
  Stdlib.Mutex.protect message_dir_cache_mu (fun () ->
    if Hashtbl.length message_dir_cache >= message_dir_cache_max
       && not (Hashtbl.mem message_dir_cache path)
    then begin
      let oldest_key = ref None in
      let oldest_used = ref max_int in
      Hashtbl.iter
        (fun k (v : cached_message_dir) ->
           if v.cmd_last_used < !oldest_used then begin
             oldest_used := v.cmd_last_used;
             oldest_key := Some k
           end)
        message_dir_cache;
      match !oldest_key with
      | Some k -> Hashtbl.remove message_dir_cache k
      | None -> ()
    end;
    incr message_dir_cache_clock;
    Hashtbl.replace
      message_dir_cache
      path
      { cmd_stamp = stamp
      ; cmd_entries = entries
      ; cmd_last_used = !message_dir_cache_clock
      })

let is_filesystem_backend config =
  match config.Workspace_utils.backend with
  | Workspace_utils.FileSystem _ -> true
  | Workspace_utils.Memory _ -> false

(* A file under [agents/] that does not decode is dropped from the listing
   and counted on [masc_persistence_read_drops_total]; nothing rewrites it.
   An open() that failed under fd pressure is not a loss and is
   logged without the data-integrity counter. *)
let load_agents_from_dir config dir ~include_inactive =
  let use_cache = is_filesystem_backend config in
  let now = if use_cache then Time_compat.now () else 0.0 in
  let yield_meter = Eio_guard.create_yield_meter ~interval:16 () in
  let dropped = ref 0 in
  let load name =
    Eio_guard.yield_step yield_meter;
    let path = Filename.concat dir name in
    let cached_agent =
      if not use_cache then None
      else
        match query_stat_regular_opt path with
        | Some stamp when query_stat_is_settled ~now stamp ->
          Stdlib.Mutex.protect agent_file_cache_mu (fun () ->
            match Hashtbl.find_opt agent_file_cache path with
            | Some (cached_stamp, agent) when equal_query_file_stat_stamp cached_stamp stamp ->
              Some agent
            | Some _ | None -> None)
        | Some _ | None -> None
    in
    match cached_agent with
    | Some agent ->
      if include_inactive || agent.status <> Masc_domain.Inactive then Some agent else None
    | None ->
      let now_before = if use_cache then Time_compat.now () else 0.0 in
      let before = if use_cache then query_stat_regular_opt path else None in
      (match read_agent_if_present config path with
       | Ok None -> None
       | Ok (Some agent) ->
         (if use_cache then
            match before, query_stat_regular_opt path with
            | Some s1, Some s2
              when query_stat_is_settled ~now:now_before s1
                   && equal_query_file_stat_stamp s1 s2
                   && query_stat_is_settled ~now:(Time_compat.now ()) s2 ->
              Stdlib.Mutex.protect agent_file_cache_mu (fun () ->
                if Hashtbl.length agent_file_cache >= agent_file_cache_max
                   && not (Hashtbl.mem agent_file_cache path)
                then Hashtbl.clear agent_file_cache;
                Hashtbl.replace agent_file_cache path (s2, agent))
            | _ -> ());
         if include_inactive || agent.status <> Masc_domain.Inactive then Some agent else None
       | Error (Agent_fd_pressure exn) ->
         incr dropped;
         Log.Workspace.warn "agent listing skipped %s under fd pressure: %s"
           path (Printexc.to_string exn);
         None
       | Error (Agent_read_error detail) ->
         incr dropped;
         Safe_ops.report_persistence_read_drop_counted
           ~surface:agents_persistence_surface
           ~reason:Read_drop_reason.Entry_load_error
           ~path ~detail;
         None)
  in
  match list_leaf_json_names config dir with
  | Error _ as error -> error
  | Ok names ->
      let agents = List.filter_map load names in
      let gaps =
        if !dropped = 0 then []
        else [ Printf.sprintf "unreadable agent records: %d" !dropped ]
      in
      Ok (agents, gaps)

let all_agent_records config =
  match load_agents_from_dir config (agents_dir config) ~include_inactive:true with
  | Ok (agents, _) -> agents
  | Error detail -> raise (Sys_error detail)

let state_backed_agent_type = "workspace-state"

let state_backed_agent timestamp (name : string) : Masc_domain.agent =
  let agent_type = state_backed_agent_type in
  let meta : Masc_domain.agent_meta =
    { session_id = "workspace-state:" ^ name
    ; agent_type
    ; pid = None
    ; hostname = None
    ; tty = None
    ; parent_task = None
    ; keeper_name = None
    ; keeper_id = None
    }
  in
  { id = None
  ; name
  ; agent_type
  ; status = Masc_domain.Active
  ; capabilities = []
  ; current_task = None
  ; session_bound_at = timestamp
  ; last_seen = timestamp
  ; meta = Some meta
  }

let state_backed_active_agents ?known_state config =
  let rows started_at names =
    normalized_string_list names |> List.map (state_backed_agent started_at)
  in
  match known_state with
  | Some state -> Some (rows state.started_at state.active_agents, [])
  | None ->
      match observe_membership config with
      | None -> None
      | Some { members; workspace_started_at; recovered } ->
          let failures = if recovered then [ "workspace membership could not be read in full" ] else [] in
          Some (rows workspace_started_at members, failures)

(* Reading the runtime roster can fail on its own while the rest of the
   observation succeeds. The empty list that comes back then is
   indistinguishable from "no runtime agents are up", so the detail travels
   beside it and the caller decides whether anyone is told: the log line alone
   left [masc_status] answering with a shorter roster and no sign that a read
   had failed. *)
let runtime_agents config =
  try (Atomic.get Workspace_hooks.runtime_agents_fn) config, None with
  | Eio.Cancel.Cancelled _ as e -> raise e
  | exn ->
    let detail = Printexc.to_string exn in
    Log.Workspace.warn
      "runtime_agents_fn failed while reading active agents: %s"
      detail;
    [], Some ("runtime agent roster: " ^ detail)

let agent_status_is_active = function
  | Masc_domain.Active | Busy | Listening -> true
  | Inactive -> false

let active_runtime_agents config =
  let agents, failure = runtime_agents config in
  ( List.filter
      (fun (agent : Masc_domain.agent) -> agent_status_is_active agent.status)
      agents
  , failure )

(* Which of the three merged sources a roster row came from. Only an agent
   record carries session and observation times of its own: a workspace-state
   row holds the workspace's start time in both fields and a Keeper registry
   row the time of the read, so a reader that wants those times as facts needs
   to know the source. *)
type agent_source =
  | Agent_record
  | Workspace_state
  | Keeper_registry

let recorded_agent (agent, source) =
  match source with
  | Agent_record -> Some agent
  | Workspace_state | Keeper_registry -> None

(* The first source to name an agent keeps the row, as the merge always did. *)
let merge_sourced primary secondary =
  let module Agent_name_set = Set.Make (String) in
  let add_if_new (seen, acc) (((agent : Masc_domain.agent), _) as row) =
    if Agent_name_set.mem agent.name seen
    then seen, acc
    else Agent_name_set.add agent.name seen, row :: acc
  in
  let seen, acc = List.fold_left add_if_new (Agent_name_set.empty, []) primary in
  let _seen, acc = List.fold_left add_if_new (seen, acc) secondary in
  List.rev acc

(** Get raw agent list (for orchestrator).
    Includes inactive agents. Requires initialization. *)
let get_agents_raw config =
  ensure_initialized config;
  all_agent_records config

(** Active agents together with whatever went wrong while reading them. The
    roster is merged from three sources and one can fail while the others
    answer, so a caller that shows the roster to a person can say so instead of
    presenting a short list as a complete one. *)
let active_agent_sources ?known_state ~runtime_gap config =
  match state_backed_active_agents ?known_state config with
  | None -> Error []
  | Some (_, (_ :: _ as failures)) when not (is_initialized config) ->
      (* An unreadable name, e.g. a dangling link, does not establish
         a workspace to which file and runtime agents can belong. *)
      Error failures
  | Some (members, state_failures) ->
    let tag source agents = List.map (fun agent -> agent, source) agents in
    let agents_path = agents_dir config in
    let records, record_failures =
      match load_agents_from_dir config agents_path ~include_inactive:false with
      | Ok observation -> observation
      | Error detail ->
          Log.Workspace.warn "agent directory could not be read: %s" detail;
          [], [ "agent directory unavailable" ]
    in
    let workspace_agents = tag Agent_record records in
    let state_agents = tag Workspace_state members in
    let runtime, runtime_failure = active_runtime_agents config in
    Ok ( merge_sourced (merge_sourced workspace_agents state_agents) (tag Keeper_registry runtime)
    , record_failures @ state_failures @ Option.to_list (Option.map runtime_gap runtime_failure) )

let public_agent_sources config =
  active_agent_sources ~runtime_gap:(fun _ -> "runtime agent roster unavailable") config

let roster_or_empty = function
  | Ok observations -> observations
  | Error failures -> [], failures

let get_active_agent_sources_observed config = roster_or_empty (public_agent_sources config)

let get_active_agents_observed ?known_state config =
  let rows, failures = roster_or_empty (active_agent_sources ?known_state ~runtime_gap:Fun.id config) in
  List.map fst rows, failures

(** Return active agents only.  Returns [[]] when MASC is not
    initialized — safe for dashboard and display contexts.
    Replaces the former [get_agents_raw_in_workspace]. *)
let get_active_agents config = fst (get_active_agents_observed config)

(** Like [get_agents_raw] but returns [[]] when not initialized
    instead of raising.  Includes inactive agents.
    Useful for keeper backlog-triage enrollment. *)
let get_all_agents config =
  if not (is_initialized config) then []
  else all_agent_records config

(** Audit owned tasks ([Claimed], [InProgress], [AwaitingVerification]) whose
    exact assignee identity is absent from explicit active workspace/session
    membership. [last_seen] is retained as observation and never changes task
    ownership. *)
let audit_orphan_tasks_in_tasks config tasks : (Masc_domain.task * string) list =
  if not (is_initialized config) then []
  else
    let active_names =
      get_active_agents config
      |> List.map (fun (agent : Masc_domain.agent) -> agent.name)
    in
    let is_active_agent assignee = List.mem assignee active_names in
    List.filter_map (fun (task : Masc_domain.task) ->
      match task.task_status with
      | Masc_domain.Claimed { assignee; _ }
      | Masc_domain.InProgress { assignee; _ }
      | Masc_domain.AwaitingVerification { assignee; _ } ->
          if is_active_agent assignee then None
          else Some (task, assignee)
      | Masc_domain.Todo | Masc_domain.Done _ | Masc_domain.Cancelled _ -> None
    ) tasks

let audit_orphan_tasks config : (Masc_domain.task * string) list =
  if not (is_initialized config) then []
  else audit_orphan_tasks_in_tasks config (read_backlog config).tasks

(* The single typed source of truth for "is this status
   orphan-eligible, and under which gauge class". EXHAUSTIVE over [task_status]
   ([@warning "-4"] absent on purpose): adding a new constructor forces a
   classification decision here at compile time, so a future orphan-eligible
   status can never be silently dropped from the gauge — the exact failure the
   old [String.equal (task_status_to_string …)] round-trip allowed. Classes
   are [Masc_domain.Task_status_tag] values, rendered with
   [Task_status_tag.to_string] only at the metric emitter. Must stay aligned
   with the orphan-eligibility match in [audit_orphan_tasks] above (both select
   Claimed / InProgress / AwaitingVerification); the surfacer test pins both the
   Some-labels and the None-set so a divergence fails the test. *)
let orphan_status_class_of_status :
    Masc_domain.task_status -> Masc_domain.Task_status_tag.t option = function
  | Masc_domain.Claimed _ -> Some Masc_domain.Task_status_tag.Claimed
  | Masc_domain.InProgress _ -> Some Masc_domain.Task_status_tag.In_progress
  | Masc_domain.AwaitingVerification _ ->
    Some Masc_domain.Task_status_tag.Awaiting_verification
  | Masc_domain.Todo | Masc_domain.Done _ | Masc_domain.Cancelled _ -> None

(* The fixed class set the gauge reports (0 when a class is empty, so a cleared
   class resets rather than going stale). Exactly the Some-range of
   [orphan_status_class_of_status]; the drift-guard test pins that equality. *)
let orphan_status_classes =
  [ Masc_domain.Task_status_tag.Claimed
  ; Masc_domain.Task_status_tag.In_progress
  ; Masc_domain.Task_status_tag.Awaiting_verification
  ]

(* Pure: count orphan-audit results per status class over the fixed class set.
   Membership is decided by the typed [orphan_status_class_of_status], not a
   string round-trip, so the grouping shares one exhaustive classifier with the
   gauge vocabulary. Separated from the metric I/O (the gauge emitter lives in
   the orchestrator pulse, which owns the Otel dependency) so the grouping is
   unit-testable without workspace or metric-store side effects. *)
let orphan_counts_by_status_class (orphans : (Masc_domain.task * string) list)
  : (Masc_domain.Task_status_tag.t * int) list =
  List.map
    (fun status_class ->
       let count =
         List.length
           (List.filter
              (fun ((task : Masc_domain.task), _assignee) ->
                 match orphan_status_class_of_status task.task_status with
                 | Some c -> Masc_domain.Task_status_tag.equal c status_class
                 | None -> false)
              orphans)
       in
       status_class, count)
    orphan_status_classes

let is_agent_active_at_path config path =
  match read_json_opt config path with
  | None -> false
  | Some json ->
      (match agent_of_yojson json with
       | Ok agent -> agent.status <> Inactive
       | Error _ -> false)

(** Check if an agent has session-bound *)
let is_agent_session_bound config ~agent_name =
  if not (is_initialized config) then false
  else
    let actual_name = resolve_agent_name config agent_name in
    let filename = safe_filename actual_name ^ ".json" in
    let agents_path = agents_dir config in
    let agent_path = Filename.concat agents_path filename in
    is_agent_active_at_path config agent_path

(** Check if filename is valid (no special characters) *)
let is_valid_filename name =
  String.for_all (fun c ->
    (c >= 'a' && c <= 'z') ||
    (c >= 'A' && c <= 'Z') ||
    (c >= '0' && c <= '9') ||
    c = '_' || c = '-' || c = '.'
  ) name

let compare_message_entry_newest_first (seq_a, name_a) (seq_b, name_b) =
  let cmp = Int.compare seq_b seq_a in
  if cmp <> 0 then cmp else String.compare name_b name_a

let select_recent_message_entries_insert ~limit kept_count min_kept_seq min_kept_name acc candidate =
  let rec insert_and_trim prefix remaining_slots ((seq, name) as item) = function
    | [] ->
      if remaining_slots > 0 then begin
        min_kept_seq := seq;
        min_kept_name := name;
        List.rev_append prefix [ item ]
      end else
        List.rev prefix
    | ((existing_seq, existing_name) as existing) :: rest ->
      if compare_message_entry_newest_first item existing <= 0 then
        let rec take_tail acc_tail slots = function
          | [] ->
            (match acc_tail with
             | (last_seq, last_name) :: _ ->
               min_kept_seq := last_seq;
               min_kept_name := last_name
             | [] -> ());
            List.rev acc_tail
          | _ when slots <= 0 ->
            (match acc_tail with
             | (last_seq, last_name) :: _ ->
               min_kept_seq := last_seq;
               min_kept_name := last_name
             | [] -> ());
            List.rev acc_tail
          | entry :: tl -> take_tail (entry :: acc_tail) (slots - 1) tl
        in
        take_tail (item :: prefix) (remaining_slots - 1) (existing :: rest)
      else if remaining_slots <= 1 then begin
        min_kept_seq := existing_seq;
        min_kept_name := existing_name;
        List.rev_append prefix [ existing ]
      end else
        insert_and_trim (existing :: prefix) (remaining_slots - 1) item rest
  in
  if !kept_count < limit then incr kept_count;
  insert_and_trim [] limit candidate acc

let select_recent_message_names ~since_seq ~limit names =
  if limit <= 0 then []
  else
    let kept_count = ref 0 in
    let min_kept_seq = ref min_int in
    let min_kept_name = ref "" in
    let yield_meter = Eio_guard.create_yield_meter () in
    let top =
      List.fold_left
        (fun acc name ->
          Eio_guard.yield_step yield_meter;
          match message_seq_of_filename name with
          | None -> acc
          | Some seq when seq <= since_seq -> acc
          | Some seq
            when !kept_count >= limit
                 && compare_message_entry_newest_first
                      (seq, name)
                      (!min_kept_seq, !min_kept_name)
                    > 0 -> acc
          | Some seq ->
            select_recent_message_entries_insert
              ~limit kept_count min_kept_seq min_kept_name acc (seq, name))
        []
        names
    in
    List.map snd top

let message_scan_yield_total = Atomic.make 0

(** Total yields performed by full message-directory scan meters
    ([select_recent_message_entries_from_array] and
    [build_sorted_message_entries]), exposed for tests only. *)
let message_scan_yield_count_for_testing () = Atomic.get message_scan_yield_total

let record_message_scan_yields meter =
  ignore
    (Atomic.fetch_and_add message_scan_yield_total
       (Eio_guard.yield_count meter))

let select_recent_message_entries_from_array ~since_seq ~limit (raw_names : string array) =
  if limit <= 0 then []
  else
    let kept_count = ref 0 in
    let min_kept_seq = ref min_int in
    let min_kept_name = ref "" in
    let yield_meter = Eio_guard.create_yield_meter () in
    let acc = ref [] in
    let n = Array.length raw_names in
    for i = 0 to n - 1 do
      Eio_guard.yield_step yield_meter;
      let name = Array.unsafe_get raw_names i in
      if is_valid_filename name then
        match message_seq_of_filename name with
        | None -> ()
        | Some seq when seq <= since_seq -> ()
        | Some seq
          when !kept_count >= limit
               && compare_message_entry_newest_first
                    (seq, name)
                    (!min_kept_seq, !min_kept_name)
                  > 0 -> ()
        | Some seq ->
          acc :=
            select_recent_message_entries_insert
              ~limit kept_count min_kept_seq min_kept_name !acc (seq, name)
    done;
    record_message_scan_yields yield_meter;
    !acc

let build_sorted_message_entries (raw_names : string array) : (int * string) array =
  let n = Array.length raw_names in
  if n = 0 then [||]
  else
    let yield_meter = Eio_guard.create_yield_meter () in
    let count = ref 0 in
    let acc = ref [] in
    for i = 0 to n - 1 do
      Eio_guard.yield_step yield_meter;
      let name = Array.unsafe_get raw_names i in
      if is_valid_filename name then
        match message_seq_of_filename name with
        | Some seq ->
          incr count;
          acc := (seq, name) :: !acc
        | None -> ()
    done;
    record_message_scan_yields yield_meter;
    let len = !count in
    if len = 0 then [||]
    else begin
      let entries = Array.make len (0, "") in
      let rec fill idx = function
        | [] -> ()
        | pair :: rest ->
          Array.unsafe_set entries idx pair;
          fill (idx + 1) rest
      in
      fill 0 !acc;
      Array.fast_sort compare_message_entry_newest_first entries;
      entries
    end

let count_entries_above_since_seq (entries : (int * string) array) ~since_seq =
  let len = Array.length entries in
  if len = 0 || fst (Array.unsafe_get entries 0) <= since_seq then 0
  else
    let lo = ref 0 in
    let hi = ref len in
    while !lo < !hi do
      let mid = !lo + ((!hi - !lo) lsr 1) in
      if fst (Array.unsafe_get entries mid) > since_seq then
        lo := mid + 1
      else
        hi := mid
    done;
    !lo

type message_dir_entries =
  | Dir_entries_missing
  | Dir_entries_sorted of (int * string) array
  | Dir_entries_uncached_raw of string array

let readdir_or_evict msgs_path =
  match Sys.readdir msgs_path with
  | raw_names -> raw_names
  | exception (Eio.Cancel.Cancelled _ as e) -> raise e
  | exception exn ->
    evict_message_dir_cache msgs_path;
    raise exn

let load_local_message_dir_entries msgs_path =
  let now_before = Time_compat.now () in
  match observe_dir_stat msgs_path with
  | Dir_missing ->
    evict_message_dir_cache msgs_path;
    Dir_entries_missing
  | Dir_non_directory_or_error ->
    evict_message_dir_cache msgs_path;
    if not (Sys.file_exists msgs_path) then Dir_entries_missing
    else begin
      Atomic.incr message_dir_cache_misses;
      Dir_entries_uncached_raw (readdir_or_evict msgs_path)
    end
  | Dir_present before_stamp ->
    if query_stat_is_settled ~now:now_before before_stamp then begin
      match lookup_message_dir_cache msgs_path before_stamp with
      | Some entries ->
        Atomic.incr message_dir_cache_hits;
        Dir_entries_sorted entries
      | None ->
        Atomic.incr message_dir_cache_misses;
        let raw_names = readdir_or_evict msgs_path in
        let after_obs = observe_dir_stat msgs_path in
        let sorted = build_sorted_message_entries raw_names in
        (match after_obs with
         | Dir_present after_stamp
           when equal_query_file_stat_stamp before_stamp after_stamp
                && query_stat_is_settled ~now:(Time_compat.now ()) after_stamp ->
           store_message_dir_cache msgs_path after_stamp sorted
         | Dir_present _ | Dir_missing | Dir_non_directory_or_error ->
           evict_message_dir_cache msgs_path);
        Dir_entries_sorted sorted
    end else begin
      evict_message_dir_cache msgs_path;
      Atomic.incr message_dir_cache_misses;
      Dir_entries_uncached_raw (readdir_or_evict msgs_path)
    end

(* Select the source before ordering the window. A committed memory key
   need not have a mirror, and two backends can use the same base path. *)
let load_message_dir_entries config msgs_path =
  match config.backend with
  | FileSystem _ -> load_local_message_dir_entries msgs_path
  | Memory _ ->
      match list_leaf_json_names config msgs_path with
      | Ok names -> Dir_entries_uncached_raw (Array.of_list names)
      | Error detail -> raise (Sys_error detail)

let read_cached_message config ~use_cache ~now path =
  let cached =
    if not use_cache then None
    else
      match query_stat_regular_opt path with
      | Some stamp when query_stat_is_settled ~now stamp ->
        Stdlib.Mutex.protect message_file_cache_mu (fun () ->
          match Hashtbl.find_opt message_file_cache path with
          | Some (cached_stamp, msg) when equal_query_file_stat_stamp cached_stamp stamp ->
            Some msg
          | Some _ | None -> None)
      | Some _ | None -> None
  in
  match cached with
  | Some msg -> Ok msg
  | None ->
    let now_before = if use_cache then Time_compat.now () else 0.0 in
    let before = if use_cache then query_stat_regular_opt path else None in
    let json = read_json config path in
    (match message_of_yojson json with
     | Ok msg ->
       (if use_cache then
          match before, query_stat_regular_opt path with
          | Some s1, Some s2
            when query_stat_is_settled ~now:now_before s1
                 && equal_query_file_stat_stamp s1 s2
                 && query_stat_is_settled ~now:(Time_compat.now ()) s2 ->
            Stdlib.Mutex.protect message_file_cache_mu (fun () ->
              if Hashtbl.length message_file_cache >= message_file_cache_max
                 && not (Hashtbl.mem message_file_cache path)
              then Hashtbl.clear message_file_cache;
              Hashtbl.replace message_file_cache path (s2, msg))
          | _ -> ());
       Ok msg
     | Error _ as err -> err)

(** Read most-recent messages without parsing the entire history directory.

    [keep] decides which messages COUNT toward [limit]. Without it a caller that
    filters afterwards cannot express "the newest [limit] messages of MINE": the
    store returns [limit] messages from every agent and the caller's filter thins
    them to an unpredictable number, which is zero once other agents fill the
    window. Callers used to compensate by requesting a multiple of what they
    wanted — 200, 2000, [limit * 5], [limit * 10] capped at 1000, a different
    guess at each call site — and each guess is wrong at some fleet size.

    Filtering here costs a wider directory walk, bounded by the messages that
    exist rather than by a guess, and stops as soon as [limit] matches are
    found. *)
(* The two reads walk different amounts of the directory, so which one is
   wanted is a caller's decision rather than a default. [Newest_window] can stop
   at [limit] names because every name it reads is an answer; [Matching] cannot
   know how far back the [limit]-th match sits. Collapsing them into an optional
   predicate would make the cheap walk the silent default for a caller that
   needed the other one — the exact shape that put a filter after the read in
   the first place. *)
type message_scan =
  | Newest_window
  | Matching of (Masc_domain.message -> bool)

let collect_from_sorted_entries config ~msgs_path ~since_seq ~limit ~scan ~warn_label entries =
  let len = Array.length entries in
  if limit <= 0 || len = 0 || fst (Array.unsafe_get entries 0) <= since_seq then []
  else
    let use_cache = is_filesystem_backend config in
    let now = if use_cache then Time_compat.now () else 0.0 in
    let yield_meter = Eio_guard.create_yield_meter ~interval:16 () in
    match scan with
    | Newest_window ->
      let max_candidates = min len limit in
      let rec loop idx acc =
        if idx >= max_candidates then List.rev acc
        else
          let seq, name = Array.unsafe_get entries idx in
          if seq <= since_seq then List.rev acc
          else begin
            Eio_guard.yield_step yield_meter;
            let path = Filename.concat msgs_path name in
            match read_cached_message config ~use_cache ~now path with
            | Ok msg when msg.seq > since_seq -> loop (idx + 1) (msg :: acc)
            | Ok _ | Error _ -> loop (idx + 1) acc
            | exception (Eio.Cancel.Cancelled _ as e) -> raise e
            | exception e ->
              Log.legacy_traceln ~level:Log.Warn ~module_name:"Workspace"
                (Printf.sprintf "[WARN] Failed to read %s %s: %s" warn_label
                   name (Printexc.to_string e));
              loop (idx + 1) acc
          end
      in
      loop 0 []
    | Matching predicate ->
      let rec loop idx remaining acc =
        if remaining <= 0 || idx >= len then List.rev acc
        else
          let seq, name = Array.unsafe_get entries idx in
          if seq <= since_seq then List.rev acc
          else begin
            Eio_guard.yield_step yield_meter;
            let path = Filename.concat msgs_path name in
            match read_cached_message config ~use_cache ~now path with
            | Ok msg when msg.seq > since_seq && predicate msg ->
              loop (idx + 1) (remaining - 1) (msg :: acc)
            | Ok _ | Error _ -> loop (idx + 1) remaining acc
            | exception (Eio.Cancel.Cancelled _ as e) -> raise e
            | exception e ->
              Log.legacy_traceln ~level:Log.Warn ~module_name:"Workspace"
                (Printf.sprintf "[WARN] Failed to read %s %s: %s" warn_label
                   name (Printexc.to_string e));
              loop (idx + 1) remaining acc
          end
      in
      loop 0 limit []

let collect_recent_messages config ~msgs_path ~since_seq ~limit ~scan ~warn_label =
  match load_message_dir_entries config msgs_path with
  | Dir_entries_missing -> []
  | Dir_entries_sorted entries ->
    collect_from_sorted_entries
      config ~msgs_path ~since_seq ~limit ~scan ~warn_label entries
  | Dir_entries_uncached_raw raw_names ->
    if limit <= 0 then []
    else
      (match scan with
       | Newest_window ->
         let candidates =
           select_recent_message_entries_from_array ~since_seq ~limit raw_names
         in
         (match candidates with
          | [] -> []
          | _ ->
            let use_cache = is_filesystem_backend config in
            let now = if use_cache then Time_compat.now () else 0.0 in
            let yield_meter = Eio_guard.create_yield_meter ~interval:16 () in
            let rec loop acc = function
              | [] -> List.rev acc
              | (seq, name) :: rest ->
                if seq <= since_seq then List.rev acc
                else begin
                  Eio_guard.yield_step yield_meter;
                  let path = Filename.concat msgs_path name in
                  match read_cached_message config ~use_cache ~now path with
                  | Ok msg when msg.seq > since_seq -> loop (msg :: acc) rest
                  | Ok _ | Error _ -> loop acc rest
                  | exception (Eio.Cancel.Cancelled _ as e) -> raise e
                  | exception e ->
                    Log.legacy_traceln ~level:Log.Warn ~module_name:"Workspace"
                      (Printf.sprintf "[WARN] Failed to read %s %s: %s" warn_label
                         name (Printexc.to_string e));
                    loop acc rest
                end
            in
            loop [] candidates)
       | Matching _ ->
         let entries = build_sorted_message_entries raw_names in
         collect_from_sorted_entries
           config ~msgs_path ~since_seq ~limit ~scan ~warn_label entries)

(** Get raw message list (for dashboard).
    Returns [[]] when MASC is not initialized. *)
let recent_messages config ~since_seq ~limit =
  if limit <= 0 then []
  else
    collect_recent_messages config ~msgs_path:(messages_dir config)
      ~since_seq ~limit ~scan:Newest_window ~warn_label:"message"

let get_messages_raw config ~since_seq ~limit =
  if is_initialized config then recent_messages config ~since_seq ~limit else []

type workspace_overview =
  | Workspace_absent of string list
  | Workspace_observed of
      { agent_sources : (Masc_domain.agent * agent_source) list
      ; roster_failures : string list
      ; backlog : (Workspace_backlog.backlog_observation, string) result
      ; recent_messages : Masc_domain.message list
      }

let observe_overview ?(message_limit = 0) config =
  match public_agent_sources config with
  | Error failures -> Workspace_absent failures
  | Ok (agent_sources, roster_failures) ->
      let backlog = read_backlog_observation_with_source_r config in
      let recent_messages = recent_messages config ~since_seq:0 ~limit:message_limit in
      Workspace_observed { agent_sources; roster_failures; backlog; recent_messages }

let get_messages_matching config ~since_seq ~limit ~keep =
  if not (is_initialized config) then []
  else
    let msgs_path = messages_dir config in
    collect_recent_messages
      config
      ~msgs_path
      ~since_seq
      ~limit
      ~scan:(Matching keep)
      ~warn_label:"message"

let is_posted_message (message : Masc_domain.message) =
  (* A stale task broadcast keeps its origin when the system replaces the text. *)
  Option.is_some message.sender_origin
  && message_kind_of_string message.msg_type <> Some Msg_cache_invalidated

let get_messages_after config ~since_seq ~limit ~keep =
  if limit <= 0 || not (is_initialized config) then []
  else
    let msgs_path = messages_dir config in
    let entries =
      match load_message_dir_entries config msgs_path with
      | Dir_entries_missing -> [||]
      | Dir_entries_sorted entries -> entries
      | Dir_entries_uncached_raw raw_names ->
        build_sorted_message_entries raw_names
    in
    let count = count_entries_above_since_seq entries ~since_seq in
    if count = 0 then []
    else
      let use_cache = is_filesystem_backend config in
      let now = if use_cache then Time_compat.now () else 0.0 in
      let yield_meter = Eio_guard.create_yield_meter ~interval:16 () in
      let rec loop idx remaining acc =
        if idx < 0 || remaining = 0 then List.rev acc
        else begin
          Eio_guard.yield_step yield_meter;
          let _, name = Array.unsafe_get entries idx in
          let path = Filename.concat msgs_path name in
          match read_cached_message config ~use_cache ~now path with
          | Ok msg when msg.seq > since_seq && keep msg ->
            loop (idx - 1) (remaining - 1) (msg :: acc)
          | Ok _ | Error _ -> loop (idx - 1) remaining acc
          | exception (Eio.Cancel.Cancelled _ as e) -> raise e
          | exception e ->
            Log.legacy_traceln ~level:Log.Warn ~module_name:"Workspace"
              (Printf.sprintf
                 "[WARN] Failed to read workspace message %s: %s"
                 name (Printexc.to_string e));
            loop (idx - 1) remaining acc
        end
      in
      loop (count - 1) limit []

let get_all_messages_raw config ~since_seq =
  get_messages_after config ~since_seq ~limit:max_int ~keep:(Fun.const true)

(** List tasks *)
let list_tasks ?(include_done = false) ?(include_cancelled = false) ?status config =
  ensure_initialized config;

  let backlog = read_backlog config in
  let tasks =
    match status with
    | Some status_filter ->
        List.filter (fun (task : task) ->
          Masc_domain.Task_status_tag.equal
            (Masc_domain.task_status_tag task.task_status)
            status_filter
        ) backlog.tasks
    | None ->
        List.filter (fun (task : task) ->
          let status = task.task_status in
          let is_done = Masc_domain.task_status_is_done status in
          let is_cancelled = match status with
            | Masc_domain.Cancelled _ -> true
            | Masc_domain.Todo | Masc_domain.Claimed _ | Masc_domain.InProgress _
            | Masc_domain.AwaitingVerification _ | Masc_domain.Done _ -> false
          in
          (include_done || not is_done) &&
          (include_cancelled || not is_cancelled)
        ) backlog.tasks
  in
  if tasks = [] then
    match status with
    | Some status_filter ->
      Printf.sprintf
        "No tasks with status '%s'."
        (Masc_domain.Task_status_tag.to_string status_filter)
    | None ->
      if backlog.tasks = [] then
        "No tasks."
      else
        "No active tasks (all done/cancelled)."
  else begin
    let buf = Buffer.create 256 in
    Buffer.add_string buf "Quest Board\n";
    Buffer.add_string buf "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━\n";

    let sorted = List.sort (fun a b -> Int.compare a.priority b.priority) tasks in
    List.iter (fun task ->
      let status_icon = Masc_domain.task_status_icon task.task_status in
      let assignee = Masc_domain.task_display_assignee task.task_status in
      let status_str = Masc_domain.string_of_task_status task.task_status in
      Printf.bprintf buf "%s [%d] %s: %s\n" status_icon task.priority task.id task.title;
      Printf.bprintf buf "   └─ %s | %s\n" status_str assignee;
      match task.task_status with
      | Masc_domain.AwaitingVerification { verification_id; _ } ->
        (* Task listing is metadata-only by construction. Evidence bytes are
           read only through [inspect_submitted_evidence_for_authority] after an
           authenticated completion authority has been produced. *)
        Printf.bprintf buf
          "   └─ verification_request=%s evidence=metadata_only\n"
          verification_id;
        Printf.bprintf buf
          "   └─ awaiting_completion_authority task_id=%s\n"
          task.id
      | Masc_domain.Todo
      | Masc_domain.Claimed _
      | Masc_domain.InProgress _
      | Masc_domain.Done _
      | Masc_domain.Cancelled _ -> ()
    ) sorted;

    Buffer.contents buf
  end

(** Get recent messages *)
let get_messages ?(posted_only = false) config ~since_seq ~limit =
  ensure_initialized config;

  let buf = Buffer.create 256 in
  Buffer.add_string buf "Recent Messages\n";
  Buffer.add_string buf "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━\n";
  let messages = match since_seq, posted_only with
    | None, false -> get_messages_raw config ~since_seq:0 ~limit
    | None, true -> get_messages_matching config ~since_seq:0 ~limit ~keep:is_posted_message
    | Some since_seq, _ ->
      let keep = if posted_only then is_posted_message else Fun.const true in
      get_messages_after config ~since_seq ~limit ~keep
  in
  List.iter
    (fun msg ->
      let time_part =
        String.sub msg.timestamp 0 (min 16 (String.length msg.timestamp))
      in
      let time_str = String.map (function 'T' -> ' ' | c -> c) time_part in
      Buffer.add_string buf
        (Printf.sprintf "[seq=%d] [%s] %s: %s\n" msg.seq time_str msg.from_agent msg.content))
    messages;

  if messages = [] then
    Buffer.add_string buf "(no new messages)\n";

  Buffer.contents buf
