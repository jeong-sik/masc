module StringMap = Map.Make (String)
module StringSet = Set.Make (String)
open Graphql_goal_activity

type criterion_review_view =
  | Criterion_review_unavailable of string
  | Criterion_review_unchecked
  | Criterion_review_pending of string option
  | Criterion_review_dispatching
  | Criterion_review_execution_unknown of string
  | Criterion_review_judgment_pending
  | Criterion_review_deferred of string option
  | Criterion_review_superseded
  | Criterion_review_viable of string
  | Criterion_review_needs_revision of string

type awaiting_timing_view = {
  creation_to_proof_seconds : float option;
  proven_at : string option;
}

type confirmed_timing_view = {
  creation_to_proof_seconds : float option;
  proof_to_confirmation_seconds : float option;
}

type confirmation_timing_view =
  | Timing_awaiting_operator of awaiting_timing_view
  | Timing_confirmed of confirmed_timing_view

type proof_pending_view = {
  request_id : string;
  requested_at : string;
  criterion : Goal_store.criterion;
}

type proof_proven_view = {
  verdict : Goal_verification.verdict;
  timing : confirmation_timing_view option;
}

type proof_refuted_view = {
  verdict : Goal_verification.verdict;
  reason : string option;
}

type human_confirmed_view = {
  verdict : Goal_verification.verdict;
  operator_id : string;
  confirmed_at : string;
  timing : confirmation_timing_view option;
}

type verification_record_view = {
  goal : Goal_store.goal;
  record : Goal_verification.record;
}

type goal_linked_task_summary_view = {
  total : int;
  done_count : int;
  awaiting_verification : int;
  archived : int;
}

type linked_tasks_view = {
  summary : goal_linked_task_summary_view;
  last_transitions : string list;
  linked_keeper_names : string list;
  responsible_keeper_names : string list;
}

type goal_links_entry = {
  backlog_tasks : Masc_domain.task list;
  linked_tasks : (linked_tasks_view, string) result;
  linked_approvals : Yojson.Safe.t list;
  pending_approval_count : int;
}

type goal_links_table = {
  (* Why the Keeper names could not be read. Every [linked_keeper_names] is
     empty then. *)
  keeper_names_unread : string option;
  entries : goal_links_entry StringMap.t;
}

type goal_task_links_unavailable_view = {
  detail : string;
  goals : Goal_store.goal list;
}

type memoized_tasks = {
  mt_tasks : Masc_domain.task list;
  mt_by_id : Masc_domain.task StringMap.t;
  mt_unanswered_by_task_id : Workspace.unanswered_rejection StringMap.t;
}

let load_tasks_uncached (config : Workspace_utils.config) :
    (memoized_tasks, string) result =
  Domain_pool_ref.submit_io_or_inline ~name:__FUNCTION__ (fun () ->
      if not (Workspace.is_initialized config) then
        Ok
          {
            mt_tasks = [];
            mt_by_id = StringMap.empty;
            mt_unanswered_by_task_id = StringMap.empty;
          }
      else
        Result.map
          (fun (b : Masc_domain.backlog) ->
            let mt_by_id =
              List.fold_left
                (fun acc (t : Masc_domain.task) -> StringMap.add t.id t acc)
                StringMap.empty b.tasks
            in
            let mt_unanswered_by_task_id =
              let with_pending =
                List.fold_left
                  (fun acc (r : Masc_domain.pending_completion_rejection) ->
                    StringMap.add r.task_id
                      (Workspace.Rejection_awaiting_delivery r) acc)
                  StringMap.empty b.pending_completion_rejections
              in
              List.fold_left
                (fun acc (r : Masc_domain.pending_completion_rejection) ->
                  StringMap.add r.task_id (Workspace.Rejection_delivered r) acc)
                with_pending b.delivered_completion_rejections
            in
            { mt_tasks = b.tasks; mt_by_id; mt_unanswered_by_task_id })
          (Workspace_backlog.read_backlog_observation_r config))

(* ------------------------------------------------------------------------- *)
(* Per-request lazy ledger projections                                       *)
(* ------------------------------------------------------------------------- *)

