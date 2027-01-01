module Workspace = Workspace_core

(** Tool_task - Core task CRUD operations

    Handles: add_task, batch_add_tasks, cancel_task, claim, claim_next,
    done, release, task_history, tasks, transition, update_priority, archive_view
*)

type context = {
  config: Workspace.config;
  agent_name: string;
  sw: Eio.Switch.t option;
}

type task_owner_hooks =
  { is_keeper_agent_identity : Workspace.config -> agent_name:string -> bool
  ; sync_current_task_binding : Workspace.config -> agent_name:string -> unit
  }

let default_task_owner_hooks =
  { is_keeper_agent_identity = (fun _ ~agent_name:_ -> false)
  ; sync_current_task_binding = (fun _ ~agent_name:_ -> ())
  }
;;

let task_owner_hooks = Atomic.make default_task_owner_hooks
let set_task_owner_hooks hooks = Atomic.set task_owner_hooks hooks
let current_task_owner_hooks () = Atomic.get task_owner_hooks

open Tool_args

let task_log_warn ~task_id fmt =
  Stdlib.Format.ksprintf
    (fun message -> Log.Task.warn "task_id=%s %s" task_id message)
    fmt

let task_agent_log_warn ~agent_name fmt =
  Stdlib.Format.ksprintf
    (fun message -> Log.Task.warn "agent_name=%s %s" agent_name message)
    fmt

let task_agent_log_error ~agent_name fmt =
  Stdlib.Format.ksprintf
    (fun message -> Log.Task.error "agent_name=%s %s" agent_name message)
    fmt

let task_failure (error : Masc_domain.masc_error) =
  let open Masc_domain in
  match error with
  | Task _ | Agent _ ->
    Tool_result.Workflow_rejection, Tool_result.Proven_pre_effect
  | Auth _ | System (System_error.ValidationError _ | System_error.StructuredValidation _) ->
    Tool_result.Policy_rejection, Tool_result.Proven_pre_effect
  | System (System_error.NotInitialized | System_error.LockContention _) ->
    Tool_result.Dependency_unavailable, Tool_result.Proven_pre_effect
  | System (System_error.StorageUnavailable _) ->
    Tool_result.Dependency_unavailable, Tool_result.Effect_outcome_unknown
  | System (System_error.IoError _) ->
    Tool_result.Runtime_failure, Tool_result.Effect_outcome_unknown
;;

let task_error_response ~tool_name ~start_time error message =
  let class_, effect_disposition = task_failure error in
  Tool_result.make_err ~class_ ~effect_disposition ~tool_name ~start_time
    ~data:(`String message) message
;;

let invalid_request ~tool_name ~start_time message =
  Tool_result.make_err ~tool_name ~start_time
    ~class_:Tool_result.Workflow_rejection
    ~effect_disposition:Tool_result.Proven_pre_effect
    ~data:(`String message) message
;;

let result_to_response ~tool_name ~start_time = function
  | Ok msg -> Tool_result.ok ~tool_name ~start_time msg
  | Error e ->
    task_error_response ~tool_name ~start_time e (Masc_domain.masc_error_to_string e)
;;

let log_task_transition_failed ~agent_name err =
  let message = Masc_domain.masc_error_to_string err in
  match err with
  | Masc_domain.Task
      (Masc_domain.Task_error.InvalidState _ | Masc_domain.Task_error.TransitionRejected _
       | Masc_domain.Task_error.BacklogVersionConflict _) ->
      task_agent_log_warn ~agent_name "task transition failed: %s" message
  | Masc_error.Task (Masc_error.Task_error.NotFound _ | (Masc_error.Task_error.AlreadyClaimed _ | (Masc_error.Task_error.InvalidId _ | Masc_error.Task_error.VerificationSuperseded _)))
  | Masc_error.Agent _ | Masc_error.Auth _ | Masc_error.System _ -> task_agent_log_error ~agent_name "task transition failed: %s" message

include Tool_task_payloads

