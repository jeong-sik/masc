(** Workspace_task_claim — claim_task_r and claim helpers.

    Extracted from Workspace_task to separate claim logic from classification,
    creation, and transitions.  All bindings are re-exported by [Workspace_task]
    via [include Workspace_task_claim]. *)

open Masc_domain
open! Workspace_utils
open! Workspace_state
open! Workspace_broadcast
open Workspace_backlog

let active_owned_task_ids_for_agent config ~agent_name (backlog : Masc_domain.backlog)
  =
  backlog.tasks
  |> List.filter_map (fun (task : Masc_domain.task) ->
         match task.task_status with
         | Claimed { assignee; _ } | InProgress { assignee; _ }
           when Workspace_task_classify.same_task_actor config assignee agent_name ->
           Some task.id
         | Todo
         | Claimed _
         | InProgress _
         | AwaitingVerification _
         | Done _
         | Cancelled _ -> None)
  |> List.sort_uniq String.compare
;;

let run_post_commit ~task_id ~agent_name ~action label f =
  try f () with
  | Eio.Cancel.Cancelled _ as exn -> raise exn
  | exn ->
    Log.TaskState.error
      "task %s committed but post-commit projection failed task_id=%s agent=%s label=%s detail=%s"
      action task_id agent_name label (Printexc.to_string exn)
;;

let plain_move ~action ~agent_name ~task_id ~from_status ~to_status =
  Workspace_hooks.Task_moved
    { task_id
    ; agent_name
    ; action
    ; from_status
    ; to_status
    ; notes = None
    ; reason = None
    ; handoff = None
    ; duration_ms = None
    ; authority = None
    }
;;