let project_criterion_review records =
  match records with
  | Error err ->
      let detail = Goal_criterion_review.error_to_string err in
      fun _goal -> Criterion_review_unavailable detail
  | Ok rows ->
      let lookup = Goal_criterion_review.current_lookup rows in
      fun (goal : Goal_store.goal) ->
        (match lookup goal with
         | None -> Criterion_review_unchecked
         | Some record ->
             (match record.phase with
              | Goal_criterion_review.Pending detail -> Criterion_review_pending detail
              | Goal_criterion_review.Dispatching _ -> Criterion_review_dispatching
              | Goal_criterion_review.Execution_unknown { detail; _ } ->
                  Criterion_review_execution_unknown detail
              | Goal_criterion_review.Judged _ -> Criterion_review_judgment_pending
              | Goal_criterion_review.Deferred receipt ->
                  Criterion_review_deferred receipt.result.fallback_reason
              | Goal_criterion_review.Superseded _ -> Criterion_review_superseded
              | Goal_criterion_review.Reviewed receipt -> (
                  match receipt.result.verdict with
                  | Some (Task.Anti_rationalization.Approve reason) ->
                      Criterion_review_viable reason
                  | Some (Task.Anti_rationalization.Reject { reason; flaws = _ }) ->
                      Criterion_review_needs_revision reason
                  | None ->
                      Criterion_review_deferred receipt.result.fallback_reason)))

let project_verification config =
  match
    Domain_pool_ref.submit_io_or_inline ~name:__FUNCTION__ (fun () ->
        Goal_verification.load_records_by_goal_id_authoritative config)
  with
  | Error detail -> fun _goal -> Error detail
  | Ok by_id ->
      fun (goal : Goal_store.goal) ->
        let record =
          match Goal_store.Goal_id_map.find_opt goal.id by_id with
          | Some r -> r
          | None -> Goal_verification.default_record ~goal_id:goal.id
        in
        Ok { goal; record }

let empty_goal_links_entry =
  {
    backlog_tasks = [];
    linked_tasks =
      Ok
        {
          summary = { total = 0; done_count = 0; awaiting_verification = 0; archived = 0 };
          last_transitions = [];
          linked_keeper_names = [];
          responsible_keeper_names = [];
        };
    linked_approvals = [];
    pending_approval_count = 0;
  }

let links_for_goal (table : goal_links_table) (goal_id : string) =
  match StringMap.find_opt goal_id table.entries with
  | Some entry -> entry
  | None -> empty_goal_links_entry

let summarize_linked_tasks ~backlog_tasks ~archived_tasks :
    goal_linked_task_summary_view =
  let total, done_count, awaiting_verification =
    List.fold_left
      (fun (total, done_count, awaiting) (task : Masc_domain.task) ->
        match task.task_status with
        | Masc_domain.Done _ -> (total + 1, done_count + 1, awaiting)
        | Masc_domain.AwaitingVerification _ ->
            (total + 1, done_count, awaiting + 1)
        | Masc_domain.Todo | Masc_domain.Claimed _ | Masc_domain.InProgress _
        | Masc_domain.Cancelled _ ->
            (total + 1, done_count, awaiting))
      (0, 0, 0)
      (backlog_tasks @ archived_tasks)
  in
  { total; done_count; awaiting_verification; archived = List.length archived_tasks }

type linked_task =
  | In_backlog of Masc_domain.task
  | In_archive of Masc_domain.task
  | Unread of string

(* The linked Tasks that [by_id], one read of the backlog, does not hold. The
   lookup is the one a Task node uses: it reads the archive after the backlog,
   and the backlog once more when both miss, so a Task on its way between the
   two is found. A link can outlive its Task, or be written just before it.
   Such a link names no Task, so it adds none. A Task that cannot be read is
   kept as [Unread]: its Goals cannot be counted, and the others still can. *)
let linked_tasks_not_in config ~by_id goals_by_task =
  let inspect = Workspace_query.task_inspector config in
  Workspace_goal_index.Task_id_map.fold
    (fun task_id goal_ids found ->
      if StringMap.mem task_id by_id then found
      else
        match inspect ~task_id with
        | Ok (Workspace_query.Inspected_task { task; location = Workspace_query.Task_backlog }) ->
            (In_backlog task, goal_ids) :: found
        | Ok (Workspace_query.Inspected_task { task; location = Workspace_query.Task_archive }) ->
            (In_archive task, goal_ids) :: found
        | Ok (Workspace_query.Task_unobserved | Workspace_query.Task_deletion_recorded _) ->
            found
        | Error detail ->
            (Unread (Printf.sprintf "linked task %s: %s" task_id detail), goal_ids) :: found)
    goals_by_task []

