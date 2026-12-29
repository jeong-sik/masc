(* See the interface. *)

let observer_events_path = "/api/v1/auth/events"
let direct_request_peers_path = "/api/v1/keeper-relationships/direct-request-peers"
let dashboard_access = Server_route.Self_authenticated Route_access.Multi_account_dashboard

type access_tier =
  | Workspace_read
  | Member_read
  | Admin_only
  | Browser_observer_sse

type authorized =
  { caller : Auth_gate.authenticated
  ; state : Authz_state.t
  }

let refused = Server_auth_context.refused

let route_access_of_tier = function
  | Workspace_read | Member_read | Browser_observer_sse -> Route_access.Read_auth
  | Admin_only -> Route_access.Permission Masc_domain.CanAdmin
;;

let authorize (trusted : Authz_zone.trusted) ~now_ms tier (request : Auth_gate.request) =
  let state = (trusted :> Authz_zone.snapshot).Authz_zone.state in
  match Auth_gate.decide trusted ~now_ms (route_access_of_tier tier) request with
  | Error reason -> Error (Auth_gate.answer reason)
  | Ok (Auth_gate.Anonymous | Auth_gate.Judged_by_route) ->
    Error (Auth_gate.answer Auth_gate.Credential_required)
  | Ok (Auth_gate.Authenticated caller) ->
    (match tier with
     | Workspace_read | Admin_only -> Ok { caller; state }
     | Member_read ->
       (match caller.Auth_gate.principal with
        | Authz_types.Principal.Human (_ : Authz_types.User_id.t) -> Ok { caller; state }
        | Authz_types.Principal.Service (_ : Authz_types.Service_id.t) ->
          Error
            (refused
               Login_routes.Forbidden_403
               "service credentials do not read what members share"))
     | Browser_observer_sse ->
       (match caller.Auth_gate.binding, request.Auth_gate.origin with
        | ( Auth_gate.Session (_ : Authz_types.Session_id.t)
          , (Authz_browser_request.Same_origin | Authz_browser_request.No_origin) ) ->
          Ok { caller; state }
        | Auth_gate.Session (_ : Authz_types.Session_id.t), Authz_browser_request.Other_origin ->
          Error
            (refused
               Login_routes.Forbidden_403
               "cross-origin observer event streams are forbidden")
        | ( (Auth_gate.Pat (_ : Authz_types.Pat_id.t)
            | Auth_gate.Service_credential (_ : Authz_types.Service_credential_id.t)
            | Auth_gate.Player_credential (_ : Authz_types.Player_credential_id.t))
          , ( Authz_browser_request.Same_origin
            | Authz_browser_request.No_origin
            | Authz_browser_request.Other_origin ) ) ->
          Error
            (refused
               Login_routes.Forbidden_403
               "observer events require a browser session cookie")))
;;

let is_admin = Server_auth_context.is_admin_session
let can_read_keeper_private = Server_auth_context.can_read_keeper_private
let can_read_keeper_memory = Server_auth_context.can_read_keeper_private
let can_read_keeper_sandbox = Server_auth_context.can_read_keeper_sandbox
let strip_single_user_auth_headers = Server_auth_context.strip_single_user_auth_headers

