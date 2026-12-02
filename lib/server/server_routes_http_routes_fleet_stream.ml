let max_queued_events = 64
let stalled_after_s = Server_mcp_transport_http_headers.sse_stalled_after_s

let frame event =
  let revision = Fleet_stream.Revision.to_int (Fleet_stream.revision_of_event event) in
  Sse_wire.format_event_yojson ~id:revision (Fleet_stream.encode event)
;;

(* Httpun adds no Content-Length to a streaming body, so closing the writer is
   the only end of the response; advertising keep-alive would make a client
   wait for an end that cannot be framed (same as [keeper_chat_stream_request_headers]). *)
let response_headers ?request () =
  let cors_headers =
    match request with
    | Some req -> Server_auth.public_read_cors_headers req
    | None -> []
  in
  Httpun.Headers.of_list
    (Http_server_eio.Response.scoped_headers ()
     @ cors_headers
     @ Server_sse_headers.stream Revalidate)
;;

let serve ?(scope_is_current = fun () -> true) ?scope_replaced ?request
    ~sw ~clock ~subscribe ~stalled_after_s ~max_queued_events reqd =
  let response =
    Server_sse_response.respond ~sw ~clock ~stalled_after_s ~flush_headers_immediately:true reqd
      (Httpun.Response.create ~headers:(response_headers ?request ()) `OK)
  in
  let send data : Server_sse_response.outcome =
    if scope_is_current ()
    then Server_sse_response.send response data
    else (
      Server_sse_response.close response;
      Closed)
  in
  (* Route through [Server_sse_response.serve] so a shutting-down [sw] closes
     [response] instead of leaving an unclosed streaming HTTP body behind. *)
  Server_sse_response.serve ~sw response (fun () ->
    let outcome =
      Eio.Switch.run (fun stream_sw ->
        let queue = Server_sse_pump.Queue.create ~max_queued_events in
        (* Nothing between subscribing and registering the removal can be
           cancelled, so a cancelled stream cannot leave its subscription
           behind. *)
        let unsubscribe = subscribe ~on_event:(Server_sse_pump.Queue.push queue) in
        Eio.Switch.on_release stream_sw unsubscribe;
        let pump () =
          Server_sse_pump.run ~source:(Server_sse_pump.Queue.source queue)
            ~step:(fun event -> Server_sse_pump.Send (frame event))
            ~closed:(fun () -> Server_sse_response.await_closed response)
            ~send
        in
        match scope_replaced with
        | None -> `Ended (pump ())
        | Some replaced ->
          Eio.Fiber.first
            (fun () -> Eio.Promise.await replaced; `Scope_replaced)
            (fun () -> `Ended (pump ())))
    in
    match outcome with
    (* [Server_sse_response.send] logs a stalled frame with the request path. *)
    | `Scope_replaced
    | `Ended (Server_sse_pump.Client_gone | Server_sse_pump.Stalled | Server_sse_pump.Finished) -> ()
    | `Ended Server_sse_pump.Source_stopped ->
      Log.Server.warn
        "Fleet stream closed: the client was %d events behind"
        max_queued_events)
;;

let filter_names_for_caller ~state ~caller (names : Fleet_stream.Names.t) =
  let visible keeper =
    match Authz_keeper_state.engine_owner state.Authz_state.keepers keeper with
    | Some Authz_keeper_state.Operator -> true
    | Some (Authz_keeper_state.Person (owner, (_ : Authz_types.Keeper_id.t))) ->
      (match caller.Auth_gate.principal with
       | Authz_types.Principal.Human user_id -> Authz_types.User_id.equal user_id owner
       | Authz_types.Principal.Service (_ : Authz_types.Service_id.t) -> false)
    | None -> false
  in
  Fleet_stream.Names.to_list names
  |> List.filter visible
  |> Fleet_stream.Names.of_list
;;

let filter_fleet_for_caller ~state ~caller (fleet : Fleet_stream.fleet) =
  let filter = filter_names_for_caller ~state ~caller in
  { fleet with
    fs_bootable_names = filter fleet.fs_bootable_names
  ; fs_running_names = filter fleet.fs_running_names
  ; fs_executable_names = filter fleet.fs_executable_names
  ; fs_turn_configuration_error_names = filter fleet.fs_turn_configuration_error_names
  ; fs_official_client_recovery_required_names =
      filter fleet.fs_official_client_recovery_required_names
  }
;;

let project_event_for_caller caller_opt (event : Fleet_stream.event) =
  match caller_opt with
  | None -> event
  | Some { Server_auth_context.caller; state } ->
    (match event with
     | Fleet_stream.Snapshot s ->
       Fleet_stream.Snapshot { s with fleet = filter_fleet_for_caller ~state ~caller s.fleet }
     | Fleet_stream.Changed c ->
       Fleet_stream.Changed { c with fleet = filter_fleet_for_caller ~state ~caller c.fleet }
     | Fleet_stream.Unavailable_snapshot _ | Fleet_stream.Degraded _ -> event)
;;

let add_routes ~sw ~clock router =
  router
  |> Server_route.get
       Server_route.Read_auth
       Fleet_stream.stream_path
       (fun state request reqd ->
          let caller_opt = Server_auth_context.current () in
          let scope = Mcp_server.workspace_scope state in
          let scope_is_current () =
            Option.exists (fun active -> active == state) (Server_auth.current_server_state ())
            && Mcp_server.Workspace_scope_epoch.equal scope.epoch
                 (Mcp_server.workspace_scope state).epoch
          in
          let refuse error =
            let json, status = Server_auth.read_workspace_precondition_error_response error in
            Http_server_eio.Response.json_value ~status ~request json reqd
          in
          match Server_auth.validate_read_workspace_precondition ~config:scope.config request with
          | Error error -> refuse error
          | Ok _ ->
          match Server_routes_http_runtime.fleet_stream_hub_for_scope ~state ~scope with
          | None -> refuse Workspace.Workspace_precondition_failed
          | Some _ when not (scope_is_current ()) ->
              refuse Workspace.Workspace_precondition_failed
          | Some hub ->
          let subscribe ~on_event =
            Fleet_stream_hub.subscribe hub ~on_event:(fun event ->
              if scope_is_current () then on_event (project_event_for_caller caller_opt event))
          in
          serve ~scope_is_current
            ~scope_replaced:(Mcp_server.workspace_scope_replaced scope)
            ~request
            ~sw
            ~clock
            ~subscribe
            ~stalled_after_s
            ~max_queued_events
            reqd)
;;