let by_goal_id goals_of items =
  List.fold_left
    (fun acc item ->
      StringSet.fold
        (fun goal_id inner ->
          let existing = Option.value ~default:[] (StringMap.find_opt goal_id inner) in
          StringMap.add goal_id (item :: existing) inner)
        (StringSet.of_list (goals_of item))
        acc)
    StringMap.empty items
  |> StringMap.map List.rev

let approval_goal_ids approval_json =
  let ids = Json_util.get_string_list approval_json "goal_ids" in
  let all_ids =
    match Json_util.get_string approval_json "goal_id" with
    | Some pending_goal_id -> pending_goal_id :: ids
    | None -> ids
  in
  StringSet.of_list all_ids

let project_goal_links config pending_approvals_lookup load_tasks =
  match Lazy.force pending_approvals_lookup with
  | Error err ->
      Error (Keeper_approval_queue_result.storage_error_to_string err)
  | Ok pending_approvals ->
      Domain_pool_ref.submit_io_or_inline ~name:__FUNCTION__ (fun () ->
          let open Result.Syntax in
          let* goals_by_task =
            Workspace_goal_index.read_task_goal_map_authoritative_r config
          in
          let+ (mt : memoized_tasks) = load_tasks () in
          let found_elsewhere =
            linked_tasks_not_in config ~by_id:mt.mt_by_id goals_by_task
          in
          let snapshot_tasks =
            List.map
              (fun (task : Masc_domain.task) ->
                ( In_backlog task
                , Workspace_goal_index.goals_for_task goals_by_task ~task_id:task.id ))
              mt.mt_tasks
          in
          let linked_by_goal_id =
            by_goal_id snd (snapshot_tasks @ found_elsewhere)
            |> StringMap.map (List.map fst)
          in
          let approvals_by_goal_id =
            by_goal_id
              (fun approval_json -> StringSet.elements (approval_goal_ids approval_json))
              pending_approvals
          in
          let keeper_names, keeper_names_unread =
            match Keeper_meta_store.keeper_names_result config with
            | Ok names -> (names, None)
            | Error detail ->
                Log.Keeper.warn "graphql goals: keeper names unread: %s" detail;
                ([], Some detail)
          in
          let keeper_name_set = StringSet.of_list keeper_names in
          let keepers_named_by actor_of tasks =
            List.filter_map
              (fun (task : Masc_domain.task) -> actor_of task.task_status)
              tasks
            |> StringSet.of_list
            |> StringSet.inter keeper_name_set
            |> StringSet.elements
          in
          let entry linked linked_approvals =
            let backlog_tasks =
              List.filter_map
                (function In_backlog task -> Some task | In_archive _ | Unread _ -> None)
                linked
            in
            let archived_tasks =
              List.filter_map
                (function In_archive task -> Some task | In_backlog _ | Unread _ -> None)
                linked
            in
            let unread =
              List.find_map
                (function Unread detail -> Some detail | In_backlog _ | In_archive _ -> None)
                linked
            in
            let linked_tasks =
              match unread with
              | Some detail -> Error detail
              | None ->
                  let tasks = backlog_tasks @ archived_tasks in
                  Ok
                    {
                      summary = summarize_linked_tasks ~backlog_tasks ~archived_tasks;
                      last_transitions = List.map Masc_domain.task_last_transition_at tasks;
                      linked_keeper_names =
                        keepers_named_by Masc_domain.task_performer_of_status tasks;
                      responsible_keeper_names =
                        keepers_named_by Masc_domain.task_assignee_of_status tasks;
                    }
            in
            {
              backlog_tasks;
              linked_tasks;
              linked_approvals;
              pending_approval_count = List.length linked_approvals;
            }
          in
          let entries =
            StringMap.merge
              (fun _goal_id linked approvals ->
                match linked, approvals with
                | None, None -> None
                | (Some _ | None), (Some _ | None) ->
                    Some
                      (entry
                         (Option.value ~default:[] linked)
                         (Option.value ~default:[] approvals)))
              linked_by_goal_id approvals_by_goal_id
          in
          { keeper_names_unread; entries })

