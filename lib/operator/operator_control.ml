open Tool_args
open Result.Syntax

include Operator_control_action

let json_of_dispatch_output body =
  try Yojson.Safe.from_string body with Yojson.Json_error _ -> `String body

let dispatch_keeper (ctx : 'a context) ~tool_name ~args =
  match ctx.delegated_dispatch with
  | None -> Error (Printf.sprintf "%s dispatch unavailable in this context" tool_name)
  | Some dispatch ->
    match dispatch ~name:tool_name ~args with
    | Some result -> Ok result
    | None -> Error (Printf.sprintf "%s dispatch unavailable" tool_name)

let dispatch_keeper_json ctx ~tool_name ~args =
  let* result = dispatch_keeper ctx ~tool_name ~args in
  match result with
  | Tool_result.Completed _ -> Ok (json_of_dispatch_output (Tool_result.message result))
  | Tool_result.Deferred _ | Tool_result.Failed _ -> Error (Tool_result.message result)

let resolve_keeper_meta_for_name (ctx : 'a context) ~(name : string) =
  match Keeper_meta_store.read_effective_meta_resolved ctx.config name with
  | Error err -> Error err
  | Ok None -> Error (Printf.sprintf "keeper not found: %s" name)
  | Ok (Some (resolved_name, meta)) -> Ok (resolved_name, meta)

let diagnostic (ctx : 'a context) ~reply (meta : Keeper_meta_contract.keeper_meta) =
  let lifecycle = Keeper_status_bridge.runtime_lifecycle_reading ctx.config meta in
  let now_ts = Time_compat.now () in
  ( Keeper_status_runtime.keeper_health_state ~meta ~lifecycle
  , Option.map (fun (r : Keeper_registry.Lifecycle_reading.t) -> r.phase) lifecycle
  , Keeper_status_runtime.keeper_diagnostic_json ~meta ~lifecycle ~reply ~now_ts )

(** {1 Domain-specific action handlers} *)

(* A handler returns what its action produced. [execute_action] adds the
   reported [tool_name] from [delegated_tool_name]. The tools a handler
   dispatches are its own business and are named where they are called. *)

let execute_broadcast (ctx : 'a context) ~sender_origin ~from_agent ~message =
  let* result =
    match
      (* The operator addressing the workspace is speech. *)
      Workspace.broadcast
        ~audience:Workspace_broadcast.Fleet_conversation
        ~sender_origin ctx.config ~from_agent ~content:message
    with
    | Ok result -> Ok result
    | Error error -> Error (Workspace.broadcast_error_to_string error)
  in
  let result_status =
    match result.mention_delivery with
    | Workspace_broadcast.Passive
    | Workspace_broadcast.Accepted
    | Workspace_broadcast.Already_accepted -> ActionOk
    | Workspace_broadcast.Pending
    | Workspace_broadcast.Deferred _ -> ActionDeferred
    | Workspace_broadcast.Rejected _ -> ActionError
  in
  Ok (Workspace_broadcast.broadcast_delivery_to_yojson result, result_status)

let execute_task_inject (ctx : 'a context) ~title ~priority ~description =
  Workspace.add_task_with_result ctx.config ~title ~priority ~description
  |> Result.map (fun (created : Workspace.add_task_success) -> `String created.summary)
  |> Result.map_error Workspace.add_task_error_to_string

