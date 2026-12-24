module Schema = Gql_field_error.Schema
module Arg = Schema.Arg
module StringMap = Map.Make (String)

let planning_cache_ttl_s = 60.0

(* ------------------------------------------------------------------------- *)
(* Internal projection records                                               *)
(* ------------------------------------------------------------------------- *)

type task_backlog_counts = {
  todo : int;
  claimed : int;
  in_progress : int;
  awaiting_verification : int;
  done_count : int;
  cancelled : int;
}

type planning_snapshot = {
  generated_at : string;
  goals : Goal_store.goal list;
  rollup : Goal_store.rollup;
  task_backlog : task_backlog_counts;
}

type cached_entry = {
  cached_at : float;
  pc_entry_id : int;
  snapshot : planning_snapshot;
}

type goals_snapshot = {
  generated_at : string;
  goals : Goal_store.goal list;
  pending_approvals_total : int;
  rollup : Goal_store.rollup;
}

(* ------------------------------------------------------------------------- *)
(* Lock-free domain value cache (invalidated on Goal / Task mutations)       *)
(* ------------------------------------------------------------------------- *)

type planning_cache_state = {
  pc_gen : int;
  pc_entries : cached_entry StringMap.t;
}

let planning_cache : planning_cache_state Atomic.t =
  Atomic.make { pc_gen = 0; pc_entries = StringMap.empty }

let rec atomic_update_cache_committed f =
  let cur = Atomic.get planning_cache in
  match f cur with
  | None -> false
  | Some next ->
      if Atomic.compare_and_set planning_cache cur next then true
      else atomic_update_cache_committed f

let invalidate_planning_cache ?base_path () =
  ignore
    (atomic_update_cache_committed (fun cur ->
         let pc_entries =
           match base_path with
           | None -> StringMap.empty
           | Some path -> StringMap.remove path cur.pc_entries
         in
         Some { pc_gen = cur.pc_gen + 1; pc_entries }))

let compute_task_backlog_counts (tasks : Masc_domain.task list) :
    task_backlog_counts =
  List.fold_left
    (fun acc (task : Masc_domain.task) ->
      match task.task_status with
      | Masc_domain.Todo -> { acc with todo = acc.todo + 1 }
      | Masc_domain.Claimed _ -> { acc with claimed = acc.claimed + 1 }
      | Masc_domain.InProgress _ ->
          { acc with in_progress = acc.in_progress + 1 }
      | Masc_domain.AwaitingVerification _ ->
          { acc with awaiting_verification = acc.awaiting_verification + 1 }
      | Masc_domain.Done _ -> { acc with done_count = acc.done_count + 1 }
      | Masc_domain.Cancelled _ -> { acc with cancelled = acc.cancelled + 1 })
    {
      todo = 0;
      claimed = 0;
      in_progress = 0;
      awaiting_verification = 0;
      done_count = 0;
      cancelled = 0;
    }
    tasks

let compute_task_backlog config =
  compute_task_backlog_counts (Workspace.get_tasks_safe config)

let load_planning_cached (config : Workspace_utils.config) =
  let now = Time_compat.now () in
  let base_path = config.base_path in
  let state = Atomic.get planning_cache in
  match StringMap.find_opt base_path state.pc_entries with
  | Some entry
    when now >= entry.cached_at && now -. entry.cached_at <= planning_cache_ttl_s ->
      Ok
        ( entry.snapshot,
          Some
            (Graphql_request_context.Stamp_planning
               { base_path; gen = state.pc_gen; entry_id = entry.pc_entry_id }) )
  | Some _ | None ->
      let start_gen = state.pc_gen in
      let read_started_at = Time_compat.now () in
      (match
         Domain_pool_ref.submit_io_or_inline ~name:__FUNCTION__ (fun () ->
             match Goal_store.list_goals_result config () with
             | Error unavailable -> Error unavailable
             | Ok goals -> Ok (goals, compute_task_backlog config))
       with
       | Error unavailable ->
           invalidate_planning_cache ~base_path ();
           Error unavailable
       | Ok (goals, task_backlog) ->
           let snapshot : planning_snapshot =
             {
               generated_at = Masc_domain.now_iso ();
               goals;
               rollup = Goal_store.compute_rollup goals;
               task_backlog;
             }
           in
           let entry_id = Graphql_request_context.next_backing_entry_id () in
           let committed =
             atomic_update_cache_committed (fun cur ->
                 if cur.pc_gen <> start_gen then None
                 else
                   match StringMap.find_opt base_path cur.pc_entries with
                   | Some existing when existing.cached_at > read_started_at ->
                       None
                   | Some _ | None ->
                       Some
                         {
                           pc_gen = cur.pc_gen;
                           pc_entries =
                             StringMap.add base_path
                               {
                                 cached_at = read_started_at;
                                 pc_entry_id = entry_id;
                                 snapshot;
                               }
                               cur.pc_entries;
                         })
           in
           let stamp =
             if committed then
               Some (Graphql_request_context.Stamp_planning { base_path; gen = start_gen; entry_id })
             else None
           in
           Ok (snapshot, stamp))

