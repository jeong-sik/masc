(** Keeper HTTP API handlers — POST handlers + GET sub-routes.

    POST handlers extracted to [Server_dashboard_http_keeper_api_post]
    (godfile decomp). *)

include Server_dashboard_http_keeper_api_post

module Limits = Server_dashboard_http_keeper_read_limits

let handle_keeper_paused_work_post =
  Server_dashboard_http_keeper_paused_work.handle_post
;;

let keeper_composite_cache_ttl_s = 5.0
let keeper_file_changes_cache_ttl_s = 10.0

let keeper_file_changes_cache_key ~masc_root ~keeper_name ~window_hours =
  (* Keep the exact effective window and field boundaries. Display rounding
     must not merge distinct reads, nor may a path contain key separators. *)
  "keeper:file-changes:" ^ Yojson.Safe.to_string (`List [
    `String masc_root;
    `String keeper_name;
    `String (Printf.sprintf "%h" window_hours);
    `Int (Keeper_tool_call_log.committed_revision ~keeper_name);
  ])
;;

(* [/file-changes] answers over a trailing time window rather than a row count.

   A count was tried first and could not say what it had covered:
   [Keeper_tool_call_log.read_recent] fills [n] rows for one keeper by scanning
   a multiple of [n] fleet rows, so asking for 500 of one keeper's calls
   returned 454 on 2026-08-24 and asking for 5,000 returned 1,409 -- and a
   caller cannot tell a keeper that made no more calls from a scan that
   stopped short.
   [read_window] has no row cap, so everything in the window is in the answer
   and the window is a fact the response can state.

   The ceiling is what the read costs, not what the log keeps. [read_window]
   parses every row in the date files the window touches, so the cost is a
   straight line in days: measured against a server holding 2026-08-22..24,
   one keeper's changes took 4.4s over 24h, 8.3s over 48h and 11.0s over 72h.
   The log retains 30 days, and asking for all of them would be about two
   minutes inside one request. Three days is what an operator can wait for.
   Reading further back is a different feature and wants an index, not a
   wider scan. *)
let file_changes_default_window_hours = 24.0
let file_changes_max_window_hours = 72.0

let keeper_metrics_response ~config ~keeper_name req =
  let error status code detail =
    status, `Assoc [ "keeper", `String keeper_name
                  ; Server_refusal.code_field code
                  ; "error", `String detail ]
  in
  if not (Keeper_config.validate_name keeper_name) then
    error `Bad_request
      Server_refusal.Code.(Memory_cleanup Invalid_keeper_name)
      "invalid keeper name"
  else
    let limit_parameters =
      Uri.query (Uri.of_string req.Httpun.Request.target)
      |> List.filter (fun (name, _) -> String.equal name "limit")
    in
    (* Preserve the existing Dashboard's fixed read window. A query cannot
       turn one selected chart into an unbounded ledger scan. The window is
       the rows the metrics store keeps as text, decoded in the job. *)
    let limit = Keeper_status_metrics.recent_metrics_row_count in
    if limit_parameters <> [] then
      error
        `Bad_request
        Server_refusal.Code.(Keeper_read Invalid_metrics_limit)
        (Printf.sprintf "the metrics window is fixed at %d rows" limit)
    else
      let reading =
        Eio_guard.with_named_switch "keeper-metrics-tail" (fun () ->
          Domain_pool_ref.submit_io_or_inline ~name:__FUNCTION__ (fun () ->
            try
              Keeper_status_metrics.newest_metrics_lines_result config ~keeper_name
              |> Result.map (fun lines ->
                List.length lines
                , List.filter_map
                    (fun line -> Result.to_option (Dated_jsonl.parse_line line))
                    lines)
              |> Result.map_error Dated_jsonl.read_error_to_string
            with
            | Sys_error detail -> Error detail
            | Unix.Unix_error (cause, operation, path) ->
              Error (Printf.sprintf "%s %s: %s" operation path (Unix.error_message cause))))
      in
      match reading with
      | Error detail ->
        error `Service_unavailable
          Server_refusal.Code.(Keeper_read Metrics_store_unavailable)
          detail
      | Ok (scanned_rows, parsed_metrics) ->
        let series, window_summary =
          Dashboard_http_keeper_detail.compute_metrics_window
            ~parsed_metrics ~series_points:limit
        in
        (* The projection counts accepted turns and heartbeats. Compare that
           count with physical coverage, so malformed and retired rows remain
           visible as skipped instead of looking like an empty history. *)
        match Json_util.assoc_member_opt "sample_points" window_summary with
        | Some (`Int accepted_rows) when accepted_rows >= 0 && accepted_rows <= scanned_rows ->
          `OK, `Assoc
            [ "keeper", `String keeper_name
            ; "series", `List series
            ; "window_summary", window_summary
            ; "scanned_rows", `Int scanned_rows
            ; "skipped_rows", `Int (scanned_rows - accepted_rows)
            ; "limit", `Int limit
            ]
        | _ ->
          error `Service_unavailable
            Server_refusal.Code.(Keeper_read Metrics_projection_invalid)
            "metrics projection row count disagrees with the read window"
;;

let cached_assoc_body_or_self cached fields =
  match List.assoc_opt "body" fields with
  | Some body -> body
  | None -> cached
;;

let cached_keeper_runtime_trace_json config name ?trace_id ?turn_id ?cursor ~limit () =
  let read () =
    Domain_pool_ref.submit_io_or_inline ~name:__FUNCTION__ (fun () ->
      keeper_runtime_trace_json config name ?trace_id ?turn_id ?cursor ~limit ()) in
  let status, body =
    (match cursor with
    | Some _ ->
        let status, body = read () in
        ( (match status with
           | `OK -> `OK
           | `Not_found -> `Not_found
           | `Conflict -> `Conflict
           | `Bad_request -> `Bad_request)
        , body )
    | None ->
      let key = keeper_runtime_trace_cache_key config name ?trace_id ?turn_id ~limit () in
      let cached = Dashboard_cache.get_or_compute key ~ttl:Limits.keeper_hot_path_cache_ttl_s @@
        Pool_work.cpu ~name:__FUNCTION__ (fun () ->
          let status, body = read () in
          let wire = match status with
            | `OK -> "ok" | `Not_found -> "not_found" | `Conflict -> "conflict"
            | `Bad_request -> "bad_request" in
          `Assoc ["status", `String wire; "body", body]) in
      (match cached with
       | `Assoc fields ->
         let status = match List.assoc_opt "status" fields with
           | Some (`String "ok") -> `OK
           | Some (`String "not_found") -> `Not_found | Some (`String "conflict") -> `Conflict
           | Some (`String "bad_request") -> `Bad_request
           (* A cached status this build cannot name is not a 200: decoding
              it as `OK would mask not_found/conflict and skip the conflict
              invalidation below. Surface it as a server error instead. *)
           | _ -> `Internal_server_error in
         status, cached_assoc_body_or_self cached fields
       | other -> `Internal_server_error, other)
     : [> `OK | `Not_found | `Conflict | `Bad_request | `Internal_server_error ]
         * Yojson.Safe.t)
  in
  (match status with
   | `Conflict -> invalidate_keeper_runtime_traces ~base_path:config.Workspace.base_path ~name
   | `OK | `Not_found | `Bad_request | `Internal_server_error -> ());
  status, body
