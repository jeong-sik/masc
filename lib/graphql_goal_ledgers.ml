module StringMap = Map.Make (String)
module StringSet = Set.Make (String)
open Graphql_goal_activity

type criterion_review_payload = {
  request_id : string;
  criterion_revision : string;
  text : string option;
}

type criterion_review_view =
  | Criterion_review_unavailable of string
  | Criterion_review_unchecked
  | Criterion_review_pending of criterion_review_payload
  | Criterion_review_dispatching of criterion_review_payload
  | Criterion_review_execution_unknown of criterion_review_payload
  | Criterion_review_judgment_pending of criterion_review_payload
  | Criterion_review_deferred of criterion_review_payload
  | Criterion_review_superseded of criterion_review_payload
  | Criterion_review_viable of criterion_review_payload
  | Criterion_review_needs_revision of criterion_review_payload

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
  open_count : int;
  terminal : int;
  awaiting_verification : int;
  cancelled : int;
  unassigned : int;
}

type goal_links_entry = {
  linked_tasks : Masc_domain.task list;
  linked_approvals : Yojson.Safe.t list;
  summary : goal_linked_task_summary_view;
  pending_approval_count : int;
  linked_keeper_names : string list;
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
             let (Goal_store.Criterion { revision; _ }) = record.criterion in
             let base = record.request_id, revision in
             (match record.phase with
              | Goal_criterion_review.Pending detail ->
                  let request_id, criterion_revision = base in
                  Criterion_review_pending
                    { request_id; criterion_revision; text = detail }
              | Goal_criterion_review.Dispatching _ ->
                  let request_id, criterion_revision = base in
                  Criterion_review_dispatching
                    { request_id; criterion_revision; text = None }
              | Goal_criterion_review.Execution_unknown { detail; _ } ->
                  let request_id, criterion_revision = base in
                  Criterion_review_execution_unknown
                    { request_id; criterion_revision; text = Some detail }
              | Goal_criterion_review.Judged _ ->
                  let request_id, criterion_revision = base in
                  Criterion_review_judgment_pending
                    { request_id; criterion_revision; text = None }
              | Goal_criterion_review.Deferred receipt ->
                  let request_id, criterion_revision = base in
                  Criterion_review_deferred
                    {
                      request_id;
                      criterion_revision;
                      text = receipt.result.fallback_reason;
                    }
              | Goal_criterion_review.Superseded _ ->
                  let request_id, criterion_revision = base in
                  Criterion_review_superseded
                    { request_id; criterion_revision; text = None }
              | Goal_criterion_review.Reviewed receipt -> (
                  let request_id, criterion_revision = base in
                  match receipt.result.verdict with
                  | Some (Task.Anti_rationalization.Approve r) ->
                      Criterion_review_viable
                        { request_id; criterion_revision; text = Some r }
                  | Some (Task.Anti_rationalization.Reject { reason = r; flaws = _ }) ->
                      Criterion_review_needs_revision
                        { request_id; criterion_revision; text = Some r }
                  | None ->
                      Criterion_review_deferred
                        {
                          request_id;
                          criterion_revision;
                          text = receipt.result.fallback_reason;
                        })))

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
    linked_tasks = [];
    linked_approvals = [];
    summary =
      {
        total = 0;
        done_count = 0;
        open_count = 0;
        terminal = 0;
        awaiting_verification = 0;
        cancelled = 0;
        unassigned = 0;
      };
    pending_approval_count = 0;
    linked_keeper_names = [];
  }

let links_for_goal (table : goal_links_table) (goal_id : string) =
  match StringMap.find_opt goal_id table.entries with
  | Some entry -> entry
  | None -> empty_goal_links_entry