let non_empty_string_field name = function
  | `Assoc fields ->
    (match List.assoc_opt name fields with
     | Some (`String value) ->
       let trimmed = String.trim value in
       if String.equal trimmed "" then None else Some trimmed
     | Some _ | None -> None)
  | `Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `String _ | `List _ -> None
;;

(* Judged by the one decoder ([Sse.event_visibility]) the hub replay path
   uses, so an observer here can never read a payload the hub would deny
   (or the reverse) over a duplicated, laxer reading of the same fields. *)
let lane_addons_visibility_permitted ~state caller payload =
  match Sse.event_visibility payload with
  | Sse.Shared -> true
  | Sse.Operator_only -> is_admin caller
  | Sse.Keeper_only keeper -> can_read_keeper_private ~state caller ~keeper
  | Sse.Unrestricted | Sse.Invalid_visibility -> false
;;

let board_event_type_is_board event_type =
  Sse_event.Board_event.is_board_kind event_type
;;

let is_board_notification payload =
  Option.equal String.equal (non_empty_string_field "method" payload) (Some "notifications/board")
  ||
  match non_empty_string_field "type" payload with
  | Some event_type -> board_event_type_is_board event_type
  | None -> false
;;

let is_opaque_board_changed_params = function
  | `Assoc fields as params ->
    List.length fields = 2
    && Option.equal String.equal (non_empty_string_field "type" params) (Some "board_changed")
    && Option.equal String.equal (non_empty_string_field "event_type" params) (Some "board.changed")
  | `Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `String _ | `List _ -> false
;;

let is_opaque_board_changed = function
  | `Assoc fields as payload ->
    if Option.equal String.equal (non_empty_string_field "method" payload) (Some "notifications/board")
    then (
      match List.assoc_opt "params" fields with
      | Some params -> is_opaque_board_changed_params params
      | None -> false)
    else is_opaque_board_changed_params payload
  | `Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `String _ | `List _ -> false
;;

let opaque_board_changed_payload =
  `Assoc
    [ "jsonrpc", `String "2.0"
    ; "method", `String "notifications/board"
    ; ( "params"
      , `Assoc [ "type", `String "board_changed"; "event_type", `String "board.changed" ] )
    ]
;;

(* The topic decides an event about one Keeper or about the operator view,
   by the rule the hub sessions use (RFC keeper-events-reach-their-readers D4).
   A workspace event still passes only by its name: one the list does not
   name stays out. *)
let observer_event_visible_to ~state caller ~about payload =
  if is_board_notification payload
  then is_opaque_board_changed payload
  else (
    match about with
    | Sse.About.Keeper _ | Sse.About.Operators ->
      Server_keeper_event_readers.reads ~state caller about
    | Sse.About.Workspace ->
      (match non_empty_string_field "type" payload with
       | Some "workspace_dataset_changed" ->
           (match non_empty_string_field "dataset" payload with
            | Some dataset ->
                (match Sse_event.Workspace_dataset.kind_of_wire dataset with
                 | Some kind when kind = `Lane_addons ->
                     lane_addons_visibility_permitted ~state caller payload
                 | Some _ -> true
                 | None -> false)
            | None -> false)
       | Some "tui_v2_dataset_changed" -> true
       | Some event_type
         when String.equal event_type Sse_event.Internal_agent_runs.event_type ->
         (* It tells the Exact lane run list's readers to read again, and only
            an Admin session reads that list (CanAdmin). The verification
            reads are CanReadState; their other readers do not get it yet.
            Quotas RFC D13. *)
         is_admin caller
       | Some _ | None -> false))
;;