;;

let cached_keeper_config_json config name =
  (* The response carries the manifest's content revision used by config CAS.
     A TTL cache could hand an editor a superseded token after masc_keeper_up
     or another in-process writer commits, so this authority-bearing endpoint
     always reads the current bytes. *)
  Domain_pool_ref.submit_io_or_inline ~name:__FUNCTION__ (fun () ->
    Dashboard_http_keeper.keeper_config_json config name)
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

let keeper_composite_status_to_string = function
  | `OK -> "ok"
  | `Not_found -> "not_found"
  | `Internal_server_error -> "internal_server_error"
;;

let keeper_composite_status_of_string_opt = function
  | "ok" -> Some `OK
  | "not_found" -> Some `Not_found
  | "internal_server_error" -> Some `Internal_server_error
  | _ -> None
;;

let cached_keeper_composite_json config name =
  let cache_key = keeper_composite_cache_key ~base_path:config.Workspace.base_path name in
  let cached =
    Dashboard_cache.get_or_compute cache_key ~ttl:keeper_composite_cache_ttl_s @@ Pool_work.cpu ~name:__FUNCTION__ (fun () ->
      let status, body =
        Domain_pool_ref.submit_io_or_inline ~name:__FUNCTION__ (fun () ->
          match Keeper_registry.get ~base_path:config.base_path name with
          | Some entry ->
            `OK, Server_dashboard_http.dashboard_keeper_composite_json ~config entry
          | None ->
            (match Keeper_meta_store.read_meta config name with
             | Error e -> `Internal_server_error, error_json e
             | Ok None ->
               ( `Not_found
               , error_json (Printf.sprintf "keeper %S not found" name) )
             | Ok (Some m) -> `OK, offline_keeper_composite_json ~config name m))
      in
      `Assoc
        [ "status", `String (keeper_composite_status_to_string status)
        ; "body", body
        ])
  in
  match cached with
  | `Assoc fields ->
    let status =
      match List.assoc_opt "status" fields with
      | Some (`String value) ->
        (match keeper_composite_status_of_string_opt value with
         | Some status -> status
         | None -> `Internal_server_error)
      | _ -> `Internal_server_error
    in
    let body = cached_assoc_body_or_self cached fields in
    status, body
  | other -> `OK, other
;;

module Route = Server_dashboard_http_keeper_get_route
module Chat_history = Server_dashboard_http_keeper_chat_history
module Tool_calls = Server_dashboard_http_keeper_tool_calls
module Memory_reads = Server_dashboard_http_keeper_memory_reads
module Turn_reads = Server_dashboard_http_keeper_turn_reads
module Trace_reads = Server_dashboard_http_keeper_trace_reads
module Prompt_reads = Server_dashboard_http_keeper_prompt_reads

let keeper_get_permission ?include_thinking path =
  Option.bind (Route.of_path path) (Route.permission ?include_thinking)
;;

let handle_keeper_get_subroutes state req request reqd =
  match Route.of_path (Http.Request.path req) with
  | Some Route.(Keeper (Metrics, name)) -> (
    let status, json =
      keeper_metrics_response ~config:(Mcp_server.workspace_config state)
        ~keeper_name:name req
    in
    Http.Response.json_value_on_cpu ~status ~request
      ~extra_headers:(Server_auth.admitted_cors_headers request)
      json reqd)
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
  | Some Route.(Keeper (Chat_initial_reply, name)) ->
    Chat_history.handle_initial_reply_get state request reqd name
  | Some Route.(Keeper (Chat_history, name)) ->
    Chat_history.handle_get state request reqd name
  | Some Route.(Keeper (Checkpoints, name)) -> (
    let (st, json) = keeper_checkpoint_inventory_json (Mcp_server.workspace_config state) name in
    let status : Httpun.Status.t =
      match st with `OK -> `OK | `Not_found -> `Not_found
    in
    Http.Response.json_value ~status ~compress:true ~request:req json reqd)
  | Some Route.(Keeper (File_changes, name)) -> (
    if not (Keeper_config.validate_name name) then
      (* A name that cannot belong to a keeper is refused rather than looked
         up. The window filters rows by an equal string, so a typo would
         otherwise come back as an empty answer -- indistinguishable from a
         real keeper that changed nothing. *)
      respond_error reqd (Printf.sprintf "invalid keeper name: %s" name)
    else
      (* A window that cannot be read is refused, not replaced by the default.
         Answering [?window_hours=abc] over the last day would report a period
         the caller did not ask for, under a field saying it did. Too wide a
         window is different: it is clamped, and the response states the
         window it actually covered. *)
      match
        match Server_utils.query_param req "window_hours" with
        | None -> Ok file_changes_default_window_hours
        | Some raw -> (
            match float_of_string_opt (String.trim raw) with
            | Some hours when hours > 0.0 ->
                Ok (Float.min hours file_changes_max_window_hours)
            | Some _ | None ->
                Error (Printf.sprintf "window_hours must be a positive number: %s" raw))
      with
      | Error detail -> respond_error reqd detail
      | Ok window_hours ->
      let config = Mcp_server.workspace_config state in
      let masc_root = Workspace.masc_dir config in
      let cache_key =
        keeper_file_changes_cache_key ~masc_root ~keeper_name:name ~window_hours
      in
      let payload =
        Dashboard_cache.get_or_compute_payload
          cache_key
          ~ttl:keeper_file_changes_cache_ttl_s
          (Pool_work.cpu ~name:__FUNCTION__ (fun () ->
            (* Folds what the store gained since the last call rather than reading
               the window again: this route answered 1.8-8.8s per call on
               2026-09-06 and was the profile's top allocator. *)
            let tally =
              Keeper_tool_call_log.file_change_tally
                ~keeper_name:name
                ~window_hours
                ()
            in
            `Assoc
              [ ("keeper", `String name)
                (* The window this answer covers, and how many of the keeper's
                   calls fell inside it. Both are stated because the changes alone
                   do not say what was looked at: no changes in an hour and no
                   calls in an hour are different facts. *)
              ; ("window_hours", `Float window_hours)
                (* From the tally, not the row list: the three outcomes partition
                   what was read, and a caller that folds rows as it reads them
                   does not keep the list to measure. *)
              ; ( "calls_in_window"
                , `Int (Keeper_tool_call_file_change.rows_counted tally) )
              ; ( "changes"
                , `List
                    (List.map
                       Keeper_tool_call_file_change.to_json
                       tally.Keeper_tool_call_file_change.changes) )
                (* Both counts ride the answer rather than a log line. A reader
                   drawing changes has to be able to say that a turn wrote more
                   than it can show: over_budget rows are changes whose text the
                   log did not keep. *)
              ; ("over_budget", `Int tally.Keeper_tool_call_file_change.over_budget)
              ; ("malformed", `Int tally.Keeper_tool_call_file_change.malformed)
              ]))
      in
      Server_cached_read_http.respond ~request:req reqd payload)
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
    let st, json = match turn_id with
      | Error detail -> `Bad_request, `Assoc ["error_kind", `String "invalid_turn_id"; "error", `String detail]
      | Ok turn_id -> cached_keeper_runtime_trace_json (Mcp_server.workspace_config state) name
          ?trace_id ?turn_id ?cursor ~limit () in
    let status : Httpun.Status.t =
      match st with
      | `OK -> `OK | `Not_found -> `Not_found | `Bad_request -> `Bad_request | `Conflict -> `Conflict
      | `Internal_server_error -> `Internal_server_error in
    Http.Response.json_value ~status ~compress:true ~request:req json reqd)
  | Some Route.(Keeper (Config, name)) -> (
    let config = (Mcp_server.workspace_config state) in
    let (st, json) =
      cached_keeper_config_json config name
    in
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
  | Some Route.(Keeper (Waiting_inventory, name)) -> (
    if not (Keeper_config.validate_name name) then
      Http.Response.json_value ~status:`Bad_request
        (`Assoc
           [ ("error", `String (Printf.sprintf "invalid keeper name: %s" name)) ])
        reqd
    else
      let expected_instances = Httpun.Headers.get_multi req.headers Sse_wire.instance_header in
      let result = Server_observer_scope.read_if_current ~state ~expected_instances
        ~read:(fun config ->
          Domain_pool_ref.submit_io_or_inline ~name:__FUNCTION__ (fun () ->
            Server_keeper_waiting_inventory.dashboard_json_for_keeper
              config ~keeper_name:name)) in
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
  | Some Route.(Keeper (Board_attention_status, name)) -> (
    (* One Keeper's row of the Board-attention status the operator snapshot
       serves for the fleet. The TUI's summary snapshot leaves Keepers out,
       so a Keeper screen asks here. *)
    if not (Keeper_config.validate_name name) then
      Http.Response.json_value ~status:`Bad_request
        (`Assoc
           [ ("error", `String (Printf.sprintf "invalid keeper name: %s" name)) ])
        reqd
    else
      let config = Mcp_server.workspace_config state in
      let status =
        Domain_pool_ref.submit_io_or_inline ~name:__FUNCTION__ (fun () ->
          Keeper_board_attention_status.read
            ~base_path:config.Workspace.base_path
            ~keeper_names:[ name ])
      in
      Http.Response.json_value ~request:req
        (Keeper_board_attention_status.to_yojson status)
        reqd)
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
            ; "pending", `Bool (Option.is_none note.consumed_at)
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
       Http.Response.json_value_on_cpu ~compress:true ~request:req json reqd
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
  | Some Route.(Keeper (Trajectory, name)) ->
    Trace_reads.handle_trajectory_get state req reqd name
  | Some Route.(Keeper (Transitions, name)) -> (
    let limit =
      Server_utils.int_query_param req "limit" ~default:20
      |> max 1 |> min 50
    in
    let base_path = (Mcp_server.workspace_config state).base_path in
    let phase = Keeper_registry.get_phase ~base_path name in
    let phase_str = match phase with
      | Some p -> `String (Keeper_state_machine.phase_to_string p)
      | None -> `Null
    in
    let transitions =
      Keeper_transition_audit.recent_transitions_json
        ~keeper_name:name ~limit
    in
    let json = `Assoc [
      "keeper", `String name;
      "current_phase", phase_str;
      "count", `Int (json_list_length transitions);
      "transitions", transitions;
    ] in
    Http.Response.json_value ~compress:true ~request:req json reqd)
  (* #12798 Dashboard Gaps: lifecycle event timeline per keeper. *)
  | Some Route.(Keeper (Lifecycle, name)) ->
    let limit =
      Server_utils.int_query_param req "limit" ~default:50
      |> max 1 |> min 200
    in
    let events =
      Keeper_lifecycle_audit.recent_json ~keeper_name:name ~limit
    in
    let json = `Assoc [
      "keeper", `String name;
      "count", `Int (json_list_length events);
      "events", events;
    ] in
    Http.Response.json_value ~compress:true ~request:req json reqd
  | Some Route.(Keeper (Eval, name)) -> (
    let base_path = (Mcp_server.workspace_config state).base_path in
    let limit =
      Server_utils.int_query_param req "limit" ~default:10
      |> max 1 |> min 100
    in
    let snapshots =
      Dashboard_eval_feed.read_latest ~base_path ~agent_name:name ~limit
    in
    let latest_verdict =
      match snapshots with
      | s :: _ -> Some s.Dashboard_eval_feed.verdict
      | [] -> None
    in
    let json = `Assoc [
      ("keeper", `String name);
      ("count", `Int (List.length snapshots));
      ("latest_coverage",
        match latest_verdict with
        | Some v -> `Float v.Dashboard_eval_feed.coverage
        | None -> `Null);
      ("latest_all_passed",
        match latest_verdict with
        | Some v -> `Bool v.Dashboard_eval_feed.all_passed
        | None -> `Null);
      ("snapshots",
        `List (List.map Dashboard_eval_feed.snapshot_to_json snapshots));
    ] in
    Http.Response.json_value ~compress:true ~request:req json reqd)
  | Some Route.(Keeper (State_diagram, name)) -> (
    let base_path = (Mcp_server.workspace_config state).base_path in
    let phase = Keeper_registry.get_phase ~base_path name in
    let current = match phase with Some p -> p | None -> Keeper_state_machine.Offline in
    let mermaid = Keeper_state_machine_mermaid.phase_to_mermaid ~current in
    let phase_str = Keeper_state_machine.phase_to_string current in
    let json =
      `Assoc
        [ "keeper", `String name
        ; "current_phase", `String phase_str
        ; "mermaid", `String mermaid
        ]
    in
    Http.Response.json_value ~compress:true ~request:req json reqd)
  | Some Route.(Keeper (Composite, name)) -> (
    (* Composite lifecycle snapshot derived from the
       registry entry via the [Keeper_composite_observer] pure
       projection. No mutation, no I/O, no provider/token access. *)
    let config = Mcp_server.workspace_config state in
    let status, json = cached_keeper_composite_json config name in
    let status : Httpun.Status.t =
      match status with
      | `OK -> `OK
      | `Not_found -> `Not_found
      | `Internal_server_error -> `Internal_server_error
    in
    Http.Response.json_value ~status ~compress:true ~request:req json reqd)
  | None ->
    respond_error ~status:`Not_found reqd "not found"
