(** Workspace_task_schedule — Scheduling: claim_next.

    Extracted from Workspace_task to separate scheduling logic (priority queue,
    existing-claim preservation) from task CRUD and state
    transitions. *)

open Masc_domain
open! Workspace_utils
open! Workspace_state
open Workspace_backlog

(** #10421: stable lowercase string label for a [task_status] suitable
    for embedding in JSONL diagnostic events.  Mirrors what the
    [task_transition] from/to fields already use so dashboards can
    join claim-loop diagnostics on identical vocabulary.  Pure; exposed for
    tests. *)
let task_status_label (status : Masc_domain.task_status) : string =
  Masc_domain.task_status_to_string status
;;

let task_is_claim_pool_candidate (task : Masc_domain.task) =
  Masc_domain.task_claim_next_action_is_claimable task
;;

let reconcile_agent_current_task_with_prepared_backlog
      config
      ?(touch_last_seen = true)
      ~agent_name
      (prepared : prepared_backlog)
  =
  let agent_file =
    Filename.concat (agents_dir config) (safe_filename agent_name ^ ".json")
  in
  if path_exists config agent_file
  then
    with_file_lock config agent_file (fun () ->
      match read_agent config agent_file with
      | Ok agent ->
        (match agent.current_task with
         | Some task_id
           when not
                  (match
                     Task_id_map.find_opt
                       task_id
                       prepared.active_assignees_by_task_id
                   with
                   | Some assignee -> String.equal assignee agent.name
                   | None -> false) ->
           let updated =
             { (agent_with_task agent None) with
               last_seen = (if touch_last_seen then now_iso () else agent.last_seen)
             }
           in
           Workspace_agent_record.write config agent_file ~previous:(Some agent) updated;
           log_event
             config
             (`Assoc
                 [ "type", `String "agent_current_task_reconciled"
                 ; "agent", `String agent.name
                 ; "ts", `String (now_iso ())
                 ])
         | Some _ | None -> ())
      | Error msg -> Log.Misc.error "agent state reconcile failed: %s" msg)
;;

(** Claim next highest priority unclaimed task.

    Scheduling logic:
    - Uses the task's explicit priority without time-derived rewriting
    - Within the same priority, prefers older tasks (FIFO) *)
let claim_next_r
      config
      ~agent_name
      ?(auto_start = false)
      ()
  =
  ensure_initialized config;
  let claim_under_lock ~record =
    try
      match read_prepared_backlog_r config with
      | Error msg -> Ok (Claim_next_error msg)
      | Ok prepared ->
        let backlog = prepared.backlog in
        let open Result.Syntax in
        let reconcile () =
          reconcile_agent_current_task_with_prepared_backlog config ~agent_name prepared
        in
        (* Priority orders candidates. Only a unique row in the locked
           primary authorizes the write. Carry the decision through commit. *)
        let now = now_iso () in
        let same_actor a = Workspace_task_classify.same_task_actor config a agent_name in
        let claimable (task : Masc_domain.task) =
          match Workspace_task_lifecycle.resolve_claim ~same_actor ~auto_start ~agent_name ~now task with
          | Worker_claim { claimed_status; final_status } ->
            Some (task.id, claimed_status, final_status)
          | Start_owned _ | Self_owned | Held_by_other _ | Held_terminal _ | Held_pending_verdict _ -> None
        in
        (match List.find_map claimable prepared.claimable_ordered_tasks with
         | None ->
           reconcile ();
           Ok Claim_next_no_unclaimed
         | Some (task_id, claimed_status, final_status) ->
           let* task = Workspace_task_lifecycle.require_for_update ~task_id backlog.tasks in
           reconcile ();
           let new_tasks =
             Workspace_task_lifecycle.replace_task { task with task_status = final_status } backlog.tasks
           in
           (* [write_backlog] stamps version/last_updated at the commit point. *)
           Workspace_task_claim.commit_claim
             config ~backlog:{backlog with tasks = new_tasks}
             ~after_commit:(fun () ->
               Task_cache_invariant.clear_stale_agent_task config
                 ~cause:Task_cache_invariant.After_commit
                 ~agent_name ~task_id:task.id
                 ~module_name:"claim_next_r.claim")
             ~record
             ~action:"claim_next"
             ~agent_name
             ~task_id:task.id
             ~from_status:task.task_status
             ~claimed_status
             ~final_status
             ~auto_start
             ~activity_payload:
               (`Assoc
                   [ "task_id", `String task.id
                   ; "title", `String task.title
                   ; "priority", `Int task.priority
                   ])
             ~log_label:"claim_next_log"
             ~log_payload:
               (`Assoc
                   [ Workspace_task_loop_event.Key.event_type, `String Workspace_task_loop_event.claim_next_type
                   ; "agent", `String agent_name
                   ; Workspace_task_loop_event.Key.transition_task, `String task.id
                   ; "priority", `Int task.priority
                   ; Workspace_task_loop_event.Key.recorded_at, `String now
                   ]);
           let base_message =
             Printf.sprintf
               "%s auto-claimed [P%d] %s: %s"
               agent_name
               task.priority
               task.id
               task.title
           in
           let message =
             if auto_start
             then base_message ^ " Task auto-started — begin work now."
             else base_message
           in
           Ok
             (Claim_next_claimed
                { task_id = task.id
                ; title = task.title
                ; priority = task.priority
                ; description = task.description
                ; contract = task.contract
                ; released_rejection_verification_id = task.released_rejection_verification_id
                ; message
                }))
    with
    | Eio.Cancel.Cancelled _ as e -> raise e
    | e -> Ok (Claim_next_error (Printexc.to_string e))
  in
  let open Result.Syntax in
  let result =
    let* _ = validate_agent_name_r agent_name in
    Workspace_task_observation.with_backlog_lock config claim_under_lock
  in
  match result with
  | Ok result -> result
  | Error err -> Claim_next_error (Masc_domain.masc_error_to_string err)
;;
