(** Lifecycle POST handler (boot/shutdown/reset/clear) for keeper dashboard API. *)

open Server_dashboard_http_keeper_api_types

module Http = Http_server_eio

let tool_detail_json body =
  try Yojson.Safe.from_string body with
  | Yojson.Json_error _ -> `String body

(* Typed outcome of a keeper lifecycle action, so the log severity is chosen by
   an exhaustive match rather than a string-parsing wildcard with a permissive
   default (#8605). [Succeeded]/[Already_live]/[Already_absent] are successes (Info);
   [Rejected] (400) and [Dispatch_none] (500) are failures (Warn) — see
   docs/spec/18-log-severity-taxonomy.md.

   The failing variants carry the sentence the caller was given, and that same
   value is what [respond_error] sends, so the log and the HTTP response cannot
   drift apart. Three different gates answer [Rejected] — operator-paused meta,
   a paused registry lane, and the dispatched tool's own error — and without
   the payload the log said only [outcome=rejected], which is not enough to
   tell them apart after the response is gone. *)
type lifecycle_outcome =
  | Succeeded
  | Already_live
  | Already_absent
  | Rejected of string
  | Dispatch_none
  | Persist_failed of string

let lifecycle_log_line ~action ~name ~actor ~duration_ms outcome =
  (* docs/spec/18-log-severity-taxonomy.md: the line carries the
     outcome, so the severity is derived from it (single emission) instead of
     a static [Info] — otherwise a rejected/failed lifecycle action hides
     under the noise floor. Failures are degraded-with-recovery (the client
     gets an error response, the server keeps serving) -> [Warn], except a
     persist failure: the transition was not durably preserved, which the
     taxonomy defines as [Error]. *)
  let level, outcome_s, reason =
    match outcome with
    | Succeeded -> (Log.Info, "ok", None)
    | Already_live -> (Log.Info, "already_live", None)
    | Already_absent -> (Log.Info, "already_absent", None)
    | Rejected why -> (Log.Warn, "rejected", Some why)
    | Dispatch_none -> (Log.Warn, "dispatch_none", None)
    | Persist_failed why -> (Log.Error, "persist_failed", Some why)
  in
  (* [reason] goes last and its newlines collapse to spaces: a dispatched
     tool's error is free text and would otherwise break the line into
     fragments no grep reassembles. *)
  let reason_s =
    match reason with
    | None -> ""
    | Some why ->
      " reason=" ^ String.map (function '\n' | '\r' -> ' ' | c -> c) why
  in
  ( level
  , Printf.sprintf
      "keeper lifecycle %s name=%s actor=%s outcome=%s duration_ms=%d%s"
      action name actor outcome_s duration_ms reason_s )

let wake_result = function
  | Keeper_registry.Exact_wake_signaled -> Ok ()
  | Exact_wake_missing -> Error (`Not_found, "Keeper has no registered lane to wake")
  | Exact_wake_replaced -> Error (`Conflict, "Keeper lane changed before the wake")
  | Exact_wake_not_running phase ->
    Error (`Conflict, "Keeper lane cannot receive a wake while " ^ Keeper_state_machine.phase_to_string phase)
  | Exact_wake_lifecycle_denied denial ->
    Error (`Conflict, "Keeper wake denied: " ^ Keeper_lifecycle_admission.autonomous_denial_to_wire denial)
  | Exact_wake_lifecycle_reserved _ -> Error (`Conflict, "Keeper lifecycle change in progress")

type shutdown_outcome =
  | Shutdown_submitted of { accepted : bool; operation_id : Keeper_shutdown_types.Operation_id.t }
  | Shutdown_target_absent

(* A shutdown is asynchronous. The tool either found no target, created
   an operation or returned the one already in progress. *)
