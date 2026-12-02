(* See server_auth_gate_wrappers.mli. *)

module Http = Http_server_eio
module Q = Authz_browser_request
module Ctx = Server_auth_context

let method_of (request : Httpun.Request.t) =
  match request.meth with
  | `GET | `HEAD -> Q.Safe
  | `POST | `PUT | `DELETE | `CONNECT | `OPTIONS | `TRACE | `Other (_ : string) -> Q.Unsafe
;;

let origin_of ~request_authority request =
  match Server_auth.classify_request_origin ~request_authority request with
  | Server_auth.Single_origin { admission = Server_auth.Same_origin; origin = (_ : string) } ->
    Q.Same_origin
  | Server_auth.Single_origin
      { admission = Server_auth.Allowed_dev_origin | Server_auth.Rejected; origin = (_ : string) }
  | Server_auth.Multiple_origins
  | Server_auth.Malformed_origin -> Q.Other_origin
  | Server_auth.Missing_origin -> Q.No_origin
;;

let session_cookie_values (request : Httpun.Request.t) =
  Httpun.Headers.get_multi request.headers "cookie"
  |> List.concat_map (fun raw ->
    Cohttp.Header.init_with "cookie" raw |> Cohttp.Cookie.Cookie_hdr.extract)
  |> List.filter_map (fun (name, value) ->
    match String.equal name Q.session_cookie, String.trim value with
    | false, (_ : string) | true, "" -> None
    | true, value -> Some value)
;;

let gate_request ?(forbid_query_token = false) ~request_authority (request : Httpun.Request.t) =
  let query_credential =
    Server_auth.request_carries_query_credential request
    || (forbid_query_token && Ctx.request_carries_any_query_token request)
  in
  { Auth_gate.credentials =
      { Authz_credential_presentation.authorization =
          Httpun.Headers.get_multi request.headers Server_auth.authorization_header_name
      ; internal_token =
          Httpun.Headers.get_multi request.headers Server_auth.internal_token_header_name
      ; session_cookies = session_cookie_values request
      ; query_credential
      }
  ; method_ = method_of request
  ; origin = origin_of ~request_authority request
  ; csrf = Http.Request.header request Q.csrf_header
  }
;;

let respond_engine_starting reqd =
  let body = Yojson.Safe.to_string (`Assoc [ "error", `String "engine_starting" ]) in
  let headers =
    Httpun.Headers.of_list
      [ "content-type", "application/json; charset=utf-8"
      ; "cache-control", "no-store"
      ; "retry-after", "1"
      ; "content-length", string_of_int (String.length body)
      ]
  in
  Http_reqd.respond_with_string reqd (Httpun.Response.create ~headers `Service_unavailable) body
;;

let respond_forbidden reqd message =
  Ctx.respond reqd (Ctx.refused Login_routes.Forbidden_403 message)
;;

let authorize_on_zone
      ?(forbid_query_token = false)
      ~zone
      ~now_ms
      route_access
      request
      reqd
      f
  =
  match Server_request_authority.current () with
  | None -> Http.Response.internal_error "the request has no admitted authority" reqd
  | Some request_authority ->
    (match Authz_zone.read zone with
     | Error uncertain -> Ctx.respond reqd (Login_routes.zone_uncertain uncertain)
     | Ok trusted ->
       let gate_req = gate_request ~forbid_query_token ~request_authority request in
       (match Auth_gate.decide trusted ~now_ms route_access gate_req with
        | Error reason -> Ctx.respond reqd (Ctx.gate_error_answer reason)
        | Ok allowed ->
          let state = (trusted :> Authz_zone.snapshot).Authz_zone.state in
          f allowed state))
;;