let sync_planning_current_task_with_owned_task (ctx : context) =
  if
    (current_task_owner_hooks ()).is_keeper_agent_identity
      ctx.config
      ~agent_name:ctx.agent_name
  then ()
  else
    let owned_task =
      Workspace.get_tasks_raw ctx.config
      |> List.find_map (fun (task : Masc_domain.task) ->
             match task.task_status with
             | Masc_domain.Claimed { assignee; _ }
             | Masc_domain.InProgress { assignee; _ } ->
                 if String.equal assignee ctx.agent_name then Some task.id else None
             | Masc_domain.Todo
             | Masc_domain.AwaitingVerification _
             | Masc_domain.Done _
             | Masc_domain.Cancelled _ -> None)
    in
    match owned_task with
    | Some task_id ->
        (match Planning_eio.set_current_task ctx.config ~agent_name:ctx.agent_name ~task_id with
         | Ok () -> ()
         | Error msg ->
             task_log_warn ~task_id
               "failed to sync planning current_task to %s: %s"
               task_id msg)
    | None -> Planning_eio.clear_current_task ctx.config ~agent_name:ctx.agent_name

let sync_owner_current_task_binding (ctx : context) =
  (current_task_owner_hooks ()).sync_current_task_binding
    ctx.config
    ~agent_name:ctx.agent_name

include Tool_task_completion_review

include Tool_task_args

(* Handlers *)

let creation_priority ?(default = Tool_defaults.Masc_add_task.priority.default) args =
  match Json_util.assoc_member_opt "priority" args with
  | None -> Ok default
  | Some json ->
    (match Shared_types.Json_safe_integer.of_json json with
     | Ok priority when priority >= 1 && priority <= 5 -> Ok priority
     | Ok _ | Error _ -> Error "Priority must be an integer between 1 and 5")
;;

let handle_add_task ?created_by ~tool_name ~start_time ctx args =
  (* Only acknowledge a precondition that the workspace actually checked.
     The success path must not re-resolve files after committing the task. *)
  let expected_workspace = Json_util.assoc_member_opt "expected_workspace" args in
  match Workspace.validate_expected_workspace ~config:ctx.config args with
  | Error error ->
      invalid_request ~tool_name ~start_time
        (Workspace.expected_workspace_error_message error)
  | Ok args ->
  let valid_keys =
    [ "title"
    ; "priority"
    ; "description"
    ; "goal_id"
    ; "contract"
    ; "predecessor_task_id"
    ; "creation_request_id"
    ]
  in
  let unknown = unknown_args ~valid_keys args in
  if Stdlib.List.length unknown > 0 then
    (* Schema rejection — operator passed unknown
       argument names. [Workflow_rejection]. *)
    invalid_request ~tool_name ~start_time
      (Printf.sprintf
        "Unknown argument(s): %s. Valid: %s"
        (String.concat ", " unknown)
        (String.concat ", " valid_keys))
  else
  let title = get_string args "title" "" in
  let description = get_string args "description" "" in
  let goal_id =
    match Safe_ops.json_string_opt "goal_id" args with
    | Some s when not (String.equal (String.trim s) "") -> Some (String.trim s)
    | _ -> None
  in
  (* Existence + terminal validation happens in
     [Workspace.add_task_with_result] inside the backlog lock (typed
     [Unknown_predecessor] / [Invalid_predecessor] / [Predecessor_not_terminal] errors). *)
  let predecessor_task_id =
    match Safe_ops.json_string_opt "predecessor_task_id" args with
    | Some s when not (String.equal (String.trim s) "") -> Some (String.trim s)
    | _ -> None
  in
  let contract_result = parse_task_contract args in
  let creation_result = Tool_task_args.parse_task_creation_request_id args in
  let trimmed_title = String.trim title in
  (* title/priority/goal_id/contract validation — all
     caller-input violations. [Workflow_rejection]. *)
  if String.equal trimmed_title "" then
    invalid_request ~tool_name ~start_time
      "Task title cannot be empty or whitespace-only"
  else
    match creation_priority args, contract_result, creation_result with
    | Error error, _, _ | _, Error error, _ | _, _, Error error ->
        invalid_request ~tool_name ~start_time error
    | Ok priority, Ok contract, Ok creation_request_id ->
        let add_result =
          let created_by =
            match created_by with
            | Some author -> author
            | None -> ctx.agent_name
          in
          Task_goal_assignment.add_task_with_result ?contract
            ?creation_request_id ?goal_id
            ?predecessor_task_id
            ~created_by ctx.config ~title:trimmed_title
            ~priority ~description
        in
        (match add_result with
         | Ok created ->
           Tool_result.make_ok
             ~tool_name
             ~start_time
             ~data:
               (`Assoc
                  ([ "ok", `Bool true
                  ; "task_id", `String created.task_id
                  ; "creation_request_id", Json_encode.string_opt
                      (Option.map Masc_domain.task_creation_request_id_to_string creation_request_id)
                  ; "summary", `String created.summary
                  ; "title", `String trimmed_title
                  ; "priority", `Int priority
                  ; "description", `String description
                  ; "goal_id", Json_encode.string_opt goal_id
                  ; ( "predecessor_task_id"
                    , Json_encode.string_opt predecessor_task_id )
                  ] @ Option.fold ~none:[] ~some:(fun observed -> ["workspace", observed]) expected_workspace))
             ()
         | Error (Workspace.Goal_source_unavailable unavailable) ->
           Goal_unavailable_envelope.tool_result ~tool_name ~start_time unavailable
         | Error
             (( Workspace.Goal_lock_failed _
              | Workspace.Unknown_goal _
              | Workspace.Ambiguous_goal _
              | Workspace.Goal_closed _
              | Workspace.Backlog_read_failed _
              | Workspace.Goal_link_write_failed _
              | Workspace.Backlog_write_failed _
              | Workspace.Unexpected_error _
              | Workspace.Unknown_predecessor _
              | Workspace.Invalid_predecessor _
              | Workspace.Predecessor_not_terminal _ ) as err) ->
           let class_, effect_disposition =
             match err with
             (* The Goal and the predecessor are checked before the Task is
                written. *)
             | Workspace.Unknown_goal _ | Workspace.Ambiguous_goal _ | Workspace.Goal_closed _
             | Workspace.Unknown_predecessor _
             | Workspace.Invalid_predecessor _
             | Workspace.Predecessor_not_terminal _ ->
               Tool_result.Workflow_rejection, Tool_result.Proven_pre_effect
             | Workspace.Goal_source_unavailable _ | Workspace.Goal_lock_failed _
             | Workspace.Backlog_read_failed _
             | Workspace.Goal_link_write_failed _ | Workspace.Backlog_write_failed _
             | Workspace.Unexpected_error _ ->
               Tool_result.Runtime_failure, Tool_result.Effect_outcome_unknown
           in
           let message = Workspace.add_task_error_to_string err in
           Tool_result.make_err ~class_ ~effect_disposition ~tool_name ~start_time
             ~data:(`String message) message)