let shutdown_outcome_of_data ~name data =
  let open Result.Syntax in
  let module Fields = Json_decode_fields in
  let absent = Json_util.assoc_member_opt Keeper_turn_lifecycle.already_absent_field data in
  let accepted = Json_util.assoc_member_opt Keeper_turn_lifecycle.accepted_field data in
  match absent, accepted, Json_util.assoc_member_opt "operation_id" data with
  | Some (`Bool true), None, None ->
    let* target = Fields.required_string_field data "name" in
    if String.equal target name then Ok Shutdown_target_absent
    else Error "keeper_down absence belongs to another Keeper"
  | None, Some (`Bool accepted), Some (`String id) ->
    let* target = Fields.required_string_field data "keeper_name" in
    let* operation_id = Keeper_shutdown_types.Operation_id.of_string id in
    if String.equal target name then Ok (Shutdown_submitted { accepted; operation_id })
    else Error "keeper_down operation belongs to another Keeper"
  | _ -> Error "keeper_down returned an ambiguous or missing operation"

type boot_preflight =
  | Boot_allowed of Keeper_registry.registry_entry option
  | Boot_phase_transitioning of Keeper_state_machine.phase
  | Boot_operator_paused
  | Boot_meta_read_failed of string
  | Boot_model_setup_required of Runtime_startup_state.reason

let is_transitioning (entry : Keeper_registry.registry_entry) =
  entry.phase = Keeper_state_machine.Draining
  || entry.phase = Keeper_state_machine.Restarting

type up_workspace_error = Workspace.expected_workspace_error =
  | Invalid_workspace_precondition
  | Workspace_precondition_failed

let validate_up_workspace ~(config : Workspace.config) args =
  Workspace.validate_expected_workspace ~config args

type lifecycle_action =
  | Lifecycle_boot
  | Lifecycle_up
  | Lifecycle_shutdown
  | Lifecycle_reset
  | Lifecycle_clear

let lifecycle_action_to_string = function
  | Lifecycle_boot -> "boot"
  | Lifecycle_up -> "up"
  | Lifecycle_shutdown -> "shutdown"
  | Lifecycle_reset -> "reset"
  | Lifecycle_clear -> "clear"

let lifecycle_action_tool_name = function
  | Lifecycle_boot | Lifecycle_up -> "masc_keeper_up"
  | Lifecycle_shutdown -> "masc_keeper_down"
  | Lifecycle_reset -> "masc_keeper_reset"
  | Lifecycle_clear -> "masc_keeper_clear"

let lifecycle_action_suffix = function
  | Lifecycle_boot -> keeper_suffix_boot
  | Lifecycle_up -> keeper_suffix_up
  | Lifecycle_shutdown -> keeper_suffix_shutdown
  | Lifecycle_reset -> keeper_suffix_reset
  | Lifecycle_clear -> keeper_suffix_clear

(* Keep the tool's failure code and any write receipt. An up refusal can
   follow a committed write, but a name conflict precedes the write. *)
let lifecycle_refusal_json ~action ~name result =
  let fields =
    match action with
    | Lifecycle_up ->
      let receipt = Option.bind (Tool_result.metadata result)
          (Json_util.assoc_member_opt "keeper_config_write") in
      [ "action", `String (lifecycle_action_to_string action); "name", `String name ]
      @ Option.to_list (Option.map (fun value -> "keeper_config_write", value) receipt)
    | Lifecycle_boot | Lifecycle_shutdown | Lifecycle_reset | Lifecycle_clear -> []
  in
  `Assoc ([ "ok", `Bool false; "error", `String (Tool_result.message result)
          ; "detail", Tool_result.data result ] @ fields)

let register_for_up ~config ~name args =
  let module Owner = Server_operator_keeper_owner in
  let refuse status detail = Error (status, error_json ~ok:false detail) in
  match Keeper_turn_up.create_only_requested args with
  | Error detail -> refuse `Bad_request detail
  | Ok create_only ->
    let registration = if create_only then Owner.Create_only config else Owner.Upsert in
    (match Owner.ensure_registered ~registration (Server_auth_context.current ()) name with
     | Ok () -> Ok ()
     | Error Owner.Already_exists ->
       Error (`Conflict, lifecycle_refusal_json ~action:Lifecycle_up ~name
                           (Keeper_turn_up.name_conflict ()))
     | Error Owner.Server_starting ->
       refuse `Service_unavailable "the server is still starting"
     | Error Owner.No_caller ->
       refuse `Service_unavailable "no authenticated caller is bound to this request"
     | Error Owner.Person_keeper ->
       refuse `Forbidden "cannot manage a Person Keeper via Operator lifecycle"
     | Error Owner.Not_admin_session ->
       refuse `Forbidden "Operator Keeper registration requires an active Admin session"
     | Error (Owner.Invalid_name detail) -> refuse `Bad_request detail
     | Error (Owner.Not_recorded detail) -> refuse `Service_unavailable detail)

