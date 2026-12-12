(** Workspace_task_create — add_task, batch_add_tasks.

    Extracted from Workspace_task to separate task creation from classification,
    claiming, and transitions.  All bindings are re-exported by [Workspace_task]
    via [include Workspace_task_create]. *)

open Masc_domain
open! Workspace_utils
open! Workspace_state
open! Workspace_broadcast
open Workspace_backlog
open Workspace_task_id

type add_task_success =
  { task_id : string
  ; summary : string
  ; title : string
  ; priority : int
  ; description : string
  ; goal_id : string option
  }

type backlog_failure =
  | Backlog_lock_failed of Masc_domain.masc_error
  | Backlog_unreadable of string
  | Task_numbers_unavailable of string
  | Workspace_not_initialized

type add_task_error =
  | Goal_source_unavailable of Goal_store_unavailable.t
      (** The goal store this build cannot read, as its own value. *)
  | Goal_lock_failed of Masc_domain.masc_error
      (** The goal file lock could not be taken; no goal was read. *)
  | Unknown_goal of string
  | Ambiguous_goal of string
  | Goal_closed of string
  | Backlog_read_failed of backlog_failure
  | Goal_link_write_failed of string
  | Backlog_write_failed of string
  | Unexpected_error of string
  | Unknown_predecessor of string
  | Invalid_predecessor of Masc_domain.masc_error
  | Predecessor_not_terminal of { predecessor_task_id : string; status : Task_status_tag.t }

type batch_add_tasks_success =
  { task_ids : string list
  ; summary : string
  ; count : int
  }

type batch_add_tasks_error =
  | Batch_goal_source_unavailable of Goal_store_unavailable.t
  | Batch_goal_lock_failed of Masc_domain.masc_error
  | Batch_unknown_goal of string
  | Batch_ambiguous_goal of string
  | Batch_goal_closed of string
  | Batch_backlog_read_failed of backlog_failure
  | Batch_goal_link_write_failed of string
  | Batch_backlog_write_failed of string
  | Batch_unexpected_error of string

let backlog_failure_to_string = function
  | Backlog_lock_failed err -> Masc_domain.masc_error_to_string err
  | Backlog_unreadable detail -> detail
  | Task_numbers_unavailable detail -> "Task number allocation failed: " ^ detail
  | Workspace_not_initialized -> "workspace is not initialized"
;;

let add_task_error_to_string = function
  | Goal_source_unavailable unavailable ->
    "Goal store unavailable: " ^ Goal_store_unavailable.to_string unavailable
  | Goal_lock_failed err ->
    "Goal store lock failed: " ^ Masc_domain.masc_error_to_string err
  | Unknown_goal id -> Printf.sprintf "Unknown goal_id '%s'" id
  | Ambiguous_goal id -> Printf.sprintf "goal_id '%s' has an ambiguous ID" id
  | Goal_closed id -> Printf.sprintf "goal_id '%s' is completed or dropped; new work cannot be linked" id
  | Backlog_read_failed failure ->
    Printf.sprintf "Error: %s" (backlog_failure_to_string failure)
  | Goal_link_write_failed msg ->
    Printf.sprintf "Error linking task to goal: %s" msg
  | Backlog_write_failed msg -> Printf.sprintf "Error writing backlog: %s" msg
  | Unexpected_error msg -> Printf.sprintf "Error: %s" msg
  | Unknown_predecessor id ->
    Printf.sprintf
      "Unknown predecessor_task_id '%s': not in the backlog (terminal tasks \
       past the archive cutoff are not linkable)"
      id
  | Invalid_predecessor error -> Masc_domain.masc_error_to_string error
  | Predecessor_not_terminal { predecessor_task_id; status } ->
    Printf.sprintf
      "predecessor_task_id '%s' is %s — a re-run link requires a terminal \
       (done/cancelled) predecessor"
      predecessor_task_id
      (Task_status_tag.to_string status)
