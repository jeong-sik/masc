(** See [keeper_world_observation_inputs.mli] for the contract. *)

open Keeper_meta_contract

type current_task_observation =
  | No_current_task
  | Current_task of
      { task : Masc_domain.task
      ; other_held_ids : Keeper_id.Task_id.t list option
      }
  | Recovered_current_task of
      { task : Masc_domain.task
      ; recovery : Workspace.backlog_recovery
      }
  | Current_task_missing of
      { task_id : Keeper_id.Task_id.t
      ; recovery : Workspace.backlog_recovery option
      }
  | Current_task_unavailable of
      { task_id : Keeper_id.Task_id.t
      ; error : string
      }

type task_age =
  | Age_days of int
  | Created_at_unreadable

type task_goal_links =
  | Active_goals of string list
  | Goal_links_unread

type claimable_task_identity =
  { task_id : Keeper_id.Task_id.t
  ; priority : int
  ; age : task_age
  ; returns : int
  ; goal_links : task_goal_links
  }

type assignment =
  | Held_claim
  | Working
  | Awaiting_review of string
  | Returned_for_correction of string
  | Return_unconfirmed

type assignments =
  | Assigned of (Keeper_id.Task_id.t * assignment) list
  | Conflicting_rows

type backlog_revision =
  { version : int
  ; assignments : assignments
  }

type backlog_snapshot =
  { unclaimed_count : int
  ; claimable_tasks : claimable_task_identity list
  ; revision : backlog_revision option
  }

let empty_backlog_snapshot =
  { unclaimed_count = 0
  ; claimable_tasks = []
  ; revision = None
  }
;;

(* Task owners are exact persisted actor names, as in
   Workspace_task_classify.same_task_actor. No name aliases. *)
module Assignees = Map.Make (String)

type task_index =
  { todo_count : int
  ; claim_candidates : (Masc_domain.task * Keeper_id.Task_id.t) list
  ; assignments_for : string -> assignments
  }

let assignments_for by_assignee name =
  match Assignees.find_opt name by_assignee with
  | Some assignments -> assignments
  | None -> Assigned []
;;

(* Check identities once per decoded list, including terminal rows. A
   duplicate invalidates counts for the owners it touches, in either order.
   Only the immutable projection is shared across observation domains. *)
let index_tasks tasks =
  let repeated = Hashtbl.create 0 in
  (* The claim path requires a unique target. Restore the original order
     while leaving out IDs that collide with any other status. *)
  let unique_candidate acc (((task : Masc_domain.task), _) as row) =
    if Hashtbl.find repeated task.id then acc else row :: acc
  in
  let rec collect todo_count candidates assigned = function
    | [] -> Ok (todo_count, List.fold_left unique_candidate [] candidates, assigned)
    | (task : Masc_domain.task) :: rest ->
      let open Result.Syntax in
      let* task_id = Keeper_id.Task_id.of_string task.id in
      Hashtbl.replace repeated task.id (Hashtbl.mem repeated task.id);
      let assign assignee state =
        collect todo_count candidates ((task_id, assignee, state) :: assigned) rest
      in
      (match task.task_status with
       | Todo ->
         let candidates =
           if Workspace_task_schedule.task_is_claim_pool_candidate task
           then (task, task_id) :: candidates
           else candidates
         in
         collect (todo_count + 1) candidates assigned rest
       | Claimed { assignee; _ } -> assign assignee Held_claim
       | InProgress { assignee; _ } -> assign assignee Working
       | AwaitingVerification { assignee; verification_id; _ } ->
         assign assignee (Awaiting_review verification_id)
       | Done _ | Cancelled _ -> collect todo_count candidates assigned rest)
  in
  let add by_assignee (id, assignee, state) =
    let assignments =
      match assignments_for by_assignee assignee with
      | Conflicting_rows -> Conflicting_rows
      | Assigned rows ->
        if Hashtbl.find repeated (Keeper_id.Task_id.to_string id)
        then Conflicting_rows
        else Assigned ((id, state) :: rows)
    in
    Assignees.add assignee assignments by_assignee
  in
  let open Result.Syntax in
  let* todo_count, claim_candidates, assigned = collect 0 [] [] tasks in
  let by_assignee = List.fold_left add Assignees.empty assigned in
  Ok { todo_count; claim_candidates; assignments_for = assignments_for by_assignee }
;;

