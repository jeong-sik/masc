(* Helpers, context, add_task, batch_add, claim, claim_next, release —
   extracted to [Tool_task_handlers] (godfile decomp). *)

open Tool_args
include Tool_task_handlers

module Workspace = Workspace_core

let invalid_request ~tool_name ~start_time message =
  Tool_result.make_err ~tool_name ~start_time
    ~class_:Tool_result.Workflow_rejection
    ~effect_disposition:Tool_result.Proven_pre_effect
    ~data:(`String message) message
;;

let workflow_rejection_result
      ~tool_name
      ~start_time
      ?rule_id
      ?recoverable
      ?extra_fields
      message
  =
  let data =
    Workflow_rejection_payload.payload
      ?rule_id
      ?recoverable
      ?extra_fields
      message
  in
  Tool_result.make_err
    ~tool_name
    ~class_:Tool_result.Workflow_rejection
    ~effect_disposition:Tool_result.Proven_pre_effect
    ~start_time
    ~data
    (Yojson.Safe.to_string data)

let handle_transition ~tool_name ~start_time ctx args =
  (* Underscore-prefixed keys (e.g. "_agent_name") are internal protocol markers
     injected by the HTTP transport and dashboard client for identity
     propagation. They are consumed upstream in Client_identity and must not
     trigger the strict-schema "Unknown argument(s)" rejection here. *)
  let is_internal_marker k =
    String.length k > 0 && Char.equal k.[0] '_'
  in
  let unknown = match args with
    | `Assoc kvs ->
      List.filter
        (fun (k, _) ->
          (not (is_internal_marker k))
          && not (List.mem k transition_known_args))
        kvs
    | _ -> []
  in
  if Stdlib.List.length unknown > 0 then
    let names = String.concat ", " (List.map fst unknown) in
    (* schema-rejection — operator passed an unknown
       argument name. [Workflow_rejection]. *)
    invalid_request ~tool_name ~start_time
      (Printf.sprintf "Unknown argument(s): %s. Valid: %s"
        names (String.concat ", " transition_known_args))
  else
  let expected_workspace = Json_util.assoc_member_opt "expected_workspace" args in
  match Workspace.validate_expected_workspace ~config:ctx.config args with
  | Error error ->
    let rule_id =
      match error with
      | Workspace.Invalid_workspace_precondition -> "task_invalid_workspace_precondition"
      | Workspace.Workspace_precondition_failed -> "task_workspace_precondition_failed"
    in
    workflow_rejection_result ~tool_name ~start_time ~rule_id
      (Workspace.expected_workspace_error_message error)
  | Ok args ->
  let task_id = get_string args "task_id" "" in
  match validate_task_id task_id with
  | Error e -> result_to_response ~tool_name ~start_time (Error e)
  | Ok task_id ->
  let action_raw = get_string args "action" "" in
  if String.equal action_raw "" then
    (* required-field violation. [Workflow_rejection]. *)
    invalid_request ~tool_name ~start_time
      (Printf.sprintf "action is required (%s)" (String.concat ", " Masc_domain.valid_task_action_strings))
  else
  match Masc_domain.task_action_of_string action_raw with
  | Error msg ->
      (* Caller passed an unknown action enum value. *)
      invalid_request ~tool_name ~start_time msg
  | Ok action ->
  let action_s = Masc_domain.task_action_to_string action in
  let notes = get_string args "notes" "" in
  let reason = get_string args "reason" "" in
  let handoff_context =
    parse_handoff_context ~agent_name:ctx.agent_name ~action args
  in
  let expected_version = get_int_opt args "expected_version" in
  Workspace.ensure_initialized ctx.config;
  match Workspace_backlog.read_prepared_backlog_r ctx.config with
  | Error msg ->
    let err = Masc_domain.System (Masc_domain.System_error.IoError msg) in
    log_task_transition_failed ~agent_name:ctx.agent_name err;
    result_to_response ~tool_name ~start_time (Error err)
  | Ok prepared ->
  (* The lifecycle decides under the backlog lock. [task_opt] supplies
     observation and metrics only. *)
  let task_opt =
    Workspace_backlog.Task_id_map.find_opt task_id prepared.tasks_by_id
  in
  match handoff_context with
  | Error error ->
      (* handoff_context parse error — caller passed
         malformed payload. *)
      invalid_request ~tool_name ~start_time error
  | Ok handoff_context ->
  (* [now () -. 60.0] used to stand in whenever the status carried no usable
     start: Todo, Done, Cancelled, an unparseable timestamp, or no task at all.
     That number reaches [Metrics_store_eio] as [started_at] and the average is
     computed as [completed_at -. started_at], so every such task recorded a
     duration of exactly one minute — indistinguishable in the aggregate from a
     task that really took one. Absence is [None] and the metric is not
     recorded (#29355). *)
  let started_at_of value = Masc_domain.parse_iso8601_opt value in
  let collaborators_of assignee =
    if (not (String.equal assignee "")) && not (String.equal assignee ctx.agent_name)
    then [ assignee ]
    else []
  in
  let (started_at_actual, collaborators_from_task) = match task_opt with
    | Some t -> (match t.task_status with
        | Masc_domain.InProgress { started_at; assignee } ->
            (started_at_of started_at, collaborators_of assignee)
        | Masc_domain.Claimed { claimed_at; assignee } ->
            (started_at_of claimed_at, collaborators_of assignee)
        (* [started_at] is the producer's original work start, preserved across
           submission and rejection (see task_status). [submitted_at] is when
           verification began, so using it reported the wait, not the work. *)
        | Masc_domain.AwaitingVerification { started_at; assignee; _ } ->
            (started_at_of started_at, collaborators_of assignee)
        | Masc_domain.Todo
        | Masc_domain.Done _
        | Masc_domain.Cancelled _ -> (None, []))
    | None -> (None, [])
  in
  (* Bind the receipt to the request created by this transition, before its
     notification can race with a verdict or another submission. An ordinary
     diagnostic read failure does not reject submission; cancellation still
     propagates through the existing preparation/commit boundary. *)
  let submission_receipt = ref None in
  let prepare_verification_request ~task_id ~assignee ~verification_id ~claim =
    let open Result.Syntax in
    let* write_request = (Atomic.get Workspace_hooks.verification_prepare_request_fn)
      ctx.config ~task_id ~assignee ~verification_id ~claim in
    Ok (fun ~task ->
      let* () = write_request ~task in
      let receipt = match Workspace_verification_store.submission_receipt
        ~base_path:ctx.config.base_path ~request_id:verification_id
        ~task_id ~worker:assignee with
        | Ok receipt -> receipt
        | Error reason ->
          `Assoc ["task_id", `String task_id; "verification_id", `String verification_id;
            "diagnostics_unavailable", `String
              (Workspace_verification_store.evidence_access_failure_to_string
                ~request_id:verification_id reason)]
      in
      submission_receipt := Some receipt;
      Ok ())
  in
  let result =
    Workspace.transition_task_outcome_r
      ctx.config
      ~agent_name:ctx.agent_name
      ~task_id
      ~action
      ~prepare_verification_request
      ?expected_version
      ~notes
      ~reason
      ?handoff_context
      ()
  in
  (* A missing task leaves any binding that still points at it stale, so it
     is reconciled the same way a committed transition is. *)
  (match result with
   | Ok _ | Error (Masc_domain.Task (Masc_domain.Task_error.NotFound _)) ->
     sync_owner_current_task_binding ctx;
     sync_planning_current_task_with_owned_task ctx
   | Error
       ( Masc_domain.Task
           ( Masc_domain.Task_error.AlreadyClaimed _
           | Masc_domain.Task_error.InvalidState _
           | Masc_domain.Task_error.BacklogVersionConflict _
           | Masc_domain.Task_error.InvalidId _
           | Masc_domain.Task_error.TransitionRejected _
           | Masc_domain.Task_error.VerificationSuperseded _ )
       | Masc_domain.Agent _ | Masc_domain.Auth _ | Masc_domain.System _ ) -> ());
  Result.iter_error (log_task_transition_failed ~agent_name:ctx.agent_name) result;
  (* Record metrics *)
  (* A metric with no real start cannot say how long the work took, and an
     invented one is worse than a missing row: it lands in the same average.
     The transition itself is already recorded elsewhere; this hook exists to
     measure duration. *)
  (match result, action, started_at_actual with
  | Ok { noop = false; _ }, Masc_domain.Cancel, Some started_at ->
       (Atomic.get Workspace_hooks.record_task_metric_fn)
         ctx.config
         ~agent_id:ctx.agent_name
         ~task_id
         ~started_at
         ~completed_at:(Some (Time_compat.now ()))
         ~terminal:Task_outcome_measurement.Cancelled
         ~error_message:
           (Some
              (* The same sentence the transition recorded: the caller may have
                 stated it in handoff_context.summary rather than in [reason]. *)
              (match
                 Masc_domain.stated_reason
                   ~reason:(Some reason)
                   ~handoff_context:
                     (Option.map
                        (fun context -> Masc_domain.Handoff_decoded context)
                        handoff_context)
               with
               | Some reason -> reason
               | None -> "Cancelled"))
         ~collaborators:collaborators_from_task
         ~handoff_from:None
         ~handoff_to:None
  | Ok { noop = true; _ }, Masc_domain.Cancel, Some _
  | Ok _, Masc_domain.Cancel, None
  | Ok _, (Masc_domain.Claim | Masc_domain.Start | Masc_domain.Submit_for_verification
            | Masc_domain.Release | Masc_domain.Done_action), _
  | Error _, _, _ -> ());
  let invalid_state_response message =
    workflow_rejection_result
      ~tool_name
      ~start_time
      ~rule_id:"task_transition_invalid_state"
      ~recoverable:false
      ~extra_fields:
        [ "task_id", `String task_id
        ; "action", `String action_s
        ; "requested_agent", `String ctx.agent_name
        ]
      (Printf.sprintf "Invalid task state: %s" message)
  in
  let transition_result_to_response = function
    | Error (Masc_domain.Task (Masc_domain.Task_error.TransitionRejected rejection)) ->
      let data = Tool_task_transition_rejection.payload rejection in
      Tool_result.make_err ~tool_name ~start_time
        ~class_:Tool_result.Workflow_rejection ~effect_disposition:Tool_result.Proven_pre_effect
        ~data (Yojson.Safe.to_string data)
    | Error (Masc_domain.Task (Masc_domain.Task_error.InvalidState message)) ->
      invalid_state_response message
    | Error (Masc_domain.Task (Masc_domain.Task_error.BacklogVersionConflict { expected; actual })) ->
      let data =
        Tool_task_transition_rejection.backlog_version_conflict_payload
          ~task_id
          ~action:action_s
          ~requested_agent:ctx.agent_name
          ~expected
          ~actual
      in
      Tool_result.make_err ~tool_name ~start_time
        ~class_:Tool_result.Workflow_rejection ~effect_disposition:Tool_result.Proven_pre_effect
        ~data (Yojson.Safe.to_string data)
    | (Error (Masc_error.Task (Masc_error.Task_error.NotFound _ | (Masc_error.Task_error.AlreadyClaimed _ | (Masc_error.Task_error.InvalidId _ | Masc_error.Task_error.VerificationSuperseded _)))) | Error (Masc_error.Agent _ | (Masc_error.Auth _ | Masc_error.System _)) | Ok _) as result -> result_to_response ~tool_name ~start_time result
  in
  match result with
  | Error error -> transition_result_to_response (Error error)
  | Ok { message; noop } ->
    let data =
      match !submission_receipt with
      | None -> `String message
      | Some receipt -> `Assoc ["result", `String message; "evidence_capture", receipt]
    in
    (* The precondition was checked before the transition. Do not reopen
       the workspace after committing, or infer the outcome from [message]. *)
    let metadata =
      Option.map (fun workspace ->
        `Assoc [
          "task_transition", `Assoc [
            "workspace", workspace;
            "task_id", `String task_id;
            "action", `String action_s;
            "noop", `Bool noop;
          ]
        ])
        expected_workspace
    in
    Tool_result.make_ok ~tool_name ~start_time ~data ?metadata ()

let handle_update_priority ~tool_name ~start_time ctx args =
  let task_id = get_string args "task_id" "" in
  let priority = get_int args "priority" 3 in
  match Workspace.update_priority ctx.config ~task_id ~priority with
  | Ok (Workspace.Updated { task_id; old_priority; new_priority }) ->
    Tool_result.ok
      ~tool_name
      ~start_time
      (Printf.sprintf "Task %s priority: P%d → P%d" task_id old_priority new_priority)
  | Ok (Workspace.Not_found { task_id }) ->
    Tool_result.error
      ~failure_class:Tool_result.Workflow_rejection
      ~tool_name
      ~start_time
      (Printf.sprintf "Task %s not found" task_id)
  | Error (Workspace.Invalid_priority_target error) ->
    Tool_result.error
      ~failure_class:Tool_result.Workflow_rejection
      ~tool_name ~start_time (Masc_domain.masc_error_to_string error)
  | Error Workspace.Not_initialized ->
    Tool_result.error
      ~failure_class:Tool_result.Workflow_rejection
      ~tool_name
      ~start_time
      "MASC workspace is not initialized"
  | Error (Workspace.Backlog_read_error detail) ->
    Tool_result.error
      ~failure_class:Tool_result.Dependency_unavailable
      ~tool_name
      ~start_time
      (Printf.sprintf "Task priority update could not read the backlog: %s" detail)
  | Error (Workspace.Backlog_write_error detail) ->
    Tool_result.error
      ~failure_class:Tool_result.Dependency_unavailable
      ~tool_name
      ~start_time
      (Printf.sprintf "Task priority update could not commit the backlog: %s" detail)
  | Error (Workspace.Lock_error error) ->
    Tool_result.error
      ~failure_class:Tool_result.Dependency_unavailable
      ~tool_name
      ~start_time
      (Printf.sprintf "Task priority update could not acquire the backlog lock: %s"
         (Masc_domain.masc_error_to_string error))
  | Error (Workspace.Unexpected_error detail) ->
    Tool_result.error
      ~failure_class:Tool_result.Runtime_failure
      ~tool_name
      ~start_time
      (Printf.sprintf "Task priority update failed: %s" detail)

let list_tasks ~tool_name ~start_time ctx args =
  let include_done = Tool_defaults.read get_bool args Tool_defaults.Masc_tasks.include_done in
  let include_cancelled = Tool_defaults.read get_bool args Tool_defaults.Masc_tasks.include_cancelled in
  let list ?status () =
    Tool_result.ok ~tool_name ~start_time
      (Workspace.list_tasks
         ctx.config
         ~include_done
         ~include_cancelled
         ?status)
  in
  let refuse message =
    Tool_result.error
      ~failure_class:Tool_result.Workflow_rejection
      ~tool_name ~start_time message
  in
  match args |> Json_util.assoc_member_opt "status" |> Option.value ~default:`Null with
  | `Null -> list ()
  | `String raw ->
    (match Masc_domain.Task_status_tag.of_string raw with
     | Some status -> list ~status ()
     | None ->
       (* Caller passed an unknown status enum value. Answering
          "No tasks." would read as an empty board. *)
       refuse
         (Printf.sprintf "unknown status %S; expected one of: %s" raw
            (String.concat ", " Masc_domain.valid_task_status_strings)))
  | `Bool _ | `Int _ | `Intlit _ | `Float _ | `List _ | `Assoc _ ->
    refuse "status must be a string"


let handle_tasks ~tool_name ~start_time ctx args =
  let refuse detail = Tool_result.error
    ~failure_class:Tool_result.Workflow_rejection ~tool_name ~start_time detail in
  match Workspace.validate_expected_workspace ~config:ctx.config args with
  | Error error -> refuse (Workspace.expected_workspace_error_message error)
  | Ok args ->
    (match Tool_task_args.parse_task_creation_request_id args with
     | Error detail -> refuse detail
     | Ok None -> list_tasks ~tool_name ~start_time ctx args
     | Ok (Some request_id) ->
       let unknown = Tool_task_args.unknown_args ~valid_keys:["creation_request_id"] args in
       if unknown <> [] then
         refuse "creation_request_id lookup cannot be combined with task-list filters or other arguments"
       else match Workspace.read_task_creation_r ctx.config ~request_id with
         | Error detail -> Tool_result.error
             ~failure_class:Tool_result.Runtime_failure ~tool_name ~start_time detail
         | Ok reading ->
           let state,ids = match reading.Workspace.creation_lookup with
             | Creation_unobserved -> "not_observed",[]
             | Creation_recorded id -> "recorded",[id]
             | Creation_ambiguous ids -> "ambiguous",ids in
           Tool_result.make_ok ~tool_name ~start_time ~data:(`Assoc [
             "ok",`Bool true;
             "creation_request_id",`String (Masc_domain.task_creation_request_id_to_string request_id);
             "workspace",`Assoc ["base_path",`String (Unix.realpath ctx.config.base_path);
                                    "masc_root",`String (Unix.realpath (Workspace.masc_dir ctx.config))];
             "backlog_version",`Int reading.creation_backlog_version;
             "creation_receipt",`Assoc ["state",`String state;
               "task_ids",`List (List.map (fun id -> `String id) ids)]]) ())

let handle_task_history ~read_review ~tool_name ~start_time ctx args =
  let selection =
    let open Result.Syntax in
    (* Preserve transport metadata, but never choose the first of two
       possible Task or verification identities. *)
    let values key =
      match args with
      | `Assoc fields -> List.filter_map (fun (name, value) ->
          if String.equal key name then Some value else None) fields
      | _ -> []
    in
    let single_id key = function
      | [`String id] when String.trim id <> "" -> Ok (String.trim id)
      | _ -> Error (key ^ " must be a single non-empty string")
    in
    let* task_id = single_id "task_id" (values "task_id") in
    let* verification_id =
      match values "verification_id" with
      | [] -> Ok None
      | ids -> Result.map Option.some (single_id "verification_id" ids)
    in
    let+ current_for =
      match values "include_current" with
      | [] | [`Bool false] -> Ok None
      | [`Bool true] ->
          (match verification_id with
           | Some _ -> Ok (Some ctx.agent_name)
           | None -> Error "include_current requires verification_id")
      | _ -> Error "include_current must be a single boolean"
    in
    task_id, verification_id, current_for
  in
  match selection with
  | Error message -> workflow_rejection_result ~tool_name ~start_time message
  | Ok (task_id, verification_id, current_for) ->
    let limit = Tool_defaults.read get_int args Tool_defaults.Masc_task_history.limit in
    (match Domain_pool_ref.submit_io_or_inline ~name:__FUNCTION__ (fun () ->
       Task_history.page ~read_review ?verification_id ?current_for ctx.config ~task_id ~limit) with
     | Ok data -> Tool_result.make_ok ~tool_name ~start_time ~data ()
     | Error error ->
       error_result_typed
         ~tool_name
         ~start_time
         ~code:Internal_error
         ("the Task ledger could not be read: " ^ Dated_jsonl.read_error_to_string error))

include Tool_task_schemas
(* Dispatch function *)
(* The masc_* task tools route on Tool_name.Task_name, so a constructor added
   there is a compile error here rather than a tool that is advertised and then
   answers "unknown". keeper_task_claim is in the keeper_* namespace and is not
   part of that vocabulary. *)
let dispatch_task_name ~read_review ?created_by ctx ~name ~args ~start = function
  | Tool_name.Task_name.Add_task ->
    handle_add_task ?created_by ~tool_name:name ~start_time:start ctx args
  | Tool_name.Task_name.Batch_add_tasks ->
    handle_batch_add_tasks ?created_by ~tool_name:name ~start_time:start ctx args
  | Tool_name.Task_name.Task_history ->
    handle_task_history ~read_review ~tool_name:name ~start_time:start ctx args
  | Tool_name.Task_name.Task_set_goal ->
    handle_set_goal ~tool_name:name ~start_time:start ctx args
  | Tool_name.Task_name.Tasks -> handle_tasks ~tool_name:name ~start_time:start ctx args
  | Tool_name.Task_name.Transition ->
    handle_transition ~tool_name:name ~start_time:start ctx args
  | Tool_name.Task_name.Update_priority ->
    handle_update_priority ~tool_name:name ~start_time:start ctx args
;;

let dispatch_internal ~read_review ?created_by ctx ~name ~args =
  let start = Tool_timing.start () in
  match Tool_name.Task_name.of_string name with
  | Some task_name ->
    Some (dispatch_task_name ~read_review ?created_by ctx ~name ~args ~start task_name)
  | None ->
    (match name with
     | "keeper_task_claim" ->
       (match Tool_task_args.parse_task_claim_request args with
        | Ok Tool_task_args.Claim_next ->
          Some (handle_claim_next ~tool_name:name ~start_time:start ctx args)
        | Ok (Tool_task_args.Claim_specific task_id) ->
          Some
            (handle_claim
               ~tool_name:name
               ~start_time:start
               ctx
               (`Assoc [ "task_id", `String task_id ]))
        | Error reason ->
          Some
            (invalid_request ~tool_name:name
               ~start_time:start
               reason))
     | _ -> None)

let dispatch ~read_review ctx ~name ~args =
  dispatch_internal ~read_review ctx ~name ~args
;;

let dispatch_for_keeper ~read_review ~created_by ctx ~name ~args =
  dispatch_internal ~read_review ~created_by ctx ~name ~args
;;