;;

let batch_add_tasks_error_to_string = function
  | Batch_goal_source_unavailable unavailable ->
    "Goal store unavailable: " ^ Goal_store_unavailable.to_string unavailable
  | Batch_goal_lock_failed err ->
    "Goal store lock failed: " ^ Masc_domain.masc_error_to_string err
  | Batch_unknown_goal id -> Printf.sprintf "Unknown goal_id '%s'" id
  | Batch_ambiguous_goal id -> Printf.sprintf "goal_id '%s' has an ambiguous ID" id
  | Batch_goal_closed id -> Printf.sprintf "goal_id '%s' is completed or dropped; new work cannot be linked" id
  | Batch_backlog_read_failed failure ->
    Printf.sprintf
      "Error adding batch tasks: %s"
      (backlog_failure_to_string failure)
  | Batch_goal_link_write_failed msg ->
    Printf.sprintf "Error linking batch tasks to goals: %s" msg
  | Batch_backlog_write_failed msg -> Printf.sprintf "Error writing batch backlog: %s" msg
  | Batch_unexpected_error msg -> Printf.sprintf "Error adding batch tasks: %s" msg
;;

let append_goal_link_rollback_failures msg rollback_failures =
  match rollback_failures with
  | [] -> msg
  | failures ->
    Printf.sprintf
      "%s; goal link rollback failed: %s"
      msg
      (String.concat "; " failures)
;;

let protect_task_create_settlement f =
  match Eio_guard.execution_context () with
  | Eio_guard.Eio_fiber -> Eio.Cancel.protect f
  | Eio_guard.Non_eio -> f ()
;;

let rollback_goal_links config task_goal_ids =
  List.filter_map
    (fun (task_id, goal_id_opt) ->
       match goal_id_opt with
       | None -> None
       | Some goal_id ->
         (match
            Workspace_goal_index.unlink_task_from_goal_result
              config
              ~goal_id
              ~task_id
          with
          | Ok () -> None
          | Error msg ->
            Some (Printf.sprintf "%s/%s: %s" goal_id task_id msg)))
    task_goal_ids
;;

type 'a unannounced =
  { value : 'a
  ; created_by : string option
  ; created : (string * string option) list (* Task id, Goal id *)
  }

(* An observer may read the backlog or the Goals, or take its own locks, so it
   hears of a new Task only after every lock the creation held is released.
   The Task is committed by then: an observer that raises is logged and the
   creation still succeeds. *)
let announce_created config { value; created_by; created } =
  List.iter
    (fun (task_id, goal_id) ->
       try
         (Atomic.get Workspace_hooks.observe_task_created_fn)
           config
           ~created_by
           ~task_id
           ~goal_id
       with
       | Eio.Cancel.Cancelled _ as exn -> raise exn
       | exn ->
         Log.Workspace.error
           "task created but its observer failed task_id=%s detail=%s"
           task_id
           (Printexc.to_string exn))
    created;
  value
;;

(** Add task — file-locked to prevent task ID collision under concurrency.
    A title is display content, not task identity or admission authority, so
    equal titles receive distinct task IDs. A workflow that needs semantic
    duplicate judgment performs that explicit LLM decision before submission. *)