(* Assign an existing goalless task to a goal. Thin adapter
   over [Task_goal_assignment.set_task_goal], which holds the precondition
   checks. All caller-input violations are [Workflow_rejection]. *)
let handle_set_goal ~tool_name ~start_time ctx args =
  match Workspace.validate_expected_workspace ~config:ctx.config args with
  | Error error ->
    invalid_request ~tool_name ~start_time
      (Workspace.expected_workspace_error_message error)
  | Ok args ->
  let valid_keys = [ "task_id"; "goal_id" ] in
  let unknown = unknown_args ~valid_keys args in
  if Stdlib.List.length unknown > 0 then
    invalid_request ~tool_name ~start_time
      (Printf.sprintf "Unknown argument(s): %s. Valid: %s"
        (String.concat ", " unknown)
        (String.concat ", " valid_keys))
  else
    let task_id = String.trim (get_string args "task_id" "") in
    let goal_id = String.trim (get_string args "goal_id" "") in
    if String.equal task_id "" then
      invalid_request ~tool_name ~start_time
        "task_id is required and cannot be empty"
    else if String.equal goal_id "" then
      invalid_request ~tool_name ~start_time
        "goal_id is required and cannot be empty"
    else (
      match Task_goal_assignment.set_task_goal ctx.config ~task_id ~goal_id with
      | Ok () ->
        Tool_result.make_ok
          ~tool_name
          ~start_time
          ~data:
            (`Assoc
               [ ("ok", `Bool true)
               ; ("task_id", `String task_id)
               ; ("goal_id", `String goal_id)
               ])
          ()
      | Error (Task_goal_assignment.Goal_source_unavailable unavailable) ->
        Goal_unavailable_envelope.tool_result ~tool_name ~start_time unavailable
      | Error
          (( Task_goal_assignment.Goal_lock_failed _
           | Task_goal_assignment.Backlog_read_failed _
           | Task_goal_assignment.Unknown_task _
           | Task_goal_assignment.Ambiguous_task _
           | Task_goal_assignment.Unknown_goal _
           | Task_goal_assignment.Ambiguous_goal _
           | Task_goal_assignment.Goal_closed _
           | Task_goal_assignment.Task_finished _
           | Task_goal_assignment.Already_assigned _
           | Task_goal_assignment.Link_write_failed _ ) as err) ->
        let class_, effect_disposition =
          match err with
          (* Every check runs before the link is written. [Already_assigned]
             can follow a backlog write, but that one only records the links
             the Task already has. *)
          | Task_goal_assignment.Unknown_task _ | Task_goal_assignment.Ambiguous_task _
          | Task_goal_assignment.Unknown_goal _
          | Task_goal_assignment.Ambiguous_goal _ | Task_goal_assignment.Goal_closed _
          | Task_goal_assignment.Task_finished _
          | Task_goal_assignment.Already_assigned _ ->
            Tool_result.Workflow_rejection, Tool_result.Proven_pre_effect
          | Task_goal_assignment.Goal_source_unavailable _
          | Task_goal_assignment.Goal_lock_failed _
          | Task_goal_assignment.Backlog_read_failed _
          | Task_goal_assignment.Link_write_failed _ ->
            Tool_result.Runtime_failure, Tool_result.Effect_outcome_unknown
        in
        let message = Task_goal_assignment.set_task_goal_error_to_string err in
        Tool_result.make_err ~class_ ~effect_disposition ~tool_name ~start_time
          ~data:(`String message) message)

let handle_batch_add_tasks ?created_by ~tool_name ~start_time ctx args =
  let valid_item_keys = [ "title"; "priority"; "description"; "goal_id"; "contract" ] in
  let tasks_json = match Json_util.assoc_member_opt "tasks" args with
    | Some (`List l) -> l
    | _ -> []
  in
  if Stdlib.List.length tasks_json = 0 then
    Tool_result.error
      ~failure_class:Tool_result.Workflow_rejection
      ~tool_name ~start_time
      "tasks array is empty or missing"
  else
  let validated = List.mapi (fun idx t ->
    let title = String.trim (Json_util.get_string t "title" |> Option.value ~default:"") in
    let description = Json_util.get_string t "description" |> Option.value ~default:"" in
    let goal_id =
      match Json_util.get_string t "goal_id" with
      | Some s when not (String.equal (String.trim s) "") -> Some (String.trim s)
      | _ -> None
    in
    let contract =
      match Json_util.assoc_member_opt "contract" t with
      | None | Some `Null -> Ok None
      | Some json ->
        parse_task_contract_object json
        |> Result.map Option.some
        |> Result.map_error (fun error ->
          Printf.sprintf "item[%d]: invalid contract payload: %s" idx error)
    in
    if String.equal title "" then
      Error (Printf.sprintf "item[%d]: title cannot be empty" idx)
    else
      match creation_priority ~default:Tool_defaults.Masc_batch_add_tasks.tasks__priority.default t, contract with
      | Error error, _ -> Error (Printf.sprintf "item[%d]: %s" idx error)
      | Ok priority, Ok contract ->
          let has_removed_field name =
            match Json_util.assoc_member_opt name t with
            | None | Some `Null -> false
            | Some _ -> true
          in
          let unknown = unknown_args ~valid_keys:valid_item_keys t in
          if has_removed_field "required_role" then
            Error (Printf.sprintf "item[%d]: required_role is no longer supported" idx)
          else if has_removed_field "required_verifier_role" then
            Error
              (Printf.sprintf "item[%d]: required_verifier_role is no longer supported" idx)
          else if Stdlib.List.length unknown > 0 then
            Error
              (Printf.sprintf "item[%d]: Unknown argument(s): %s. Valid: %s" idx
                 (String.concat ", " unknown)
                 (String.concat ", " valid_item_keys))
          else
            Ok (title, priority, description, contract, goal_id)
      | Ok _, Error error -> Error error
  ) tasks_json in
  let errors = List.filter_map (function Error e -> Some e | Ok _ -> None) validated in
  if Stdlib.List.length errors > 0 then
    Tool_result.error
      ~failure_class:Tool_result.Workflow_rejection
      ~tool_name ~start_time
      (Printf.sprintf "Validation failed:\n%s" (String.concat "\n" errors))
  else
    let tasks =
      List.filter_map (function Ok t -> Some t | Error _ -> None) validated
    in
    let batch_result =
      let created_by =
        match created_by with
        | Some author -> author
        | None -> ctx.agent_name
      in
      Task_goal_assignment.batch_add_tasks_with_contracts_result
        ~created_by ctx.config tasks
    in
    (match batch_result with
     | Ok created ->
       Tool_result.make_ok
         ~tool_name
         ~start_time
         ~data:
           (`Assoc
              [ "ok", `Bool true
              ; "task_ids", `List (List.map (fun task_id -> `String task_id) created.task_ids)
              ; "summary", `String created.summary
              ; "count", `Int created.count
              ])
         ()
     | Error (Workspace.Batch_goal_source_unavailable unavailable) ->
       Goal_unavailable_envelope.tool_result ~tool_name ~start_time unavailable
     | Error
         (( Workspace.Batch_goal_lock_failed _
          | Workspace.Batch_unknown_goal _
          | Workspace.Batch_ambiguous_goal _
          | Workspace.Batch_goal_closed _
          | Workspace.Batch_backlog_read_failed _
          | Workspace.Batch_goal_link_write_failed _
          | Workspace.Batch_backlog_write_failed _
          | Workspace.Batch_unexpected_error _ ) as err) ->
       Tool_result.error
         ~failure_class:(match err with
           | Workspace.Batch_unknown_goal _ | Workspace.Batch_ambiguous_goal _
           | Workspace.Batch_goal_closed _ -> Tool_result.Workflow_rejection
           | Workspace.Batch_goal_source_unavailable _ | Workspace.Batch_goal_lock_failed _
           | Workspace.Batch_backlog_read_failed _
           | Workspace.Batch_goal_link_write_failed _ | Workspace.Batch_backlog_write_failed _
           | Workspace.Batch_unexpected_error _ -> Tool_result.Runtime_failure)
         ~tool_name
         ~start_time
         (Workspace.batch_add_tasks_error_to_string err))