(* The backlog store hands back the same decoded record while the file is
   unchanged ([Workspace_backlog] caches by mtime and size), so the task list
   is physically shared across observations. Validating every task id again
   on each of them, a regex per task, was 2-3% of the main thread on a live
   keeper (RFC main-domain-scheduler-latency section 8.8). One entry: the
   last list seen and what it parsed to. A different list, which is what a
   changed backlog produces, is parsed afresh. *)
let identities_memo
  : (Masc_domain.task list * (task_index, string) result) option Atomic.t
  =
  Atomic.make None
;;

let tasks_with_identities_memoized tasks =
  match Atomic.get identities_memo with
  | Some (seen, result) when seen == tasks -> result
  | Some _ | None ->
    (* A changed backlog: parse every task id again, on the domain pool when
       one is installed, so the regex per task does not run on the fiber. *)
    let result =
      Domain_pool_ref.submit_cpu_or_inline ~name:__FUNCTION__ (fun () -> index_tasks tasks)
    in
    Atomic.set identities_memo (Some (tasks, result));
    result
;;

let in_progress_goal_ids ~(config : Workspace.config) =
  Goal_store.list_goals_result config ()
  |> Result.map
       (List.filter_map (fun (goal : Goal_store.goal) ->
          if Goal_phase.admits_self_directed_progress goal.phase
          then Some goal.id
          else None))
;;

(* The in-progress Goals each Task is linked to: [active_goals] is the Goal
   read the observation already made, and the primary link registry is read
   here, the reader the turn's task context uses. [Error] when either is
   unreadable, so the caller marks every row unread instead of unlinked. The
   registry is read only when a Goal is in progress. *)
let active_goals_by_task ~(config : Workspace.config) ~active_goals =
  match active_goals with
  | Error unavailable -> Error (Goal_store.unavailable_to_string unavailable)
  | Ok goal_ids ->
    (match goal_ids with
     | [] -> Ok (fun ~task_id:(_ : string) -> [])
     | active_goal_ids ->
       Result.map
         (fun goals_by_task ~task_id ->
            Workspace_goal_index.goals_for_task goals_by_task ~task_id
            |> List.filter (fun goal_id -> List.exists (String.equal goal_id) active_goal_ids))
         (Workspace_goal_index.read_task_goal_map_authoritative_r config))
;;

let seconds_per_day = 86_400.0