let add_task_unannounced_with_result
      ?contract
      ?goal_id
      ?created_by
      ?creation_request_id
      ?predecessor_task_id
      config
      ~title
      ~priority
      ~description
  =
  ensure_initialized config;
  let lock_path = backlog_lock_path config in
  let actor = Option.value ~default:"system" created_by in
  let goal_id = Workspace_task_classify.trim_opt goal_id in
  let predecessor_task_id = Workspace_task_classify.trim_opt predecessor_task_id in
  try
    match
      with_file_lock_r config lock_path (fun () ->
        match read_backlog_r config with
        | Error detail ->
          Error (Backlog_read_failed (Backlog_unreadable detail))
        | Ok backlog ->
          (* A re-run link must point at an existing, terminal task.
             Validated inside the lock against the same backlog snapshot the new
             task is appended to, so the check cannot race a concurrent write. *)
          (match
             match predecessor_task_id with
             | None -> Ok ()
             | Some pid ->
               (match Workspace_task_lifecycle.find_for_update ~task_id:pid backlog.tasks with
                | Error error -> Error (Invalid_predecessor error)
                | Ok None -> Error (Unknown_predecessor pid)
                | Ok (Some p) ->
                  if task_status_is_terminal p.task_status
                  then Ok ()
                  else
                    Error
                      (Predecessor_not_terminal
                         { predecessor_task_id = pid
                         ; status = task_status_tag p.task_status
                         }))
           with
           | Error e -> Error e
           | Ok () ->
             let open Result.Syntax in
             let* number =
               next_task_number_r config backlog ~count:1
               |> Result.map_error (fun detail -> Backlog_read_failed (Task_numbers_unavailable detail))
             in
             let task_id = Printf.sprintf "task-%03d" number in
             let contract =
               Option.map Workspace_task_classify.normalize_task_contract contract
             in
             let new_task =
               { id = task_id
               ; title
               ; description
               ; task_status = Todo
               ; priority
               ; files = []
               ; created_at = now_iso ()
               ; created_by
               ; predecessor_task_id
               ; contract
               ; handoff_context = None
               ; cycle_count = 0
               ; execution_links = Masc_domain.no_execution_links
               }
             in
             (* [write_backlog] stamps version/last_updated at the commit point. *)
             let task_creation_receipts = match creation_request_id with
               | None -> backlog.task_creation_receipts
               | Some creation_request_id ->
                 backlog.task_creation_receipts @ [{creation_request_id;created_task_id=task_id}] in
             let new_backlog =
               { backlog with tasks = backlog.tasks @ [ new_task ]; task_creation_receipts } in
             let new_backlog, after_primary_commit =
               Workspace_task_observation.stage_inputs config new_backlog
                 [ Workspace_hooks.Creation { task = new_task; goal_id } ] in
             (* Scope [Cancel.protect] strictly to the irreversible goal-link
                + backlog commit + rollback settlement, never across lock
                acquisition or read/validation. *)
             protect_task_create_settlement (fun () ->
               match
                 match goal_id with
                 | None -> Ok ()
                 | Some goal_id ->
                   Workspace_goal_index.link_task_to_goal_result
                     config
                     ~goal_id
                     ~task_id
               with
               | Error msg ->
                 Error
                   (Goal_link_write_failed
                      (append_goal_link_rollback_failures
                         msg
                         (rollback_goal_links config [ task_id, goal_id ])))
               | Ok () -> (
                 match write_backlog_result ?after_primary_commit config new_backlog with
                 | Error msg ->
                     (* Rollback the goal link we just wrote so the registry does
                        not reference a task that was not durably published. *)
                     Error
                       (Backlog_write_failed
                          (append_goal_link_rollback_failures
                             msg
                             (rollback_goal_links config [ task_id, goal_id ])))
                 | Ok _ ->
                     let created_by_json = Json_util.string_opt_to_json created_by in
                     Workspace_task_classify.emit_task_activity
                       config
                       ~agent_name:actor
                       ~task_id
                       ~kind:(Event_kind.Task.to_string Event_kind.Task.Created)
                       ~payload:
                         (`Assoc
                             [ "task_id", `String task_id
                             ; "title", `String title
                             ; "goal_id", Json_util.string_opt_to_json goal_id
                             ; "priority", `Int priority
                             ; "created_by", created_by_json
                             ; ( "predecessor_task_id"
                               , Json_util.string_opt_to_json predecessor_task_id )
                             ]);
                     let _ =
                       broadcast ~audience:System_record
                         config
                         ~from_agent:actor
                         ~content:(Printf.sprintf "New quest: %s" title)
                     in
                     let summary = Printf.sprintf "Added %s: %s" task_id title in
                     Ok
                       { value =
                           { task_id; summary; title; priority; description; goal_id }
                       ; created_by
                       ; created = [ task_id, goal_id ]
                       }))))
    with
    | Ok result -> result
    | Error err -> Error (Backlog_read_failed (Backlog_lock_failed err))
  with
  | Eio.Cancel.Cancelled _ as e -> raise e
  | e -> Error (Unexpected_error (Printexc.to_string e))
