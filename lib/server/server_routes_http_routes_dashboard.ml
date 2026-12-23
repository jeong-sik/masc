(* server_routes_http_routes_dashboard — dashboard route registration. *)

open Server_auth
open Server_dashboard_http
open Server_routes_http_common
open Server_routes_http_keeper_stream

module Http = Http_server_eio
module Handlers = Server_routes_http_dashboard_handlers
module Keeper_api_types = Server_dashboard_http_keeper_api_types

let standard_cache_ttl_s = Server_dashboard_http_core_cache.standard_cache_ttl_s

let execute_output_keeper ~prefix path =
  match Server_utils.extract_path_param ~prefix path with
  | None -> None
  | Some encoded ->
    let keeper = Uri.pct_decode encoded |> String.trim in
    if String.equal keeper "" then None else Some keeper
;;

let handle_execute_output_stream ~sw ~clock _state req inner_reqd =
       let path = Http.Request.path req in
       let keeper =
         match
           execute_output_keeper
             ~prefix:"/api/dashboard/execute-output/"
             path
         with
         | Some value -> Some value
         | None ->
           execute_output_keeper
             ~prefix:"/api/v1/dashboard/execute-output/"
             path
       in
       match keeper with
       | None ->
         Keeper_api_types.respond_error
           ~status:`Bad_request
           ~request:req
           inner_reqd
           "keeper path parameter is required"
       | Some keeper_name when not (Keeper_config.validate_name keeper_name) ->
         Keeper_api_types.respond_error
           ~status:`Bad_request
           ~request:req
           inner_reqd
           "invalid keeper name"
       | Some keeper_name ->
         Server_auth_gate_wrappers.with_keeper_access
           inner_reqd
           ~scope:Server_auth_context.Private_read
           ~keeper:keeper_name
           (fun () ->
         match Server_keeper_event_readers.current () with
         | None -> Server_auth_gate_wrappers.respond_request_authority_missing inner_reqd
         | Some admission ->
         (* Who reads the Keeper can change while the stream is open (RFC
            keeper-events-reach-their-readers D6), so every frame after the
            first is judged again. *)
         let reads_now () = Server_keeper_event_readers.reads_keeper admission ~keeper:keeper_name in
         let headers =
           Httpun.Headers.of_list
             (Server_sse_headers.stream Private_no_store
              @ Http.Response.scoped_headers ()
              @ public_read_cors_headers req)
         in
         let response =
           Server_sse_response.respond ~sw ~clock
             ~stalled_after_s:Server_mcp_transport_http_headers.sse_stalled_after_s
             inner_reqd (Httpun.Response.create ~headers `OK)
         in
         let write_string data =
           match Server_sse_response.send response data with
           | Server_sse_response.Written -> true
           | Closed | Stalled -> false
         in
         let write_json json =
           write_string (Dashboard_execute_output.sse_frame json)
         in
         let subscriber = Dashboard_execute_output.subscribe ~keeper_name in
         (* The handler must return to the HTTP driver before awaiting a
            flush, so the frames go out from a fiber of the response
            ([Server_sse_response.serve]). The subscriber is installed first
            so that events arriving while the first frame is in flight remain
            observable. The response ends the loop when its client is gone,
            and the subscriber goes once the loop has ended. *)
         Server_sse_response.serve ~sw response
           ~release:(fun () -> Option.iter Dashboard_execute_output.unsubscribe subscriber)
           (fun () ->
              match subscriber with
              | None ->
                ignore (write_json (Dashboard_execute_output.event_json ~keeper_name) : bool)
              | Some subscriber ->
                let wrote_initial =
                  write_string
                    (Sse_wire.retry_frame ~milliseconds:sse_dashboard_retry_backoff_ms)
                  && write_json (Dashboard_execute_output.initial_event_json subscriber)
                in
                if wrote_initial then (
                  (* The response writes the keepalive while no event comes. *)
                  let rec loop () =
                    let event = Dashboard_execute_output.take_event subscriber in
                    if reads_now () && write_json (Dashboard_execute_output.stream_event_json event)
                    then loop ()
                  in
                  loop ())))

module For_testing = struct
  include Server_routes_http_routes_runtime_config.For_testing

end

let add_routes ~sw ~clock router =
  Graphql_logs_and_keeper_memory.install_server_memory_health_reader
    (Some
       { Graphql_logs_and_keeper_memory.read_fleet =
           (fun ~base_path ->
             let cache_key, read =
               Server_dashboard_http_keeper_memory_health.fleet_request ~base_path
             in
             (Dashboard_cache.get_or_compute_payload
                ~preparation:Dashboard_cache.Http_encodings cache_key
                ~ttl:standard_cache_ttl_s
                (Pool_work.cpu
                   ~name:"Graphql_logs_and_keeper_memory.keeperMemoryHealth"
                   read))
               .json)
       ; read_row =
           (fun ~base_path ~keeper ->
             Pool_work.submit
               (Pool_work.cpu
                  ~name:"Graphql_logs_and_keeper_memory.keeperMemoryHealthRow"
                  (fun () ->
                    Server_dashboard_http_keeper_memory_health
                    .keeper_memory_health_row_http_json ~base_path ~keeper)))
       });
  router
  (* POST /api/v1/broadcast - HTTP API for external tools *)
  |> Server_route.post (Server_route.Token_permission Masc_domain.CanBroadcast) "/api/v1/broadcast" (fun state agent_name _req reqd ->
         Http.Request.read_body_async reqd (fun body_str ->
           Handlers.handle_broadcast state agent_name reqd body_str
         )
       )
  |> Server_route.prefix_get Server_route.Read_auth
       "/api/dashboard/execute-output/"
       (handle_execute_output_stream ~sw ~clock)
  |> Server_route.prefix_get Server_route.Read_auth
       "/api/v1/dashboard/execute-output/"
       (handle_execute_output_stream ~sw ~clock)
  |> Server_routes_http_routes_setup.add_routes
  |> Server_route.get Server_route.Ready_read_signed_in "/api/v1/runtime/resolved" (fun state req reqd ->
         let json =
           Server_dashboard_runtime_resolved_json.build
             ~generated_at_iso:(Masc_domain.now_iso ())
             ~config:(Mcp_server.workspace_config state)
         in
         Http.Response.json_value ~compress:true ~request:req json reqd)
  (* The operator's accounts: where each credential lives and the usage
     windows its provider reported. Admin only (RFC
     operator-quota-under-accounts §4.2); the public document above names no
     account. *)
  |> Server_route.get (Server_route.Token_permission Server_provider_usage_history.read_permission) "/api/v1/runtime/accounts" (fun _state _agent_name req reqd ->
         let json =
           Server_dashboard_runtime_resolved_json.build_accounts
             ~generated_at_iso:(Masc_domain.now_iso ())
         in
         Http.Response.json_value ~compress:true ~request:req json reqd)
  (* What only a person can clear (RFC
     a-stuck-keeper-spills-to-a-spare-lane-and-the-operator-is-told, 제안 2).
     The list names account scopes, so it takes the accounts read's
     permission. *)
  |> Server_route.get (Server_route.Token_permission Server_provider_usage_history.read_permission) "/api/v1/runtime/alerts" (fun state _agent_name req reqd ->
         (* One workspace scope names the list and is the one it was read
            under: a read crossing a workspace replacement is refused. *)
         let expected_instances = Httpun.Headers.get_multi req.headers Sse_wire.instance_header in
         match
           Server_observer_scope.read_if_current ~state ~expected_instances
             ~read:(fun config -> Server_runtime_alerts.current ~config ~now:(Time_compat.now ()))
         with
         | Ok (instance_id, Ok alerts) ->
           Http.Response.json_value ~compress:true ~request:req
             ~extra_headers:[ Sse_wire.instance_header, instance_id ]
             (Server_runtime_alerts.to_json ~instance_id alerts) reqd
         | Ok ((_ : string), Error Server_runtime_alerts.Authorization_unreadable) ->
           Http.Response.json_value ~status:`Service_unavailable ~request:req
             (`Assoc
                [ "error", `String "the authorization zone cannot say which Keepers are the operator's" ])
             reqd
         | Error error ->
           let status, code =
             match error with
             | Server_observer_scope.Ambiguous_instance ->
               `Bad_request, Server_refusal.Code.(Observer Observer_instance_ambiguous)
             | Instance_mismatch | Scope_changed ->
               `Conflict, Server_refusal.Code.(Observer Observer_instance_changed)
           in
           Http.Response.json_value ~status ~request:req
             (`Assoc [ Server_refusal.code_field code; "error", `String "observer generation unavailable" ])
             reqd)
  |> Server_routes_http_routes_skills.add_routes
  |> Server_routes_http_routes_runtime_config.add_routes
  |> Server_routes_http_routes_runtime_models.add_routes ~sw ~clock
  |> Server_route.get (Server_route.Permission Masc_domain.CanAdmin) "/api/v1/dashboard/logs" (fun state req reqd ->
         match Server_logs_query.of_request req with
         | Error json ->
           Http.Response.json_value ~status:`Bad_request ~compress:true ~request:req json reqd
         | Ok query ->
           let config = Mcp_server.workspace_config state in
           (match Server_logs_query.installation_param req with
            | None ->
              let entries = Server_logs_query.read query in
              (* Bounds read after the slice: seqs are monotonic, so the
                 window can only have grown — never claims more history
                 than the slice actually had available. *)
              let ring_bounds = Log.Ring.bounds () in
              let json = Server_logs_query.to_json ~config query ~ring_bounds entries in
              Http.Response.json_value ~compress:true ~request:req json reqd
            | Some installation ->
              (* One installation's rows are rare among the rest, so they are
                 read from yesterday's and today's daily files, which keep
                 what the ring evicted or did not restore. *)
              (match Server_logs_query.installation_conflicts query with
               | _ :: _ as params ->
                 Http.Response.json_value ~status:`Bad_request ~compress:true ~request:req
                   (`Assoc
                     [ "error", `String "installation_query_conflict"
                     ; ( "message"
                       , `String "installation reads the daily files and takes only limit and level" )
                     ; "params", `List (List.map (fun param -> `String param) params)
                     ])
                   reqd
               | [] ->
                 let logs_dir = Filename.concat (Workspace.masc_dir config) Common.logs_dirname in
                 (match
                    Systhread_host.run ~label:"dashboard-logs-installation" (fun () ->
                      Server_logs_query.read_installation_rows ~logs_dir
                        ~now:(Unix.gettimeofday ()) ~installation
                        ~limit:query.Server_logs_query.limit
                        ~min_level:query.Server_logs_query.min_level)
                  with
                  | Error message ->
                    Http.Response.json_value ~status:`Internal_server_error ~compress:true
                      ~request:req
                      (`Assoc
                        [ "error", `String "log_files_unreadable"
                        ; "message", `String message
                        ; "installation", `String installation
                        ])
                      reqd
                  | Ok { Server_logs_query.entries; unreadable_rows } ->
                    let ring_bounds = Log.Ring.bounds () in
                    let json =
                      Server_logs_query.to_json
                        ~installation:{ Server_dashboard_logs_json.installation; unreadable_rows }
                        ~config query ~ring_bounds entries
                    in
                    Http.Response.json_value ~compress:true ~request:req json reqd)))
       )
  |> Server_route.post (Server_route.Permission Masc_domain.CanReadState) "/api/v1/dashboard/link-previews" (fun state req reqd ->
           let max_bytes = 65_536 in
           Http.Request.read_body_async_with_limit reqd ~max_bytes
             ~on_body:(fun body_str ->
               Handlers.handle_dashboard_link_previews state req reqd body_str)
             ~on_error:(function
               | Http.Request.Too_large limit ->
                 Http.Response.json_value ~status:`Payload_too_large ~request:req
                   (`Assoc [ "ok", `Bool false; "error", `String (Http.Request.too_large_body limit) ])
                   reqd
               | Http.Request.Internal exn ->
                 Http.Response.json_value ~status:`Internal_server_error ~request:req
                   (`Assoc [ "ok", `Bool false; "error", `String (Printexc.to_string exn) ])
                   reqd))
  |> Server_route.get (Server_route.Permission Masc_domain.CanReadState) "/api/v1/dashboard/link-preview-image"
       Handlers.handle_dashboard_link_preview_thumbnail
  |> Server_route.get (Server_route.Permission Masc_domain.CanReadState) "/api/v1/dashboard/workspace-memory-curator" (fun state req reqd ->
           (* The curator owner's activity and last pass, read without waking
              it, so an operator can tell a pass at work from one that waits.
              [owner: null] means this server runs no owner for the workspace
              (no memory lanes here, setup unfinished, or shutting down). *)
           let base_path = (Mcp_server.workspace_config state).base_path in
           match Server_workspace_memory_curator.Status.read ~base_path with
           | Error detail ->
             Http.Response.json_value ~status:`Service_unavailable ~request:req
               (`Assoc [ "error", `String detail ]) reqd
           | Ok None -> Http.Response.json_value ~request:req (`Assoc [ "owner", `Null ]) reqd
           | Ok (Some status) ->
             Http.Response.json_value ~request:req
               (`Assoc [ "owner", Server_workspace_memory_curator.Status.to_json status ]) reqd)
  |> Server_route.get Server_route.Ready_read_signed_in "/api/v1/dashboard/keeper-memory-health" (fun state req reqd ->
         let base_path = (Mcp_server.workspace_config state).base_path in
         (* [?keeper=] answers that Keeper's row alone, so a reader told that
            one Keeper's row moved reads that row instead of the fleet. *)
         match Option.map String.trim (Server_utils.query_param req "keeper") with
         | None ->
           let cache_key, read = Server_dashboard_http_keeper_memory_health.fleet_request ~base_path in
           respond_cached_read ~request:req ~reqd ~cache_key
             ~ttl:standard_cache_ttl_s (Pool_work.cpu ~name:__FUNCTION__ read)
         | Some "" ->
           respond_json_value_with_cors ~status:`Bad_request req reqd
             (`Assoc [ "error", `String "keeper is empty" ])
         | Some keeper ->
           Http.Response.json_value ~compress:true ~request:req
             (Pool_work.submit
                (Pool_work.cpu ~name:__FUNCTION__ (fun () ->
                   Server_dashboard_http_keeper_memory_health.keeper_memory_health_row_http_json
                     ~base_path ~keeper)))
             reqd)
  |> Server_routes_http_routes_keeper_gate.add_routes
  |> Server_route.post (Server_route.Token_permission Masc_domain.CanAdmin) "/api/v1/dashboard/schedule/prune" (fun state operator_name request reqd ->
           let config = Mcp_server.workspace_config state in
           match Server_dashboard_http_schedule_actions.prune_request_http_json
                   ~config ~operator_name ~target:request.Httpun.Request.target with
           | Ok json -> respond_json_value_with_cors request reqd json
           | Error message ->
             respond_json_value_with_cors ~status:`Bad_request request reqd
               (operator_error_json message)
         )
  |> Server_route.get (Server_route.Permission Masc_domain.CanAdmin) "/api/v1/operator/digest" (fun state req reqd ->
         let actor =
           match Server_auth_context.current () with
           | Some ctx -> Some (Server_auth_context.actor_of_principal ctx.caller.principal)
           | None -> Server_auth.dashboard_actor_for_request req
         in
         match operator_digest_http_json ~state ~clock ~actor with
         | Ok json ->
             Http.Response.json_value ~compress:true ~request:req json reqd
         | Error message ->
             respond_json_value_with_cors ~status:`Bad_request req reqd (operator_error_json message)
       )
  |> Server_route.post (Server_route.Tool_actor { tool_name = "masc_operator_action" }) "/api/v1/operator/action" (fun state authorized_actor req reqd ->
         let request = req in
         let auth_caller =
           Option.map (fun (ctx : Server_auth_context.caller_context) -> ctx.caller)
             (Server_auth_context.current ())
         in
         let legacy_keeper_caller = legacy_operator_keeper_caller () in
         Http.Request.read_body_async reqd (fun body_str ->
           try
             let args = Yojson.Safe.from_string body_str in
             let result =
               match auth_caller with
               | Some caller ->
                 operator_action_for_caller_http_json ~state ~sw ~clock ~caller ~args
               | None ->
                 operator_action_http_json
                   ~keeper_caller:legacy_keeper_caller ~state ~sw ~clock ~authorized_actor req ~args
             in
             match result with
             | Ok json ->
                 respond_json_value_with_cors request reqd json
             | Error message ->
                 respond_json_value_with_cors ~status:`Bad_request request reqd (operator_error_json message)
           with Yojson.Json_error msg ->
             respond_json_value_with_cors ~status:`Bad_request request reqd (operator_error_json (Printf.sprintf "invalid json: %s" msg))
         )
       )
  |> Server_route.post (Server_route.Tool_actor { tool_name = "masc_operator_confirm" }) "/api/v1/operator/confirm" (fun state authorized_actor req reqd ->
         let request = req in
         let auth_caller =
           Option.map (fun (ctx : Server_auth_context.caller_context) -> ctx.caller)
             (Server_auth_context.current ())
         in
         let legacy_keeper_caller = legacy_operator_keeper_caller () in
         Http.Request.read_body_async reqd (fun body_str ->
           try
             let args = Yojson.Safe.from_string body_str in
             let result =
               match auth_caller with
               | Some caller ->
                 operator_confirm_for_caller_http_json ~state ~sw ~clock ~caller ~args
               | None ->
                 operator_confirm_http_json
                   ~keeper_caller:legacy_keeper_caller ~state ~sw ~clock ~authorized_actor req ~args
             in
             match result with
             | Ok json ->
                 respond_json_value_with_cors request reqd json
             | Error (Operator_control.Policy_rejected message) ->
                 respond_json_value_with_cors ~status:`Forbidden request reqd (operator_error_json message)
             | Error (Operator_control.Request_rejected message) ->
                 respond_json_value_with_cors ~status:`Bad_request request reqd (operator_error_json message)
           with Yojson.Json_error msg ->
             respond_json_value_with_cors ~status:`Bad_request request reqd (operator_error_json (Printf.sprintf "invalid json: %s" msg))
         )
       )
  |> Server_route.post (Server_route.Token_permission Masc_domain.CanAdmin) "/api/v1/dashboard/goals/candle/hold/release" (fun state _actor req reqd ->
         Http.Request.read_body_async reqd (fun body ->
           let bad_request message =
             Error (`Bad_request, Keeper_api_types.error_json ~ok:false message) in
           let parse_hold_identity fields =
             let expected = List.filter (fun (key, _) -> String.equal key "expected_hold") fields in
             match expected with
             | [] -> Ok None
             | [_, `Assoc entries] when List.length entries = 2 ->
               (match List.assoc_opt "request_id" entries, List.assoc_opt "verification_run_id" entries with
                | Some (`String request_id), Some (`String verification_run_id)
                  when String.trim request_id <> "" && String.trim verification_run_id <> "" ->
                  Ok (Some ({request_id; verification_run_id} : Candle_hold_release.hold_identity))
                | _ -> bad_request "expected_hold must contain request_id and verification_run_id")
             | _ -> bad_request "invalid expected_hold precondition" in
           let answer =
             let open Result.Syntax in
             let* json = match Yojson.Safe.from_string body with
               | json -> Ok json
               | exception Yojson.Json_error detail -> bad_request ("invalid JSON: " ^ detail) in
             let* goal_id, hold = match json with
               | `Assoc fields ->
                 (match List.assoc_opt "goal_id" fields with
                  | Some (`String goal_id) when String.trim goal_id <> "" ->
                    let* hold = parse_hold_identity fields in
                    Ok (String.trim goal_id, hold)
                  | Some (`String _) -> bad_request "goal_id must not be blank"
                  | Some _ -> bad_request "goal_id must be a string"
                  | None -> bad_request "goal_id field is required")
               | _ -> bad_request "the body must be a JSON object" in
             let config = Mcp_server.workspace_config state in
             let* _workspace_matched =
               Workspace.validate_expected_workspace ~config json
               |> Result.map_error Server_refusal.expected_workspace_error in
             Domain_pool_ref.submit_io_or_inline ~name:__FUNCTION__ (fun () ->
               match Candle_hold_release.release ~now:(fun () -> Eio.Time.now clock) ~config
                       ~goal_id ~expected_hold:hold with
               | Ok outcome ->
                 (match outcome with
                  | Candle_hold_release.Released _ -> Candle_payout_worker.wake ()
                  | Candle_hold_release.Not_waiting _ | Candle_hold_release.Not_held _
                  | Candle_hold_release.Unknown_goal _ | Candle_hold_release.Superseded _ -> ());
                 Ok outcome
               | Error detail -> bad_request detail)
           in
           match answer with
           | Error (status, response) ->
             respond_json_value_with_cors ~status req reqd response
           | Ok (Candle_hold_release.Released { goal_id }) ->
             respond_json_value_with_cors req reqd
               (`Assoc ["ok", `Bool true; "outcome", `String "released"; "goal_id", `String goal_id])
           | Ok (Candle_hold_release.Not_waiting { goal_id }) ->
             respond_json_value_with_cors ~status:`Conflict req reqd
               (`Assoc ["ok", `Bool false; "outcome", `String "not_waiting"; "goal_id", `String goal_id])
           | Ok (Candle_hold_release.Not_held { goal_id }) ->
             respond_json_value_with_cors ~status:`Conflict req reqd
               (`Assoc ["ok", `Bool false; "outcome", `String "not_held"; "goal_id", `String goal_id])
           | Ok (Candle_hold_release.Unknown_goal { goal_id }) ->
             respond_json_value_with_cors ~status:`Bad_request req reqd
               (`Assoc ["ok", `Bool false; "outcome", `String "unknown_goal"; "goal_id", `String goal_id])
           | Ok (Candle_hold_release.Superseded { goal_id }) ->
             respond_json_value_with_cors ~status:`Conflict req reqd
               (`Assoc ["ok", `Bool false; "outcome", `String "superseded"; "goal_id", `String goal_id])))
  (* Schedule projection, served by its owner. The no-query aggregate keeps its
     shared live cache; an exact schedule_id lookup reads the same ledger and
     row encoder without adding a client-controlled cache key. *)
  |> Server_route.get Server_route.Ready_read_signed_in "/api/v1/dashboard/scheduled-automation" (fun state req reqd ->
         match
           Server_dashboard_http.dashboard_scheduled_automation_query_http_response
             ~config:(Mcp_server.workspace_config state)
             req
         with
         | Server_dashboard_http.Scheduled_automation_payload payload ->
           Server_cached_read_http.respond ~request:req reqd payload
         | Server_dashboard_http.Scheduled_automation_json json ->
           Http.Response.json_value ~compress:true ~request:req json reqd
       )
  |> Server_route.get Server_route.Ready_read_signed_in
       "/api/v1/dashboard/scheduled-automation/failures" (fun state req reqd ->
         let config = Mcp_server.workspace_config state in
         let json =
           Domain_pool_ref.submit_io_or_inline ~name:"dashboard_schedule_failures" (fun () ->
             Server_dashboard_schedule_projection.scheduled_automation_failures_json config)
         in
         Http.Response.json_value_on_cpu ~compress:true ~request:req json reqd
       )
  |> Server_route.get (Server_route.Token_permission Masc_domain.CanAdmin) "/api/v1/diagnostics/memprof" (fun _state _agent_name req reqd ->
            let json = Server_diagnostics_memprof.report_json () in
            Http.Response.json_value ~compress:true ~request:req json reqd)
  |> Server_diagnostics_memprof.register_counter_routes
  (* Operator diagnostic, never cached and never public: the walk stalls
     the process, so only an admin token may ask for it, and each call
     must walk afresh to say what the heap holds now. *)
  |> Server_route.get (Server_route.Token_permission Masc_domain.CanAdmin) "/api/v1/diagnostics/heap-roots" (fun _state _agent_name req reqd ->
            let json = Server_diagnostics_heap_roots.report_json () in
            Http.Response.json_value ~compress:true ~request:req json reqd)
  |> Server_route.get Server_route.Ready_read_signed_in "/api/v1/dashboard/transport-health" (fun _state req reqd ->
         Http.Response.json_value ~compress:true ~request:req
           (Transport_metrics.transport_health_json ()) reqd)
  (* An operator's own verdict on a harness row. The label is ground truth
     for judge calibration, so it takes the admin permission and the
     authenticated caller becomes the labeler — no anonymous ground truth. *)
  |> Server_route.post (Server_route.Token_permission Masc_domain.CanAdmin) "/api/v1/dashboard/harness-label" (fun state agent_name req reqd ->
           Http.Request.read_body_async reqd (fun body_str ->
             match Dashboard_harness_health.parse_label_body body_str with
             | Error message ->
               Keeper_api_types.respond_error ~status:`Bad_request ~request:req reqd message
             | Ok label ->
               Dashboard_harness_health.record_operator_label
                 ~base_path:(Mcp_server.workspace_config state).base_path
                 ~labeler:agent_name label;
               Http.Response.json_value ~request:req
                 (`Assoc [ "ok", `Bool true ]) reqd))

  (* ── Dashboard delete actions (extracted) ── *)
  |> Server_dashboard_http_delete_actions.add_delete_action_routes

  (* ── Keeper routes (extracted) ── *)
  |> Server_routes_http_routes_keepers.add_routes ~sw ~clock

  (* ── Agent API routes (extracted) ── *)
  |> Server_dashboard_http_agent_api.add_agent_api_routes