let project_observer_event ~state caller ~about ~event_id ~frame ~payload =
  if is_board_notification payload
  then Some (Sse.format_event_yojson ~id:event_id opaque_board_changed_payload)
  else if not (observer_event_visible_to ~state caller ~about payload)
  then None
  else
    match about, payload with
    | (Sse.About.Workspace | Sse.About.Keeper _ | Sse.About.Operators), `Assoc fields
      when List.assoc_opt "type" fields = Some (`String Workspace_dataset_event.event_type)
        && List.assoc_opt "dataset" fields =
           Some (`String (Workspace_dataset_event.dataset_name World_memory)) ->
      (* Only the occurrence committed to the hub knows whether anything
         was withdrawn. Never accept an impact field supplied in a payload. *)
      let clean () = List.filter (fun (key, _) -> not (String.equal key "impact")) fields in
      if Sse.extension_visible ~event_id ~frame
          ~may_read:(Server_keeper_event_readers.reads ~state caller)
      then Some (Sse.format_event_yojson ~id:event_id
        (`Assoc (("impact", `String "added_only") :: clean ())))
      else if List.mem_assoc "impact" fields
      then Some (Sse.format_event_yojson ~id:event_id (`Assoc (clean ())))
      else Some frame
    | (Sse.About.Workspace | Sse.About.Keeper _ | Sse.About.Operators), _ -> Some frame
;;

let with_authorized ?(forbid_query_token = false) ~login ~tier request reqd f =
  Server_login_http.with_authority reqd (fun request_authority ->
    Server_login_http.on_trusted login reqd (fun trusted ->
      let gate_req =
        Server_auth_gate_wrappers.gate_request
          ~forbid_query_token
          ~request_authority
          request
      in
      match authorize trusted ~now_ms:(Server_login_http.now_ms login) tier gate_req with
      | Error answer -> Server_login_http.respond reqd answer
      | Ok auth -> f gate_req auth))
;;

let handle_direct_request_peers ~login request reqd =
  with_authorized ~forbid_query_token:true ~login ~tier:Member_read request reqd
    (fun _gate_request { caller; state } ->
       let keepers =
         Keeper_access.visible_keeper_names ~state caller
         |> List.map (fun name -> `String name)
       in
       Server_auth.respond_no_store_json_value
         ~cors:(Server_auth.admitted_cors_headers request) request reqd
         (`Assoc
            [ "schema", `String "masc.keeper_direct_request_peers.v1"
            ; "keepers", `List keepers
            ]))
;;

let with_engine_after_auth ~engine_state reqd f =
  match engine_state () with
  | None -> Server_auth_gate_wrappers.respond_engine_starting reqd
  | Some state -> f state
;;

(* See the interface. The request is judged as the stream judges it, so only
   a caller that can open the stream learns its position. *)
let observer_cursor ~engine_state trusted ~now_ms ~request_authority request =
  let gate_req =
    Server_auth_gate_wrappers.gate_request ~forbid_query_token:true ~request_authority request
  in
  match authorize trusted ~now_ms Browser_observer_sse gate_req with
  | Error (_ : Login_routes.answer) -> None
  | Ok (_ : authorized) ->
    Option.map
      (fun (_ : Mcp_server.server_state) ->
         { Sse_wire.instance_id = Server_observer_instance.id
         ; event_id = Sse.current_id ()
         })
      (engine_state ())
;;

(* ---- Cookie-authenticated Observer SSE (GET /api/v1/auth/events) ---- *)

let resync_gap_frame ~last_event_id ~missed_through =
  Sse.format_event_yojson
    ~event_type:"observer_resync_required"
    (`Assoc
       [ "type", `String "observer_resync_required"
       ; "reason", `String "replay_gap"
       ; "last_event_id", `Int last_event_id
       ; "missed_through", `Int missed_through
       ])
;;

let handle_observer_events ~sw ~clock ~login ~engine_state request reqd =
  with_authorized
    ~forbid_query_token:true
    ~login
    ~tier:Browser_observer_sse
    request
    reqd
    (fun gate_req (_ : authorized) ->
       with_engine_after_auth ~engine_state reqd (fun (_ : Mcp_server.server_state) ->
         match Server_mcp_transport_http_headers.get_last_event_id request with
         | Error err ->
           Server_login_http.respond
             reqd
             (refused
                Login_routes.Bad_request_400
                (Server_mcp_transport_http_headers.last_event_id_error_to_string err))
         | Ok last_event_id_opt ->
           let handshake, cursor =
             Sse_wire.negotiate_observer
               ~instance_id:Server_observer_instance.id
               ~current_event_id:(Sse.current_id ())
               ~headers:(Httpun.Headers.to_list request.headers)
               ~last_event_id:last_event_id_opt
           in
           let active_auth () =
             match Authz_zone.read login.Login_routes.zone with
             | Error (_ : Authz_zone.uncertain) -> None
             | Ok trusted ->
               (match
                  authorize
                    trusted
                    ~now_ms:(Server_login_http.now_ms login)
                    Browser_observer_sse
                    gate_req
                with
                | Ok auth -> Some auth
                | Error (_ : Login_routes.answer) -> None)
           in
           (* The replay is read with the request judged once, here. A request
              that cannot be judged ends the stream, as the live pump does,
              rather than skip the topic events it could not judge while the
              cursor passes them. *)
           let replay_auth = active_auth () in
           let queue = Server_sse_pump.Queue.create ~max_queued_events:Sse.stream_capacity in
           (* Subscribe BEFORE replay lookup so no event committed between replay
              capture and live pump startup can be lost; overlap is deduplicated
              by [seen_replay_ids]. *)
           let unsubscribe =
             Sse.subscribe_publication_inputs (Server_sse_pump.Queue.push queue)
           in
           let response, replay_opt =
             try
               let replay =
                 match replay_auth with
                 | None -> None
                 | Some auth ->
                   Option.map
                     (fun last_event_id ->
                       let replay =
                         Sse.replay_after_for_account_observer
                           ~may_read:
                             (Server_keeper_event_readers.reads ~state:auth.state auth.caller)
                           last_event_id
                       in
                       last_event_id, replay)
                     cursor
               in
               let headers =
                 Httpun.Headers.of_list
                   (Server_sse_headers.stream Private_no_store
                    @ Server_observer_instance.replay_headers handshake (Option.map snd replay)
                    @ Sse_wire.observer_identity_headers
                        { Sse_wire.version = Build_version.current
                        ; binary_commit = Build_identity.embedded_commit
                        })
               in
               (* A quiet stream asks again whether its reader may still read: a
                  keepalive while it may, the end once it may not. *)
               let response =
                 Server_sse_response.respond
                   ~sw ~clock
                   ~stalled_after_s:Server_mcp_transport_http_headers.sse_stalled_after_s
                   ~flush_headers_immediately:true
                   ~idle:(fun () ->
                     match active_auth () with
                     | Some (_ : authorized) -> Server_sse_response.Keepalive
                     | None -> Server_sse_response.Finish)
                   reqd (Httpun.Response.create ~headers `OK)
               in
               response, replay
             with exn ->
               unsubscribe ();
               raise exn
           in
           let seen_replay_ids : (int, unit) Hashtbl.t = Hashtbl.create 32 in
           Option.iter
             (fun (_, (replay : Sse.replay)) ->
               List.iter
                 (fun (delivery : Sse.delivery) ->
                   Hashtbl.replace seen_replay_ids delivery.Sse.event_id ())
                 replay.Sse.deliveries)
             replay_opt;
           let send = Server_sse_response.send response in
           let send_frame frame =
             match send frame with
             | Server_sse_response.Written -> true
             | Server_sse_response.Closed | Server_sse_response.Stalled -> false
           in
           let send_replay () =
             match replay_opt with
             | None ->
               (* Last-Event-ID alone cannot identify the server run it is from.
                  SSE readers that only consume frames must refresh as well. *)
               (match handshake.replay with
                | Sse_wire.Reset Sse_wire.Unscoped_cursor ->
                  send_frame
                    (Sse.format_event_yojson ~event_type:"observer_resync_required"
                       (`Assoc [ "type", `String "observer_resync_required"
                               ; "reason", `String "unscoped_cursor" ]))
                | Sse_wire.Fresh | Sse_wire.Resumed | Sse_wire.Resumed_after_gap _
                | Sse_wire.Reset (Sse_wire.Instance_changed | Sse_wire.Cursor_ahead) -> true)
             | Some (last_event_id, { Sse.deliveries; continuity }) ->
               let after_gap_ok =
                 match continuity with
                 | Sse.Continuous -> true
                 | Sse.After_gap { missed_through } ->
                   send_frame (resync_gap_frame ~last_event_id ~missed_through)
               in
               if not after_gap_ok
               then false
               else
                 let rec flush = function
                   | [] -> true
                   | (delivery : Sse.delivery) :: rest ->
                     (match active_auth (), delivery.Sse.audience with
                      | None, (Sse.Broadcast_audience _ | Sse.Session_audience _) -> false
                      (* The replay keeps broadcasts alone; a delivery to one
                         session has no topic to judge, so it is not shown. *)
                      | Some (_ : authorized), Sse.Session_audience (_ : string) -> flush rest
                      | Some auth, Sse.Broadcast_audience { about; target = _ } ->
                        (match
                           project_observer_event
                             ~state:auth.state
                             auth.caller
                             ~about
                             ~event_id:delivery.Sse.event_id
                             ~frame:delivery.Sse.frame
                             ~payload:delivery.Sse.payload
                         with
                         | Some projected_frame ->
                           if send_frame projected_frame then flush rest else false
                         | None -> flush rest))
                 in
                 flush deliveries
           in
           let produce () =
             match replay_auth with
             | None -> ()
             | Some (_ : authorized) ->
               if send_frame (Server_mcp_transport_http_headers.sse_prime_event ()) && send_replay ()
               then (
                 let (_ : Server_sse_pump.ending) =
                   Server_sse_pump.run
                     ~source:(Server_sse_pump.Queue.source queue)
                     ~step:(fun (ev : Sse.external_event) ->
                       if Hashtbl.mem seen_replay_ids ev.Sse.ext_event_id
                       then (
                         Hashtbl.remove seen_replay_ids ev.Sse.ext_event_id;
                         Server_sse_pump.Skip)
                       else (
                         match active_auth () with
                         | None -> Server_sse_pump.Stop
                         | Some auth ->
                           (match
                              project_observer_event
                                ~state:auth.state
                                auth.caller
                                ~about:ev.Sse.ext_about
                                ~event_id:ev.Sse.ext_event_id
                                ~frame:ev.Sse.ext_frame
                                ~payload:ev.Sse.ext_payload
                            with
                            | Some projected_frame -> Server_sse_pump.Send projected_frame
                            | None -> Server_sse_pump.Skip)))
                     ~closed:(fun () -> Server_sse_response.await_closed response)
                     ~send
                 in
                 ())
           in
           Server_sse_response.serve ~sw ~release:unsubscribe response produce))
;;

let add_routes ~sw ~clock ~login ~engine_state router =
  router
  |> Server_route.get
       dashboard_access
       direct_request_peers_path
       (handle_direct_request_peers ~login)
  |> Server_route.get
       dashboard_access
       observer_events_path
       (handle_observer_events ~sw ~clock ~login ~engine_state)
;;