let execute_keeper_probe (ctx : 'a context) ~keeper_caller keeper =
  let name = Keeper_id.Keeper_name.to_string keeper in
  let status_args =
    `Assoc
      [
        ("name", `String name);
        ("fast", `Bool false);
        ("include_context", `Bool false);
        ("include_metrics_overview", `Bool true);
        ("include_history_tail", `Bool false);
      ]
  in
  let* status_json =
    dispatch_keeper_json ctx ~tool_name:"masc_keeper_status" ~args:status_args
  in
  let* resolved_name, meta = resolve_keeper_meta_for_name ctx ~name in
  let reply =
    if Keeper_access.check_in_process ~caller:keeper_caller ~keeper:resolved_name
         ~scope:Keeper_access_scope.Private_read
    then Operator_keeper_reply.read ~scope:Probe ~base_dir:ctx.config.base_path ~keeper_name:resolved_name
    else Keeper_status_runtime.Reply_not_read
  in
  let _, _, diagnostic = diagnostic ctx ~reply meta in
  Ok (`Assoc [ ("status", status_json); ("diagnostic", diagnostic) ])

type recovery =
  | Not_required
  | Stopping
  | Stop_failed
  | Starting
  | Start_failed
  | Unverified
  | Not_recovered
  | Recovered

let recovery_fields = function
  | Not_required -> ActionOk, "not_required", false
  | Stopping -> ActionDeferred, "stopping", false
  | Stop_failed -> ActionError, "stop_failed", false
  | Starting -> ActionDeferred, "starting", false
  | Start_failed -> ActionError, "start_failed", false
  | Unverified -> ActionError, "unverified", false
  | Not_recovered -> ActionError, "not_recovered", false
  | Recovered -> ActionOk, "recovered", true

let execute_keeper_recover (ctx : 'a context) keeper =
  let* resolved_name, meta =
    resolve_keeper_meta_for_name ctx ~name:(Keeper_id.Keeper_name.to_string keeper)
  in
  let before_health, before_phase, before = diagnostic ctx ~reply:Reply_not_read meta in
  let answer outcome details =
    let status, state, recovered = recovery_fields outcome in
    Ok ( `Assoc ([ "recovery", `String state; "recovered", `Bool recovered; "before", before ]
                 @ details)
       , status )
  in
  let invoke tool_name =
    dispatch_keeper ctx ~tool_name ~args:(`Assoc [ "name", `String resolved_name ])
  in
  let start details =
    let* up = invoke "masc_keeper_up" in
    let details = ("up", Tool_result.data up) :: details in
    match up with
    | Tool_result.Failed err -> answer Start_failed (("message", `String err.message) :: details)
    | Tool_result.Deferred _ -> answer Starting details
    | Tool_result.Completed _ ->
      match resolve_keeper_meta_for_name ctx ~name:resolved_name with
      | Error detail -> answer Unverified (("message", `String detail) :: details)
      | Ok (_, after_meta) ->
        let health, phase, after = diagnostic ctx ~reply:Reply_not_read after_meta in
        let details = ("after", after) :: details in
        match health with
        | Keeper_types.KH_healthy | KH_idle -> answer Recovered details
        | KH_offline when phase = Some Keeper_state_machine.Restarting ->
          answer Starting details
        | KH_offline | KH_failing ->
          let message =
            Printf.sprintf "keeper remained %s after recovery attempt"
              (Keeper_status_runtime.keeper_health_to_string health)
          in
          answer Not_recovered (("message", `String message) :: details)
  in
  let stopping details =
    answer Stopping (("next_action", `String "confirm_recovery_after_shutdown") :: details)
  in
  let with_shutdown details when_clear =
    match Keeper_turn_lifecycle.active_operation ~config:ctx.config resolved_name with
    | Error detail -> answer Unverified (("message", `String detail) :: details)
    | Ok None -> when_clear ()
    | Ok (Some operation) ->
      let open Keeper_shutdown_types in
      let details =
        ("shutdown_operation_id", `String (Operation_id.to_string operation.operation_id)) ::
        ("shutdown_phase", `String (phase_to_string operation.phase)) :: details
      in
      match operation.phase with
      | Prepared | Joining_lanes | Joined_idle | Finalizing_tasks _ | Cleanup_ready _
      | Finalized { completion = Completion_pending _; _ } -> stopping details
      | Blocked _ | Reconciliation_required _
      | Finalized { completion = Completion_delivery_failed _; _ } ->
        answer Stop_failed (("next_action", `String "inspect_shutdown") :: details)
      | Finalized { completion = (Completion_not_requested | Completion_delivered _); _ }
      | Owner_absent _ | Operator_absence_acknowledged _ | Superseded _ ->
        answer Unverified details
  in
  let registered () =
    Keeper_registry.get ~base_path:ctx.config.base_path resolved_name
  in
  with_shutdown [] (fun () ->
    if not (Keeper_status_runtime.keeper_recoverable before_health) then
      answer Not_required
        [ "skipped_reason", `String "keeper is already healthy enough; recovery not required" ]
    else
      match before_phase with
      | Some Keeper_state_machine.Restarting -> answer Starting []
      | Some Offline when Option.exists
          (fun (entry : Keeper_registry.registry_entry) -> entry.conditions.launch_pending)
          (registered ()) -> answer Starting []
      | Some Draining -> stopping []
      | None ->
        (match registered () with
         | None -> start []
         | Some _ -> answer Unverified [])
      | Some (Stopped | Crashed | Offline) -> start []
      | Some (Paused | Running) ->
        let* down = invoke "masc_keeper_down" in
        let details = [ "down", Tool_result.data down ] in
        match down with
        | Tool_result.Failed err -> answer Stop_failed (("message", `String err.message) :: details)
        | Tool_result.Deferred _ -> stopping details
        | Tool_result.Completed _ ->
          (* Submission can complete while the shutdown still owns admission.
             Neither its acceptance nor a missing lane releases that fence. *)
          with_shutdown details (fun () ->
            match registered () with
            | Some _ -> answer Unverified details
            | None -> start details))