;;

let add_task_with_result
      ?contract
      ?goal_id
      ?created_by
      ?creation_request_id
      ?predecessor_task_id
      config
      ~title
      ~priority
      ~description
  =
  Result.map
    (announce_created config)
    (add_task_unannounced_with_result
       ?contract
       ?goal_id
       ?created_by
       ?creation_request_id
       ?predecessor_task_id
       config
       ~title
       ~priority
       ~description)
;;

let add_task ?contract ?goal_id ?created_by config ~title ~priority
    ~description =
  match
    add_task_with_result
      ?contract
      ?goal_id
      ?created_by
      config
      ~title
      ~priority
      ~description
  with
  | Ok created -> created.summary
  | Error err -> add_task_error_to_string err
;;

(** Add multiple tasks in a batch *)
let batch_add_tasks_unannounced_with_result ?created_by config tasks =
  ensure_initialized config;
  (* Each Goal id as a single creation takes it, so the link and the
     announcement agree: trimmed, and none for a blank one. *)
  let tasks =
    List.map
      (fun (title, priority, description, contract, goal_id) ->
         ( title
         , priority
         , description
         , contract
         , Workspace_task_classify.trim_opt goal_id ))
      tasks
  in
  let lock_path = backlog_lock_path config in
  let actor = Option.value ~default:"system" created_by in
  try
    match
      with_file_lock_r config lock_path (fun () ->
        match read_backlog_r config with
        | Error detail ->
          Error (Batch_backlog_read_failed (Backlog_unreadable detail))
        | Ok _ when tasks = [] ->
          Ok { value = { task_ids = []; summary = "Added 0 tasks"; count = 0 }
             ; created_by; created = [] }
        | Ok backlog ->
          let open Result.Syntax in
          let* first =
            next_task_number_r config backlog ~count:(List.length tasks)
            |> Result.map_error (fun detail -> Batch_backlog_read_failed (Task_numbers_unavailable detail))
          in
          let added_tasks_with_goal_ids =
            List.mapi
              (fun offset (title, priority, description, contract, goal_id) ->
                 let task_id = Printf.sprintf "task-%03d" (first + offset) in
                 let contract =
                   Option.map
                     Workspace_task_classify.normalize_task_contract
                     contract
                 in
                 let task =
                   { id = task_id
                   ; title
                   ; description
                   ; task_status = Todo
                   ; priority
                   ; files = []
                   ; created_at = now_iso ()
                   ; created_by
                   (* batch add does not carry re-run links: only
                      masc_add_task takes that arg *)
                   ; predecessor_task_id = None
                   ; contract
                   ; handoff_context = None
                   ; cycle_count = 0
                   ; execution_links = Masc_domain.no_execution_links
                   }
                 in
                 (task, goal_id))
              tasks
          in
          let added_tasks = List.map fst added_tasks_with_goal_ids in
          (* [write_backlog] stamps version/last_updated at the commit point. *)
          let new_backlog = { backlog with tasks = backlog.tasks @ added_tasks } in
          let new_backlog, after_primary_commit =
            Workspace_task_observation.stage_inputs config new_backlog
              (List.map (fun (task, goal_id) -> Workspace_hooks.Creation { task; goal_id })
                 added_tasks_with_goal_ids) in
          protect_task_create_settlement (fun () ->
            match
              Workspace_goal_index.link_tasks_to_goals_result
                config
                (List.map
                   (fun ((task : Masc_domain.task), goal_id) -> task.id, goal_id)
                   added_tasks_with_goal_ids)
            with
            | Error msg ->
              Error
                (Batch_goal_link_write_failed
                   (append_goal_link_rollback_failures
                      msg
                      (rollback_goal_links
                         config
                         (List.map
                            (fun ((task : Masc_domain.task), goal_id) -> task.id, goal_id)
                            added_tasks_with_goal_ids))))
            | Ok () -> (
              match write_backlog_result ?after_primary_commit config new_backlog with
              | Error msg ->
                  (* Rollback goal links for the tasks that were just linked so
                     the registry does not reference unpublished tasks. *)
                  Error
                    (Batch_backlog_write_failed
                       (append_goal_link_rollback_failures
                          msg
                          (rollback_goal_links
                             config
                             (List.map
                                (fun ((task : Masc_domain.task), goal_id) -> task.id, goal_id)
                                added_tasks_with_goal_ids))))
              | Ok _ ->
                  List.iter
                    (fun ((task : Masc_domain.task), goal_id) ->
                       let created_by_json = Json_util.string_opt_to_json task.created_by in
                       Workspace_task_classify.emit_task_activity
                         config
                         ~agent_name:actor
                         ~task_id:task.id
                         ~kind:(Event_kind.Task.to_string Event_kind.Task.Created)
                         ~payload:
                           (`Assoc
                               [ "task_id", `String task.id
                               ; "title", `String task.title
                               ; "goal_id", Json_util.string_opt_to_json goal_id
                               ; "priority", `Int task.priority
                               ; "created_by", created_by_json
                               ]))
                    added_tasks_with_goal_ids;
                  let summary =
                    String.concat
                      ", "
                      (List.map (fun (t : Masc_domain.task) -> t.id) added_tasks)
                  in
                  let msg =
                    Printf.sprintf
                      "New batch of %d quests added: %s"
                      (List.length added_tasks)
                      summary
                  in
                  (match broadcast ~audience:System_record config ~from_agent:actor ~content:msg with
                   | Ok _ -> ()
                   | Error error ->
                     Log.Workspace.error
                       "batch task creation committed but broadcast was not persisted actor=%s task_ids=%s detail=%s"
                       actor
                       summary
                       (broadcast_error_to_string error));
                  let count = List.length added_tasks in
                  let task_ids = List.map (fun (task : Masc_domain.task) -> task.id) added_tasks in
                  let summary = Printf.sprintf "Added %d tasks: %s" count summary in
                  Ok
                    { value = { task_ids; summary; count }
                    ; created_by
                    ; created =
                        List.map
                          (fun ((task : Masc_domain.task), goal_id) -> task.id, goal_id)
                          added_tasks_with_goal_ids
                    })))
    with
    | Ok result -> result
    | Error err -> Error (Batch_backlog_read_failed (Backlog_lock_failed err))
  with
  | Eio.Cancel.Cancelled _ as e -> raise e
  | e -> Error (Batch_unexpected_error (Printexc.to_string e))
;;

let batch_add_tasks_internal_with_result ?created_by config tasks =
  Result.map
    (announce_created config)
    (batch_add_tasks_unannounced_with_result ?created_by config tasks)
;;

let batch_add_tasks_internal ?created_by config tasks =
  match batch_add_tasks_internal_with_result ?created_by config tasks with
  | Ok created -> created.summary
  | Error err -> batch_add_tasks_error_to_string err
;;

let batch_add_tasks ?created_by config tasks =
  batch_add_tasks_internal
    ?created_by
    config
    (List.map
       (fun (title, priority, description, goal_id) ->
          title, priority, description, None, goal_id)
       tasks)
;;

let batch_add_tasks_with_contracts_result ?created_by config tasks =
  batch_add_tasks_internal_with_result ?created_by config tasks
;;