let with_human_member reqd ~on_member ~legacy =
  match Ctx.current () with
  | None ->
    (match Runtime_account_access.current_multi_account_zone () with
     | Some _ -> respond_forbidden reqd "member access requires an active workspace member"
     | None -> legacy ())
  | Some { Ctx.caller; state } ->
    (match caller.Auth_gate.principal, caller.Auth_gate.role with
     | Authz_types.Principal.Human (_ : Authz_types.User_id.t), (Masc_domain.Admin | Masc_domain.Worker) ->
       on_member caller state
     | Authz_types.Principal.Human (_ : Authz_types.User_id.t), (Masc_domain.Player | Masc_domain.Reader)
     | Authz_types.Principal.Service (_ : Authz_types.Service_id.t),
       (Masc_domain.Admin | Masc_domain.Worker | Masc_domain.Player | Masc_domain.Reader) ->
       respond_forbidden reqd "member access requires an active workspace member")
;;

let with_keeper_access reqd ~scope ~keeper f =
  match Ctx.current () with
  | None ->
    (match Runtime_account_access.current_multi_account_zone () with
     | Some _ -> respond_forbidden reqd "caller is not authorized for this Keeper"
     | None -> f ())
  | Some { Ctx.caller; state } ->
    if Ctx.check_keeper_access ~state ~caller ~scope ~keeper
    then f ()
    else respond_forbidden reqd "caller is not authorized for this Keeper"
;;

let run_authorized_state
      ~require_ready
      ~quota
      ~check_read_precondition
      ~allowed
      ~authz_state
      handler
      request
      reqd
  =
  let state_opt =
    if require_ready
    then Server_auth.ready_server_state ()
    else Server_auth.current_server_state ()
  in
  match state_opt with
  | None -> respond_engine_starting reqd
  | Some state ->
    (match Server_auth.check_agent_rate_limit ~quota request reqd with
     | Error () -> ()
     | Ok () ->
       let clean_request = Ctx.strip_single_user_auth_headers request in
       let run_with_caller () =
         let invoke s req r =
           match allowed with
           | Auth_gate.Authenticated caller ->
             Ctx.with_caller ~caller ~state:authz_state (fun () -> handler s (Some caller) req r)
           | Auth_gate.Anonymous | Auth_gate.Judged_by_route ->
             handler s None req r
         in
         if check_read_precondition
         then Server_auth.with_read_workspace_precondition state invoke clean_request reqd
         else invoke state clean_request reqd
       in
       run_with_caller ())
;;

let run_private_authorized_state ~quota ~allowed ~authz_state handler request reqd =
  let refuse status message =
    Http.Response.with_scoped_headers
      [ "cache-control", "no-store"
      ; "referrer-policy", "no-referrer"
      ; "x-content-type-options", "nosniff"
      ]
      (fun () ->
         Http.Response.json_value
           ~status
           ~compress:false
           ~request
           (`Assoc [ "error", `String message ])
           reqd)
  in
  match Server_auth.current_server_state () with
  | None -> refuse `Service_unavailable "private operator service unavailable"
  | Some state ->
    (match Server_auth.check_agent_rate_limit ~quota request reqd with
     | Error () -> ()
     | Ok () ->
       let clean_request = Ctx.strip_single_user_auth_headers request in
       (match allowed with
        | Auth_gate.Authenticated caller ->
          Ctx.with_caller ~caller ~state:authz_state (fun () ->
            handler state (Ctx.actor_of_principal caller.Auth_gate.principal) clean_request reqd)
        | Auth_gate.Anonymous | Auth_gate.Judged_by_route ->
          refuse `Unauthorized "private operator authorization refused"))
;;

let with_multi_or_legacy ~route_access ~require_ready ~quota ~check_read_precondition ~legacy handler request reqd =
  match Runtime_account_access.current_multi_account_zone () with
  | None -> legacy handler request reqd
  | Some (zone, now_ms) ->
    authorize_on_zone ~zone ~now_ms:(now_ms ()) route_access request reqd (fun allowed authz_state ->
      run_authorized_state
        ~require_ready
        ~quota
        ~check_read_precondition
        ~allowed
        ~authz_state
        (fun state (_ : Auth_gate.authenticated option) req reqd -> handler state req reqd)
        request
        reqd)
;;

