module Input = Server_observation_input

(* The scan reads the Keepers' registered phase and failures, their stored
   metadata, which Keepers exist, the task backlog, and whether Keeper boot is
   switched on. Every phase, failure and metadata change is announced as that
   Keeper's row. *)
let can_change_the_reading : Input.t -> bool = function
  | Keeper { change = Row; _ }
  | Every_keeper_row
  | Dataset (Backlog | Runtime_config)
  | Store Runtime_config -> true
  | Keeper
      { change =
          ( Phase _ | Composite | Turn | Turn_preview | Chat | Native_tasks
          | Child_content | Memory_journal | Async_requests | Asks
          | Tool_approval_waits | Tool_approval_mode | Event_queue
          | Waiting_inventory _ )
      ; _
      }
  | Dataset
      ( Repositories | Candle_ledger | Candle_shop_receipts | Verification_requests
      | Keeper_metrics _ | Harness_verdicts | Goals | Keeper_oauth_attempts _
      | Clients | Account_emails | Provider_usage | Provider_standing
      | Runtime_alerts | Keeper_costs | Runtime_probe | Runtime_metrics | Lanes
      | Machine_live _ | Memory_health _ | World_memory | Play_seats
      | Dashboard_observation _ | Play_room _ | Lane_addons _
      | Browser_observation _ | Patchbay )
  | Store
      ( Schedule | Pending_confirms | Goals | Skill_catalog | Lane_addon_exports
      | Tools )
  | Chat_operation _ | Gate _ | Connector _ | Board | Board_attention _
  | Execution_invalidated | Agent_core _ | Telemetry_sample | Transport_state
  | Telemetry_gap _ | Keeper_tool_call _ | Keeper_approval_audit _
  | Workspace_agent_signal _ | Workspace_messages _ -> false
;;

(* One turn changes several rows, and many Keepers take turns at once. A change
   is read no sooner than this after the previous change was, so one scan
   answers all of them. *)
let change_read_spacing_s = 2.0

(* The scan opens every Keeper's metadata file. On a loaded host that has taken
   6 to 10 seconds, which is still an answer. *)
let scan_timeout_s = 20.0

let follow ~sw ~clock ~changes ~scan ~send =
  let told = ref Fleet_stream.nothing_told in
  let revision = ref 0 in
  let tell outcome =
    match Fleet_stream.tell !told ~at:(Time_compat.now ()) outcome with
    | None -> ()
    | Some (now_told, event) ->
      told := now_told;
      incr revision;
      send
        (Sse_wire.format_event_yojson ~id:!revision
           (Fleet_stream.encode ~revision:!revision event))
  in
  let failed : Proactive_refresh.failure -> unit = function
    | Timed_out _ -> tell (Error Fleet_stream.Scan_timed_out)
    | Raised _ -> tell (Error Fleet_stream.Scan_failed)
  in
  Proactive_refresh.start_on_change ~sw ~clock ~changes
    ~config:
      { (Proactive_refresh.default_config ~label:"fleet stream"
           ~interval_s:Server_observation_retry.initial_delay_s)
        with
        timeout_s = scan_timeout_s
      ; change_read_spacing_s
      ; on_failure = Some failed
      }
    ~compute:scan
    ~on_result:(fun fleet -> tell (Ok fleet))
;;

let scans : (string, Fleet_stream.fleet) Single_flight.t = Single_flight.create ()

let shared_scan (config : Workspace.config) =
  Single_flight.run scans ~key:config.base_path
    ~submit:(Domain_pool_ref.submit_io_or_inline ~name:__FUNCTION__)
    (fun () -> Server_routes_http_runtime_fleet_scan.fleet_stream_reading config)
;;

(* Httpun adds no Content-Length to a streaming body, so closing the writer is
   the only end of the response; advertising keep-alive would make a client
   wait for an end that cannot be framed (same as [keeper_chat_stream_request_headers]). *)
let response_headers request =
  Httpun.Headers.of_list
    (Http_server_eio.Response.scoped_headers ()
     @ Server_auth.public_read_cors_headers request
     @ Server_sse_headers.stream Revalidate)
;;

let serve ~sw ~clock ~owner ~request reqd =
  let config = Server_observer_scope.stream_config owner in
  let output =
    Server_sse_response.respond ~sw ~clock
      ~stalled_after_s:Server_mcp_transport_http_headers.sse_stalled_after_s
      ~flush_headers_immediately:true reqd
      (Httpun.Response.create ~headers:(response_headers request) `OK)
  in
  let send frame =
    if Server_observer_scope.stream_is_current owner
    then
      (* A frame that did not reach the client closes the response, and that
         ends this producer. *)
      ignore (Server_sse_response.send output frame : Server_sse_response.outcome)
  in
  Server_sse_response.serve ~sw output (fun () ->
    Eio.Switch.run (fun stream_sw ->
      let changes = Eio.Stream.create 1 in
      let mutex = Stdlib.Mutex.create () in
      (* Subscribed before the first scan: a change that lands while it runs is
         scanned again. *)
      Input.subscribe ~sw:stream_sw ~base_path:config.base_path
        ~observer_instance_id:(Server_observer_scope.stream_instance owner)
        (fun input ->
          if can_change_the_reading input
          then
            Stdlib.Mutex.protect mutex (fun () ->
              if Eio.Stream.is_empty changes then Eio.Stream.add changes ()));
      follow ~sw:stream_sw ~clock ~changes ~scan:(fun () -> shared_scan config) ~send;
      Server_observer_scope.await_stream_replaced owner))
;;

let add_routes ~sw ~clock router =
  router
  |> Server_route.get Server_route.Read_auth Fleet_stream.stream_path
       (fun state request reqd ->
         let owner = Server_observer_scope.capture_stream ~state in
         match
           Server_auth.validate_read_workspace_precondition
             ~config:(Server_observer_scope.stream_config owner) request
         with
         | Ok _ -> serve ~sw ~clock ~owner ~request reqd
         | Error error ->
           let json, status = Server_auth.read_workspace_precondition_error_response error in
           Http_server_eio.Response.json_value ~status ~request json reqd)
;;
