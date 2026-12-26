(** Keeper HTTP API handlers — POST handlers + GET sub-routes.

    POST handlers extracted to [Server_dashboard_http_keeper_api_post]
    (godfile decomp). *)

include Server_dashboard_http_keeper_api_post

module Limits = Server_dashboard_http_keeper_read_limits

let handle_keeper_paused_work_post =
  Server_dashboard_http_keeper_paused_work.handle_post
;;

let keeper_config_json config name =
  (* The answer carries the declaration's content revision, which the next
     change of the configuration is checked against, so every read takes the
     current bytes. *)
  Domain_pool_ref.submit_io_or_inline ~name:__FUNCTION__ (fun () ->
    Dashboard_http_keeper_snapshot.keeper_config_json config name)
;;

let offline_keeper_composite_json ~config name (m : Keeper_meta_contract.keeper_meta) =
  let now = Time_compat.now () in
  let phase, attention_state =
    if m.paused
    then "paused", Server_dashboard_http_composite_claims.Attention_paused
    else "offline", Server_dashboard_http_composite_claims.Attention_offline
  in
  let reason =
    if m.paused then "paused_without_registry_entry" else "registry_absent"
  in
  let secret_projection =
    Keeper_secret_projection.dashboard_status_json
      ~base_path:config.Workspace.base_path
      ~keeper_name:name
  in
  `Assoc
    [ "keeper", `String name
    ; "correlation_id", `String (Printf.sprintf "keeper:%s:offline" name)
    ; "run_id", `String (Printf.sprintf "keeper:%s:offline" name)
    ; "ts", `Float now
    ; "phase", `String phase
    ; "turn_phase", `String "idle"
    ; "decision", `Assoc [ "stage", `String "idle" ]
    ; "runtime", `Assoc [ "state", `String "offline" ]
    ; "invariants", `Assoc [ "phase_derivation_agreement", `Bool true ]
    ; "is_live", `Bool false
    ; "live_turn", `Null
    ; "last_outcome", `Null
    ; "idle_seconds", `Int 0
    ; "last_turn_ts", `Float m.runtime.usage.last_turn_ts
    ; "fsm_guard_violations", `Int 0
    ; "fsm_guard_violation_breakdown", `List []
    ; "secret_projection", secret_projection
    ; ( "runtime_attention"
      , `Assoc
          [ ( "state"
            , `String
                (Server_dashboard_http_composite_claims.runtime_attention_state_to_wire
                   attention_state) )
          ; "needs_attention", `Bool true
          ; "blocked", `Bool false
          ; "fiber_stop_requested", `Bool false
          ; "reason", `String reason
          ; "raw_phase", `String phase
          ; "is_live", `Bool false
          ; "source", `String "offline_composite_fallback"
          ; "execution_current", `Bool false
          ; "stale_execution_receipt", `Bool false
          ; "live_turn_started_at", `Null
          ; "live_turn_last_progress_at", `Null
          ] )
    ; "recommended_actions", `List []
    ]
;;

let keeper_composite_json ~config name : Httpun.Status.t * Yojson.Safe.t =
  match Server_dashboard_http_composite_enrich.registered_keeper_composite_json ~config name with
  | Some body -> `OK, body
  | None ->
    (match Keeper_meta_store.read_meta config name with
     | Error e -> `Internal_server_error, error_json e
     | Ok None -> `Not_found, error_json (Printf.sprintf "keeper %S not found" name)
     | Ok (Some m) -> `OK, offline_keeper_composite_json ~config name m)
;;

module Route = Server_dashboard_http_keeper_get_route
module Chat_history = Server_dashboard_http_keeper_chat_history
module Tool_calls = Server_dashboard_http_keeper_tool_calls
module Memory_reads = Server_dashboard_http_keeper_memory_reads
module Turn_reads = Server_dashboard_http_keeper_turn_reads
module Trace_reads = Server_dashboard_http_keeper_trace_reads
module Prompt_reads = Server_dashboard_http_keeper_prompt_reads

let handle_keeper_get_subroutes state req request reqd =
  match Route.of_path (Http.Request.path req) with
  | Some Route.(Keeper (Github_identity, name)) -> (
    if not (Keeper_config.validate_name name) then
      Server_auth.respond_json_value_with_cors ~status:`Bad_request request reqd
        (error_json (Printf.sprintf "invalid keeper name: %s" name))
    else
      let config = Mcp_server.workspace_config state in
      (* Effective meta: the lane is chosen by the TOML-owned
         [sandbox_profile], which a persisted read answers with the default. *)
      match Keeper_meta_store.read_effective_meta config name with
      | Error message ->
        Server_auth.respond_json_value_with_cors ~status:`Internal_server_error request reqd
          (error_json message)
      | Ok None ->
        Server_auth.respond_json_value_with_cors ~status:`Not_found request reqd
          (error_json (Printf.sprintf "keeper %S not found" name))
      | Ok (Some meta) ->
        let hostname =
          match Server_utils.query_param req "hostname" with
          | Some hostname -> hostname
          | None -> Keeper_github_identity.default_hostname
        in
        (match Keeper_github_login_lane.observe ~config ~meta ~hostname with
         | Error message ->
           Server_auth.respond_json_value_with_cors ~status:`Bad_request request reqd
             (error_json message)
         | Ok observation ->
           Server_auth.respond_json_value_with_cors ~status:`OK request reqd
             (Keeper_github_identity.observation_to_yojson observation)))
  | Some Route.(Keeper (Chat_history_page, name)) ->
    Chat_history.handle_page_get state req request reqd name
  | Some Route.(Keeper (Chat_history, name)) ->
    Chat_history.handle_get state request reqd name
  | Some Route.(Keeper (Checkpoints, name)) -> (
    let (st, json) = keeper_checkpoint_inventory_json (Mcp_server.workspace_config state) name in
    let status : Httpun.Status.t =
      match st with `OK -> `OK | `Not_found -> `Not_found
    in
    Http.Response.json_value ~status ~compress:true ~request:req json reqd)
  | Some Route.(Keeper (Paused_work, _)) ->
    Server_dashboard_http_keeper_paused_work.handle_get state req reqd
  | Some Route.(Keeper (Runtime_trace, name)) -> (
    let trace_id = Server_utils.query_param req "trace_id" in
    let turn_id = match Server_utils.query_param req "turn_id" with
      | None -> Ok None
      | Some raw ->
        (match int_of_string_opt (String.trim raw) with
         | Some id -> Ok (Some id)
         | None -> Error "turn_id must be an integer") in
    let cursor = Server_utils.query_param req "cursor" in
    let limit =
      Server_utils.int_query_param req "limit" ~default:200
      |> max 1 |> min Limits.trajectory_max_limit
    in
    match turn_id with
    | Error detail ->
      Http.Response.json_value ~status:`Bad_request ~request:req
        (`Assoc ["error_kind", `String "invalid_turn_id"; "error", `String detail]) reqd
    | Ok turn_id ->
      let config = Mcp_server.workspace_config state in
      Http.Response.json_value_of_work ~request:req
        (Pool_work.cpu ~name:__FUNCTION__ (fun () ->
           let status, body = keeper_runtime_trace_json config name ?trace_id ?turn_id ?cursor ~limit () in
           (status :> Httpun.Status.t), body))
        reqd)
  | Some Route.(Keeper (Config, name)) -> (
    let config = (Mcp_server.workspace_config state) in
    let st, json = keeper_config_json config name in
    let status : Httpun.Status.t =
      match st with `OK -> `OK | `Not_found -> `Not_found
    in
    Http.Response.json_value ~status ~compress:true ~request:req json reqd)
  | Some Route.(Keeper (Tool_stats, name)) ->
    Tool_calls.handle_stats_get state req reqd name
  | Some Route.(Keeper (Tool_result, keeper)) ->
    Tool_calls.handle_result_get state req reqd keeper
  | Some Route.(Keeper (Tool_calls, name)) ->
    Tool_calls.handle_calls_get state req reqd name
  | Some Route.(Keeper (Activity_summary, name)) ->
    Server_dashboard_http_keeper_activity_summary.handle_get state req reqd name
  | Some Route.(Keeper (Waiting_inventory, name)) -> (
    if not (Keeper_config.validate_name name) then
      Http.Response.json_value ~status:`Bad_request
        (`Assoc
           [ ("error", `String (Printf.sprintf "invalid keeper name: %s" name)) ])
        reqd
    else
      let caller = Server_auth_context.keeper_caller () in
      let expected_instances = Httpun.Headers.get_multi req.headers Sse_wire.instance_header in
      let result = Server_observer_scope.read_if_current ~state ~expected_instances
        ~read:(fun config ->
          Domain_pool_ref.submit_io_or_inline ~name:__FUNCTION__ (fun () ->
            Server_keeper_waiting_inventory.dashboard_json_for_keeper
              ~caller config ~keeper_name:name)) in
      (match result with
       | Ok (instance, json) ->
         Http.Response.json_value ~compress:true ~request:req
           ~extra_headers:[Sse_wire.instance_header, instance] json reqd
       | Error error ->
         let status, code = match error with
           | Server_observer_scope.Ambiguous_instance ->
             `Bad_request, Server_refusal.Code.(Observer Observer_instance_ambiguous)
           | Instance_mismatch | Scope_changed ->
             `Conflict, Server_refusal.Code.(Observer Observer_instance_changed) in
         Http.Response.json_value ~status ~request:req
           (`Assoc
              [ Server_refusal.code_field code
              ; "error", `String "observer generation unavailable"
              ])
           reqd))
  | Some Route.(Keeper (Working_context, name)) ->
    Memory_reads.handle_working_context_get state req reqd name
  | Some Route.(Keeper (Memory_facts, name)) ->
    Memory_reads.handle_facts_get state req reqd name
  | Some Route.(Keeper (Memory_journal, name)) ->
    Memory_reads.handle_journal_get state req reqd name
  | Some Route.(Keeper (Memory_os_internals, name)) ->
    Memory_reads.handle_memory_os_internals_get state req reqd name
  | Some Route.(Keeper (Operator_note, name)) -> (
    (* Read-only here: the operator asks whether a note is pending or
       which turn consumed it. The write surface belongs to the operator control
       plane and is a separate change. *)
    (match
       Keeper_operator_note.read ~config:(Mcp_server.workspace_config state) ~keeper:name
     with
     | Ok note ->
       Http.Response.json_value ~compress:true ~request:req
         (`Assoc
            [ "keeper", `String name
            ; "dashboard_surface", `String "/api/v1/keepers/:name/operator-note"
            ; ( "pending"
              , `Bool
                  (match note.delivery with
                   | Keeper_operator_note.Pending -> true
                   | Keeper_operator_note.Consumed _ -> false) )
            ; "note", Keeper_operator_note.to_json note
            ])
         reqd
     | Error (Keeper_operator_note.No_note as error) ->
       Http.Response.json_value ~status:`Not_found
         (`Assoc
            [ "error", `String (Keeper_operator_note.read_error_to_string error) ])
         reqd
     | Error
         ((Keeper_operator_note.Read_unknown_keeper _
          | Keeper_operator_note.Malformed _) as error) ->
       Http.Response.json_value ~status:`Bad_request
         (`Assoc
            [ "error", `String (Keeper_operator_note.read_error_to_string error) ])
         reqd))
  | Some Route.(Keeper (Next_request, name)) -> (
    (* What the next Agent Core request would carry, computed from the values
       a turn uses and nothing a turn owns: no dispatch, no cursor, no note.
       Offloaded from the HTTP serving fiber so checkpoint, turn-record reads,
       and JSON tree construction do not stall concurrent dashboard requests. *)
    let config = Mcp_server.workspace_config state in
    (match
       Domain_pool_ref.submit_cpu_or_inline ~name:__FUNCTION__ (fun () ->
         Keeper_next_request_forecast.forecast ~config ~keeper_name:name
         |> Result.map (fun forecast ->
              match Keeper_next_request_forecast.to_json forecast with
              | `Assoc fields ->
                `Assoc
                  (("dashboard_surface", `String "/api/v1/keepers/:name/next-request")
                   :: fields)
              | (`Bool _ | `Float _ | `Int _ | `Intlit _ | `List _ | `Null | `String _) as json ->
                json))
     with
     | Ok json ->
       Http.Response.json_value ~compress:true ~request:req json reqd
     | Error detail ->
       Http.Response.json_value ~status:`Not_found
         (`Assoc [ "error", `String detail ])
         reqd))
  | Some Route.(Keeper (Prompt_captures, name)) ->
    Prompt_reads.handle_prompt_captures_get state req reqd name
  | Some Route.(Keeper (Prompt_capture, name)) ->
    Prompt_reads.handle_prompt_capture_get state req reqd name
  | Some Route.(Keeper (Prompt_diff, name)) ->
    Prompt_reads.handle_prompt_diff_get state req reqd name
  | Some Route.(Keeper (Provider_input_part, name)) ->
    Prompt_reads.handle_provider_input_part_get state req reqd name
  | Some Route.(Keeper (Reply_memory_formation, name)) ->
    Server_dashboard_http_keeper_memory_formation.handle_get state req reqd name
  | Some Route.(Keeper (Reply_evidence, name)) ->
    Prompt_reads.handle_reply_evidence_get state req reqd name
  | Some Route.(Keeper (Reply_evidence_part, name)) ->
    Prompt_reads.handle_reply_evidence_part_get state req reqd name
  | Some Route.(Keeper (Provider_input, name)) ->
    Prompt_reads.handle_provider_input_manifest_get state req reqd name
  | Some Route.(Keeper (Cache_outcome, name)) ->
    Prompt_reads.handle_cache_outcome_get state req reqd name
  | Some Route.(Keeper (Raw_traces, name)) ->
    Trace_reads.handle_raw_traces_get state req reqd name
  | Some Route.(Keeper (Raw_trace, name)) ->
    Trace_reads.handle_raw_trace_get state req reqd name
  | Some Route.(Keeper (Turn_records, name)) ->
    Turn_reads.handle_records_get state req reqd name
  | Some Route.(Keeper (Turn_transcript, name)) ->
    Turn_reads.handle_transcript_get state req reqd name
  | Some Route.(Keeper (Composite, name)) -> (
    (* Composite lifecycle snapshot derived from the
       registry entry via the [Keeper_composite_observer] pure
       projection. No mutation, no I/O, no provider/token access. *)
    let config = Mcp_server.workspace_config state in
    Http.Response.json_value_of_work ~request:req
      (Pool_work.cpu ~name:__FUNCTION__ (fun () -> keeper_composite_json ~config name))
      reqd)
  | None ->
    respond_error ~status:`Not_found reqd "not found"