type tasks_snapshot = {
  ts_generated_at : string;
  ts_tasks : Masc_domain.task list;
  ts_backlog : task_backlog_counts;
}

let goal_rollup_typ =
  Schema.obj "GoalRollup"
    ~fields:
      [ Schema.field "activeCount"
          ~typ:(Schema.non_null Schema.int)
          ~args:Arg.[]
          ~resolve:(fun _ (r : Goal_store.rollup) -> r.active_count)
      ; Schema.field "verifyingCount"
          ~typ:(Schema.non_null Schema.int)
          ~args:Arg.[]
          ~resolve:(fun _ (r : Goal_store.rollup) -> r.verifying_count)
      ; Schema.field "awaitingConfirmationCount"
          ~typ:(Schema.non_null Schema.int)
          ~args:Arg.[]
          ~resolve:(fun _ (r : Goal_store.rollup) ->
            r.awaiting_confirmation_count)
      ; Schema.field "doneCount"
          ~typ:(Schema.non_null Schema.int)
          ~args:Arg.[]
          ~resolve:(fun _ (r : Goal_store.rollup) -> r.done_count)
      ; Schema.field "droppedCount"
          ~typ:(Schema.non_null Schema.int)
          ~args:Arg.[]
          ~resolve:(fun _ (r : Goal_store.rollup) -> r.dropped_count)
      ; Schema.field "pausedCount"
          ~typ:(Schema.non_null Schema.int)
          ~args:Arg.[]
          ~resolve:(fun _ (r : Goal_store.rollup) -> r.paused_count)
      ; Schema.field "blockedCount"
          ~typ:(Schema.non_null Schema.int)
          ~args:Arg.[]
          ~resolve:(fun _ (r : Goal_store.rollup) -> r.blocked_count)
      ]

let task_backlog_counts_typ =
  Schema.obj "TaskBacklogCounts"
    ~fields:
      [ Schema.field "todo"
          ~typ:(Schema.non_null Schema.int)
          ~args:Arg.[]
          ~resolve:(fun _ (t : task_backlog_counts) -> t.todo)
      ; Schema.field "claimed"
          ~typ:(Schema.non_null Schema.int)
          ~args:Arg.[]
          ~resolve:(fun _ (t : task_backlog_counts) -> t.claimed)
      ; Schema.field "inProgress"
          ~typ:(Schema.non_null Schema.int)
          ~args:Arg.[]
          ~resolve:(fun _ (t : task_backlog_counts) -> t.in_progress)
      ; Schema.field "awaitingVerification"
          ~typ:(Schema.non_null Schema.int)
          ~args:Arg.[]
          ~resolve:(fun _ (t : task_backlog_counts) -> t.awaiting_verification)
      ; Schema.field "done"
          ~typ:(Schema.non_null Schema.int)
          ~args:Arg.[]
          ~resolve:(fun _ (t : task_backlog_counts) -> t.done_count)
      ; Schema.field "cancelled"
          ~typ:(Schema.non_null Schema.int)
          ~args:Arg.[]
          ~resolve:(fun _ (t : task_backlog_counts) -> t.cancelled)
      ]