let project_goal_activity config goal_links_lookup =
  match Lazy.force goal_links_lookup with
  | Error detail -> Ok (fun _goal -> Activity_unavailable detail)
  | Ok table ->
      let now_ts = Time_compat.now () in
      (* What a Keeper does now is activity of the Goals it owes work to, not of
         every Goal it once finished a Task for. Load the latest receipt and
         decision event of those Keepers together off the main Eio domain. *)
      let responsible_keeper_names =
        StringMap.fold
          (fun _ (entry : goal_links_entry) acc ->
            match entry.linked_tasks with
            | Error _ -> acc
            | Ok linked ->
                List.fold_left (fun s k -> StringSet.add k s) acc linked.responsible_keeper_names)
          table.entries StringSet.empty
        |> StringSet.elements
      in
      let activity_by_keeper =
        match responsible_keeper_names with
        | [] -> StringMap.empty
        | _ :: _ ->
            Domain_pool_ref.submit_io_or_inline ~name:__FUNCTION__ (fun () ->
                List.fold_left
                  (fun acc keeper_name ->
                    let receipt = Keeper_execution_receipt.latest_json config keeper_name in
                    let decision =
                      Keeper_runtime_trust_snapshot.latest_activity ~config ~keeper_name
                    in
                    match keeper_event ~receipt ~decision with
                    | Some event -> StringMap.add keeper_name event acc
                    | None -> acc)
                  StringMap.empty responsible_keeper_names)
      in
      let lookup (goal : Goal_store.goal) =
        let entry = links_for_goal table goal.id in
        match entry.linked_tasks with
        | Error detail -> Activity_unavailable detail
        | Ok linked ->
            let runtime =
              List.filter_map
                (fun name -> StringMap.find_opt name activity_by_keeper)
                linked.responsible_keeper_names
            in
            project_activity ~now_ts ~updated_at:goal.updated_at
              ~tasks:linked.last_transitions ~approvals:entry.linked_approvals ~runtime
      in
      Ok lookup

let ordered_seconds start finish =
  match start, finish with
  | Some first, Some last when first <= last -> Some (last -. first)
  | _ -> None

let timing_for_proven ~(goal : Goal_store.goal)
    (verdict : Goal_verification.verdict) =
  match verdict.outcome with
  | Goal_verification.Refuted _ -> None
  | Goal_verification.Proven ->
      (match goal.phase with
       | Goal_phase.Awaiting_confirmation ->
           let created = Masc_domain.parse_iso8601_opt goal.created_at in
           let proven = Masc_domain.parse_iso8601_opt verdict.recorded_at in
           let proven_at =
             match created, proven with
             | Some first, Some proof when proof < first -> None
             | None, Some _ | Some _, Some _ -> Some verdict.recorded_at
             | None, None | Some _, None -> None
           in
           Some
             (Timing_awaiting_operator
                {
                  creation_to_proof_seconds = ordered_seconds created proven;
                  proven_at;
                })
       | Goal_phase.Executing
       | Goal_phase.Verifying
       | Goal_phase.Completed
       | Goal_phase.Dropped
       | Goal_phase.Paused _
       | Goal_phase.Blocked _ -> None)

let timing_for_confirmed ~(goal : Goal_store.goal)
    (verdict : Goal_verification.verdict)
    (confirmation : Goal_verification.confirmation) =
  match verdict.outcome with
  | Goal_verification.Refuted _ -> None
  | Goal_verification.Proven ->
      (match goal.phase with
       | Goal_phase.Completed ->
           let times =
             Goal_verification.confirmed_intervals ~goal verdict confirmation
           in
           Some
             (Timing_confirmed
                {
                  creation_to_proof_seconds = times.creation_to_proof_seconds;
                  proof_to_confirmation_seconds =
                    times.proof_to_confirmation_seconds;
                })
       | Goal_phase.Executing
       | Goal_phase.Verifying
       | Goal_phase.Awaiting_confirmation
       | Goal_phase.Dropped
       | Goal_phase.Paused _
       | Goal_phase.Blocked _ -> None)