let execute_keeper_message (ctx : 'a context) ~keeper ~message =
  let args =
    `Assoc
      [ "target", `String (Keeper_id.Keeper_name.to_string keeper)
      ; "capability", `String "invoke_turn"
      ; "prompt", `String message
      ]
  in
  dispatch_keeper_json ctx ~tool_name:Keeper_tool_name.(to_string Keeper_delegate) ~args

let execute_action (ctx : 'a context) ~keeper_caller ~sender_origin (request : action_request) :
    (Yojson.Safe.t * action_result_status, string) result =
  let completed result = Ok (result, ActionOk) in
  let* result, result_status =
    match request.action with
    | Broadcast { message } ->
      execute_broadcast ctx ~sender_origin ~from_agent:request.actor ~message
    | Task_inject { title; priority; description } ->
      Result.bind (execute_task_inject ctx ~title ~priority ~description) completed
    | Keeper_message { keeper; message } ->
      Result.bind (execute_keeper_message ctx ~keeper ~message) completed
    | Keeper_probe keeper -> Result.bind (execute_keeper_probe ctx ~keeper_caller keeper) completed
    | Keeper_recover keeper -> execute_keeper_recover ctx keeper
  in
  Ok
    ( `Assoc
        [ ("tool_name", `String (delegated_tool_name (catalog_action request.action)))
        ; ("result", result)
        ]
    , result_status )

(* Every action is staged for confirmation and runs from [confirm_json]. What
   is staged, and shown in the preview, is the action as it was read. *)
