
open Server_auth

module Http = Http_server_eio
module Mcp_session = Mcp_session
module Mcp_server = Mcp_server
module Mcp_eio = Mcp_server_eio
module Workspace = Workspace
module Workspace_utils = Workspace_utils
module Keeper_tool_surface = Keeper_tool_surface
module Keeper_types = Keeper_types
module Keeper_runtime = Keeper_runtime
module Ag_ui = Ag_ui
module Tool_operator = Tool_operator
module Operator_control = Operator_control
module Build_identity = Build_identity
module Tempo = Tempo
module Auth = Auth
module Board = Board
module Board_dispatch = Board_dispatch
module Progress = Progress
module Sse = Sse
module Safe_ops = Safe_ops
module Board_tool = Board_tool
module Process_eio = Process_eio
module Server_mcp_transport_http = Server_mcp_transport_http

let mcp_protocol_versions = Server_mcp_transport_http.mcp_protocol_versions

let mcp_protocol_version_default =
  Server_mcp_transport_http.mcp_protocol_version_default

let default_base_path = Server_mcp_transport_http.default_base_path

let get_cookie_value = Server_mcp_transport_http.get_cookie_value

let current_server_state_opt () = current_server_state ()


let is_mcp_transport_request router request =
  Http.Router.has_access router request
    (Route_access.Self_authenticated Route_access.Mcp_transport)
;;

(** Validate an HTTP(S) Origin against the authority admitted at request entry.
    Native clients without an Origin remain valid. *)
let validate_origin ~request_authority (request : Httpun.Request.t) =
  match classify_request_origin ~request_authority request with
  | Missing_origin -> true
  | Single_origin { admission = (Same_origin | Allowed_dev_origin); _ } -> true
  | Single_origin { admission = Rejected; _ }
  | Multiple_origins
  | Malformed_origin ->
    false

let mcp_profile_access = function
  | Server_mcp_transport_http.Full | Server_mcp_transport_http.Managed_agent ->
    Route_access.Read_auth
  | Server_mcp_transport_http.Operator_remote ->
    Route_access.Permission Masc_domain.CanAdmin
  | Server_mcp_transport_http.Seat ->
    Route_access.Permission Masc_domain.CanPlayMachine

