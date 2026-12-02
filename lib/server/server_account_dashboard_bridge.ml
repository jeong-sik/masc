(* See the interface. *)

module Http = Http_server_eio
module Env = Server_dashboard_http_v2_envelope

let observer_events_path = "/api/v1/auth/events"
let dashboard_access = Server_route.Self_authenticated Route_access.Multi_account_dashboard
let max_dashboard_mutation_bytes = 512 * 1024
let exact_lane_run_page_default = 50
let exact_lane_run_page_max = 200
let exact_lane_run_detail_prefix = "/api/v1/dashboard/exact-lane-runs/"
let wiki_slug_prefix = "/api/v1/wiki/"
let board_post_prefix = "/api/v1/board/"
let published_artifacts_path = "/api/v1/published-artifacts"
let published_artifact_prefix = published_artifacts_path ^ "/"
let sandbox_keeper_prefix = "/api/v1/infra/sandboxes/"

type access_tier =
  | Workspace_read
  | Member_read
  | Admin_only
  | Browser_observer_sse

type authorized =
  { caller : Auth_gate.authenticated
  ; state : Authz_state.t
  }

let refused status text = Login_routes.json status [ "error", `String text ]

let gate_error_answer reason =
  let status =
    if Auth_gate.is_unauthenticated reason
    then Login_routes.Unauthorized_401
    else Login_routes.Forbidden_403
  in
  refused status (Auth_gate.reason_to_string reason)
;;

let route_access_of_tier = function
  | Workspace_read | Member_read | Browser_observer_sse -> Route_access.Read_auth
  | Admin_only -> Route_access.Permission Masc_domain.CanAdmin
;;

let authorize (trusted : Authz_zone.trusted) ~now_ms tier (request : Auth_gate.request) =
  let state = (trusted :> Authz_zone.snapshot).Authz_zone.state in
  match Auth_gate.decide trusted ~now_ms (route_access_of_tier tier) request with
  | Error reason -> Error (gate_error_answer reason)
  | Ok (Auth_gate.Anonymous | Auth_gate.Judged_by_route) ->
    Error (gate_error_answer Auth_gate.Credential_required)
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

let is_admin (caller : Auth_gate.authenticated) =
  match caller.Auth_gate.role, caller.Auth_gate.pat_binding with
  | Masc_domain.Admin, Authz_types.Pat_binding.Not_pat -> true
  | Masc_domain.Admin, Authz_types.Pat_binding.Pat (_ : Authz_types.Pat_scope.t)
  | (Masc_domain.Worker | Masc_domain.Player | Masc_domain.Reader),
    (Authz_types.Pat_binding.Not_pat | Authz_types.Pat_binding.Pat (_ : Authz_types.Pat_scope.t)) ->
    false
;;

let actor_of_principal = function
  | Authz_types.Principal.Human user_id -> Authz_types.User_id.to_string user_id
  | Authz_types.Principal.Service service_id -> Authz_types.Service_id.to_string service_id
;;

let owned_keeper_names ~state (caller : Auth_gate.authenticated) =
  match caller.Auth_gate.principal with
  | Authz_types.Principal.Human user_id ->
    Authz_keeper_state.owned_by state.Authz_state.keepers user_id
    |> List.map (fun (_keeper_id, (keeper : Authz_keeper_state.keeper)) ->
      Authz_types.Engine_name.to_string keeper.engine_name)
  | Authz_types.Principal.Service (_ : Authz_types.Service_id.t) -> []
;;

let operator_keeper_names ~state =
  Authz_keeper_state.operator_engine_names state.Authz_state.keepers
  |> List.map Authz_types.Engine_name.to_string
;;

let board_reader_of ~state (caller : Auth_gate.authenticated) =
  let owned = owned_keeper_names ~state caller in
  let visible_keepers =
    if is_admin caller then List.sort_uniq String.compare (owned @ operator_keeper_names ~state)
    else owned
  in
  Masc_board_handlers.Board_access.Workspace_member
    { actor_id = actor_of_principal caller.Auth_gate.principal
    ; owned_keeper_ids = visible_keepers
    }
;;

let caller_owns_person_keeper (caller : Auth_gate.authenticated) owner =
  match caller.Auth_gate.principal with
  | Authz_types.Principal.Human user_id -> Authz_types.User_id.equal user_id owner
  | Authz_types.Principal.Service (_ : Authz_types.Service_id.t) -> false
;;

(* D4 / #55931: private Keeper reads (memory, keeper-scoped addons, private SSE
   streams) are Admin-only for Operator Keepers and Owner-only (Admin DENIED)
   for Person Keepers. Unregistered names fail closed. *)
let can_read_keeper_private ~state caller ~keeper =
  match Authz_keeper_state.engine_owner state.Authz_state.keepers keeper with
  | Some Authz_keeper_state.Operator -> is_admin caller
  | Some (Authz_keeper_state.Person (owner, (_ : Authz_types.Keeper_id.t))) ->
    caller_owns_person_keeper caller owner
  | None -> false
;;

let can_read_keeper_memory ~state caller ~keeper =
  can_read_keeper_private ~state caller ~keeper
;;

let can_read_keeper_sandbox ~state caller ~keeper =
  match Authz_keeper_state.engine_owner state.Authz_state.keepers keeper with
  | Some Authz_keeper_state.Operator -> is_admin caller
  | Some (Authz_keeper_state.Person (owner, (_ : Authz_types.Keeper_id.t))) ->
    is_admin caller || caller_owns_person_keeper caller owner
  | None -> false
;;

let non_empty_string_field name = function
  | `Assoc fields ->
    (match List.assoc_opt name fields with
     | Some (`String value) ->
       let trimmed = String.trim value in
       if String.equal trimmed "" then None else Some trimmed
     | Some _ | None -> None)
  | _ -> None
;;

let event_keeper_name_of payload =
  match non_empty_string_field "name" payload with
  | Some _ as found -> found
  | None ->
    (match non_empty_string_field "keeper" payload with
     | Some _ as found -> found
     | None -> non_empty_string_field "keeper_name" payload)
;;

let lane_addons_visibility_permitted ~state caller payload =
  match payload with
  | `Assoc fields ->
    (match List.assoc_opt "visibility" fields with
     | Some (`Assoc _ as vis) ->
       (match non_empty_string_field "kind" vis with
        | Some "shared" -> true
        | Some "operator" -> is_admin caller
        | Some "keeper" ->
          (match non_empty_string_field "keeper" vis with
           | Some keeper -> can_read_keeper_private ~state caller ~keeper
           | None -> false)
        | Some _ | None -> false)
     | Some _ | None -> false)
  | _ -> false
;;

let board_event_type_is_board = function
  | "board_changed"
  | "post_created"
  | "comment_added"
  | "post_voted"
  | "comment_voted"
  | "reaction_changed"
  | "post_changed" -> true
  | _ -> false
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
  | _ -> false
;;

let is_opaque_board_changed = function
  | `Assoc fields as payload ->
    if Option.equal String.equal (non_empty_string_field "method" payload) (Some "notifications/board")
    then (
      match List.assoc_opt "params" fields with
      | Some params -> is_opaque_board_changed_params params
      | None -> false)
    else is_opaque_board_changed_params payload
  | _ -> false
;;

let opaque_board_changed_payload =
  `Assoc
    [ "jsonrpc", `String "2.0"
    ; "method", `String "notifications/board"
    ; ( "params"
      , `Assoc [ "type", `String "board_changed"; "event_type", `String "board.changed" ] )
    ]
;;

let observer_event_visible_to ~state caller payload =
  if is_board_notification payload
  then is_opaque_board_changed payload
  else (
    match non_empty_string_field "type" payload with
    | Some
        ( "keeper_chat_operation_event"
        | "keeper_chat_appended"
        | "keeper_turn_preview_changed"
        | "keeper_tool_call"
        | "keeper_tool_approval_waits_changed"
        | "keeper_lifecycle"
        | "keeper_compaction"
        | "keeper_handoff"
        | "keeper_guardrail" ) ->
      (match event_keeper_name_of payload with
       | Some keeper -> can_read_keeper_private ~state caller ~keeper
       | None -> false)
    | Some
        ( "operator_snapshot"
        | "operator_digest"
        | "operator_action_required"
        | "approval:pending"
        | "approval:resolved"
        | "approval:expired"
        | "runtime_param_changed"
        | "agent_core:relay_dropped" ) -> is_admin caller
    | Some "workspace_dataset_changed"
      when Option.equal String.equal (non_empty_string_field "dataset" payload) (Some "lane_addons")
      -> lane_addons_visibility_permitted ~state caller payload
    | Some
        ( "workspace_dataset_changed"
        | "tui_v2_dataset_changed"
        | "workspace_message_delivery_changed"
        | "task_update"
        | "agent_joined"
        | "agent_left"
        | "broadcast"
        | "oas_heartbeat"
        | "fusion_run_status"
        | "verification_run_status"
        | "goal_verification_run_status"
        | "heartbeat"
        | "connected" ) -> true
    | Some _ | None -> false)
;;

let project_observer_event ~state caller ~event_id ~frame ~payload =
  if is_board_notification payload
  then Some (Sse.format_event_yojson ~id:event_id opaque_board_changed_payload)
  else if observer_event_visible_to ~state caller payload
  then Some frame
  else None
;;

let strip_single_user_auth_headers (request : Httpun.Request.t) =
  let should_strip_header name =
    let lower = String.lowercase_ascii name in
    String.equal lower "authorization"
    || String.equal lower "x-masc-internal-token"
    || String.equal lower "x-masc-agent"
    || String.equal lower "x-masc-agent-name"
    || String.equal lower "x-gate-agent"
    || String.equal lower "cookie"
  in
  let should_strip_query key =
    let lower = String.lowercase_ascii key in
    String.equal lower "agent"
    || String.equal lower "agent_name"
    || String.equal lower "me"
    || String.equal lower "token"
    || String.equal lower "access_token"
  in
  let headers =
    Httpun.Headers.to_list request.Httpun.Request.headers
    |> List.filter (fun (name, (_ : string)) -> not (should_strip_header name))
    |> Httpun.Headers.of_list
  in
  let uri = Uri.of_string request.Httpun.Request.target in
  let query =
    Uri.query uri
    |> List.filter (fun (key, (_ : string list)) -> not (should_strip_query key))
  in
  let target = Uri.to_string (Uri.with_query uri query) in
  Httpun.Request.create
    ~version:request.Httpun.Request.version
    ~headers
    request.Httpun.Request.meth
    target
;;

let request_carries_observer_query_token (request : Httpun.Request.t) =
  let query = Uri.query (Uri.of_string request.Httpun.Request.target) in
  List.exists
    (fun (key, (_ : string list)) ->
      let lower = String.lowercase_ascii key in
      String.equal lower "token" || String.equal lower "access_token")
    query
;;

let with_authorized ?(forbid_query_token = false) ~login ~tier request reqd f =
  Server_login_http.with_authority reqd (fun request_authority ->
    Server_login_http.on_trusted login reqd (fun trusted ->
      let base_gate = Server_login_http.gate_request ~request_authority request in
      let gate_req =
        if forbid_query_token && request_carries_observer_query_token request
        then
          { base_gate with
            Auth_gate.credentials =
              { base_gate.Auth_gate.credentials with
                Authz_credential_presentation.query_credential = true
              }
          }
        else base_gate
      in
      match authorize trusted ~now_ms:(Server_login_http.now_ms login) tier gate_req with
      | Error answer -> Server_login_http.respond reqd answer
      | Ok auth -> f gate_req auth))
;;

let with_engine_after_auth ~engine_state reqd f =
  match engine_state () with
  | None ->
    Server_login_http.respond
      reqd
      (refused Login_routes.Service_unavailable_503 "engine_starting")
  | Some state -> f state
;;

let with_engine ~login ~engine_state ~tier request reqd f =
  with_authorized ~login ~tier request reqd (fun (_ : Auth_gate.request) auth ->
    with_engine_after_auth ~engine_state reqd (fun state -> f state auth))
;;

let respond_json_error ?(status = `Bad_request) ~request reqd message =
  Http.Response.json_value
    ~status
    ~request
    (Server_refusal.json ~fields:[ "ok", `Bool false ] message)
    reqd
;;

let respond_v2_result ~request reqd = function
  | Ok json -> Http.Response.json_value ~compress:true ~request json reqd
  | Error (status, json) -> Http.Response.json_value ~status ~compress:true ~request json reqd
;;

let v2_error_result ~field code message =
  Error (Env.error_status code, Env.error_json ~field ~code message)
;;

let non_empty_trimmed_param req key =
  match Server_utils.query_param req key with
  | None -> None
  | Some raw ->
    let trimmed = String.trim raw in
    if String.equal trimmed "" then None else Some trimmed
;;

let extract_wiki_slug req =
  match Server_utils.extract_path_param ~prefix:wiki_slug_prefix (Http.Request.path req) with
  | None -> None
  | Some raw ->
    let decoded = Uri.pct_decode raw |> String.trim in
    if String.equal decoded "" || String.contains decoded '/' then None else Some decoded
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
       with_engine_after_auth ~engine_state reqd (fun state ->
         match Server_mcp_transport_http_headers.get_last_event_id request with
         | Error err ->
           Server_login_http.respond
             reqd
             (refused
                Login_routes.Bad_request_400
                (Server_mcp_transport_http_headers.last_event_id_error_to_string err))
         | Ok last_event_id_opt ->
           let owner = Server_observer_scope.capture_stream ~state in
           let observer_instance_id = Server_observer_scope.stream_instance owner in
           let is_current () = Server_observer_scope.stream_is_current owner in
           let handshake, cursor =
             Sse_wire.negotiate_observer
               ~instance_id:observer_instance_id
               ~current_event_id:(Sse.current_id ())
               ~headers:(Httpun.Headers.to_list request.headers)
               ~last_event_id:last_event_id_opt
           in
           let active_auth () =
             if not (is_current ()) then None
             else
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
           let queue = Server_sse_pump.Queue.create ~max_queued_events:Sse.stream_capacity in
           (* Subscribe BEFORE replay lookup so no event committed between replay
              capture and live pump startup can be lost; overlap is deduplicated
              by [seen_replay_ids]. *)
           let unsubscribe =
             Sse.subscribe_publication_inputs
               ~observer_instance_id
               (Server_sse_pump.Queue.push queue)
           in
           let response, replay_opt =
             try
               let replay =
                 Option.map
                   (fun last_event_id ->
                     let replay =
                       Sse.replay_after_for_session ~observer_instance_id
                         ~session_id:("ma-observer-" ^ string_of_int (Sse.fresh_client_id ()))
                         ~kind:Sse.Observer last_event_id
                     in
                     last_event_id, replay)
                   cursor
               in
               let headers =
                 Httpun.Headers.of_list
                   (Server_sse_headers.stream Private_no_store
                    @ Server_observer_scope.replay_headers handshake (Option.map snd replay)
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
           let send frame =
             if is_current () then Server_sse_response.send response frame
             else Server_sse_response.Closed
           in
           let send_frame frame =
             match send frame with
             | Server_sse_response.Written -> true
             | Server_sse_response.Closed | Server_sse_response.Stalled -> false
           in
           let send_replay () =
             match replay_opt with
             | None ->
               (* Last-Event-ID alone cannot identify a workspace generation.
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
                     (match active_auth () with
                      | None -> false
                      | Some auth ->
                        (match
                           project_observer_event
                             ~state:auth.state
                             auth.caller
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
           Server_sse_response.serve ~sw ~release:unsubscribe response (fun () ->
             Eio.Fiber.first (fun () -> Server_observer_scope.await_stream_replaced owner)
               produce)))
;;

(* ---- Workspace Read handlers (Worker + Admin) ---- *)

let handle_shell ~login ~engine_state req reqd =
  with_engine ~login ~engine_state ~tier:Workspace_read req reqd (fun state (_ : authorized) ->
    let light = Server_utils.bool_query_param req "light" ~default:false in
    let timing = Server_timing.create () in
    (* Omit [~request] so single-user [Server_auth] projection never runs. *)
    let json =
      Server_dashboard_snapshot_select.select_shell_json
        ?clock:state.Mcp_server.clock
        ~timing
        ~light
        (Mcp_server.workspace_config state)
    in
    Http.Response.json_value
      ~compress:true
      ~request:req
      ~extra_headers:(Server_timing.extra_header timing)
      json
      reqd)
;;

let handle_bootstrap ~sw ~clock ~login ~engine_state req reqd =
  with_engine ~login ~engine_state ~tier:Workspace_read req reqd (fun state (_ : authorized) ->
    let clean_req = strip_single_user_auth_headers req in
    let json =
      Server_dashboard_http.dashboard_bootstrap_http_json
        ~include_request_auth:false
        ~state
        ~sw
        ~clock
        clean_req
    in
    Http.Response.json_value_on_cpu ~compress:true ~request:req json reqd)
;;

let handle_execution ~sw ~clock ~login ~engine_state req reqd =
  with_engine ~login ~engine_state ~tier:Workspace_read req reqd (fun state (_ : authorized) ->
    let clean_req = strip_single_user_auth_headers req in
    let timing = Server_timing.create () in
    let context = Server_dashboard_http.execution_http_request ~state clean_req in
    let response =
      Server_dashboard_http.dashboard_execution_wire_response ~sw ~clock ~timing context
    in
    match response with
    | Server_dashboard_http.Execution_json json ->
      Http.Response.json_value_on_cpu
        ~compress:true
        ~request:req
        ~extra_headers:(Server_timing.extra_header timing)
        json
        reqd
    | Server_dashboard_http.Execution_payload payload ->
      let body, headers =
        Dashboard_cache.select_http_representation
          ~accept_encoding:(Httpun.Headers.get req.Httpun.Request.headers "accept-encoding")
          payload
      in
      Http.Response.json_lazy
        ~compress:false
        ~request:req
        ~etag:payload.Dashboard_cache.etag
        ~extra_headers:(headers @ Server_timing.extra_header timing)
        (fun () -> body)
        reqd)
;;

let handle_execution_publication ~login ~engine_state req reqd =
  with_engine ~login ~engine_state ~tier:Workspace_read req reqd (fun state (_ : authorized) ->
    let clean_req = strip_single_user_auth_headers req in
    match
      Server_dashboard_http.execution_publication_of_request
        (Server_dashboard_http.execution_http_request ~state clean_req)
    with
    | Some payload ->
      let body, headers =
        Dashboard_cache.select_http_representation
          ~accept_encoding:(Httpun.Headers.get req.Httpun.Request.headers "accept-encoding")
          payload
      in
      Http.Response.json_lazy
        ~compress:false
        ~request:req
        ~etag:payload.Dashboard_cache.etag
        ~extra_headers:headers
        (fun () -> body)
        reqd
    | None ->
      Http.Response.json_value
        ~status:`Not_found
        ~request:req
        (`Assoc [ "error", `String "no execution projection has been announced yet" ])
        reqd)
;;

let handle_execution_trust ~sw ~clock ~login ~engine_state req reqd =
  with_engine ~login ~engine_state ~tier:Workspace_read req reqd (fun state (_ : authorized) ->
    let clean_req = strip_single_user_auth_headers req in
    let prepared =
      Server_dashboard_http.dashboard_execution_trust_http_prepared ~state ~sw ~clock clean_req
    in
    Server_cached_read_http.respond_prepared ~request:req reqd prepared)
;;

let handle_board ~login ~engine_state req reqd =
  with_engine ~login ~engine_state ~tier:Workspace_read req reqd (fun state auth ->
    let config = Mcp_server.workspace_config state in
    let reader = board_reader_of ~state:auth.state auth.caller in
    let actor = Some (actor_of_principal auth.caller.Auth_gate.principal) in
    Server_cached_read_http.respond
      ~request:req
      reqd
      (Server_dashboard_http.dashboard_memory_http_payload ~config ~reader ~actor req))
;;

let handle_board_post ~login ~engine_state req reqd =
  with_engine ~login ~engine_state ~tier:Member_read req reqd (fun state auth ->
    match
      Server_utils.extract_path_param ~prefix:board_post_prefix (Http.Request.path req)
    with
    | None -> respond_json_error ~request:req reqd "post_id is required"
    | Some post_id ->
      (* The member is both the reader and the person whose reactions and votes
         the body marks. *)
      let actor = Some (actor_of_principal auth.caller.Auth_gate.principal) in
      Server_routes_http_routes_activity.respond_board_post_detail
        ~reader:(board_reader_of ~state:auth.state auth.caller)
        ~reaction_actor:actor
        ~voter:actor
        ~config:(Mcp_server.workspace_config state)
        ~post_id
        req
        reqd)
;;

let handle_board_hearths ~login ~engine_state req reqd =
  with_engine ~login ~engine_state ~tier:Member_read req reqd (fun state auth ->
    Server_routes_http_routes_activity.respond_board_hearths
      ~reader:(board_reader_of ~state:auth.state auth.caller)
      ~config:(Mcp_server.workspace_config state)
      req
      reqd)
;;

let handle_board_sub_boards ~login ~engine_state req reqd =
  with_engine ~login ~engine_state ~tier:Member_read req reqd (fun _state auth ->
    Server_routes_http_routes_activity.respond_board_sub_boards
      reqd
      ~reader:(board_reader_of ~state:auth.state auth.caller))
;;

let handle_board_sub_board ~login ~engine_state req reqd =
  with_engine ~login ~engine_state ~tier:Member_read req reqd (fun _state auth ->
    let status, json =
      Server_routes_http_runtime.board_sub_board_detail_json
        ~reader:(board_reader_of ~state:auth.state auth.caller)
        ~path:(Http.Request.path req)
    in
    Http.Response.json_value ~status ~request:req json reqd)
;;

(* ---- Published artifacts and attachments ---- *)

(* A member who is not an Admin learns that the store failed, not which files
   of the host it names. *)
let artifact_host_detail (caller : Auth_gate.authenticated) =
  if is_admin caller
  then Server_routes_http_routes_published_artifacts.Shown
  else Server_routes_http_routes_published_artifacts.Withheld
;;

let respond_artifact ~request reqd
    (response : Server_routes_http_routes_published_artifacts.response) =
  Http.Response.json_value
    ~status:response.status
    ~compress:true
    ~request
    ~extra_headers:[ "cache-control", "private, no-store" ]
    response.json
    reqd
;;

let handle_published_artifacts ~login ~engine_state req reqd =
  with_engine ~login ~engine_state ~tier:Member_read req reqd (fun state auth ->
    respond_artifact
      ~request:req
      reqd
      (Server_routes_http_routes_published_artifacts.list
         ~host_detail:(artifact_host_detail auth.caller)
         ~base_path:(Mcp_server.workspace_config state).base_path))
;;

let handle_published_artifact ~login ~engine_state req reqd =
  with_engine ~login ~engine_state ~tier:Member_read req reqd (fun state auth ->
    match
      Server_routes_http_routes_published_artifacts.read
        ~host_detail:(artifact_host_detail auth.caller)
        ~base_path:(Mcp_server.workspace_config state).base_path
        ~actor:(Some (actor_of_principal auth.caller.Auth_gate.principal))
        ~request:req
    with
    | Server_routes_http_routes_published_artifacts.Response response ->
      respond_artifact ~request:req reqd response
    | Server_routes_http_routes_published_artifacts.Private ->
      (* A member reads private revisions too; refuse if the store still
         withholds one. *)
      Server_login_http.respond
        reqd
        (refused Login_routes.Forbidden_403 "artifact is private"))
;;

(* Durable attachments are shared with the workspace. A transient frame of a
   Keeper opens only to the member who owns a Keeper that still pins it. *)
let member_may_read_attachment ~state caller store (meta : Attachment_store.meta) =
  match meta.retention with
  | Attachment_store.Durable -> true
  | Attachment_store.Ephemeral _ ->
    let owned = owned_keeper_names ~state caller in
    Eio_unix.run_in_systhread (fun () ->
      List.exists
        (fun keeper ->
           Attachment_store.has_ephemeral_pin store ~keeper ~sha256:meta.sha256)
        owned)
;;

let handle_attachment ~login ~engine_state req reqd =
  with_engine ~login ~engine_state ~tier:Member_read req reqd (fun state auth ->
    Server_routes_http_routes_attachments.serve_get_subpath
      ~may_read:(member_may_read_attachment ~state:auth.state auth.caller)
      (* The answer depends on who asks and may stay in a browser for a year;
         the next member to sign in on that browser must ask again. *)
      ~extra_headers:[ "vary", "Cookie" ]
      ~base_path:(Mcp_server.workspace_config state).base_path
      req
      reqd)
;;

let handle_planning ~login ~engine_state req reqd =
  with_engine ~login ~engine_state ~tier:Workspace_read req reqd (fun state (_ : authorized) ->
    Server_cached_read_http.respond
      ~request:req
      reqd
      (Server_dashboard_http.cached_planning_payload ~config:(Mcp_server.workspace_config state)))
;;

let handle_goals ~login ~engine_state req reqd =
  with_engine ~login ~engine_state ~tier:Workspace_read req reqd (fun state (_ : authorized) ->
    Server_cached_read_http.respond
      ~request:req
      reqd
      (Server_dashboard_http.cached_goals_tree_payload
         ~config:(Mcp_server.workspace_config state)))
;;

let handle_goal_detail ~login ~engine_state req reqd =
  with_engine ~login ~engine_state ~tier:Workspace_read req reqd (fun state (_ : authorized) ->
    match non_empty_trimmed_param req "goal_id" with
    | None -> respond_json_error ~request:req reqd "goal_id query param is required"
    | Some goal_id ->
      let config = Mcp_server.workspace_config state in
      let json =
        Domain_pool_ref.submit_cpu_or_inline ~name:__FUNCTION__ (fun () ->
          Server_dashboard_http.dashboard_goal_detail_http_json ~config ~goal_id)
      in
      Http.Response.json_value ~compress:true ~request:req json reqd)
;;

let handle_task_history_page ~login ~engine_state req reqd =
  with_engine ~login ~engine_state ~tier:Workspace_read req reqd (fun state (_ : authorized) ->
    Server_routes_http_dashboard_handlers.handle_dashboard_task_history_page state req reqd)
;;

let handle_task_history ~login ~engine_state req reqd =
  with_engine ~login ~engine_state ~tier:Workspace_read req reqd (fun state (_ : authorized) ->
    Server_routes_http_dashboard_handlers.handle_dashboard_task_history state req reqd)
;;

let handle_workspace ~login ~engine_state req reqd =
  with_engine ~login ~engine_state ~tier:Workspace_read req reqd (fun state (_ : authorized) ->
    let clean_req = strip_single_user_auth_headers req in
    Server_routes_http_dashboard_handlers.handle_dashboard_workspace state clean_req reqd)
;;

let handle_tools ~login ~engine_state req reqd =
  with_engine ~login ~engine_state ~tier:Workspace_read req reqd (fun state auth ->
    let keeper_param = non_empty_trimmed_param req "keeper" in
    match keeper_param with
    | Some keeper when not (Keeper_config.validate_name keeper) ->
      respond_json_error ~status:`Bad_request ~request:req reqd "invalid keeper name"
    | Some keeper when not (can_read_keeper_sandbox ~state:auth.state auth.caller ~keeper) ->
      respond_json_error ~status:`Forbidden ~request:req reqd "keeper access denied"
    | Some _ | None ->
      let timing = Server_timing.create () in
      let response =
        Server_dashboard_snapshot_select.select_tools_response
          ~timing
          ?keeper:keeper_param
          (Mcp_server.workspace_config state)
      in
      let extra_headers = Server_timing.extra_header timing in
      match response with
      | Server_dashboard_snapshot_select.Tools_json json ->
        Http.Response.json_value ~compress:true ~request:req ~extra_headers json reqd
      | Server_dashboard_snapshot_select.Tools_prepared tools ->
        let body, headers =
          Http_response_payload.select_prepared
            ~accept_encoding:(Httpun.Headers.get req.Httpun.Request.headers "accept-encoding")
            tools.Dashboard_snapshot.encoded
        in
        Http.Response.json_lazy
          ~compress:false
          ~request:req
          ~etag:tools.Dashboard_snapshot.etag
          ~extra_headers:(headers @ extra_headers)
          (fun () -> body)
          reqd)
;;

let handle_telemetry ~login ~engine_state req reqd =
  with_engine ~login ~engine_state ~tier:Workspace_read req reqd (fun state (_ : authorized) ->
    Server_routes_http_routes_dashboard_setup.handle_telemetry state req reqd)
;;

let handle_telemetry_summary ~login ~engine_state req reqd =
  with_engine ~login ~engine_state ~tier:Workspace_read req reqd (fun state (_ : authorized) ->
    let timing = Server_timing.create () in
    let json =
      Server_dashboard_snapshot_select.select_telemetry_summary_json
        ~timing
        (Mcp_server.workspace_config state)
    in
    Http.Response.json_value
      ~compress:true
      ~request:req
      ~extra_headers:(Server_timing.extra_header timing)
      json
      reqd)
;;

let handle_cache_stats ~login ~engine_state req reqd =
  with_engine
    ~login
    ~engine_state
    ~tier:Workspace_read
    req
    reqd
    (fun (_ : Mcp_server.server_state) (_ : authorized) ->
       Http.Response.json_value ~compress:true ~request:req (Dashboard_cache.stats ()) reqd)
;;

let handle_runtime_defaults ~login ~engine_state req reqd =
  with_engine
    ~login
    ~engine_state
    ~tier:Workspace_read
    req
    reqd
    (fun (_ : Mcp_server.server_state) (_ : authorized) ->
       let prepared = Server_dashboard_runtime_defaults_json.current_prepared () in
       Server_cached_read_http.respond_prepared ~request:req reqd prepared)
;;

let handle_runtime_resolved ~login ~engine_state req reqd =
  with_engine ~login ~engine_state ~tier:Workspace_read req reqd (fun state (_ : authorized) ->
    let json =
      Server_dashboard_runtime_resolved_json.build
        ~generated_at_iso:(Masc_domain.now_iso ())
        ~config:(Mcp_server.workspace_config state)
    in
    Http.Response.json_value ~compress:true ~request:req json reqd)
;;

let handle_runtime_observables ~login ~engine_state req reqd =
  with_engine
    ~login
    ~engine_state
    ~tier:Workspace_read
    req
    reqd
    (fun (_ : Mcp_server.server_state) (_ : authorized) ->
       let prepared =
         Server_dashboard_http_runtime_observables.runtime_observables_http_prepared ()
       in
       Server_cached_read_http.respond_prepared ~request:req reqd prepared)
;;

let handle_transport_health ~login ~engine_state req reqd =
  with_engine ~login ~engine_state ~tier:Workspace_read req reqd (fun state (_ : authorized) ->
    let prepared = Server_dashboard_http.dashboard_transport_health_http_prepared ~state in
    Server_cached_read_http.respond_prepared ~request:req reqd prepared)
;;

let handle_verification_runs ~login ~engine_state req reqd =
  with_engine
    ~login
    ~engine_state
    ~tier:Workspace_read
    req
    reqd
    (fun (_ : Mcp_server.server_state) (_ : authorized) ->
       let runs = Verification_run_registry.list_runs (Verification_run_registry.global ()) in
       let json =
         `Assoc
           [ "generated_at", `String (Masc_domain.now_iso ())
           ; "count", `Int (List.length runs)
           ; "runs", `List (List.map Verification_run_registry.run_to_yojson runs)
           ]
       in
       Http.Response.json_value ~compress:true ~request:req json reqd)
;;

let handle_goal_verification_runs ~login ~engine_state req reqd =
  with_engine
    ~login
    ~engine_state
    ~tier:Workspace_read
    req
    reqd
    (fun (_ : Mcp_server.server_state) (_ : authorized) ->
       let runs =
         Goal_verification_run_registry.list_runs (Goal_verification_run_registry.global ())
       in
       let json =
         `Assoc
           [ "generated_at", `String (Masc_domain.now_iso ())
           ; "count", `Int (List.length runs)
           ; "runs", `List (List.map Goal_verification_run_registry.row_to_yojson runs)
           ]
       in
       Http.Response.json_value ~compress:true ~request:req json reqd)
;;

let handle_scheduled_automation ~login ~engine_state req reqd =
  with_engine ~login ~engine_state ~tier:Workspace_read req reqd (fun state (_ : authorized) ->
    let json =
      Server_dashboard_http.dashboard_scheduled_automation_query_http_json
        ~config:(Mcp_server.workspace_config state)
        req
    in
    Http.Response.json_value ~compress:true ~request:req json reqd)
;;

let handle_project_snapshot ~sw ~clock ~login ~engine_state req reqd =
  with_engine ~login ~engine_state ~tier:Workspace_read req reqd (fun state (_ : authorized) ->
    let clean_req = strip_single_user_auth_headers req in
    let timing = Server_timing.create () in
    let json =
      Server_dashboard_snapshot_select.select_project_snapshot_json
        ~state
        ~sw
        ~clock
        ~timing
        clean_req
    in
    Http.Response.json_value
      ~compress:true
      ~request:req
      ~extra_headers:(Server_timing.extra_header timing)
      json
      reqd)
;;

let handle_candle_ledger ~login ~engine_state req reqd =
  with_engine ~login ~engine_state ~tier:Workspace_read req reqd (fun state (_ : authorized) ->
    let base_path = (Mcp_server.workspace_config state).base_path in
    let limit = Server_utils.int_query_param req "limit" ~default:100 in
    let keeper = non_empty_trimmed_param req "keeper" in
    let result =
      Domain_pool_ref.submit_io_or_inline ~name:__FUNCTION__ (fun () ->
        Server_dashboard_http_candle_config.candle_ledger_json ~limit ?keeper ~base_path ())
    in
    respond_v2_result ~request:req reqd result)
;;

let handle_wiki_list ~login ~engine_state req reqd =
  with_engine ~login ~engine_state ~tier:Workspace_read req reqd (fun state (_ : authorized) ->
    let base_path = (Mcp_server.workspace_config state).base_path in
    let tag = non_empty_trimmed_param req "tag" in
    let source_res =
      match non_empty_trimmed_param req "source" with
      | None -> Ok None
      | Some trimmed ->
        (match Wiki_page.source_of_string_opt trimmed with
         | Some src -> Ok (Some src)
         | None ->
           v2_error_result
             ~field:"source"
             Env.Invalid_param
             (Printf.sprintf
                "unknown wiki source %S; valid: %s"
                trimmed
                (String.concat ", " Wiki_page.valid_source_strings)))
    in
    let sort_res =
      match Server_utils.query_param req "sort" with
      | None -> Ok Server_dashboard_http_wiki.Sort_title
      | Some raw ->
        (match Server_dashboard_http_wiki.sort_order_of_string raw with
         | Some sort -> Ok sort
         | None ->
           v2_error_result
             ~field:"sort"
             Env.Invalid_param
             (Printf.sprintf "unknown sort %S; valid: title, updated, rank" raw))
    in
    let result =
      match source_res, sort_res with
      | Error err, _ | _, Error err -> Error err
      | Ok source, Ok sort ->
        Domain_pool_ref.submit_io_or_inline ~name:__FUNCTION__ (fun () ->
          Server_dashboard_http_wiki.list_json ?tag ?source ~sort ~base_path ())
    in
    respond_v2_result ~request:req reqd result)
;;

let handle_wiki_log ~login ~engine_state req reqd =
  with_engine ~login ~engine_state ~tier:Workspace_read req reqd (fun state (_ : authorized) ->
    let base_path = (Mcp_server.workspace_config state).base_path in
    let limit = Server_utils.int_query_param req "limit" ~default:100 in
    let before_idx_res =
      match Server_utils.query_param req "before_idx" with
      | None -> Ok None
      | Some raw ->
        (match int_of_string_opt (String.trim raw) with
         | Some n when n >= 0 -> Ok (Some n)
         | Some _ | None ->
           v2_error_result
             ~field:"before_idx"
             Env.Invalid_param
             "before_idx must be a non-negative integer")
    in
    let page = non_empty_trimmed_param req "page" in
    let result =
      match before_idx_res with
      | Error err -> Error err
      | Ok before_idx ->
        Domain_pool_ref.submit_io_or_inline ~name:__FUNCTION__ (fun () ->
          Server_dashboard_http_wiki.log_json ~limit ?before_idx ?page ~base_path ())
    in
    respond_v2_result ~request:req reqd result)
;;

let handle_wiki_search ~login ~engine_state req reqd =
  with_engine ~login ~engine_state ~tier:Workspace_read req reqd (fun state (_ : authorized) ->
    let base_path = (Mcp_server.workspace_config state).base_path in
    let query =
      match Server_utils.query_param req "q" with
      | Some q -> q
      | None -> Option.value ~default:"" (Server_utils.query_param req "query")
    in
    let limit = Server_utils.int_query_param req "limit" ~default:30 in
    let result =
      Domain_pool_ref.submit_io_or_inline ~name:__FUNCTION__ (fun () ->
        Server_dashboard_http_wiki.search_json ~limit ~base_path ~query ())
    in
    respond_v2_result ~request:req reqd result)
;;

let handle_wiki_lint ~login ~engine_state req reqd =
  with_engine ~login ~engine_state ~tier:Workspace_read req reqd (fun state (_ : authorized) ->
    let base_path = (Mcp_server.workspace_config state).base_path in
    let page = non_empty_trimmed_param req "page" in
    let result =
      Domain_pool_ref.submit_io_or_inline ~name:__FUNCTION__ (fun () ->
        Server_dashboard_http_wiki.lint_json ?page ~base_path ())
    in
    respond_v2_result ~request:req reqd result)
;;

let handle_wiki_get_page ~login ~engine_state req reqd =
  with_engine ~login ~engine_state ~tier:Workspace_read req reqd (fun state (_ : authorized) ->
    let base_path = (Mcp_server.workspace_config state).base_path in
    let result =
      match extract_wiki_slug req with
      | None -> v2_error_result ~field:"slug" Env.Invalid_param "wiki slug is required"
      | Some slug ->
        Domain_pool_ref.submit_io_or_inline ~name:__FUNCTION__ (fun () ->
          Server_dashboard_http_wiki.get_page_json ~base_path ~slug ())
    in
    respond_v2_result ~request:req reqd result)
;;

let handle_memory_world ~login ~engine_state req reqd =
  with_engine ~login ~engine_state ~tier:Workspace_read req reqd (fun state (_ : authorized) ->
    let config = Mcp_server.workspace_config state in
    let result =
      Domain_pool_ref.submit_io_or_inline ~name:__FUNCTION__ (fun () ->
        Server_dashboard_http_memory_v2.world_json ~config ())
    in
    respond_v2_result ~request:req reqd result)
;;

let handle_memory_diff ~login ~engine_state req reqd =
  with_authorized ~login ~tier:Workspace_read req reqd (fun (_ : Auth_gate.request) auth ->
    let parsed =
      Server_dashboard_http_memory_v2.parse_diff_query
        ~scope:(Server_utils.query_param req "scope")
        ~keeper:(Server_utils.query_param req "keeper")
        ~window:(Server_utils.query_param req "window")
        ~from_rev:(Server_utils.query_param req "from_rev")
        ~to_rev:(Server_utils.query_param req "to_rev")
    in
    match parsed with
    | Error (field, msg) ->
      respond_v2_result ~request:req reqd (v2_error_result ~field Env.Invalid_param msg)
    | Ok ((Server_dashboard_http_memory_v2.Scope_keeper keeper as scope), range) ->
      if not (can_read_keeper_memory ~state:auth.state auth.caller ~keeper)
      then
        Server_login_http.respond
          reqd
          (refused Login_routes.Forbidden_403 "caller does not own this Keeper")
      else
        with_engine_after_auth ~engine_state reqd (fun state ->
          let config = Mcp_server.workspace_config state in
          let result =
            Domain_pool_ref.submit_io_or_inline ~name:__FUNCTION__ (fun () ->
              Server_dashboard_http_memory_v2.diff_json ~config ~scope ~range ())
          in
          respond_v2_result ~request:req reqd result)
    | Ok ((Server_dashboard_http_memory_v2.Scope_world as scope), range) ->
      with_engine_after_auth ~engine_state reqd (fun state ->
        let config = Mcp_server.workspace_config state in
        let result =
          Domain_pool_ref.submit_io_or_inline ~name:__FUNCTION__ (fun () ->
            Server_dashboard_http_memory_v2.diff_json ~config ~scope ~range ())
        in
        respond_v2_result ~request:req reqd result))
;;

let handle_sandboxes_fleet ~sw ~clock ~login ~engine_state req reqd =
  with_engine ~login ~engine_state ~tier:Admin_only req reqd (fun state (_ : authorized) ->
    let base_path = (Mcp_server.workspace_config state).base_path in
    respond_v2_result ~request:req reqd
      (Server_dashboard_http_infra_sandboxes.get_fleet_json ~sw ~clock ~base_path ()))
;;

let handle_sandbox_keeper ~sw ~clock ~login ~engine_state req reqd =
  with_authorized ~login ~tier:Workspace_read req reqd (fun (_ : Auth_gate.request) auth ->
    match Server_utils.extract_path_param ~prefix:sandbox_keeper_prefix (Http.Request.path req) with
    | None ->
      respond_v2_result
        ~request:req
        reqd
        (v2_error_result ~field:"keeper" Env.Invalid_param "keeper name is required")
    | Some raw ->
      let keeper = Uri.pct_decode raw |> String.trim in
      if not (can_read_keeper_sandbox ~state:auth.state auth.caller ~keeper)
      then
        Server_login_http.respond
          reqd
          (refused Login_routes.Forbidden_403 "caller does not own this Keeper")
      else
        with_engine_after_auth ~engine_state reqd (fun state ->
          let base_path = (Mcp_server.workspace_config state).base_path in
          respond_v2_result
            ~request:req
            reqd
            (Server_dashboard_http_infra_sandboxes.get_keeper_json ~sw ~clock ~base_path ~keeper ())))
;;

(* ---- Admin-only handlers (CanAdmin + CSRF for mutations) ---- *)

let handle_logs ~login ~engine_state req reqd =
  with_engine ~login ~engine_state ~tier:Admin_only req reqd (fun state (_ : authorized) ->
    match Server_logs_query.of_request req with
    | Error json -> Http.Response.json_value ~status:`Bad_request ~compress:true ~request:req json reqd
    | Ok query ->
      let entries = Server_logs_query.read query in
      let ring_bounds = Log.Ring.bounds () in
      let json =
        Server_logs_query.to_json
          ~config:(Mcp_server.workspace_config state)
          query
          ~ring_bounds
          entries
      in
      Http.Response.json_value ~compress:true ~request:req json reqd)
;;

let handle_operator_snapshot ~sw ~clock ~login ~engine_state req reqd =
  with_engine ~login ~engine_state ~tier:Admin_only req reqd (fun state auth ->
    let clean_req = strip_single_user_auth_headers req in
    let actor = actor_of_principal auth.caller.Auth_gate.principal in
    let json =
      Server_dashboard_http.operator_snapshot_for_actor_http_json ~state ~sw ~clock ~actor clean_req
    in
    Http.Response.json_value ~compress:true ~request:req json reqd)
;;

let handle_operator_digest ~sw ~clock ~login ~engine_state req reqd =
  with_engine ~login ~engine_state ~tier:Admin_only req reqd (fun state auth ->
    let clean_req = strip_single_user_auth_headers req in
    let actor = actor_of_principal auth.caller.Auth_gate.principal in
    match
      Server_dashboard_http.operator_digest_for_actor_http_json ~state ~sw ~clock ~actor clean_req
    with
    | Ok json -> Http.Response.json_value ~compress:true ~request:req json reqd
    | Error message ->
      Http.Response.json_value
        ~status:`Bad_request
        ~request:req
        (Server_dashboard_http.operator_error_json message)
        reqd)
;;

let handle_config_schema ~login ~engine_state req reqd =
  with_engine ~login ~engine_state ~tier:Admin_only req reqd (fun state (_ : authorized) ->
    let base_path = (Mcp_server.workspace_config state).base_path in
    let result =
      match
        Server_dashboard_http_candle_config.parse_target
          ~target:(Server_utils.query_param req "target")
          ~keeper:(Server_utils.query_param req "keeper")
      with
      | Error (field, msg) -> v2_error_result ~field Env.Invalid_param msg
      | Ok target ->
        Domain_pool_ref.submit_io_or_inline ~name:__FUNCTION__ (fun () ->
          Server_dashboard_http_candle_config.config_schema_json ~base_path ~target ())
    in
    respond_v2_result ~request:req reqd result)
;;

let handle_config_patch ~login ~engine_state req reqd =
  with_engine ~login ~engine_state ~tier:Admin_only req reqd (fun state auth ->
    Server_login_http.with_body ~max_bytes:max_dashboard_mutation_bytes reqd (fun body_str ->
      let config = Mcp_server.workspace_config state in
      let actor = actor_of_principal auth.caller.Auth_gate.principal in
      let result =
        Domain_pool_ref.submit_io_or_inline ~name:__FUNCTION__ (fun () ->
          Server_dashboard_http_candle_config.config_patch_json ~config ~actor ~body_str ())
      in
      respond_v2_result ~request:req reqd result))
;;

let handle_wiki_put_page ~login ~engine_state req reqd =
  with_engine ~login ~engine_state ~tier:Admin_only req reqd (fun state auth ->
    Server_login_http.with_body ~max_bytes:max_dashboard_mutation_bytes reqd (fun body_str ->
      let config = Mcp_server.workspace_config state in
      let actor = actor_of_principal auth.caller.Auth_gate.principal in
      let result =
        match extract_wiki_slug req with
        | None -> v2_error_result ~field:"slug" Env.Invalid_param "wiki slug is required"
        | Some slug ->
          Domain_pool_ref.submit_io_or_inline ~name:__FUNCTION__ (fun () ->
            Server_dashboard_http_wiki.put_page_json ~config ~actor ~slug ~body_str ())
      in
      respond_v2_result ~request:req reqd result))
;;

let handle_sandboxes_probe ~sw ~clock ~login ~engine_state req reqd =
  with_engine ~login ~engine_state ~tier:Admin_only req reqd (fun state (_ : authorized) ->
    Server_login_http.with_body reqd (fun (_ : string) ->
      let base_path = (Mcp_server.workspace_config state).base_path in
      let started = Server_dashboard_http_infra_sandboxes.trigger_probe ~sw ~clock ~base_path () in
      Http.Response.json_value
        ~status:`Accepted
        ~request:req
        (Env.ok
           (`Assoc
              [ "accepted", `Bool true
              ; "refresh_started", `Bool started
              ; "scope", `String "all"
              ]))
        reqd))
;;

let handle_standalone_lanes ~login ~engine_state req reqd =
  with_engine
    ~login
    ~engine_state
    ~tier:Admin_only
    req
    reqd
    (fun (_ : Mcp_server.server_state) (_ : authorized) ->
       Http.Response.json_value
         ~compress:true
         ~request:req
         (Server_standalone_lane_projection.snapshot_json ())
         reqd)
;;

let handle_exact_lane_runs ~login ~engine_state req reqd =
  with_engine
    ~login
    ~engine_state
    ~tier:Admin_only
    req
    reqd
    (fun (_ : Mcp_server.server_state) (_ : authorized) ->
       let limit =
         Server_utils.int_query_param req "limit" ~default:exact_lane_run_page_default
         |> Server_utils.clamp ~min_v:1 ~max_v:exact_lane_run_page_max
       in
       let before =
         match
           ( Option.bind (Server_utils.query_param req "before_started_at") float_of_string_opt
           , Server_utils.query_param req "before_run_id" )
         with
         | Some started_at, Some run_id when not (String.equal (String.trim run_id) "") ->
           Ok (Some (started_at, run_id))
         | None, None -> Ok None
         | _ -> Error "before_started_at and before_run_id must be given together"
       in
       let lane = non_empty_trimmed_param req "lane" in
       let run_kind =
         match Server_utils.query_param req "run_kind" with
         | None -> Ok None
         | Some value ->
           Server_standalone_lane_projection.run_kind_of_string value |> Result.map Option.some
       in
       match before, run_kind with
       | Error message, _ | _, Error message -> respond_json_error ~request:req reqd message
       | Ok before, Ok run_kind ->
         (match
            Server_standalone_lane_projection.recent_run_page_json ~limit ~before ~lane ~run_kind
          with
          | Error message -> respond_json_error ~request:req reqd message
          | Ok json -> Http.Response.json_value ~compress:true ~request:req json reqd))
;;

let handle_exact_lane_run_detail ~login ~engine_state req reqd =
  with_engine
    ~login
    ~engine_state
    ~tier:Admin_only
    req
    reqd
    (fun (_ : Mcp_server.server_state) (_ : authorized) ->
       let offset = String.length exact_lane_run_detail_prefix in
       let target = Uri.path (Uri.of_string req.Httpun.Request.target) in
       let raw =
         if String.length target <= offset
         then ""
         else String.sub target offset (String.length target - offset)
       in
       let run_id = Uri.pct_decode raw in
       if String.equal (String.trim run_id) ""
       then respond_json_error ~request:req reqd "run_id is required"
       else (
         match Server_standalone_lane_projection.run_detail_json ~run_id with
         | Server_standalone_lane_projection.Detail_not_found ->
           respond_json_error
             ~status:`Not_found
             ~request:req
             reqd
             ("no retained standalone lane run named " ^ run_id)
         | Server_standalone_lane_projection.Detail_ambiguous ->
           respond_json_error
             ~status:`Internal_server_error
             ~request:req
             reqd
             ("multiple standalone run registries contain " ^ run_id)
         | Server_standalone_lane_projection.Detail_found json ->
           Http.Response.json_value ~compress:true ~request:req json reqd))
;;

let handle_operator_mutation ~run ~sw ~clock ~login ~engine_state req reqd =
  with_engine ~login ~engine_state ~tier:Admin_only req reqd (fun state auth ->
    Server_login_http.with_body ~max_bytes:max_dashboard_mutation_bytes reqd (fun body_str ->
      match Yojson.Safe.from_string body_str with
      | exception Yojson.Json_error msg ->
        Http.Response.json_value
          ~status:`Bad_request
          ~request:req
          (Server_dashboard_http.operator_error_json (Printf.sprintf "invalid json: %s" msg))
          reqd
      | args ->
        (match run ~state ~sw ~clock ~caller:auth.caller ~args with
         | Ok json -> Http.Response.json_value ~request:req json reqd
         | Error message ->
           Http.Response.json_value
             ~status:`Bad_request
             ~request:req
             (Server_dashboard_http.operator_error_json message)
             reqd)))
;;

let handle_schedule_prune ~login ~engine_state req reqd =
  with_engine ~login ~engine_state ~tier:Admin_only req reqd (fun state auth ->
    Server_login_http.with_body reqd (fun (_ : string) ->
      let config = Mcp_server.workspace_config state in
      let operator_name = actor_of_principal auth.caller.Auth_gate.principal in
      match Server_dashboard_http_schedule_actions.prune_request_http_json
              ~config ~operator_name ~target:req.Httpun.Request.target with
      | Ok json -> Http.Response.json_value ~request:req json reqd
      | Error message ->
        Http.Response.json_value
          ~status:`Bad_request
          ~request:req
          (Server_dashboard_http.operator_error_json message)
          reqd))
;;

(* A member who may read what members share. *)
let with_member_read ~login request reqd f =
  with_authorized
    ~login
    ~tier:Member_read
    request
    reqd
    (fun (_ : Auth_gate.request) (_ : authorized) -> f ())
;;

let add_routes ~shared_source ~sw ~clock ~login ~engine_state router =
  (* Board posts, wiki pages, published artifacts and attachments are read
     from the base path of this server, or, when [config.json] names a
     [shared_source], from that installation (RFC
     accounts-read-a-running-installation 3.5). In the second case each of
     their routes is relayed or closed, so a member sees none of these records
     of this server. *)
  let with_member = with_member_read ~login in
  let relayed_or_own ~own ~relayed =
    match shared_source with
    | None -> own
    | Some source -> relayed source ~clock ~with_member
  in
  let own_or_closed ~own =
    match shared_source with
    | None -> own
    | Some (_ : Shared_source.t) -> Server_account_shared_relay.closed ~with_member
  in
  (* Wiki pages and artifact documents of an installation name their media as
     [/api/v1/media/<sha256>]. An account server reads no media of its own, so
     without a [shared_source] it has no such route. *)
  let with_shared_media router =
    match shared_source with
    | None -> router
    | Some source ->
      router
      |> Server_route.prefix_get
           dashboard_access
           Masc_network_defaults.media_path_prefix
           (Server_account_shared_relay.media
              ~prefix:Masc_network_defaults.media_path_prefix
              source
              ~clock
              ~with_member)
  in
  router
  (* Cookie-authenticated Observer SSE *)
  |> Server_route.get
       dashboard_access
       observer_events_path
       (handle_observer_events ~sw ~clock ~login ~engine_state)
  (* Workspace Read routes (Admin + Worker; Keeper-scoped routes check ownership) *)
  |> Server_route.get dashboard_access "/api/v1/dashboard/shell" (handle_shell ~login ~engine_state)
  |> Server_route.get
       dashboard_access
       "/api/v1/dashboard/bootstrap"
       (handle_bootstrap ~sw ~clock ~login ~engine_state)
  |> Server_route.get
       dashboard_access
       "/api/v1/dashboard/execution"
       (handle_execution ~sw ~clock ~login ~engine_state)
  |> Server_route.get
       dashboard_access
       "/api/v1/dashboard/execution/publication"
       (handle_execution_publication ~login ~engine_state)
  |> Server_route.get
       dashboard_access
       "/api/v1/dashboard/execution-trust"
       (handle_execution_trust ~sw ~clock ~login ~engine_state)
  |> Server_route.get
       dashboard_access
       "/api/v1/dashboard/board"
       (relayed_or_own
          ~own:(handle_board ~login ~engine_state)
          ~relayed:Server_account_shared_relay.board_posts)
  (* Shared reads: Board posts and sub-boards, published artifacts and
     attachments. Writing them stays on the single-user server. *)
  |> Server_route.get
       dashboard_access
       "/api/v1/board/hearths"
       (relayed_or_own
          ~own:(handle_board_hearths ~login ~engine_state)
          ~relayed:Server_account_shared_relay.board_hearths)
  |> Server_route.get
       dashboard_access
       "/api/v1/board/sub-boards"
       (relayed_or_own
          ~own:(handle_board_sub_boards ~login ~engine_state)
          ~relayed:Server_account_shared_relay.board_sub_boards)
  |> Server_route.prefix_get
       dashboard_access
       Server_routes_http_runtime.board_sub_board_detail_prefix
       (relayed_or_own
          ~own:(handle_board_sub_board ~login ~engine_state)
          ~relayed:
            (Server_account_shared_relay.board_sub_board
               ~prefix:Server_routes_http_runtime.board_sub_board_detail_prefix))
  |> Server_route.prefix_get
       dashboard_access
       board_post_prefix
       (relayed_or_own
          ~own:(handle_board_post ~login ~engine_state)
          ~relayed:(Server_account_shared_relay.board_post ~prefix:board_post_prefix))
  |> Server_route.get
       dashboard_access
       published_artifacts_path
       (relayed_or_own
          ~own:(handle_published_artifacts ~login ~engine_state)
          ~relayed:Server_account_shared_relay.artifacts)
  |> Server_route.prefix_get
       dashboard_access
       published_artifact_prefix
       (relayed_or_own
          ~own:(handle_published_artifact ~login ~engine_state)
          ~relayed:(Server_account_shared_relay.artifact ~prefix:published_artifact_prefix))
  |> Server_route.prefix_get
       dashboard_access
       Attachment_store.url_prefix
       (relayed_or_own
          ~own:(handle_attachment ~login ~engine_state)
          ~relayed:(Server_account_shared_relay.attachment ~prefix:Attachment_store.url_prefix))
  |> with_shared_media
  |> Server_route.get
       dashboard_access
       "/api/v1/dashboard/planning"
       (handle_planning ~login ~engine_state)
  |> Server_route.get dashboard_access "/api/v1/dashboard/goals" (handle_goals ~login ~engine_state)
  |> Server_route.get
       dashboard_access
       "/api/v1/dashboard/goals/detail"
       (handle_goal_detail ~login ~engine_state)
  |> Server_route.get
       dashboard_access
       "/api/v1/dashboard/tasks/history/page"
       (handle_task_history_page ~login ~engine_state)
  |> Server_route.get
       dashboard_access
       "/api/v1/dashboard/tasks/history"
       (handle_task_history ~login ~engine_state)
  |> Server_route.get
       dashboard_access
       "/api/v1/dashboard/workspace"
       (handle_workspace ~login ~engine_state)
  |> Server_route.get dashboard_access "/api/v1/dashboard/tools" (handle_tools ~login ~engine_state)
  |> Server_route.get
       dashboard_access
       "/api/v1/dashboard/telemetry"
       (handle_telemetry ~login ~engine_state)
  |> Server_route.get
       dashboard_access
       "/api/v1/dashboard/telemetry/summary"
       (handle_telemetry_summary ~login ~engine_state)
  |> Server_route.get
       dashboard_access
       "/api/v1/dashboard/cache-stats"
       (handle_cache_stats ~login ~engine_state)
  |> Server_route.get
       dashboard_access
       "/api/v1/dashboard/runtime-defaults"
       (handle_runtime_defaults ~login ~engine_state)
  |> Server_route.get
       dashboard_access
       "/api/v1/runtime/resolved"
       (handle_runtime_resolved ~login ~engine_state)
  |> Server_route.get
       dashboard_access
       "/api/v1/dashboard/runtime-observables"
       (handle_runtime_observables ~login ~engine_state)
  |> Server_route.get
       dashboard_access
       "/api/v1/dashboard/transport-health"
       (handle_transport_health ~login ~engine_state)
  |> Server_route.get
       dashboard_access
       "/api/v1/dashboard/verification-runs"
       (handle_verification_runs ~login ~engine_state)
  |> Server_route.get
       dashboard_access
       "/api/v1/dashboard/goal-verification-runs"
       (handle_goal_verification_runs ~login ~engine_state)
  |> Server_route.get
       dashboard_access
       "/api/v1/dashboard/scheduled-automation"
       (handle_scheduled_automation ~login ~engine_state)
  |> Server_route.get
       dashboard_access
       "/api/v1/dashboard/project-snapshot"
       (handle_project_snapshot ~sw ~clock ~login ~engine_state)
  |> Server_route.get
       dashboard_access
       "/api/v1/candle/ledger"
       (handle_candle_ledger ~login ~engine_state)
  |> Server_route.get
       dashboard_access
       "/api/v1/wiki"
       (relayed_or_own
          ~own:(handle_wiki_list ~login ~engine_state)
          ~relayed:Server_account_shared_relay.wiki_pages)
  |> Server_route.get
       dashboard_access
       "/api/v1/wiki/log"
       (own_or_closed ~own:(handle_wiki_log ~login ~engine_state))
  |> Server_route.get
       dashboard_access
       "/api/v1/wiki/search"
       (relayed_or_own
          ~own:(handle_wiki_search ~login ~engine_state)
          ~relayed:Server_account_shared_relay.wiki_search)
  |> Server_route.get
       dashboard_access
       "/api/v1/wiki/lint"
       (own_or_closed ~own:(handle_wiki_lint ~login ~engine_state))
  |> Server_route.prefix_get
       dashboard_access
       wiki_slug_prefix
       (relayed_or_own
          ~own:(handle_wiki_get_page ~login ~engine_state)
          ~relayed:(Server_account_shared_relay.wiki_page ~prefix:wiki_slug_prefix))
  |> Server_route.get
       dashboard_access
       "/api/v1/memory/world"
       (handle_memory_world ~login ~engine_state)
  |> Server_route.get
       dashboard_access
       "/api/v1/memory/diff"
       (handle_memory_diff ~login ~engine_state)
  |> Server_route.prefix_get
       dashboard_access
       sandbox_keeper_prefix
       (handle_sandbox_keeper ~sw ~clock ~login ~engine_state)
  (* Admin-only routes (Admin session; CSRF enforced on POST/PUT) *)
  |> Server_route.get dashboard_access "/api/v1/dashboard/logs" (handle_logs ~login ~engine_state)
  |> Server_route.get
       dashboard_access
       "/api/v1/operator"
       (handle_operator_snapshot ~sw ~clock ~login ~engine_state)
  |> Server_route.get
       dashboard_access
       "/api/v1/operator/digest"
       (handle_operator_digest ~sw ~clock ~login ~engine_state)
  |> Server_route.get
       dashboard_access
       "/api/v1/config/schema"
       (handle_config_schema ~login ~engine_state)
  |> Server_route.post
       dashboard_access
       "/api/v1/config/patch"
       (handle_config_patch ~login ~engine_state)
  |> Server_route.prefix_put
       dashboard_access
       wiki_slug_prefix
       (own_or_closed ~own:(handle_wiki_put_page ~login ~engine_state))
  |> Server_route.get
       dashboard_access
       "/api/v1/infra/sandboxes"
       (handle_sandboxes_fleet ~sw ~clock ~login ~engine_state)
  |> Server_route.post
       dashboard_access
       "/api/v1/infra/sandboxes/probe"
       (handle_sandboxes_probe ~sw ~clock ~login ~engine_state)
  |> Server_route.get
       dashboard_access
       "/api/v1/dashboard/standalone-lanes"
       (handle_standalone_lanes ~login ~engine_state)
  |> Server_route.get
       dashboard_access
       "/api/v1/dashboard/exact-lane-runs"
       (handle_exact_lane_runs ~login ~engine_state)
  |> Server_route.prefix_get
       dashboard_access
       exact_lane_run_detail_prefix
       (handle_exact_lane_run_detail ~login ~engine_state)
  |> Server_route.post
       dashboard_access
       "/api/v1/operator/action"
       (handle_operator_mutation
          ~run:Server_dashboard_http.operator_action_for_caller_http_json
          ~sw
          ~clock
          ~login
          ~engine_state)
  |> Server_route.post
       dashboard_access
       "/api/v1/operator/confirm"
       (handle_operator_mutation
          ~run:Server_dashboard_http.operator_confirm_for_caller_http_json
          ~sw
          ~clock
          ~login
          ~engine_state)
  |> Server_route.post
       dashboard_access
       "/api/v1/dashboard/schedule/prune"
       (handle_schedule_prune ~login ~engine_state)
;;
