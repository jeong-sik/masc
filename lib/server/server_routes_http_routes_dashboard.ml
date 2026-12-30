(* server_routes_http_routes_dashboard — dashboard route registration. *)

open Server_auth
open Server_dashboard_http
open Server_routes_http_common
open Server_routes_http_keeper_stream

module Http = Http_server_eio
module Handlers = Server_routes_http_dashboard_handlers
module Keeper_api_types = Server_dashboard_http_keeper_api_types

(* The Curator works across Keepers. Its counts and failures can describe
   sources this dashboard session cannot read. Start the member response
   from the activity variant, without serializing the operator snapshot. *)
let curator_status ~caller (status : Server_workspace_memory_curator.Status.t) =
  if Keeper_access.operates_in_process ~caller then
    Server_workspace_memory_curator.Status.to_json status
  else
    let phase = match status.activity with
      | Server_workspace_memory_curator.Waiting -> if status.pending then "queued" else "idle"
      | Reading_stores _ -> "reading"
      | Preparing_request _ -> "preparing"
      | Walking_lane _ -> "asking"
      | Recording_answer _ -> "recording"
    in
    `Assoc [ "phase", `String phase ]
;;

let execute_output_keeper ~prefix path =
  match Server_utils.extract_path_param ~prefix path with
  | None -> None
  | Some encoded ->
    let keeper = Uri.pct_decode encoded |> String.trim in
    if String.equal keeper "" then None else Some keeper
;;

(* A [Tool_actor] route runs only for a caller its gate admitted. The action
   and confirm routes judge that caller, not the name the route is given. *)
let with_admitted_caller reqd f =
  match Server_auth_context.current () with
  | Some { Server_auth_context.caller; state = (_ : Authz_state.t) } -> f caller
  | None ->
    Server_auth_context.respond reqd
      (Auth_gate.answer Auth_gate.Credential_required)
;;

let handle_execute_output_stream ~sw ~clock _state req inner_reqd =
       match
         execute_output_keeper
           ~prefix:"/api/v1/dashboard/execute-output/"
           (Http.Request.path req)
       with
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
                    if write_json (Dashboard_execute_output.stream_event_json event) then loop ()
                  in
                  loop ())))

(* One answer travels on the POST that requested it. This stream has no
   shared channel, replay or cursor. A slow reader can miss intermediate
   states, but never holds a provider seat for a socket flush. *)
let stream_world_answer ~sw ~clock ~base_path ~caller reqd body =
  let module Observer = Server_world_observer in
  let module Stream = Server_sse_response in
  let headers =
    Httpun.Headers.of_list (Http.Response.scoped_headers () @ Server_sse_headers.stream Private_no_store)
  in
  let response =
    Stream.respond ~sw ~clock
      ~stalled_after_s:Server_mcp_transport_http_headers.sse_stalled_after_s
      ~flush_headers_immediately:true reqd (Httpun.Response.create ~headers `OK)
  in
  Stream.serve ~sw response (fun () ->
    let send event_type payload =
      Stream.send response (Sse_wire.format_event_yojson ~event_type payload)
    in
    let changed = Change_signal.create () and latest = ref None in
    let report stage activity =
      latest := Some (stage, activity);
      Change_signal.announce changed
    in
    let rec deliver () =
      Change_signal.await changed;
      match !latest with
      | None -> deliver ()
      | Some (stage, activity) ->
        (* A second change may already have woken this fiber before it
           read the first signal. Consume the state once, before sending. *)
        latest := None;
        let name = match activity with
          | Observer.Choosing -> "choosing"
          | Waiting -> "waiting"
          | Measuring -> "measuring"
          | Requesting -> "requesting"
        in
        let progress =
          `Assoc [ "stage", `String (Server_world_evidence.stage_name stage); "activity", `String name ]
        in
        match send "progress" progress with
        | Written -> deliver ()
        | Closed | Stalled -> `Disconnected
    in
    let answer () = `Finished (Observer.answer ~base_path ~caller ~report body) in
    match Eio.Fiber.first deliver answer with
    | `Disconnected -> ()
    | `Finished result ->
      let event, payload = match result with
        | Ok story -> "answer", story
        | Error refusal ->
          let status, error = Server_refusal.to_status_and_json refusal in
          "refused", `Assoc [ "status", `Int (Httpun.Status.to_code status); "body", error ]
      in
      ignore (send event payload : Stream.outcome))
;;