let action_json ?actor (ctx : _ context) args :
    (Yojson.Safe.t, string) result =
  let actor, actor_source = resolved_actor ?actor ctx in
  let* request = action_request_of_args ~actor args in
  let action_type = catalog_action request.action in
  let target_type = Operator_action_catalog.target_type action_type in
  let target_id = action_target_id request.action in
  let delegated_tool = delegated_tool_name action_type in
  let trace_id = trace_id "ops" in
  let expires_at = Masc_domain.iso8601_of_unix_seconds (Unix.gettimeofday () +. remote_confirm_ttl_seconds) in
  let* token = generate_confirm_token ~clock:ctx.clock ctx.config in
  let preview = preview_of_action request in
  let entry =
    {
      confirm_token = token;
      trace_id;
      actor = request.actor;
      actor_source;
      action_type = Operator_action_catalog.to_string action_type;
      target_type =
        Operator_action_constants.target_type_to_string target_type;
      target_id;
      payload = action_payload request.action;
      delegated_tool;
      created_at = Masc_domain.now_iso ();
      expires_at = Some expires_at;
    }
  in
  let* () = upsert_pending_confirm ctx.config entry in
  append_action_log ctx.config
    {
      trace_id;
      actor = request.actor;
      remote_session_id = ctx.mcp_session_id;
      remote_client_type = remote_client_type_of_context ctx;
      action_type;
      target_type;
      target_id;
      delegated_tool;
      confirmation_state = Preview;
      result_status = ActionOk;
      latency_ms = 0;
      created_at = Masc_domain.now_iso ();
    };
  Ok
    (Tool_args.ok_assoc
       [
         ("trace_id", `String trace_id);
         ("confirm_required", `Bool true);
         ("confirm_token", `String entry.confirm_token);
         ("preview", preview);
         ("tool_name", `String delegated_tool);
         ("expires_at", `String expires_at);
       ])

(** The closed decision type of the operator confirm gate. Parsing an
    incoming "decision" field yields exactly one of these; unknown values
    are rejected at the parse site instead of falling through to a string
    comparison downstream (#27512). *)
type confirm_decision =
  | Confirm
  | Deny

(* The pending-confirm entry stores its action/target as wire words; the
   action log carries the typed values, so decode strictly at this boundary
   (the words were written from these variants by [action_json]). *)
let log_entry_fields (entry : Operator_pending_confirm.pending_confirm) =
  let open Result.Syntax in
  let* action_type =
    match Operator_action_catalog.of_string entry.action_type with
    | Some action -> Ok action
    | None ->
      Error
        (Printf.sprintf
           "pending-confirm entry has unsupported action_type: %S"
           entry.action_type)
  in
  let* target_type =
    match Operator_action_constants.target_type_of_string entry.target_type with
    | Some target -> Ok target
    | None ->
      Error
        (Printf.sprintf
           "pending-confirm entry has unsupported target_type: %S"
           entry.target_type)
  in
  Ok (action_type, target_type)
;;

type confirm_error =
  | Policy_rejected of string
  | Request_rejected of string
  | Authorization_unread of string

let confirm_error_to_string = function
  | Policy_rejected message | Request_rejected message | Authorization_unread message ->
    message
;;

let confirm_json ?actor ~keeper_caller (ctx : _ context) args :
    (Yojson.Safe.t, confirm_error) result =
  let req result = Result.map_error (fun message -> Request_rejected message) result in
  let actor, actor_source = resolved_actor ?actor ctx in
  let values key =
    match args with
    | `Assoc fields -> List.filter_map (fun (name, value) ->
        if String.equal name key then Some value else None) fields
    | _ -> []
  in
  let* decision =
    match values "decision" with
    | [] -> Ok Confirm
    | [`String "confirm"] -> Ok Confirm
    | [`String "deny"] -> Ok Deny
    | [`String raw] ->
        Error (Request_rejected
          (Printf.sprintf "decision must be \"confirm\" or \"deny\" (got: %S)" raw))
    | _ -> Error (Request_rejected "decision must be one confirm or deny")
  in
  match values "confirm_token" with
  | [`String confirm_token] when String.trim confirm_token <> "" -> (
      let* entries = raw_pending_confirms_result ctx.config |> req in
      match List.find_opt (fun entry ->
        String.equal entry.confirm_token confirm_token) entries with
      | None -> Error (Request_rejected "pending confirmation not found")
      | Some entry when pending_confirm_expired entry ->
          let* action_type, target_type = log_entry_fields entry |> req in
          (* Prune only entries that are still expired under the lock. *)
          let* _ = read_pending_confirms_result ctx.config |> req in
          append_action_log ctx.config
            {
              trace_id = entry.trace_id;
              actor;
              remote_session_id = ctx.mcp_session_id;
              remote_client_type = remote_client_type_of_context ctx;
              action_type;
              target_type;
              target_id = entry.target_id;
              delegated_tool = entry.delegated_tool;
              confirmation_state = Expired;
              result_status = ActionError;
              latency_ms = 0;
              created_at = Masc_domain.now_iso ();
            };
          Audit_log.log_gate_decision ctx.config
            ~agent_id:actor ~trace_id:entry.trace_id
            ~decision:Audit_log.Gate_expired ~action_type:entry.action_type
            ~confirmation_state:(confirmation_state_to_string Expired) ();
          Error (Request_rejected "pending confirmation expired")
      | Some entry when not (String.equal actor entry.actor) ->
          let* action_type, target_type = log_entry_fields entry |> req in
          append_action_log ctx.config
            {
              trace_id = entry.trace_id;
              actor;
              remote_session_id = ctx.mcp_session_id;
              remote_client_type = remote_client_type_of_context ctx;
              action_type;
              target_type;
              target_id = entry.target_id;
              delegated_tool = entry.delegated_tool;
              confirmation_state = Denied;
              result_status = ActionError;
              latency_ms = 0;
              created_at = Masc_domain.now_iso ();
            };
          Audit_log.log_gate_decision ctx.config
            ~agent_id:actor ~trace_id:entry.trace_id
            ~decision:Audit_log.Gate_unauthorized ~action_type:entry.action_type
            ~confirmation_state:(confirmation_state_to_string Denied) ();
          Error (Request_rejected "actor is not allowed to confirm this action")
      | Some entry -> (
          match decision with
          | Deny -> (
            let* action_type, target_type = log_entry_fields entry |> req in
            let* () = consume_pending_confirm ctx.config entry |> req in
            append_action_log ctx.config
              {
                trace_id = entry.trace_id;
                actor;
                remote_session_id = ctx.mcp_session_id;
                remote_client_type = remote_client_type_of_context ctx;
                action_type;
                target_type;
                target_id = entry.target_id;
                delegated_tool = entry.delegated_tool;
                confirmation_state = Denied;
                result_status = ActionOk;
                latency_ms = 0;
                created_at = Masc_domain.now_iso ();
              };
            Audit_log.log_gate_decision ctx.config
              ~agent_id:actor ~trace_id:entry.trace_id
              ~decision:Audit_log.Gate_deny ~action_type:entry.action_type
              ~confirmation_state:(confirmation_state_to_string Denied) ();
            Ok
              (Tool_args.ok_assoc
                 [ "trace_id", `String entry.trace_id
                 ; "decision", `String "deny"
                 ; "tool_name", `String entry.delegated_tool
                 ; "result_status", `String "not_executed"
                 ; "executed_action", pending_confirm_to_yojson entry
                 ]))
          | Confirm ->
            let* action_type, target_type = log_entry_fields entry |> req in
            let started_at = Unix.gettimeofday () in
            let* request = action_request_of_pending_confirm entry |> req in
            let* () =
              let named_keeper =
                match request.action with
                | Broadcast _ | Task_inject _ -> None
                | Keeper_message { keeper; message = _ } ->
                  Some (keeper, Keeper_access_scope.Private_mutate)
                | Keeper_probe keeper -> Some (keeper, Keeper_access_scope.Private_read)
                | Keeper_recover keeper ->
                  Some (keeper, Keeper_access_scope.Operator_admin)
              in
              match named_keeper with
              | None -> Ok ()
              | Some (keeper_name, scope) ->
                Keeper_access.judge_named_keeper
                  ~caller:keeper_caller
                  ~scope
                  ~allow_unregistered_for_admin:false
                  ~keeper:(Keeper_id.Keeper_name.to_string keeper_name)
                |> Result.map_error (fun refusal ->
                  let message = Keeper_access.refusal_to_string refusal in
                  match refusal with
                  | Keeper_access.Denied (_ : Keeper_access.denial) -> Policy_rejected message
                  | Keeper_access.Unjudged (_ : Authz_zone.uncertain) ->
                    Authorization_unread message)
            in
            let* () = consume_pending_confirm ctx.config entry |> req in
            let sender_origin =
              match entry.actor_source, actor_source with
              | Workspace_hooks.Browser_admin, Workspace_hooks.Browser_admin ->
                Masc_domain.Authenticated_operator
              | Workspace_hooks.Other_actor, _
              | Workspace_hooks.Browser_admin, Workspace_hooks.Other_actor ->
                Masc_domain.External_request
            in
            let outcome = execute_action ctx ~keeper_caller ~sender_origin request in
            let result_status =
              match outcome with
              | Ok (_, result_status) -> result_status
              | Error _ -> ActionError
            in
            let latency_ms = int_of_float ((Unix.gettimeofday () -. started_at) *. 1000.0) in
            append_action_log ctx.config
              {
                trace_id = entry.trace_id;
                actor = entry.actor;
                remote_session_id = ctx.mcp_session_id;
                remote_client_type = remote_client_type_of_context ctx;
                action_type;
                target_type;
                target_id = entry.target_id;
                delegated_tool = entry.delegated_tool;
                confirmation_state = Confirmed;
                result_status;
                latency_ms;
                created_at = Masc_domain.now_iso ();
              };
            Audit_log.log_gate_decision ctx.config
              ~agent_id:entry.actor ~trace_id:entry.trace_id
              ~decision:Audit_log.Gate_confirm ~action_type:entry.action_type
              ~confirmation_state:(confirmation_state_to_string Confirmed) ();
            let* executed, _ = outcome |> req in
            let fields =
              [ ("trace_id", `String entry.trace_id)
              ; ("decision", `String "confirm")
              ; ("tool_name", `String entry.delegated_tool)
              ; ("result", executed)
              ; ("executed_action", pending_confirm_to_yojson entry)
              ]
            in
            Ok
              (match result_status with
               | ActionOk -> Tool_args.ok_assoc fields
               | ActionDeferred -> `Assoc (("status", `String "deferred") :: fields)
               | ActionError -> Tool_args.error_assoc fields)))
  | _ -> Error (Request_rejected "confirm_token is required exactly once")