let goal_mirror_summary_typ =
  Schema.obj "GoalMirrorSummary"
    ~fields:
      [ Schema.field "status"
          ~typ:(Schema.non_null Graphql_goal_fields.goal_mirror_status_kind_typ)
          ~args:Arg.[]
          ~resolve:(fun _ (m : Goal_store.mirror_status) ->
            Graphql_goal_fields.mirror_status_kind_of m)
      ; Schema.field "goalCount"
          ~typ:Schema.int
          ~args:Arg.[]
          ~resolve:(fun _ (m : Goal_store.mirror_status) ->
            match m with
            | Goal_store.Mirror_decodes { goal_count; _ } -> Some goal_count
            | Goal_store.Mirror_absent | Goal_store.Mirror_unreadable _
            | Goal_store.Mirror_nonregular _ | Goal_store.Mirror_rejected _ ->
                None)
      ]

let goal_store_unavailable_typ =
  Schema.obj "GoalStoreUnavailable"
    ~fields:
      [ Schema.field "reason"
          ~typ:(Schema.non_null Graphql_goal_fields.goal_unavailable_reason_kind_typ)
          ~args:Arg.[]
          ~resolve:(fun _ (u : Goal_store.unavailable) ->
            Graphql_goal_fields.unavailable_reason_kind_of u.reason)
      ; Schema.field "field"
          ~typ:Schema.string
          ~args:Arg.[]
          ~resolve:(fun _ (u : Goal_store.unavailable) ->
            match u.reason with
            | Goal_store.Schema_rejected { field; _ } -> Some field
            | Goal_store.Missing_after_init | Goal_store.Unreadable _
            | Goal_store.Nonregular _ | Goal_store.Not_json _ ->
                None)
      ; Schema.field "file"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (u : Goal_store.unavailable) -> u.file)
      ; Schema.field "mirror"
          ~typ:(Schema.non_null goal_mirror_summary_typ)
          ~args:Arg.[]
          ~resolve:(fun _ (u : Goal_store.unavailable) -> u.mirror)
      ; Schema.field "resetStep"
          ~typ:(Schema.non_null Graphql_goal_fields.goal_reset_step_kind_typ)
          ~args:Arg.[]
          ~resolve:(fun _ (u : Goal_store.unavailable) ->
            Graphql_goal_fields.reset_step_kind_of u.reset_step)
      ]

let planning_snapshot_typ =
  Schema.obj "PlanningSnapshot"
    ~fields:
      [ Schema.field "generatedAt"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (s : planning_snapshot) -> s.generated_at)
      ; Schema.field "goals"
          ~typ:(Schema.non_null (Schema.list (Schema.non_null Graphql_entity_graph.goal_typ)))
          ~args:Arg.[]
          ~resolve:(fun _ (s : planning_snapshot) -> s.goals)
      ; Schema.field "rollup"
          ~typ:(Schema.non_null goal_rollup_typ)
          ~args:Arg.[]
          ~resolve:(fun _ (s : planning_snapshot) -> s.rollup)
      ; Schema.field "taskBacklog"
          ~typ:(Schema.non_null task_backlog_counts_typ)
          ~args:Arg.[]
          ~resolve:(fun _ (s : planning_snapshot) -> s.task_backlog)
      ]