let jsonrpc_call_of_body body =
  match Mcp_request_body.field "method" body with
  | Some (`String meth) ->
    let id_opt = Mcp_request_body.field "id" body in
    let params_opt = Mcp_request_body.field "params" body in
    let tool_name_opt =
      match params_opt with
      | Some (`Assoc params) ->
        (match List.assoc_opt "name" params with
         | Some (`String name) -> Some name
         | Some _ | None -> None)
      | Some _ | None -> None
    in
    Some (meth, id_opt, params_opt, tool_name_opt)
  | Some _ | None -> None

let tool_name_of_definition = function
  | `Assoc fields ->
    (match List.assoc_opt "name" fields with
     | Some (`String name) -> Some name
     | Some _ | None -> None)
  | `Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `String _ | `List _ -> None

let merge_person_tools_in_list_response response_json =
  match response_json with
  | `Assoc top_fields ->
    (match List.assoc_opt "result" top_fields with
     | Some (`Assoc result_fields) ->
       (match List.assoc_opt "tools" result_fields with
        | Some (`List existing_tools) ->
          let existing_names =
            List.filter_map tool_name_of_definition existing_tools
          in
          let extra_person_tools =
            Server_person_mcp.tool_definitions_json ()
            |> List.filter (fun def ->
              match tool_name_of_definition def with
              | Some name -> not (List.mem name existing_names)
              | None -> false)
          in
          let updated_result =
            `Assoc
              (List.map
                 (fun (k, v) ->
                   if String.equal k "tools"
                   then k, `List (extra_person_tools @ existing_tools)
                   else k, v)
                 result_fields)
          in
          `Assoc
            (List.map
               (fun (k, v) -> if String.equal k "result" then k, updated_result else k, v)
               top_fields)
        | Some _ | None -> response_json)
     | Some _ | None -> response_json)
  | `Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `String _ | `List _ -> response_json

let respond_person_mcp reqd { Server_person_mcp.status; headers; body } =
  let headers = headers @ [ "content-length", string_of_int (String.length body) ] in
  Http_reqd.respond_with_string
    reqd
    (Httpun.Response.create ~headers:(Httpun.Headers.of_list headers) status)
    body

(* A listen stream lives as long as the client keeps it, past the moment the
   engine is ready, and a tool list waits for that moment. Each runs on its
   own fiber as the ready transport's does on the runtime switch: the
   connection that brought it is not held, which on HTTP/2 would hold every
   other stream of that connection. The switch is the server's root switch, on
   whose domain this handler runs, so an exception fails the request and does
   not end the switch. *)
let reply_person_mcp (inst : Server_person_mcp.installation) reqd ~when_ready reply =
  let on_its_own_fiber ~method_ serve =
    Eio.Fiber.fork ~sw:inst.sw (fun () ->
      try serve () with
      | Eio.Cancel.Cancelled _ as cancelled -> raise cancelled
      | exn ->
        Log.Server.error
          "%s of the person MCP endpoint raised: %s"
          method_
          (Printexc.to_string exn);
        Http_reqd.report_exn reqd exn)
  in
  match reply with
  | Server_person_mcp.Answer answer -> respond_person_mcp reqd answer
  | Server_person_mcp.Listen { subscription_id; filter; stream_headers } ->
    on_its_own_fiber ~method_:"subscriptions/listen" (fun () ->
      Server_mcp_listen_stream.serve
        ~clock:(Eio.Stdenv.clock inst.env)
        ~stalled_after_s:Server_mcp_transport_http_headers.sse_stalled_after_s
        ~max_queued_events:Sse.stream_capacity
        ~subscription_id
        ~filter
        ~headers:(Httpun.Headers.of_list stream_headers)
        reqd)
  | Server_person_mcp.Tool_list ->
    on_its_own_fiber ~method_:"tools/list" (fun () ->
      Server_startup_state.await_state_ready ();
      when_ready ())

(* [caller] is the one [Auth_gate] authenticated for this request; the
   transport serves it and does not authenticate again. *)
let mcp_transport_http_deps ~caller ?handle_request_override ()
    : Server_mcp_transport_http.deps =
  {
    get_origin =
      (fun request ->
        match Server_request_authority.current () with
        | None -> ""
        | Some request_authority ->
          (match classify_request_origin ~request_authority request with
           | Missing_origin -> "*"
           | Single_origin
               { origin; admission = (Same_origin | Allowed_dev_origin) } ->
             origin
           | Single_origin { admission = Rejected; _ }
           | Multiple_origins
           | Malformed_origin -> ""));
    cors_headers =
      (fun origin ->
        if String.equal origin "" then [ "vary", "Origin" ]
        else cors_headers origin);
    auth_token_from_request;
    is_ready =
      (fun () ->
        match current_server_state_opt () with
        | None -> false
        | Some _ -> (Server_startup_state.snapshot ()).state_ready);
    get_runtime_result =
      (fun () ->
        match current_server_state_opt () with
        | None -> Error "Server state not initialized"
        | Some state -> (
            match (state.Mcp_server.sw, state.Mcp_server.clock) with
            | Some sw, Some clock ->
                let default_handle
                    ?(profile = Server_mcp_transport_http.Full)
                    ?mcp_session_id
                    ?otel_mcp_protocol_version
                    ?otel_transport_context
                    ~principal request_body =
                  Mcp_server_eio.handle_request ~clock ~sw ~profile
                    ?mcp_session_id ?otel_mcp_protocol_version
                    ?otel_transport_context
                    ~sender:principal state request_body
                in
                let handle_request =
                  match handle_request_override with
                  | None -> default_handle
                  | Some wrap ->
                    fun ?(profile = Server_mcp_transport_http.Full)
                        ?mcp_session_id
                        ?otel_mcp_protocol_version
                        ?otel_transport_context
                        ~principal request_body ->
                      wrap
                        ~profile
                        ~default:(fun body ->
                          default_handle ~profile ?mcp_session_id
                            ?otel_mcp_protocol_version ?otel_transport_context
                            ~principal body)
                        request_body
                in
                Ok
                  {
                    base_path = (Mcp_server.workspace_config state).base_path;
                    sw;
                    clock;
                    handle_request;
                    clear_resource_subscriptions_for_session =
                      Mcp_server_eio.clear_resource_subscriptions_for_session;
                  }
            | None, _ -> Error "Eio switch not available"
            | _, None -> Error "Eio clock not available"));
    get_base_path =
      (fun () ->
        match current_server_state_opt () with
        | Some state -> (Mcp_server.workspace_config state).base_path
        | None -> Server_mcp_transport_http.default_base_path ());
    get_server_state = current_server_state_opt;
    principal = Request_principal.of_caller caller;
  }

(* [may_read] judges the request this gate admitted again on every call
   (RFC keeper-events-reach-their-readers D2); a stream registers it with the
   hub. *)
let with_multi_account_mcp_gate ~access request reqd ~on_authorized =
  match Runtime_account_access.current_multi_account_zone () with
  | None -> Server_auth_gate_wrappers.respond_engine_starting reqd
  | Some (zone, now_ms) ->
    Server_auth_gate_wrappers.authorize_on_zone_admitted
      ~forbid_query_token:true
      ~zone
      ~now_ms:(now_ms ())
      access
      request
      reqd
      (fun allowed authz_state admission ->
        match allowed with
        | Auth_gate.Authenticated caller ->
          let may_read = Server_keeper_event_readers.may_read admission in
          Server_auth_context.with_caller ~caller ~state:authz_state (fun () ->
            on_authorized ~caller ~may_read)
        | Auth_gate.Anonymous | Auth_gate.Judged_by_route ->
          Server_auth_context.respond
            reqd
            (Auth_gate.answer Auth_gate.Credential_required))

let handle_get_mcp ?(profile = Server_mcp_transport_http.Full) ?sse_kind
    request reqd =
  with_multi_account_mcp_gate
    ~access:(mcp_profile_access profile)
    request
    reqd
    ~on_authorized:(fun ~caller ~may_read ->
      let deps = mcp_transport_http_deps ~caller () in
      Server_mcp_transport_http.handle_get_mcp ~deps ~may_read ~profile ?sse_kind request reqd)

(* [waited] is the body of a tool list request that waited for the engine. The
   request is judged again from the start, so one whose credential ended
   meanwhile is refused. *)
let rec unified_post_mcp ~person_installation ~zone_override ~profile ~waited request reqd =
  let zone_opt =
    match zone_override with
    | Some pair -> Some pair
    | None -> Runtime_account_access.current_multi_account_zone ()
  in
  match zone_opt with
  | None -> Server_auth_gate_wrappers.respond_engine_starting reqd
  | Some (zone, now_ms) ->
    (match Server_request_authority.current () with
     | None -> Http.Response.internal_error "the request has no admitted authority" reqd
     | Some request_authority ->
       (match Authz_zone.read zone with
        | Error uncertain ->
          Server_auth_context.respond reqd (Login_routes.zone_uncertain uncertain)
        | Ok trusted ->
          let gate_req =
            Server_auth_gate_wrappers.gate_request
              ~forbid_query_token:true
              ~request_authority
              request
          in
          let now_ms_val = now_ms () in
          (match Auth_gate.decide trusted ~now_ms:now_ms_val (mcp_profile_access profile) gate_req with
           | Error reason ->
             Server_auth_context.respond reqd (Auth_gate.answer reason)
           | Ok (Auth_gate.Anonymous | Auth_gate.Judged_by_route) ->
             Server_auth_context.respond
               reqd
               (Auth_gate.answer Auth_gate.Credential_required)
           | Ok (Auth_gate.Authenticated caller) ->
             (* A streamed answer outlives this judgement, so the response judges
                the request again ([Server_sse_response]). *)
             Server_keeper_event_readers.with_admission
               (Server_keeper_event_readers.admission (mcp_profile_access profile) gate_req)
             @@ fun () ->
             let authz_state = (trusted :> Authz_zone.snapshot).Authz_zone.state in
             let engine_ready =
               match current_server_state_opt () with
               | Some _ -> (Server_startup_state.snapshot ()).state_ready
               | None -> false
             in
             if not engine_ready then (
               match profile, person_installation, waited with
               | Server_mcp_transport_http.Full, Some inst, None ->
                 let principal = Request_principal.of_caller caller in
                 Http.Request.read_body_async_with_limit
                   reqd
                   ~max_bytes:Server_person_mcp.max_message_bytes
                   ~on_body:(fun text ->
                     let body = Mcp_request_body.parse text in
                     let respond_startup_error ~status message =
                       let startup_deps =
                         mcp_transport_http_deps
                           ~caller
                           ()
                       in
                       let protocol_version =
                         Server_mcp_transport_http.get_protocol_version request
                       in
                       let err_body =
                         Mcp_error_code.jsonrpc_error_body
                           Mcp_error_code.Invalid_request
                           ~message
                         |> Server_mcp_transport_http_session.correlate_error_body_to_request
                              ~request_body:body
                       in
                       let headers =
                         Httpun.Headers.of_list
                           (("content-length", string_of_int (String.length err_body))
                            :: Server_mcp_transport_http_headers.sessionless_json_headers
                                 ~cors_headers:(startup_deps.cors_headers (startup_deps.get_origin request))
                                 protocol_version)
                       in
                       Http_reqd.respond_with_string
                         reqd
                         (Httpun.Response.create ~headers status)
                         err_body
                     in
                     let stateless_request =
                       Server_mcp_transport_http.request_uses_stateless_protocol request body
                     in
                     let is_stateful_initialize =
                       not stateless_request
                       && Server_mcp_transport_http.method_from_body body = Some "initialize"
                       && (match Server_mcp_transport_http.protocol_version_from_body body with
                           | Some pv -> not (Mcp_transport_protocol.is_stateless_protocol_version pv)
                           | None -> true)
                     in
                     let provided_sid_opt =
                       if stateless_request
                       then None
                       else Server_mcp_transport_http.get_session_id_any request
                     in
                     let startup_init_session =
                       match provided_sid_opt with
                       | None ->
                         if is_stateful_initialize
                         then Ok (Some (Mcp_session.generate ()))
                         else Ok None
                       | Some sid when not (Mcp_session.is_valid sid) ->
                         respond_startup_error ~status:`Bad_request "Invalid MCP session ID";
                         Error ()
                       | Some sid ->
                         (match
                            Server_mcp_transport_http.verify_post_session_owner
                              ~principal ~session_id:sid
                          with
                          | Error failure ->
                            let startup_deps =
                              mcp_transport_http_deps
                                ~caller
                                ()
                            in
                            let protocol_version =
                              Server_mcp_transport_http.get_protocol_version request
                            in
                            Server_mcp_transport_http_respond.respond_mcp_session_forbidden
                              ?id:(Server_mcp_transport_http.body_jsonrpc_id body)
                              ~deps:startup_deps
                              ~endpoint:"POST /mcp"
                              request
                              reqd
                              ~session_id:sid
                              ~protocol_version
                              (Server_mcp_transport_http_types.auth_failure_of_masc_error failure);
                            Error ()
                          | Ok () ->
                            (match
                               Server_mcp_transport_http.validate_mcp_session_profile
                                 ~profile:Server_mcp_transport_http.Full sid
                             with
                             | Error msg ->
                               respond_startup_error ~status:`Conflict msg;
                               Error ()
                             | Ok () ->
                               (match
                                  Server_mcp_transport_http.validate_session_known
                                    ~session_was_provided:true
                                    ~is_known:(Server_mcp_transport_http.is_known_session sid)
                                    body
                                with
                                | Error msg ->
                                  respond_startup_error ~status:`Not_found msg;
                                  Error ()
                                | Ok () ->
                                  if is_stateful_initialize
                                  then Ok (Some sid)
                                  else Ok None)))
                     in
                     match startup_init_session with
                     | Error () -> ()
                     | Ok session_id_opt ->
                       let person_caller =
                         { Server_person_mcp.trusted; now_ms = now_ms_val; gate = gate_req }
                       in
                       let reply =
                         match Server_person_mcp.answer inst person_caller request ~body, session_id_opt with
                         | ( ((Server_person_mcp.Listen _ | Server_person_mcp.Tool_list) as later)
                           , (Some _ | None) ) -> later
                         | (Server_person_mcp.Answer _ as answer), None -> answer
                         | Server_person_mcp.Answer ({ Server_person_mcp.status; headers; body = resp_body } as ans) as answer,
                           Some session_id ->
                           if status = `OK then
                             (match
                                try Some (Yojson.Safe.from_string resp_body)
                                with Yojson.Json_error _ -> None
                              with
                              | None -> answer
                              | Some response_json ->
                                Server_mcp_transport_http.remember_protocol_version_if_initialize_succeeded
                                  ~owner:principal.agent_name
                                  session_id
                                  ~request_body:body
                                  ~response_json;
                                if Server_mcp_transport_http.is_known_session session_id then begin
                                  Server_mcp_transport_http.remember_mcp_profile
                                    session_id
                                    Server_mcp_transport_http.Full;
                                  let pv =
                                    Server_mcp_transport_http.get_protocol_version_for_session
                                      ~session_id request
                                  in
                                  let existing_headers =
                                    List.filter
                                      (fun (k, _) ->
                                        let lk = String.lowercase_ascii k in
                                        not (String.equal lk "mcp-session-id"
                                             || String.equal lk "mcp-protocol-version"))
                                      headers
                                  in
                                  Server_person_mcp.Answer
                                    { ans with
                                      headers =
                                        existing_headers
                                        @ Server_mcp_transport_http.mcp_headers session_id pv
                                    }
                                end
                                else answer)
                           else answer
                       in
                       let when_ready () =
                         unified_post_mcp
                           ~person_installation
                           ~zone_override
                           ~profile
                           ~waited:(Some text)
                           request
                           reqd
                       in
                       reply_person_mcp inst reqd ~when_ready reply)
                   ~on_error:(function
                     | Http.Request.Too_large max_bytes ->
                       Http.Response.text
                         ~status:`Payload_too_large
                         (Http.Request.too_large_body max_bytes)
                         reqd
                     | Http.Request.Internal exn ->
                       Log.Misc.warn "mcp: request body read failed: %s" (Printexc.to_string exn);
                       Http.Response.internal_error "the request body was not read" reqd)
               | Server_mcp_transport_http.Full, Some _, Some _
               | Server_mcp_transport_http.Full, None, (Some _ | None)
               | ( ( Server_mcp_transport_http.Managed_agent
                   | Server_mcp_transport_http.Operator_remote
                   | Server_mcp_transport_http.Seat )
                 , (Some _ | None)
                 , (Some _ | None) ) ->
                 Server_auth_gate_wrappers.respond_engine_starting reqd)
             else (
               let handle_request_override ~profile:call_profile ~default request_body =
                 Server_auth_context.with_caller ~caller ~state:authz_state (fun () ->
                   match jsonrpc_call_of_body request_body with
                   | Some ("tools/call", id_opt, params_opt, Some tool_name)
                     when call_profile = Server_mcp_transport_http.Full
                          && Server_person_mcp.is_person_tool tool_name ->
                     (match person_installation with
                      | Some inst ->
                        let person_caller =
                          { Server_person_mcp.trusted; now_ms = now_ms_val; gate = gate_req }
                        in
                        Server_person_mcp.call_tool_jsonrpc
                          inst
                          person_caller
                          ~id:(Option.value ~default:`Null id_opt)
                          ~params:params_opt
                      | None -> default request_body)
                   | Some ("tools/list", _id_opt, _params_opt, _tool_name)
                     when call_profile = Server_mcp_transport_http.Full
                          && Option.is_some person_installation ->
                     let response = default request_body in
                     (match caller.Auth_gate.principal, caller.Auth_gate.role with
                      | Authz_types.Principal.Human _, (Masc_domain.Admin | Masc_domain.Worker) ->
                        merge_person_tools_in_list_response response
                      | Authz_types.Principal.Human _, Masc_domain.Player
                      | Authz_types.Principal.Service _,
                        (Masc_domain.Admin | Masc_domain.Worker | Masc_domain.Player) ->
                        response)
                   | Some _ | None ->
                     default request_body)
               in
               let deps =
                 mcp_transport_http_deps
                   ~caller
                   ~handle_request_override
                   ()
               in
               Server_auth_context.with_caller ~caller ~state:authz_state (fun () ->
                 (* Bearer tokens are metered once at HTTP ingress
                    ([Server_http_ingress.try_rate_limit_block]). Browser
                    sessions have no bearer header at ingress, so meter them
                    here once verified. *)
                 let rate_limit_ok =
                   match Server_auth.auth_token_from_request request with
                   | Some _ -> Ok ()
                   | None ->
                     Server_auth.check_agent_rate_limit
                       ~quota:Server_auth.Metered_operation
                       request
                       reqd
                 in
                 match rate_limit_ok with
                 | Error () -> ()
                 | Ok () ->
                   Server_mcp_transport_http.handle_post_mcp
                     ~deps
                     ~profile
                     ?body:waited
                     request
                     reqd)))))
;;

let handle_unified_post_mcp
    ?person_installation
    ?zone_override
    ?(profile = Server_mcp_transport_http.Full)
    request reqd =
  unified_post_mcp ~person_installation ~zone_override ~profile ~waited:None request reqd

let handle_post_mcp ?(profile = Server_mcp_transport_http.Full) request reqd =
  handle_unified_post_mcp ~profile request reqd

let handle_delete_mcp ?(profile = Server_mcp_transport_http.Full) request reqd =
  with_multi_account_mcp_gate
    ~access:(mcp_profile_access profile)
    request
    reqd
    ~on_authorized:(fun ~caller ~may_read:(_ : Sse.About.t -> bool) ->
      let deps = mcp_transport_http_deps ~caller () in
      Server_mcp_transport_http.handle_delete_mcp ~deps ~profile request reqd)

let handle_ag_ui_events request reqd =
  with_multi_account_mcp_gate
    ~access:Route_access.Read_auth
    request
    reqd
    ~on_authorized:(fun ~caller ~may_read ->
      let deps = mcp_transport_http_deps ~caller () in
      Server_mcp_transport_http.handle_ag_ui_events ~deps ~may_read request reqd)

let handle_presence_events request reqd =
  with_multi_account_mcp_gate
    ~access:Route_access.Read_auth
    request
    reqd
    ~on_authorized:(fun ~caller ~may_read ->
      let deps = mcp_transport_http_deps ~caller () in
      Server_mcp_transport_http.handle_presence_events ~deps ~may_read request reqd)