let handle_claim ~tool_name ~start_time ctx args =
  (* #18965 — removed [is_agent_session_bound] hard gate.  Agent-internal tag
     dispatch path bypasses MCP entry session binding, so this gate produced
     false-negative rejects for every agent turn (fleet evidence:
     <base-path>/.masc/agents/ empty while agents run normally; only
     masc_claim/keeper_task_claim failed).  Workspace.claim_task_r works on
     agent_name alone; gate added no real authorization. *)
  if Option.is_some (Json_util.assoc_member_opt "agent_role" args) then
    Tool_result.error
      ~failure_class:Tool_result.Workflow_rejection
      ~tool_name ~start_time
      "agent_role is no longer supported"
  else
  let task_id = get_string args "task_id" "" in
  match validate_task_id task_id with
  | Error e -> result_to_response ~tool_name ~start_time (Error e)
  | Ok task_id ->
  let result =
    Workspace.claim_task_r ctx.config ~agent_name:ctx.agent_name ~task_id ()
  in
  (match result with
   | Ok _ ->
       sync_owner_current_task_binding ctx;
       sync_planning_current_task_with_owned_task ctx
   | Error e -> task_log_warn ~task_id "task claim failed for %s: %s" task_id (Masc_domain.masc_error_to_string e));
  result_to_response ~tool_name ~start_time result

let handle_claim_next ~tool_name ~start_time ctx _args =
  (* #18965 — removed [is_agent_session_bound] hard gate (same rationale as
     [handle_claim] above).  Workspace.claim_next_r operates on
     [~agent_name] alone; backlog read does not require an entry under
     agents_dir. *)
  let result = Workspace.claim_next_r ctx.config ~agent_name:ctx.agent_name () in
  match result with
  | Workspace.Claim_next_claimed { message; task_id; _ } ->
    sync_owner_current_task_binding ctx;
    sync_planning_current_task_with_owned_task ctx;
    append_claim_observation message ~now:(Time_compat.now ())
      ~agent_name:ctx.agent_name ~task_id
    |> Tool_result.ok ~tool_name ~start_time
  | Workspace.Claim_next_no_unclaimed ->
    Tool_result.ok ~tool_name ~start_time "No unclaimed tasks available"
  | Workspace.Claim_next_error e ->
    task_error_response ~tool_name ~start_time e
      (Printf.sprintf "Error: %s" (Masc_domain.masc_error_to_string e))