(* The order the rows are shown in, which is not the order a claim without a
   task id picks in ([Workspace.claim_next_r]: priority, then oldest):

   1. Tasks linked to an in-progress Goal. A Goal is what the operator and
      the Keepers declared they are advancing now.
   2. The author's priority.
   3. Newest first, so a Task a turn just added is not behind every older
      sibling of its priority (#29101).
   4. Task id.

   Measured on one fleet backlog on 2026-11-12, 465 claimable Tasks of which
   84 were linked to an in-progress Goal: the first ten rows of the claim
   order were 28 to 66 days old and one of them was Goal-linked; the first
   ten rows of this order were 6 to 14 days old and all ten were Goal-linked.

   A Task whose [created_at] does not parse sorts after the ones that do
   within its priority. Its age is [Created_at_unreadable], not zero. When the
   Goal links cannot be read every row is [Goal_links_unread] and step 1 does
   not apply. *)
let claimable_rows ~(config : Workspace.config) ~keeper_name ~active_goals ~now = function
  | [] -> []
  | claimable ->
    let goal_links_of =
      match active_goals_by_task ~config ~active_goals with
      | Ok active_goals -> fun ~task_id -> Active_goals (active_goals ~task_id)
      | Error detail ->
        Log.Keeper.warn ~keeper_name "claimable tasks: Goal links unreadable: %s" detail;
        fun ~task_id:(_ : string) -> Goal_links_unread
    in
    let goal_rank (row : claimable_task_identity) =
      match row.goal_links with
      | Active_goals (_ :: _) -> 0
      | Active_goals [] | Goal_links_unread -> 1
    in
    let newest_first left right =
      match left, right with
      | Some left, Some right -> Float.compare right left
      | Some _, None -> -1
      | None, Some _ -> 1
      | None, None -> 0
    in
    claimable
    |> List.map (fun ((task : Masc_domain.task), task_id) ->
      let created = Masc_domain.parse_iso8601_opt task.created_at in
      ( created
      , { task_id
        ; priority = task.priority
        ; age =
            (match created with
             | Some created ->
               Age_days (int_of_float (Float.floor ((now -. created) /. seconds_per_day)))
             | None -> Created_at_unreadable)
        ; returns = task.cycle_count
        ; goal_links = goal_links_of ~task_id:task.id
        } ))
    |> List.sort (fun (left_created, left) (right_created, right) ->
      match Int.compare (goal_rank left) (goal_rank right) with
      | 0 ->
        (match Int.compare left.priority right.priority with
         | 0 ->
           (match newest_first left_created right_created with
            | 0 ->
              String.compare
                (Keeper_id.Task_id.to_string left.task_id)
                (Keeper_id.Task_id.to_string right.task_id)
            | order -> order)
         | order -> order)
      | order -> order)
    |> List.map snd
;;

(* Acknowledging a notification does not resolve a rejection. Read the
   current relation from this snapshot, never from the cached Task list,
   the last wake or a predecessor retained across release. *)
let with_current_returns (backlog : Masc_domain.backlog) assignments =
  match assignments, backlog.pending_completion_rejections, backlog.delivered_completion_rejections with
  | Conflicting_rows, _, _ | Assigned [], _, _ | Assigned _, [], [] -> assignments
  | Assigned rows, _, _ ->
    let resolve ((id, state) as row) =
      match state with
      | Held_claim | Awaiting_review _ -> row
      | Working | Returned_for_correction _ | Return_unconfirmed ->
        let task_id = Keeper_id.Task_id.to_string id in
        match Workspace_task_rejection_outbox.current_rejection backlog ~task_id with
        | Ok None -> id, Working
        | Ok (Some item) -> id, Returned_for_correction item.verification_id
        | Error _ -> id, Return_unconfirmed
    in
    Assigned (List.map resolve rows)
;;

(** Read one authoritative backlog snapshot. Counts, claimable rows, and
    revision are projected from the same primary read. *)
let read_backlog_snapshot ~(config : Workspace.config) ~(meta : keeper_meta) ~active_goals
  : backlog_snapshot
  =
  try
    match Workspace.read_backlog_observation_with_source_r config with
    | Error message ->
      Otel_metric_store.inc_counter
        Keeper_metrics.(to_string ObservationQueryFailures)
        ~labels:
          [ ( "operation"
            , Runtime_observation_query_operation.(to_label Read_backlog_snapshot) )
          ]
        ();
      Log.Keeper.warn "read_backlog_snapshot: backlog read failed: %s" message;
      empty_backlog_snapshot
    | Ok { Workspace.recovered_from = Some recovery; _ } ->
      Otel_metric_store.inc_counter
        Keeper_metrics.(to_string ObservationQueryFailures)
        ~labels:
          [ ( "operation"
            , Runtime_observation_query_operation.(to_label Read_backlog_snapshot) )
          ]
        ();
      Log.Keeper.warn
        "read_backlog_snapshot: recovery snapshot is non-authoritative: %s"
        recovery.primary_error;
      empty_backlog_snapshot
    | Ok { Workspace.observed_backlog = backlog; recovered_from = None } ->
    (match tasks_with_identities_memoized backlog.tasks with
     | Error reason ->
       Otel_metric_store.inc_counter
         Keeper_metrics.(to_string ObservationQueryFailures)
         ~labels:
           [ ( "operation"
             , Runtime_observation_query_operation.(to_label Read_backlog_snapshot) )
           ]
         ();
       Log.Keeper.warn
         "read_backlog_snapshot: invalid task identity: %s"
         reason;
       empty_backlog_snapshot
     | Ok index ->
       let assignments = with_current_returns backlog (index.assignments_for meta.name) in
       let claimable_tasks =
         claimable_rows
           ~config
           ~keeper_name:meta.name
           ~active_goals
           ~now:(Time_compat.now ())
           index.claim_candidates
       in
       { unclaimed_count = index.todo_count
       ; claimable_tasks
       ; revision = Some { version = backlog.version; assignments }
       })
  with
  | Eio.Cancel.Cancelled _ as e -> raise e
  | ex ->
    Otel_metric_store.inc_counter
      Keeper_metrics.(to_string ObservationQueryFailures)
      ~labels:
        [ ( "operation"
          , Runtime_observation_query_operation.(to_label Read_backlog_snapshot) )
        ]
      ();
    Log.Keeper.warn "read_backlog_snapshot failed: %s" (Printexc.to_string ex);
    raise ex
;;

(* Ownership alone cannot disambiguate two rows with different assignees.
   Check the other IDs together, against every status in this same snapshot. *)
let other_held_ids ~config ~keeper_name ~current_id backlog =
  let held =
    Workspace_task.active_owned_task_ids_for_agent config ~agent_name:keeper_name backlog
  in
  match List.partition (String.equal current_id) held with
  | [], _ -> None
  | _ :: _, [] -> Some []
  | _ :: _, (_ :: _ as candidates) ->
    Workspace_task_id.unique_task_ids_in ~candidates backlog.tasks
    |> List.filter_map (fun id -> Keeper_id.Task_id.of_string id |> Result.to_option)
    |> Option.some
;;

(** Resolve the keeper's claimed task to a source-preserving observation. *)
let read_current_task ~(config : Workspace.config) ~(meta : keeper_meta)
  : current_task_observation
  =
  match meta.current_task_id with
  | None -> No_current_task
  | Some task_id ->
    let record_unavailable error =
      Otel_metric_store.inc_counter
        Keeper_metrics.(to_string ObservationQueryFailures)
        ~labels:
          [ ( "operation"
            , Runtime_observation_query_operation.(to_label Read_current_task) )
          ]
        ();
      Log.Keeper.warn
        "read_current_task unavailable task_id=%s: %s"
        (Keeper_id.Task_id.to_string task_id)
        error
    in
    try
      match Workspace.read_backlog_observation_with_source_r config with
      | Error message ->
        record_unavailable message;
        Current_task_unavailable { task_id; error = message }
      | Ok { Workspace.observed_backlog = backlog; recovered_from = None } ->
        let task_id_string = Keeper_id.Task_id.to_string task_id in
        (match Workspace_task_lifecycle.find_for_update ~task_id:task_id_string backlog.tasks with
         | Error reason ->
           let error = Masc_domain.masc_error_to_string reason in
           record_unavailable error;
           Current_task_unavailable { task_id; error }
         | Ok (Some task) ->
           let other_held_ids =
             other_held_ids ~config ~keeper_name:meta.name ~current_id:task_id_string backlog
           in
           Current_task { task; other_held_ids }
         | Ok None -> Current_task_missing { task_id; recovery = None })
      | Ok
          { Workspace.observed_backlog = backlog
          ; recovered_from = Some recovery
          } ->
        let task_id_string = Keeper_id.Task_id.to_string task_id in
        (match
           List.find_opt
             (fun (t : Masc_domain.task) -> String.equal t.id task_id_string)
             backlog.tasks
         with
         | Some task -> Recovered_current_task { task; recovery }
         | None -> Current_task_missing { task_id; recovery = Some recovery })
    with
    | Eio.Cancel.Cancelled _ as e -> raise e
    | ex ->
      let rendered = Printexc.to_string ex in
      record_unavailable rendered;
      raise ex
;;

(** Count live keeper fibers for keeper world state.

    Keepers do not write the legacy [.masc/agents/] registry.  That registry may
    be empty while keepers are running normally, so keeper observations must use
    the live keeper registry instead. *)
let count_running_keeper_fibers ~(config : Workspace.config) : int =
  try Keeper_registry.count_running ~base_path:config.base_path () with
  | Eio.Cancel.Cancelled _ as e -> raise e
  | ex ->
    Otel_metric_store.inc_counter
      Keeper_metrics.(to_string ObservationQueryFailures)
      ~labels:
        [
          ( "operation",
            Runtime_observation_query_operation.(
              to_label Count_running_keeper_fibers) );
        ]
      ();
    Log.Keeper.warn "count_running_keeper_fibers failed: %s" (Printexc.to_string ex);
    0
;;

(** Seconds since the keeper's last turn of any channel, or since it was
    created when it has not run one. *)
let compute_idle_seconds ~(meta : keeper_meta) : int =
  let now_ts = Time_compat.now () in
  let created_ts =
    Workspace_resilience.Time.parse_iso8601_opt meta.created_at |> Option.value ~default:0.0
  in
  let activity_ts = max created_ts meta.runtime.usage.last_turn_ts in
  if activity_ts <= 0.0 then 0 else int_of_float (max 0.0 (now_ts -. activity_ts))
;;