let planning_result_typ : (Graphql_request_context.ctx, [ `PlanningResult ]) Schema.abstract_typ =
  Schema.union "PlanningResult"

let planning_as_snapshot =
  Schema.add_type planning_result_typ planning_snapshot_typ

let planning_as_unavailable =
  Schema.add_type planning_result_typ goal_store_unavailable_typ

let approval_queue_unavailable_typ =
  Schema.obj "ApprovalQueueUnavailable"
    ~fields:
      [ Schema.field "title"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (_ : Keeper_approval_queue_result.storage_error) ->
            Keeper_approval_queue_result.approval_queue_unavailable_title)
      ; Schema.field "operatorDetail"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (err : Keeper_approval_queue_result.storage_error) ->
            Keeper_approval_queue_result.storage_error_to_string err)
      ]

let goal_task_links_unavailable_typ =
  Schema.obj "GoalTaskLinksUnavailable"
    ~fields:
      [ Schema.field "detail"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (u : Graphql_goal_ledgers.goal_task_links_unavailable_view) -> u.Graphql_goal_ledgers.detail)
      ; Schema.field "goals"
          ~typ:(Schema.non_null (Schema.list (Schema.non_null Graphql_entity_graph.goal_typ)))
          ~args:Arg.[]
          ~resolve:(fun _ (u : Graphql_goal_ledgers.goal_task_links_unavailable_view) -> u.Graphql_goal_ledgers.goals)
      ]

let goals_snapshot_typ =
  Schema.obj "GoalsSnapshot"
    ~fields:
      [ Schema.field "generatedAt"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (s : goals_snapshot) -> s.generated_at)
      ; Schema.field "goals"
          ~typ:(Schema.non_null (Schema.list (Schema.non_null Graphql_entity_graph.goal_typ)))
          ~args:Arg.[]
          ~resolve:(fun _ (s : goals_snapshot) -> s.goals)
      ; Schema.field "pendingApprovalsTotal"
          ~typ:(Schema.non_null Schema.int)
          ~args:Arg.[]
          ~resolve:(fun _ (s : goals_snapshot) -> s.pending_approvals_total)
      ; Schema.field "rollup"
          ~typ:(Schema.non_null goal_rollup_typ)
          ~args:Arg.[]
          ~resolve:(fun _ (s : goals_snapshot) -> s.rollup)
      ]

let goals_result_typ : (Graphql_request_context.ctx, [ `GoalsResult ]) Schema.abstract_typ =
  Schema.union "GoalsResult"

let goals_as_approval_queue_unavailable =
  Schema.add_type goals_result_typ approval_queue_unavailable_typ

let goals_as_store_unavailable =
  Schema.add_type goals_result_typ goal_store_unavailable_typ

let goals_as_task_links_unavailable =
  Schema.add_type goals_result_typ goal_task_links_unavailable_typ

let goals_as_snapshot =
  Schema.add_type goals_result_typ goals_snapshot_typ

let tasks_snapshot_typ =
  Schema.obj "TasksSnapshot"
    ~fields:
      [ Schema.field "generatedAt"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (s : tasks_snapshot) -> s.ts_generated_at)
      ; Schema.field "currentTasks"
          ~doc:
            "The tasks a screen lists: those that have not ended, in backlog \
             order, then the latest ones that ended in the last day."
          ~typ:(Schema.non_null (Schema.list (Schema.non_null Graphql_entity_graph.task_typ)))
          ~args:Arg.[]
          ~resolve:(fun _ (s : tasks_snapshot) ->
            Task_visibility.listed
              (Task_visibility.current ~now:(Time_compat.now ()) s.ts_tasks))
      ; Schema.field "backlog"
          ~typ:(Schema.non_null task_backlog_counts_typ)
          ~args:Arg.[]
          ~resolve:(fun _ (s : tasks_snapshot) -> s.ts_backlog)
      ; Graphql_connections.keyset_connection_field
          ~doc:
            "Relay cursor connection over workspace backlog tasks, ordered \
             newest-first by (createdAt, taskId) with identity-anchored keyset \
             cursors; totalCount reflects this backlog snapshot."
          ~name:"tasksConnection" ~codec:Graphql_task_fields.task_key_codec
          ~key_of:Graphql_task_fields.task_connection_key
          ~map_node:Fun.id ~conn_typ:Graphql_entity_graph.task_connection_typ
          ~items:(fun (s : tasks_snapshot) -> s.ts_tasks)
      ]

let tasks_backlog_unavailable_typ =
  Schema.obj "TasksBacklogUnavailable"
    ~fields:
      [ Schema.field "detail"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (detail : string) -> detail)
      ]

let tasks_result_typ : (Graphql_request_context.ctx, [ `TasksResult ]) Schema.abstract_typ =
  Schema.union "TasksResult"

let tasks_as_snapshot = Schema.add_type tasks_result_typ tasks_snapshot_typ

let tasks_as_backlog_unavailable =
  Schema.add_type tasks_result_typ tasks_backlog_unavailable_typ