let handle_keeper_lifecycle_post ?body_str ~sw ~clock ~(action : lifecycle_action)
    state agent_name req reqd =
  let action_wire = lifecycle_action_to_string action in
  let tool_name = lifecycle_action_tool_name action in
  let suffix = lifecycle_action_suffix action in
  match extract_keeper_name_for_suffix (Http.Request.path req) suffix with
  | Error reason -> respond_error reqd reason
  | Ok keeper ->
    let name = Keeper_id.Keeper_name.to_string keeper in
    let config = Mcp_server.workspace_config state in
    let persist_keeper_pause () =
      match Keeper_owner_registry.get ~base_path:config.base_path ~keeper_name:name with
      | Ok owner
        when Option.exists
               (fun (meta : Keeper_meta_contract.keeper_meta) -> meta.paused)
               (Keeper_owner.projection owner).meta ->
        true
      | Ok _ ->
        (match
           Keeper_owner_registry.apply_meta
             ~base_path:config.base_path
             ~keeper_name:name
             (Keeper_owner_reducer.Pause
                { reason =
                    Keeper_latched_reason.Operator_paused
                      { operator_actor = Keeper_latched_reason.Keeper_down }
                ; updated_at = Keeper_meta_contract.now_iso ()
                })
         with
         | Ok (Some _) -> true
         | Ok None ->
          Log.Keeper.warn
            "keeper %s pause: owner metadata missing — skipping paused-state persist"
            name;
          Otel_metric_store.inc_counter
            Keeper_metrics.(to_string PausedStatePersistErrors)
            ~labels:[("phase", Keeper_paused_state_persist_phase.(to_label Lifecycle_pause_persist));
                     ("reason", "meta_missing")]
            ();
          false
         | Error error ->
           Log.Keeper.error
             "keeper %s pause: owner command failed: %s"
             name
             (Keeper_owner_registry.command_error_to_string error);
           Otel_metric_store.inc_counter
             Keeper_metrics.(to_string PausedStatePersistErrors)
             ~labels:
               [ ( "phase"
                 , Keeper_paused_state_persist_phase.(to_label Lifecycle_pause_persist) )
               ; "reason", "owner_command_error"
               ]
             ();
           false)
      | Error lookup_error ->
          Log.Keeper.error
            "keeper %s pause: owner lookup failed: %s"
            name
            (Keeper_owner_registry.lookup_error_to_string lookup_error);
          Otel_metric_store.inc_counter
            Keeper_metrics.(to_string PausedStatePersistErrors)
            ~labels:[("phase", Keeper_paused_state_persist_phase.(to_label Lifecycle_pause_persist));
                     ("reason", "owner_lookup_error")]
            ();
          false
    in
    let keeper_ctx : _ Keeper_tool_surface.context =
      {
        config;
        agent_name;
        sw;
        clock;
        proc_mgr = state.Mcp_server.proc_mgr;
        net = state.Mcp_server.net;
        publication_recovery_provider =
          Mcp_server.publication_recovery_availability_provider state;
      }
    in
    let args_result =
      match action with
      | Lifecycle_clear -> (
          match body_str with
          | None ->
              Error "request body is required for clear"
          | Some raw -> (
              try
                let parsed = Yojson.Safe.from_string raw in
                match parsed with
                | `Assoc fields ->
                    (* The check every other caller of the tool passes. The
                       clear reads [preserve_system_prompt] as absent when it
                       is misspelled or not a boolean, and what it then takes
                       away does not come back. *)
                    Tool_input_validation.check_registered
                      ~name:tool_name
                      (`Assoc (("name", `String name) :: List.remove_assoc "name" fields))
                | _ ->
                    Error "request body must be a JSON object"
              with
              | Yojson.Json_error err ->
                  Error (Printf.sprintf "invalid json: %s" err)))
      | Lifecycle_up -> (
          (* The body carries the create-or-update settings (instructions,
             mention_targets, ...). Empty body still dispatches name-only so
             the contract's own validation — not this route — decides what a
             bare up means. *)
          match body_str with
          | None | Some "" -> Ok (`Assoc [("name", `String name)])
          | Some raw -> (
              try
                let parsed = Yojson.Safe.from_string raw in
                match parsed with
                | `Assoc fields ->
                    Ok (`Assoc (("name", `String name) :: List.remove_assoc "name" fields))
                | _ ->
                    Error "request body must be a JSON object"
              with
              | Yojson.Json_error err ->
                  Error (Printf.sprintf "invalid json: %s" err)))
      | Lifecycle_boot | Lifecycle_shutdown | Lifecycle_reset ->
          Ok (`Assoc [("name", `String name)])
    in
    match args_result with
    | Error msg ->
        respond_error ~ok:false reqd msg
    | Ok args ->
      (* Use the same captured workspace config for admission and dispatch;
         never resolve the global current workspace again between them. *)
      match
        (match action with
         | Lifecycle_up -> validate_up_workspace ~config args
         | Lifecycle_boot | Lifecycle_shutdown | Lifecycle_reset | Lifecycle_clear -> Ok args)
      with
      | Error Invalid_workspace_precondition ->
        respond_error ~request:req ~ok:false reqd "invalid expected_workspace precondition"
      | Error Workspace_precondition_failed ->
        Http.Response.json_value ~status:`Conflict ~request:req
          (Server_refusal.json
             ~code:Server_refusal.Code.(Workspace Workspace_precondition_failed)
             ~fields:[ "ok", `Bool false ]
             "workspace changed since identity probe; Keeper was not created")
          reqd
      | Ok args ->
        let started_at = Eio.Time.now clock in
        let duration_ms () =
          (Eio.Time.now clock -. started_at) *. 1000.0 |> int_of_float
        in
        let log_lifecycle_result (outcome : lifecycle_outcome) =
          let level, line =
            lifecycle_log_line ~action:action_wire ~name ~actor:agent_name
              ~duration_ms:(duration_ms ()) outcome
          in
          Log.Server.emit level line
        in
        Log.Server.info "keeper lifecycle %s name=%s actor=%s started"
          action_wire name agent_name;
        let boot_preflight =
          match action with
          | Lifecycle_up | Lifecycle_shutdown | Lifecycle_reset | Lifecycle_clear ->
            Boot_allowed None
          | Lifecycle_boot ->
            match Keeper_registry.get ~base_path:config.base_path name with
            | Some entry when is_transitioning entry ->
              Boot_phase_transitioning entry.phase
            | Some _ | None ->
              (match
                 if Runtime_startup_state.requires_setup () then
                   match Runtime_startup_state.get () with
                   | Setup_required reason -> Some reason
                   | Not_initialized | Available -> None
                 else None
               with
               | Some reason -> Boot_model_setup_required reason
               | None ->
                 match Keeper_meta_store.read_meta config name with
                 | Error error -> Boot_meta_read_failed error
                 | Ok meta_opt ->
                   (* Re-read the registry entry after metadata I/O yields so a
                      concurrent shutdown or restart cannot slip past the phase
                      guard or report already_live on a draining/stopped lane. *)
                   let current_entry =
                     Keeper_registry.get ~base_path:config.base_path name
                   in
                   (match current_entry with
                    | Some entry when is_transitioning entry ->
                      Boot_phase_transitioning entry.phase
                    | Some _ | None ->
                      (match meta_opt with
                       | None -> Boot_allowed current_entry
                       | Some meta ->
                         (match
                            Keeper_lifecycle_admission.state
                              ~paused:meta.paused
                              ~latched_reason:meta.latched_reason
                          with
                          | Keeper_lifecycle_admission.Paused _ ->
                            Boot_operator_paused
                          | Keeper_lifecycle_admission.Active ->
                            Boot_allowed current_entry))))
        in
        (match boot_preflight with
         | Boot_phase_transitioning phase ->
           let why =
             Printf.sprintf
               "keeper is currently %s; wait for the transition to settle \
                before booting"
               (Keeper_state_machine.phase_to_string phase)
           in
           log_lifecycle_result (Rejected why);
           Http.Response.json_value
             ~status:`Conflict
             ~request:req
             (Server_refusal.json
                ~code:Server_refusal.Code.Keeper_boot_phase_conflict
                ~fields:[ "ok", `Bool false ]
                why)
             reqd
         | Boot_model_setup_required reason ->
           let why = Runtime_startup_state.message reason in
           log_lifecycle_result (Rejected why);
           respond_error ~status:`Service_unavailable ~request:req ~ok:false reqd why
         | Boot_meta_read_failed error ->
           let why =
             Printf.sprintf "keeper boot preflight read failed: %s" error
           in
           log_lifecycle_result (Persist_failed why);
           respond_error
             ~status:`Internal_server_error
             ~request:req
             ~ok:false
             reqd
             why
         | Boot_operator_paused ->
           let why =
             "keeper is operator-paused; commit Resume_owner through the \
              directive endpoint"
           in
           log_lifecycle_result (Rejected why);
           respond_error
             ~status:`Conflict
             ~request:req
             ~ok:false
             reqd
             why
         | Boot_allowed boot_entry ->
        (match boot_entry with
         | Some entry
           when entry.conditions.fiber_alive
                && not entry.conditions.stop_requested
                && entry.phase = Keeper_state_machine.Paused ->
           let why =
             "keeper registry lane is paused; commit Resume_owner through the \
              directive endpoint"
           in
           log_lifecycle_result (Rejected why);
           respond_error
             ~status:`Conflict
             ~request:req
             ~ok:false
             reqd
             why
         | Some entry
           when entry.conditions.fiber_alive
                && not entry.conditions.stop_requested
                && entry.phase = Keeper_state_machine.Running ->
           (* Dashboard boot is an idempotent lifecycle action.  If a keeper
              is already live, do not send it through masc_keeper_up's update
              path: that path intentionally stop/starts changed keepers, and
              doing so during an active turn creates duplicate fibers and
              contradictory stopped/executing surfaces. Wake an already
              running fiber without changing its pause disposition. *)
           (match wake_result (Keeper_registry.wakeup_running_exact ~intent:Reactive_signal entry) with
            | Error (status, why) ->
              log_lifecycle_result (Rejected why);
              respond_error ~status:(status :> Httpun.Status.t) ~request:req ~ok:false reqd why
            | Ok () ->
              log_lifecycle_result Already_live;
              Http.Response.json_value ~compress:true ~request:req
                (`Assoc
                   [ "ok", `Bool true
                   ; "action", `String action_wire
                   ; "name", `String name
                   ; "already_live", `Bool true
                   ; "signalled", `Bool true
                   ; "detail", Keeper_meta_json.meta_to_json entry.meta
                   ])
                reqd)
         | Some _ | None ->
           let operator_registration_ok =
             match action with
             | Lifecycle_up -> register_for_up ~config ~name args
             | Lifecycle_boot | Lifecycle_shutdown | Lifecycle_reset | Lifecycle_clear ->
               Ok ()
           in
           (match operator_registration_ok with
            | Error (status, json) ->
              Http.Response.json_value ~status ~request:req json reqd
            | Ok () ->
           (match Keeper_tool_surface.dispatch
                     ~keeper_caller:(Server_auth_context.keeper_caller ())
                     keeper_ctx ~name:tool_name ~args with
            | Some result when Tool_result.is_success result ->
              (match action with
               | Lifecycle_boot | Lifecycle_clear ->
                 let body = Tool_result.message result in
                 let post_action_result =
                   match action with
                   | Lifecycle_clear ->
                     (match Keeper_registry.get_phase ~base_path:config.base_path name with
                      | Some Keeper_state_machine.Paused
                        when not (persist_keeper_pause ()) ->
                        Error "paused-state persist failed after clear"
                      | Some
                          ( Keeper_state_machine.Paused
                          | Keeper_state_machine.Offline
                          | Keeper_state_machine.Running
                          | Keeper_state_machine.Draining
                          | Keeper_state_machine.Stopped
                          | Keeper_state_machine.Crashed
                          | Keeper_state_machine.Restarting )
                      | None ->
                        Ok ())
                   | Lifecycle_boot | Lifecycle_up | Lifecycle_shutdown | Lifecycle_reset -> Ok ()
                 in
                 (match post_action_result with
                  | Error msg ->
                    log_lifecycle_result (Persist_failed msg);
                    respond_error
                      ~status:`Internal_server_error
                      ~request:req
                      ~ok:false
                      reqd
                      msg
                  | Ok () ->
                    log_lifecycle_result Succeeded;
                    Http.Response.json_value ~compress:true ~request:req
                      (`Assoc
                         [
                           ("ok", `Bool true);
                           ("action", `String action_wire);
                           ("name", `String name);
                           ("detail", tool_detail_json body);
                         ])
                      reqd)
               | Lifecycle_up | Lifecycle_shutdown | Lifecycle_reset ->
                 let post_action_result =
                   match action with
                   | Lifecycle_shutdown ->
                     (match shutdown_outcome_of_data ~name (Tool_result.data result) with
                      | Error detail -> Error detail
                      | Ok Shutdown_target_absent -> Ok (Some Shutdown_target_absent)
                      | Ok (Shutdown_submitted _ as submitted) ->
                        if persist_keeper_pause ()
                        then Ok (Some submitted)
                        else Error "paused-state persist failed after shutdown")
                   | Lifecycle_up | Lifecycle_reset | Lifecycle_boot | Lifecycle_clear -> Ok None
                 in
                 (match post_action_result with
                  | Error msg ->
                    log_lifecycle_result (Persist_failed msg);
                    respond_error
                      ~status:`Internal_server_error
                      ~request:req
                      ~ok:false
                      reqd
                      msg
                  | Ok outcome ->
                    log_lifecycle_result
                      (match outcome with
                       | Some Shutdown_target_absent -> Already_absent
                       | Some (Shutdown_submitted _) | None -> Succeeded);
                    let create_detail =
                      match action with
                      | Lifecycle_up -> [ ("detail", Tool_result.data result) ]
                      | Lifecycle_boot | Lifecycle_shutdown | Lifecycle_reset | Lifecycle_clear ->
                        []
                    in
                    let shutdown_detail =
                      match outcome with
                      | Some Shutdown_target_absent -> [ ("already_absent", `Bool true) ]
                      | Some (Shutdown_submitted { accepted; operation_id }) ->
                        [ "operation_id", `String (Keeper_shutdown_types.Operation_id.to_string operation_id)
                        ; "shutdown_status", `String (if accepted then "submitted" else "already_pending")
                        ]
                      | None -> []
                    in
                    Http.Response.json_value ~compress:true ~request:req
                      (`Assoc
                         ([
                            ("ok", `Bool true);
                            ("action", `String action_wire);
                            ("name", `String name);
                          ]
                         @ create_detail
                         @ shutdown_detail))
                      reqd))
            | Some result ->
              let body = Tool_result.message result in
              log_lifecycle_result (Rejected body);
              Http.Response.json_value ~status:`Bad_request ~request:req
                (lifecycle_refusal_json ~action ~name result)
                reqd
            | None ->
              log_lifecycle_result Dispatch_none;
              respond_error ~status:`Internal_server_error ~request:req ~ok:false
                reqd "dispatch returned None"))))

let complete_resume_missing_registry_lane
      ~sw
      ~clock
      state
      ~config
      ~name
      ~request
      (success : Keeper_paused_work_resume_transaction.success)
  =
  match success.projection with
  | Keeper_paused_work_resume_transaction.Applied _
  | Keeper_paused_work_resume_transaction.Committed_followup_failed
      ( Keeper_paused_work_resume_transaction.Invalid_request _
      | Keeper_paused_work_resume_transaction.Reservation_conflict _
      | Keeper_paused_work_resume_transaction.Receipt_lock_failed _
      | Keeper_paused_work_resume_transaction.Receipt_read_failed _
      | Keeper_paused_work_resume_transaction.Receipt_conflict _
      | Keeper_paused_work_resume_transaction.Operation_conflict
      | Keeper_paused_work_resume_transaction.Receipt_write_failed _
      | Keeper_paused_work_resume_transaction.Durable_meta_read_failed _
      | Keeper_paused_work_resume_transaction.Durable_meta_missing
      | Keeper_paused_work_resume_transaction.Durable_owner_identity_changed
      | Keeper_paused_work_resume_transaction.Durable_owner_not_paused
      | Keeper_paused_work_resume_transaction.Registry_owner_identity_changed
      | Keeper_paused_work_resume_transaction.Registry_owner_not_paused _
      | Keeper_paused_work_resume_transaction.Projection_failed _ ) ->
    success
  | Keeper_paused_work_resume_transaction.Committed_followup_failed
      Keeper_paused_work_resume_transaction.Registry_owner_missing ->
    (match Keeper_meta_store.read_meta config name with
     | Error _ | Ok None -> success
     | Ok (Some meta)
       when meta.paused
            || not
                 (Keeper_id.Trace_id.equal
                    meta.runtime.trace_id
                    success.receipt.expected_trace_id) ->
       success
     | Ok (Some meta) ->
       let keeper_ctx : _ Keeper_types_profile.context =
         { config
         ; agent_name = meta.name
         ; sw
         ; clock
         ; proc_mgr = state.Mcp_server.proc_mgr
         ; net = state.Mcp_server.net
         ; publication_recovery_provider =
             Mcp_server.publication_recovery_availability_provider state
         }
       in
       (match Keeper_keepalive.start_keepalive keeper_ctx meta with
        | Keeper_keepalive.Keepalive_started _
        | Keeper_keepalive.Keepalive_already_registered _ ->
          (match
             Keeper_paused_work_resume_transaction.resume
               config
               ~keeper_name:name
               request
           with
           | Ok replayed -> { replayed with commit_status = success.commit_status }
           | Error _ -> success)
        | ( Keeper_keepalive.Keepalive_lane_ownership_lost
          | Keeper_keepalive.Keepalive_lifecycle_denied _
          | Keeper_keepalive.Keepalive_registration_rejected _
          | Keeper_keepalive.Keepalive_fiber_start_rejected _
          | Keeper_keepalive.Keepalive_launch_callback_failed _
          | Keeper_keepalive.Keepalive_fork_rejected _
          | Keeper_keepalive.Keepalive_account_refused _ ) as outcome ->
          Log.Keeper.warn
            "resume_owner keepalive launch failed for %s: %s"
            name
            (Keeper_keepalive.start_keepalive_outcome_to_string outcome);
          success))