let emit_auto_start_side_effects config ~agent_name ~task_id ~from_status ~to_status =
  let run label f = run_post_commit ~task_id ~agent_name ~action:"start" label f in
  run "broadcast" (fun () ->
    let _ =
      broadcast
        ~audience:System_record
        config
        ~from_agent:agent_name
        ~content:(Printf.sprintf "Started %s" task_id)
    in
    ());
  run "activity" (fun () ->
    Workspace_task_classify.emit_task_activity
      config
      ~agent_name
      ~task_id
      ~kind:(Event_kind.Task.to_string Event_kind.Task.Started)
      ~payload:(`Assoc [ "task_id", `String task_id ]));
  run "push_task_event" (fun () ->
    (Atomic.get Workspace_hooks.push_task_event_fn)
      ~event_type:"masc/task_transition"
      ~details:
        [ "task_id", `String task_id
        ; "action", `String "start"
        ; "agent_name", `String agent_name
        ]);
  run "transition_log" (fun () ->
    log_event
      config
      (Workspace_task_classify.transition_log_event
         ~agent_name
         ~task_id
         ~from_status
         ~to_status
         ~action:(Masc_domain.task_action_to_string Masc_domain.Start)
         ~assignee:agent_name
         ()))
;;

let claim_broadcast_content ~task_id = Printf.sprintf "Claimed %s" task_id

let commit_claim
      config
      ~backlog
      ~after_commit
      ~record
      ~action
      ~agent_name
      ~task_id
      ~from_status
      ~claimed_status
      ~final_status
      ~auto_start
      ~activity_payload
      ~log_label
      ~log_payload
  =
  let claim = plain_move ~action:Masc_domain.Claim ~agent_name ~task_id ~from_status ~to_status:claimed_status in
  let observations =
    if auto_start then [claim; plain_move ~action:Masc_domain.Start ~agent_name ~task_id
                                    ~from_status:claimed_status ~to_status:final_status]
    else [claim] in
  let backlog, after_primary_commit = Workspace_task_observation.stage_sources config backlog observations in
  write_backlog ?after_primary_commit ~after_commit config backlog;
  List.iter record observations;
  let run label f = run_post_commit ~task_id ~agent_name ~action label f in
  (* Update agent status — takes [with_file_lock] on the agent file via
     [Workspace_task_classify.update_local_agent_state] to keep the record
     consistent with concurrent task transitions that hold the agent-file lock
     (PR #6634). *)
  run "agent_state" (fun () ->
    Workspace_task_classify.update_local_agent_state config ~agent_name (fun agent ->
      { agent with status = Busy; current_task = Some task_id }));
  run "broadcast" (fun () ->
    let _ =
      broadcast
        ~audience:System_record
        config
        ~from_agent:agent_name
        ~content:(claim_broadcast_content ~task_id)
    in
    ());
  run "activity" (fun () ->
    Workspace_task_classify.emit_task_activity
      config
      ~agent_name
      ~task_id
      ~kind:(Event_kind.Task.to_string Event_kind.Task.Claimed)
      ~payload:activity_payload);
  run log_label (fun () -> log_event config log_payload);
  if auto_start
  then
    emit_auto_start_side_effects
      config
      ~agent_name
      ~task_id
      ~from_status:claimed_status
      ~to_status:final_status
;;

(** Claim [task_id] for [agent_name]. *)
let claim_task_with_details_r
      config
      ~agent_name
      ~task_id
      ?(auto_start = false)
      ()
  : (Masc_domain.task * string) Masc_domain.masc_result
  =
  let open Result.Syntax in
  let* () = if not (is_initialized config) then Error (Masc_domain.System Masc_domain.System_error.NotInitialized) else Ok () in
  let* () =
    match validate_agent_name_r agent_name, validate_task_id_r task_id with
    | Error e, _ -> Error e
    | _, Error e -> Error e
    | Ok _, Ok _ -> Ok ()
  in
  Workspace_task_observation.with_backlog_lock config (fun ~record ->
    match read_backlog_r config with
    | Error msg -> Error (Masc_domain.System (Masc_domain.System_error.IoError msg))
    | Ok backlog ->
      (try
         let* task = Workspace_task_lifecycle.require_for_update ~task_id backlog.tasks in
         let now = now_iso () in
         let run_claim_post_commit label f =
           run_post_commit ~task_id ~agent_name ~action:"claim" label f
         in
         match Workspace_task_lifecycle.resolve_claim
                 ~same_actor:(fun a -> Workspace_task_classify.same_task_actor config a agent_name)
                 ~agent_name ~now task with
         | Held_terminal status ->
           (* Terminal tasks (Done or Cancelled) cannot be claimed — point the
              caller at the linked re-run path instead of AlreadyClaimed. *)
           let detail =
             match status with
             | Masc_domain.Done _ ->
               Printf.sprintf
                 "Task %s is %s — completed work is terminal. To run it \
                  again, create a new task with predecessor_task_id=%s \
                  (masc_add_task)."
                 task_id
                 (Masc_domain.task_status_to_string status)
                 task_id
             | Masc_domain.Cancelled _ ->
               Printf.sprintf
                 "Task %s is %s — cancelled work is terminal and cannot be \
                  claimed. To run it again, create a new task with \
                  predecessor_task_id=%s (masc_add_task)."
                 task_id
                 (Masc_domain.task_status_to_string status)
                 task_id
             | Masc_domain.Todo
             | Masc_domain.Claimed _
             | Masc_domain.InProgress _
             | Masc_domain.AwaitingVerification _ ->
               Printf.sprintf
                 "Task %s is %s — terminal task cannot be claimed."
                 task_id
                 (Masc_domain.task_status_to_string status)
           in
           Error (Masc_domain.Task (Masc_domain.Task_error.InvalidState detail))
         | Held_by_other other -> Error (Masc_domain.Task (Masc_domain.Task_error.AlreadyClaimed { task_id; by = other }))
         | Held_pending_verdict { verification_id } ->
           Error
             (Masc_domain.Task
                (Masc_domain.Task_error.InvalidState
                   (Printf.sprintf
                      "Task %s awaits a completion authority's verdict \
                       (verification_id=%s) and is not claimable by any agent. A \
                       Keeper is not a verifier."
                      task_id
                      verification_id)))
         | Self_owned ->
           (match task.task_status with
            | Claimed _ as from_status when auto_start ->
              let to_status = Masc_domain.InProgress { assignee = agent_name; started_at = now } in
              let started_task = { task with task_status = to_status } in
              let new_tasks = Workspace_task_lifecycle.replace_task started_task backlog.tasks in
              let observation = plain_move ~action:Masc_domain.Start ~agent_name ~task_id ~from_status ~to_status in
              let new_backlog, after_primary_commit =
                Workspace_task_observation.stage_source config {backlog with tasks = new_tasks} observation in
              write_backlog
                ?after_primary_commit
                ~after_commit:(fun () ->
                  Task_cache_invariant.clear_stale_agent_task config
                    ~cause:Task_cache_invariant.After_commit
                    ~agent_name ~task_id ~status:started_task.task_status
                    ~module_name:"claim_task_r.already_mine_auto_start")
                config new_backlog;
              record observation;
              run_claim_post_commit "agent_state" (fun () ->
                Workspace_task_classify.update_local_agent_state config ~agent_name (fun agent ->
                  { agent with status = Busy; current_task = Some task_id }));
              emit_auto_start_side_effects config ~agent_name ~task_id ~from_status ~to_status;
              let msg =
                Printf.sprintf
                  "Task %s is already claimed by you. Task auto-started — begin work now."
                  task_id
              in
              Ok (started_task, msg)
            | Claimed _ | InProgress _ ->
              Ok (task, Printf.sprintf "Task %s is already claimed by you" task_id)
            | Todo | AwaitingVerification _ | Done _ | Cancelled _ ->
              Error (Masc_domain.Task (Masc_domain.Task_error.InvalidState
                "Claim resolution does not match the active Task")))
         | Worker_claim claimed_status ->
           let final_status =
             if auto_start
             then Masc_domain.InProgress { assignee = agent_name; started_at = now }
             else claimed_status
           in
           let claimed_task = { task with task_status = final_status } in
           let new_tasks = Workspace_task_lifecycle.replace_task claimed_task backlog.tasks in
           (* [write_backlog] stamps version/last_updated at the commit point. *)
           commit_claim
             config ~backlog:{backlog with tasks = new_tasks}
             ~after_commit:(fun () ->
               Task_cache_invariant.clear_stale_agent_task config
                 ~cause:Task_cache_invariant.After_commit
                 ~agent_name ~task_id ~status:claimed_task.task_status
                 ~module_name:"claim_task_r.claimed_ok")
             ~record
             ~action:"claim"
             ~agent_name
             ~task_id
             ~from_status:Masc_domain.Todo
             ~claimed_status
             ~final_status:claimed_task.task_status
             ~auto_start
             ~activity_payload:(`Assoc [ "task_id", `String task_id ])
             ~log_label:"claim_log"
             ~log_payload:
               (`Assoc
                   [ "type", `String "task_claim"
                   ; "agent", `String agent_name
                   ; ( "actor_kind"
                     , `String
                         (Workspace_task_classify.task_actor_kind_to_string
                            Workspace_task_classify.Agent) )
                   ; "task", `String task_id
                   ; "ts", `String now
                   ]);
           let base_msg = Printf.sprintf "%s claimed %s" agent_name task_id in
           let claim_msg =
             if auto_start
             then base_msg ^ " Task auto-started — begin work now."
             else base_msg
           in
           Ok (claimed_task, claim_msg)
       with
       | Eio.Cancel.Cancelled _ as e -> raise e
       | e -> Error (Masc_domain.System (Masc_domain.System_error.IoError (Printexc.to_string e)))))
;;

let claim_task_r config ~agent_name ~task_id ?(auto_start = false) ()
  : string Masc_domain.masc_result
  =
  Result.map snd (claim_task_with_details_r config ~agent_name ~task_id ~auto_start ())
;;