let with_multi_actor_or_legacy ~route_access ~quota ~check_read_precondition ~legacy handler request reqd =
  match Runtime_account_access.current_multi_account_zone () with
  | None -> legacy handler request reqd
  | Some (zone, now_ms) ->
    authorize_on_zone ~zone ~now_ms:(now_ms ()) route_access request reqd (fun allowed authz_state ->
      match allowed with
      | Auth_gate.Authenticated caller ->
        let actor = Ctx.actor_of_principal caller.Auth_gate.principal in
        run_authorized_state
          ~require_ready:false
          ~quota
          ~check_read_precondition
          ~allowed
          ~authz_state
          (fun state (_ : Auth_gate.authenticated option) req reqd -> handler state actor req reqd)
          request
          reqd
      | Auth_gate.Anonymous | Auth_gate.Judged_by_route ->
        Ctx.respond reqd (Ctx.gate_error_answer Auth_gate.Credential_required))
;;

let with_public_read handler request reqd =
  with_multi_or_legacy
    ~route_access:(Route_access.Public_read Route_access.Credential_when_strict)
    ~require_ready:true
    ~quota:(Server_auth.read_request_quota request.Httpun.Request.meth)
    ~check_read_precondition:true
    ~legacy:Server_auth.with_public_read
    handler
    request
    reqd
;;

let with_public_read_open_when_strict handler request reqd =
  with_multi_or_legacy
    ~route_access:(Route_access.Public_read Route_access.Open_when_strict)
    ~require_ready:true
    ~quota:(Server_auth.read_request_quota request.Httpun.Request.meth)
    ~check_read_precondition:true
    ~legacy:Server_auth.with_public_read_open_when_strict
    handler
    request
    reqd
;;

let with_read_auth handler request reqd =
  with_multi_or_legacy
    ~route_access:Route_access.Read_auth
    ~require_ready:false
    ~quota:(Server_auth.read_request_quota request.Httpun.Request.meth)
    ~check_read_precondition:true
    ~legacy:Server_auth.with_read_auth
    handler
    request
    reqd
;;

let with_permission_auth ~permission handler request reqd =
  with_multi_or_legacy
    ~route_access:(Route_access.Permission permission)
    ~require_ready:false
    ~quota:(Server_auth.read_request_quota request.Httpun.Request.meth)
    ~check_read_precondition:true
    ~legacy:(Server_auth.with_permission_auth ~permission)
    handler
    request
    reqd
;;

let with_token_permission_auth ~permission handler request reqd =
  with_multi_actor_or_legacy
    ~route_access:(Route_access.Token_permission permission)
    ~quota:(Server_auth.read_request_quota request.Httpun.Request.meth)
    ~check_read_precondition:true
    ~legacy:(Server_auth.with_token_permission_auth ~permission)
    handler
    request
    reqd
;;

let with_private_token_permission_auth ~permission handler request reqd =
  match Runtime_account_access.current_multi_account_zone () with
  | None -> Server_auth.with_private_token_permission_auth ~permission handler request reqd
  | Some (zone, now_ms) ->
    authorize_on_zone
      ~zone
      ~now_ms:(now_ms ())
      (Route_access.Private_token_permission permission)
      request
      reqd
      (fun allowed authz_state ->
         run_private_authorized_state
           ~quota:Server_auth.Metered_operation
           ~allowed
           ~authz_state
           handler
           request
           reqd)
;;

let with_tool_auth ~tool_name handler request reqd =
  with_multi_or_legacy
    ~route_access:(Route_access.Tool { tool_name })
    ~require_ready:false
    ~quota:Server_auth.Metered_operation
    ~check_read_precondition:false
    ~legacy:(Server_auth.with_tool_auth ~tool_name)
    handler
    request
    reqd
;;

let with_tool_observation_auth ~tool_name handler request reqd =
  with_multi_or_legacy
    ~route_access:(Route_access.Tool_observation { tool_name })
    ~require_ready:false
    ~quota:(Server_auth.read_request_quota request.Httpun.Request.meth)
    ~check_read_precondition:false
    ~legacy:(Server_auth.with_tool_observation_auth ~tool_name)
    handler
    request
    reqd