let summarize_linked_tasks (tasks : Masc_domain.task list) :
    goal_linked_task_summary_view =
  let total, done_count, open_count, terminal, awaiting, cancelled, unassigned =
    List.fold_left
      (fun (total, done_c, open_c, term_c, await_c, canc_c, unass_c)
           (task : Masc_domain.task) ->
        let assignee = Masc_domain.task_performer_of_status task.task_status in
        let done_c =
          if Masc_domain.task_status_is_done task.task_status then done_c + 1
          else done_c
        in
        let open_c, term_c =
          if Masc_domain.task_status_is_terminal task.task_status then
            (open_c, term_c + 1)
          else (open_c + 1, term_c)
        in
        let await_c =
          match task.task_status with
          | Masc_domain.AwaitingVerification _ -> await_c + 1
          | Masc_domain.Todo | Masc_domain.Claimed _
          | Masc_domain.InProgress _ | Masc_domain.Done _
          | Masc_domain.Cancelled _ ->
              await_c
        in
        let canc_c =
          match task.task_status with
          | Masc_domain.Cancelled _ -> canc_c + 1
          | Masc_domain.Todo | Masc_domain.Claimed _
          | Masc_domain.InProgress _ | Masc_domain.AwaitingVerification _
          | Masc_domain.Done _ ->
              canc_c
        in
        let unass_c =
          match assignee with None -> unass_c + 1 | Some _ -> unass_c
        in
        (total + 1, done_c, open_c, term_c, await_c, canc_c, unass_c))
      (0, 0, 0, 0, 0, 0, 0) tasks
  in
  {
    total;
    done_count;
    open_count;
    terminal;
    awaiting_verification = awaiting;
    cancelled;
    unassigned;
  }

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
          match Workspace_goal_index.read_goal_task_links_authoritative_r config with
          | Error detail -> Error detail
          | Ok goal_task_links -> (
              match load_tasks () with
              | Error detail -> Error detail
              | Ok (mt : memoized_tasks) ->
                  let tasks = mt.mt_tasks in
                  let task_goal_index =
                    Workspace_goal_index.build_task_goal_index ~goal_task_links ()
                  in
                  let tasks_by_goal_id =
                    List.fold_left
                      (fun acc (task : Masc_domain.task) ->
                        let goal_ids =
                          Option.value ~default:[]
                            (Hashtbl.find_opt task_goal_index task.id)
                          |> StringSet.of_list
                        in
                        StringSet.fold
                          (fun goal_id inner ->
                            let existing =
                              Option.value ~default:[] (StringMap.find_opt goal_id inner)
                            in
                            StringMap.add goal_id (task :: existing) inner)
                          goal_ids acc)
                      StringMap.empty tasks
                    |> StringMap.map List.rev
                  in
                  let keeper_names, keeper_names_unread =
                    match Keeper_meta_store.keeper_names_result config with
                    | Ok names -> (names, None)
                    | Error detail ->
                        Log.Keeper.warn "graphql goals: keeper names unread: %s" detail;
                        ([], Some detail)
                  in
                  let keeper_name_set = StringSet.of_list keeper_names in
                  let approvals_by_goal_id =
                    List.fold_left
                      (fun acc approval_json ->
                        StringSet.fold
                          (fun goal_id inner ->
                            let existing =
                              Option.value ~default:[] (StringMap.find_opt goal_id inner)
                            in
                            StringMap.add goal_id (approval_json :: existing) inner)
                          (approval_goal_ids approval_json) acc)
                      StringMap.empty pending_approvals
                    |> StringMap.map List.rev
                  in
                  let all_goal_ids =
                    StringSet.union
                      (StringMap.fold
                         (fun k _ acc -> StringSet.add k acc)
                         tasks_by_goal_id StringSet.empty)
                      (StringMap.fold
                         (fun k _ acc -> StringSet.add k acc)
                         approvals_by_goal_id StringSet.empty)
                  in
                  let entries =
                    StringSet.fold
                      (fun goal_id acc ->
                        let linked_tasks =
                          Option.value ~default:[]
                            (StringMap.find_opt goal_id tasks_by_goal_id)
                        in
                        let linked_approvals =
                          Option.value ~default:[]
                            (StringMap.find_opt goal_id approvals_by_goal_id)
                        in
                        let summary = summarize_linked_tasks linked_tasks in
                        let linked_keeper_names =
                          linked_tasks
                          |> List.filter_map (fun (task : Masc_domain.task) ->
                                 match
                                   Masc_domain.task_performer_of_status task.task_status
                                 with
                                 | Some assignee
                                   when StringSet.mem assignee keeper_name_set ->
                                     Some assignee
                                 | Some _ | None -> None)
                          |> List.sort_uniq String.compare
                        in
                        StringMap.add goal_id
                          {
                            linked_tasks;
                            linked_approvals;
                            summary;
                            pending_approval_count = List.length linked_approvals;
                            linked_keeper_names;
                          }
                          acc)
                      all_goal_ids StringMap.empty
                  in
                  Ok { keeper_names_unread; entries }))

let project_goal_activity config goal_links_lookup =
  match Lazy.force goal_links_lookup with
  | Error detail -> Ok (fun _goal -> Activity_unavailable detail)
  | Ok table ->
      let now_ts = Time_compat.now () in
      (* Only Keepers linked to at least one Goal can contribute to any Goal's
         activity lookup; load their latest receipt and decision event
         together off the main Eio domain. *)
      let linked_keeper_names =
        StringMap.fold
          (fun _ (entry : goal_links_entry) acc ->
            List.fold_left (fun s k -> StringSet.add k s) acc entry.linked_keeper_names)
          table.entries StringSet.empty
        |> StringSet.elements
      in
      let activity_by_keeper =
        match linked_keeper_names with
        | [] -> StringMap.empty
        | _ :: _ ->
            Domain_pool_ref.submit_io_or_inline ~name:__FUNCTION__ (fun () ->
                List.fold_left
                  (fun acc keeper_name ->
                    let receipt = Keeper_execution_receipt.latest_json config keeper_name in
                    let decision =
                      Keeper_runtime_trust_snapshot.latest_activity ~config ~keeper_name
                    in
                    match keeper_event ~keeper_name ~receipt ~decision with
                    | Some event -> StringMap.add keeper_name event acc
                    | None -> acc)
                  StringMap.empty linked_keeper_names)
      in
      let lookup (goal : Goal_store.goal) =
        let entry = links_for_goal table goal.id in
        let runtime =
          List.filter_map
            (fun name -> StringMap.find_opt name activity_by_keeper)
            entry.linked_keeper_names
        in
        project_activity ~now_ts ~updated_at:goal.updated_at
          ~tasks:(List.map Masc_domain.task_last_transition_at entry.linked_tasks)
          ~approvals:entry.linked_approvals ~runtime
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