let add_routes ~sw ~clock router =
  router
  (* POST /api/v1/broadcast - HTTP API for external tools *)
  |> Server_route.post (Server_route.Token_permission Masc_domain.CanBroadcast) "/api/v1/broadcast" (fun state agent_name _req reqd ->
         Http.Request.read_body_async reqd (fun body_str ->
           Handlers.handle_broadcast state agent_name reqd body_str
         )
       )
  |> Server_route.prefix_get Server_route.Read_auth
       "/api/v1/dashboard/execute-output/"
       (handle_execute_output_stream ~sw ~clock)
  |> Server_routes_http_routes_setup.add_routes
  (* What only a person can clear. The list names account scopes, so it takes
     the accounts read's permission. *)
  |> Server_route.get (Server_route.Token_permission Server_provider_usage_history.read_permission) "/api/v1/runtime/alerts" (fun state _agent_name req reqd ->
         match Server_observer_instance.admit_if_named req with
         | Error refusal -> Server_observer_instance.refuse refusal reqd
         | Ok () ->
           let config = Mcp_server.workspace_config state in
           (* Walks every Keeper, runtime and account and looks for each
              client's program, as the broadcast's own read does. *)
           (match
              Domain_pool_ref.submit_io_or_inline ~name:"Server_runtime_alerts.current" (fun () ->
                Server_runtime_alerts.current ~config ~now:(Time_compat.now ()))
            with
            | Ok alerts ->
              let instance_id = Server_observer_instance.id in
              Http.Response.json_value ~compress:true ~request:req
                ~extra_headers:[ Sse_wire.instance_header, instance_id ]
                (Server_runtime_alerts.to_json ~instance_id alerts) reqd
            | Error unread ->
              let reason =
                match unread with
                | Server_runtime_alerts.Authorization_unreadable ->
                  "the authorization zone cannot say which Keepers are the operator's"
                | Server_runtime_alerts.Lane_registry_being_replaced ->
                  "the model settings are being saved; read the list again"
              in
              Http.Response.json_value ~status:`Service_unavailable ~request:req
                (`Assoc [ "error", `String reason ]) reqd))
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
  (* Uses the host's model order. Reading the World view never starts a model. *)
  |> Server_route.post (Server_route.Token_permission World_access.ask_observer)
       "/api/v1/dashboard/world-observer" (fun state _operator request reqd ->
         with_admitted_caller reqd @@ fun caller ->
         let base_path = (Mcp_server.workspace_config state).Workspace.base_path in
         let respond (status, json) =
           Http.Response.json_value ~request ~status
             ~extra_headers:[ "cache-control", "private, no-store" ] json reqd
         in
         let refuse error = respond (Server_refusal.to_status_and_json error) in
         Http.Request.read_body_async_with_limit reqd
           ~max_bytes:(Http.Request.max_body_bytes ())
           ~on_body:(fun body ->
             if Mcp_transport_protocol.Http_negotiation.accepts_sse_header
                  (Httpun.Headers.get request.headers "accept")
             then stream_world_answer ~sw ~clock ~base_path ~caller reqd body
             else
               match Server_world_observer.answer ~base_path ~caller body with
               | Ok answer -> respond (`OK, answer)
               | Error refusal -> refuse refusal)
           ~on_error:(function
             | Http.Request.Too_large limit ->
               refuse (Server_refusal.make ~status:`Payload_too_large Server_refusal.Code.Invalid_request
                 (Http.Request.too_large_body limit))
             | Http.Request.Internal exn ->
               Log.Server.error "world observer request failed exception=%s" (Printexc.exn_slot_name exn);
               refuse (Server_refusal.make Server_refusal.Code.Internal_error "해설 요청을 읽지 못했습니다.")))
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
           let respond ?status value = respond_no_store_json_value ~cors:[] ?status req reqd value in
           match Server_workspace_memory_curator.Status.read ~base_path with
           | Error detail ->
             Log.Server.warn "curator status unavailable: %s" detail;
             respond ~status:`Service_unavailable (`Assoc [ "error", `String "curator status unavailable" ])
           | Ok None -> respond (`Assoc [ "owner", `Null ])
           | Ok (Some status) ->
             let owner = curator_status ~caller:(Server_auth_context.keeper_caller ()) status in
             respond (`Assoc [ "owner", owner ]))
  |> Server_routes_http_routes_keeper_gate.add_routes
  |> Server_route.post (Server_route.Token_permission Masc_domain.CanAdmin) "/api/v1/dashboard/schedule/prune" (fun state operator_name request reqd ->
           let config = Mcp_server.workspace_config state in
           match Server_dashboard_http.dashboard_schedule_prune_http_json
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
         match
           Operator_control.digest_json
             ?actor
             ~caller:(Server_auth_context.keeper_caller ())
             (Mcp_server.workspace_config state)
         with
         | Ok json ->
             Http.Response.json_value ~compress:true ~request:req json reqd
         | Error message ->
             respond_json_value_with_cors ~status:`Bad_request req reqd (operator_error_json message)
       )
  |> Server_route.post (Server_route.Tool_actor { tool_name = "masc_operator_action" }) "/api/v1/operator/action" (fun state (_ : string) request reqd ->
         with_admitted_caller reqd @@ fun caller ->
         Http.Request.read_body_async reqd (fun body_str ->
           try
             let args = Yojson.Safe.from_string body_str in
             match
               Result.bind
                 (Tool_input_validation.check_registered ~name:"masc_operator_action" args)
                 (fun args -> operator_action_http_json ~state ~sw ~clock ~caller ~args)
             with
             | Ok json ->
                 respond_json_value_with_cors request reqd json
             | Error message ->
                 respond_json_value_with_cors ~status:`Bad_request request reqd (operator_error_json message)
           with Yojson.Json_error msg ->
             respond_json_value_with_cors ~status:`Bad_request request reqd (operator_error_json (Printf.sprintf "invalid json: %s" msg))
         )
       )
  |> Server_route.post (Server_route.Tool_actor { tool_name = "masc_operator_confirm" }) "/api/v1/operator/confirm" (fun state (_ : string) request reqd ->
         with_admitted_caller reqd @@ fun caller ->
         Http.Request.read_body_async reqd (fun body_str ->
           try
             let args = Yojson.Safe.from_string body_str in
             (* No [decision] confirms, so a misspelled one must not read as none. *)
             match
               Result.bind
                 (Tool_input_validation.check_registered ~name:"masc_operator_confirm" args
                  |> Result.map_error (fun refusal -> Operator_control.Request_rejected refusal))
                 (fun args -> operator_confirm_http_json ~state ~sw ~clock ~caller ~args)
             with
             | Ok json ->
                 respond_json_value_with_cors request reqd json
             | Error (Operator_control.Policy_rejected message) ->
                 respond_json_value_with_cors ~status:`Forbidden request reqd (operator_error_json message)
             | Error (Operator_control.Authorization_unread message) ->
                 respond_json_value_with_cors ~status:`Service_unavailable request reqd (operator_error_json message)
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
  |> Server_route.get Server_route.Ready_read_signed_in
       "/api/v1/dashboard/scheduled-automation/failures" (fun state req reqd ->
         let config = Mcp_server.workspace_config state in
         (* Asked here, because the pool job runs off the request's fiber. *)
         let caller = Server_auth_context.keeper_caller () in
         let json =
           Domain_pool_ref.submit_io_or_inline ~name:"dashboard_schedule_failures" (fun () ->
             Server_dashboard_schedule_failures.to_json ~caller config)
         in
         Http.Response.json_value ~compress:true ~request:req json reqd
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
               let config = Mcp_server.workspace_config state in
               match Domain_pool_ref.submit_io_or_inline ~name:__FUNCTION__ (fun () ->
                 Dashboard_harness_health.record_operator_label ~config ~labeler:agent_name label)
               with
               | Ok receipt ->
                   Http.Response.json_value ~request:req
                     (Dashboard_harness_health.label_receipt_to_yojson receipt) reqd
               | Error Dashboard_harness_health.Write_unconfirmed ->
                   Keeper_api_types.respond_error ~status:`Service_unavailable ~request:req reqd
                     "Correction not confirmed. Read the latest judgments before resubmitting."
               | Error Dashboard_harness_health.Note_changed ->
                   Keeper_api_types.respond_error ~status:`Conflict ~request:req reqd
                     "The selected note no longer matches the submission. Read it again."
               | Error Dashboard_harness_health.Source_unavailable ->
                   Keeper_api_types.respond_error ~status:`Service_unavailable ~request:req reqd
                     "The submission could not be checked. No correction was recorded."))

  (* ── Dashboard delete actions (extracted) ── *)
  |> Server_dashboard_http_delete_actions.add_delete_action_routes

  (* ── Keeper routes (extracted) ── *)
  |> Server_routes_http_routes_keepers.add_routes ~sw ~clock