;;

let with_tool_actor_auth ~tool_name handler request reqd =
  with_multi_actor_or_legacy
    ~route_access:(Route_access.Tool_actor { tool_name })
    ~quota:Server_auth.Metered_operation
    ~check_read_precondition:false
    ~legacy:(Server_auth.with_tool_actor_auth ~tool_name)
    handler
    request
    reqd
;;

let pat_allows_keeper_mutation (caller : Auth_gate.authenticated) =
  match caller.Auth_gate.pat_binding with
  | Authz_types.Pat_binding.Not_pat -> true
  | Authz_types.Pat_binding.Pat { Authz_types.Pat_scope.scope; expires_at = _ } ->
    Authz_types.Effect_scope.mem
      Authz_types.Effect.Manage_own_keeper
      scope.Authz_types.Authorization_scope.allowed_effects
;;

let with_keeper_subpath_auth ~scope ~keeper ~legacy handler request reqd =
  match Runtime_account_access.current_multi_account_zone () with
  | None -> legacy handler request reqd
  | Some (zone, now_ms) ->
    let route_access =
      match scope with
      | Ctx.Operator_admin -> Route_access.Permission Masc_domain.CanAdmin
      | Ctx.Private_read | Ctx.Private_mutate | Ctx.Sandbox_or_stop -> Route_access.Read_auth
    in
    let is_unsafe =
      match method_of request with
      | Q.Safe -> false
      | Q.Unsafe -> true
    in
    authorize_on_zone
      ~zone
      ~now_ms:(now_ms ())
      route_access
      request
      reqd
      (fun allowed authz_state ->
         match allowed with
         | Auth_gate.Authenticated caller ->
           if not (Ctx.check_keeper_access ~state:authz_state ~caller ~scope ~keeper)
           then respond_forbidden reqd "caller is not authorized for this Keeper"
           else if is_unsafe && not (pat_allows_keeper_mutation caller)
           then
             Ctx.respond
               reqd
               (Ctx.gate_error_answer Auth_gate.Pat_scope_lacks_own_keeper)
           else (
             let actor = Ctx.actor_of_principal caller.Auth_gate.principal in
             run_authorized_state
               ~require_ready:false
               ~quota:(Server_auth.read_request_quota request.Httpun.Request.meth)
               ~check_read_precondition:true
               ~allowed
               ~authz_state
               (fun state (_ : Auth_gate.authenticated option) req reqd -> handler state actor req reqd)
               request
               reqd)
         | Auth_gate.Anonymous | Auth_gate.Judged_by_route ->
           Ctx.respond reqd (Ctx.gate_error_answer Auth_gate.Credential_required))
;;

let with_keeper_body_mutation_auth ~legacy_tool_name handler request reqd =
  match Runtime_account_access.current_multi_account_zone () with
  | None -> Server_auth.with_tool_actor_auth ~tool_name:legacy_tool_name handler request reqd
  | Some (zone, now_ms) ->
    authorize_on_zone
      ~zone
      ~now_ms:(now_ms ())
      Route_access.Read_auth
      request
      reqd
      (fun allowed authz_state ->
         match allowed with
         | Auth_gate.Authenticated caller ->
           if not (pat_allows_keeper_mutation caller)
           then
             Ctx.respond
               reqd
               (Ctx.gate_error_answer Auth_gate.Pat_scope_lacks_own_keeper)
           else (
             let actor = Ctx.actor_of_principal caller.Auth_gate.principal in
             run_authorized_state
               ~require_ready:false
               ~quota:Server_auth.Metered_operation
               ~check_read_precondition:false
               ~allowed
               ~authz_state
               (fun state (_ : Auth_gate.authenticated option) req reqd -> handler state actor req reqd)
               request
               reqd)
         | Auth_gate.Anonymous | Auth_gate.Judged_by_route ->
           Ctx.respond reqd (Ctx.gate_error_answer Auth_gate.Credential_required))
;;
