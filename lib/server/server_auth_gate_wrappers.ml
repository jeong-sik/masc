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

let gate_request ?(forbid_query_token = false) ~request_authority (request : Httpun.Request.t) =
  let query_credential =
    Server_auth.request_carries_query_credential request
    || (forbid_query_token && Ctx.request_carries_any_query_token request)
  in
  { Auth_gate.credentials = Ctx.presented ~query_credential request
  ; method_ = method_of request
  ; origin = origin_of ~request_authority request
  ; csrf = Http.Request.header request Q.csrf_header
  }
;;

(* The body is the typed [server_booting] refusal, so a client branches on
   [code]. [step] is the boot step the readiness probe reports too: one of the
   fixed words of [Startup_progress.step_to_string]. *)
let respond_engine_starting reqd =
  let step = Startup_progress.step_to_string (Startup_progress.current_step ()) in
  let body =
    Yojson.Safe.to_string
      (Server_refusal.json
         ~code:Server_refusal.Code.(Workspace Server_booting)
         ~fields:[ "step", `String step ]
         "the server is still starting")
  in
  let headers =
    Httpun.Headers.of_list
      ([ "content-type", "application/json; charset=utf-8"
       ; "cache-control", "no-store"
       ; "content-length", string_of_int (String.length body)
       ]
       @ Server_auth.not_initialized_headers)
  in
  Http_reqd.respond_with_string reqd (Httpun.Response.create ~headers `Service_unavailable) body
;;

let respond_forbidden reqd message =
  Ctx.respond reqd (Ctx.refused Login_routes.Forbidden_403 message)
;;

type keeper_access_refusal =
  | Engine_starting
  | Request_authority_missing
  | Refused of Login_routes.answer

let respond_keeper_access_refusal reqd = function
  | Engine_starting -> respond_engine_starting reqd
  | Request_authority_missing -> Http.Response.internal_error "the request has no admitted authority" reqd
  | Refused answer -> Ctx.respond reqd answer
;;

let respond_request_authority_missing reqd =
  respond_keeper_access_refusal reqd Request_authority_missing
;;

let decide_on_zone
      ?(forbid_query_token = false)
      ~zone
      ~now_ms
      route_access
      request
  =
  match Server_request_authority.current () with
  | None -> Error Request_authority_missing
  | Some request_authority ->
    (match Authz_zone.read zone with
     | Error uncertain -> Error (Refused (Login_routes.zone_uncertain uncertain))
     | Ok trusted ->
       let gate_req = gate_request ~forbid_query_token ~request_authority request in
       (match Auth_gate.decide trusted ~now_ms route_access gate_req with
        | Error reason -> Error (Refused (Auth_gate.answer reason))
        | Ok allowed ->
          let snap = (trusted :> Authz_zone.snapshot) in
          Ok (allowed, snap.Authz_zone.state, snap.Authz_zone.head, gate_req)))
;;

(* The judged request is bound to the fiber for the handler, which receives
   the request without its credentials, and handed to [f] for a caller that
   builds a stream's reader itself (RFC keeper-events-reach-their-readers D2). *)
let authorize_on_zone_with_head ?forbid_query_token ~zone ~now_ms route_access request reqd f =
  match decide_on_zone ?forbid_query_token ~zone ~now_ms route_access request with
  | Error reason -> respond_keeper_access_refusal reqd reason
  | Ok (allowed, state, authz_head, gate_req) ->
    let admission = Server_keeper_event_readers.admission route_access gate_req in
    Server_keeper_event_readers.with_admission admission (fun () ->
      f allowed state authz_head admission)
;;

let authorize_on_zone_admitted ?forbid_query_token ~zone ~now_ms route_access request reqd f =
  authorize_on_zone_with_head ?forbid_query_token ~zone ~now_ms route_access request reqd
    (fun allowed state (_ : Authz_record.head) admission -> f allowed state admission)
;;

let authorize_on_zone ?forbid_query_token ~zone ~now_ms route_access request reqd f =
  authorize_on_zone_admitted ?forbid_query_token ~zone ~now_ms route_access request reqd
    (fun allowed state (_ : Server_keeper_event_readers.admission) -> f allowed state)
;;

let with_human_member reqd ~on_member =
  match Ctx.current () with
  | None -> respond_forbidden reqd "member access requires an active workspace member"
  | Some { Ctx.caller; state } ->
    if Auth_gate.is_human_member caller
    then on_member caller state
    else respond_forbidden reqd "member access requires an active workspace member"
;;

let caller_mutates_keeper keeper =
  match Ctx.current () with
  | Some { Ctx.caller; state } ->
    Result.is_ok
      (Keeper_access.judge
         ~state
         ~caller:(Keeper_access.Caller caller)
         ~scope:Keeper_access_scope.Private_mutate
         ~keeper)
  | None -> false
;;

let with_keeper_access reqd ~scope ~keeper f =
  let judged =
    match Ctx.current () with
    | None -> Error Keeper_access.Denied_access
    | Some { Ctx.caller; state } ->
      Keeper_access.judge ~state ~caller:(Keeper_access.Caller caller) ~scope ~keeper
  in
  match judged with
  | Ok () ->
    (match Server_keeper_event_readers.current () with
     | None -> f ()
     | Some admission ->
       (* A stream [f] opens ends when the caller loses this Keeper. *)
       Server_keeper_event_readers.with_admission
         (Server_keeper_event_readers.on_keeper admission ~scope ~keeper)
         f)
  | Error denial -> respond_forbidden reqd (Keeper_access.denial_to_string denial)
;;

let run_authorized_state
      ~require_ready
      ~quota
      ~check_read_precondition
      ~allowed
      ~authz_state
      ~authz_head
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
    let run_checked caller_opt =
      match Server_auth.check_agent_rate_limit ~quota request reqd with
      | Error () -> ()
      | Ok () ->
        let clean_request = Ctx.strip_single_user_auth_headers request in
        let invoke s req r = handler s caller_opt req r in
        if check_read_precondition
        then Server_auth.with_read_workspace_precondition state invoke clean_request reqd
        else invoke state clean_request reqd
    in
    (match allowed with
     | Auth_gate.Authenticated caller ->
       Ctx.with_caller ~caller ~state:authz_state ~authz_head (fun () -> run_checked (Some caller))
     | Auth_gate.Anonymous | Auth_gate.Judged_by_route -> run_checked None)
;;

let run_private_authorized_state ~quota ~allowed ~authz_state ~authz_head handler request reqd =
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
    (match allowed with
     | Auth_gate.Authenticated caller ->
       Ctx.with_caller ~caller ~state:authz_state ~authz_head (fun () ->
         match Server_auth.check_agent_rate_limit ~quota request reqd with
         | Error () -> ()
         | Ok () ->
           let clean_request = Ctx.strip_single_user_auth_headers request in
           handler state (Ctx.actor_of_principal caller.Auth_gate.principal) clean_request reqd)
     | Auth_gate.Anonymous | Auth_gate.Judged_by_route ->
       refuse `Unauthorized "private operator authorization refused")
;;

let with_multi ~route_access ~require_ready ~quota ~check_read_precondition handler request reqd =
  match Runtime_account_access.current_multi_account_zone () with
  | None -> respond_engine_starting reqd
  | Some (zone, now_ms) ->
    authorize_on_zone_with_head ~zone ~now_ms:(now_ms ()) route_access request reqd
      (fun allowed authz_state authz_head (_ : Server_keeper_event_readers.admission) ->
         run_authorized_state
           ~require_ready
           ~quota
           ~check_read_precondition
           ~allowed
           ~authz_state
           ~authz_head
           (fun state (_ : Auth_gate.authenticated option) req reqd -> handler state req reqd)
           request
           reqd)
;;

let with_multi_principal ~route_access ~quota ~check_read_precondition handler request reqd =
  match Runtime_account_access.current_multi_account_zone () with
  | None -> respond_engine_starting reqd
  | Some (zone, now_ms) ->
    authorize_on_zone_with_head ~zone ~now_ms:(now_ms ()) route_access request reqd
      (fun allowed authz_state authz_head (_ : Server_keeper_event_readers.admission) ->
         match allowed with
         | Auth_gate.Authenticated caller ->
           let principal = caller.Auth_gate.principal in
           let pat_binding = caller.Auth_gate.pat_binding in
           run_authorized_state
             ~require_ready:false
             ~quota
             ~check_read_precondition
             ~allowed
             ~authz_state
             ~authz_head
             (fun state (_ : Auth_gate.authenticated option) req reqd ->
                handler state principal pat_binding req reqd)
             request
             reqd
         | Auth_gate.Anonymous | Auth_gate.Judged_by_route ->
           Ctx.respond reqd (Auth_gate.answer Auth_gate.Credential_required))
;;

let with_multi_actor ~route_access ~quota ~check_read_precondition handler =
  with_multi_principal ~route_access ~quota ~check_read_precondition
    (fun state principal (_ : Authz_types.Pat_binding.t) ->
       handler state (Ctx.actor_of_principal principal))
;;

let with_ready_read_signed_in handler request reqd =
  with_multi
    ~route_access:(Route_access.Ready_read Route_access.Signed_in)
    ~require_ready:true
    ~quota:(Server_auth.read_request_quota request.Httpun.Request.meth)
    ~check_read_precondition:true
    handler
    request
    reqd
;;

let with_ready_read_anyone handler request reqd =
  with_multi
    ~route_access:(Route_access.Ready_read Route_access.Anyone)
    ~require_ready:true
    ~quota:(Server_auth.read_request_quota request.Httpun.Request.meth)
    ~check_read_precondition:true
    handler
    request
    reqd
;;

let with_read_auth handler request reqd =
  with_multi
    ~route_access:Route_access.Read_auth
    ~require_ready:false
    ~quota:(Server_auth.read_request_quota request.Httpun.Request.meth)
    ~check_read_precondition:true
    handler
    request
    reqd
;;

let with_permission_auth ~permission handler request reqd =
  with_multi
    ~route_access:(Route_access.Permission permission)
    ~require_ready:false
    ~quota:(Server_auth.read_request_quota request.Httpun.Request.meth)
    ~check_read_precondition:true
    handler
    request
    reqd
;;

let with_token_permission_auth ~permission handler request reqd =
  with_multi_actor
    ~route_access:(Route_access.Token_permission permission)
    ~quota:(Server_auth.read_request_quota request.Httpun.Request.meth)
    ~check_read_precondition:true
    handler
    request
    reqd
;;

let with_private_token_permission_auth ~permission handler request reqd =
  match Runtime_account_access.current_multi_account_zone () with
  | None -> respond_engine_starting reqd
  | Some (zone, now_ms) ->
    authorize_on_zone_with_head
      ~zone
      ~now_ms:(now_ms ())
      (Route_access.Private_token_permission permission)
      request
      reqd
      (fun allowed authz_state authz_head (_ : Server_keeper_event_readers.admission) ->
         run_private_authorized_state
           ~quota:Server_auth.Metered_operation
           ~allowed
           ~authz_state
           ~authz_head
           handler
           request
           reqd)
;;

let with_tool_auth ~tool_name handler request reqd =
  with_multi
    ~route_access:(Route_access.Tool { tool_name })
    ~require_ready:false
    ~quota:Server_auth.Metered_operation
    ~check_read_precondition:false
    handler
    request
    reqd
;;

let with_tool_actor_auth ~tool_name handler request reqd =
  with_multi_actor
    ~route_access:(Route_access.Tool_actor { tool_name })
    ~quota:Server_auth.Metered_operation
    ~check_read_precondition:false
    handler
    request
    reqd
;;

let with_tool_principal_auth ~tool_name handler request reqd =
  with_multi_principal
    ~route_access:(Route_access.Tool_actor { tool_name })
    ~quota:Server_auth.Metered_operation
    ~check_read_precondition:false
    handler
    request
    reqd
;;

let admit_keeper_subpath ~scope ~keeper request =
  match Runtime_account_access.current_multi_account_zone () with
  | None -> Error Engine_starting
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
    (match decide_on_zone ~zone ~now_ms:(now_ms ()) route_access request with
     | Error reason -> Error reason
     | Ok (Auth_gate.Authenticated caller, authz_state, authz_head, gate_req) ->
       (match
          Keeper_access.checked
            ~state:authz_state
            ~caller:(Keeper_access.Caller caller)
            ~scope
            ~keeper
        with
        | Error denial ->
          Error
            (Refused
               (Ctx.refused Login_routes.Forbidden_403 (Keeper_access.denial_to_string denial)))
        | Ok () ->
          if is_unsafe && not (Keeper_access.pat_allows_keeper_mutation caller)
          then Error (Refused (Auth_gate.answer Auth_gate.Pat_scope_lacks_own_keeper))
          else (
            let admission = Server_keeper_event_readers.admission route_access gate_req in
            Ok
              ( caller
              , authz_state
              , authz_head
              , Server_keeper_event_readers.on_keeper admission ~scope ~keeper )))
     | Ok ((Auth_gate.Anonymous | Auth_gate.Judged_by_route), _, _, (_ : Auth_gate.request)) ->
       Error (Refused (Auth_gate.answer Auth_gate.Credential_required)))
;;

let decide_keeper_subpath ~scope ~keeper request =
  admit_keeper_subpath ~scope ~keeper request
  |> Result.map
       (fun (caller, state, (_ : Authz_record.head), (_ : Server_keeper_event_readers.admission)) ->
          caller, state)
;;

let authorize_keeper_subpath ~scope ~keeper request reqd on_allowed =
  match admit_keeper_subpath ~scope ~keeper request with
  | Error reason -> respond_keeper_access_refusal reqd reason
  | Ok (caller, state, (_ : Authz_record.head), admission) ->
    Server_keeper_event_readers.with_admission admission (fun () -> on_allowed caller state)
;;

let with_keeper_subpath_auth ~scope ~keeper handler request reqd =
  match admit_keeper_subpath ~scope ~keeper request with
  | Error reason -> respond_keeper_access_refusal reqd reason
  | Ok (caller, authz_state, authz_head, admission) ->
    Server_keeper_event_readers.with_admission admission (fun () ->
      let actor = Ctx.actor_of_principal caller.Auth_gate.principal in
      run_authorized_state
        ~require_ready:false
        ~quota:(Server_auth.read_request_quota request.Httpun.Request.meth)
        ~check_read_precondition:true
        ~allowed:(Auth_gate.Authenticated caller)
        ~authz_state
        ~authz_head
        (fun state (_ : Auth_gate.authenticated option) req reqd -> handler state actor req reqd)
        request
        reqd)
;;

let with_keeper_body_mutation_auth handler request reqd =
  match Runtime_account_access.current_multi_account_zone () with
  | None -> respond_engine_starting reqd
  | Some (zone, now_ms) ->
    authorize_on_zone_with_head
      ~zone
      ~now_ms:(now_ms ())
      Route_access.Read_auth
      request
      reqd
      (fun allowed authz_state authz_head (_ : Server_keeper_event_readers.admission) ->
         match allowed with
         | Auth_gate.Authenticated caller ->
           if not (Keeper_access.pat_allows_keeper_mutation caller)
           then
             Ctx.respond
               reqd
               (Auth_gate.answer Auth_gate.Pat_scope_lacks_own_keeper)
           else (
             let actor = Ctx.actor_of_principal caller.Auth_gate.principal in
             run_authorized_state
               ~require_ready:false
               ~quota:Server_auth.Metered_operation
               ~check_read_precondition:false
               ~allowed
               ~authz_state
               ~authz_head
               (fun state (_ : Auth_gate.authenticated option) req reqd -> handler state actor req reqd)
               request
               reqd)
         | Auth_gate.Anonymous | Auth_gate.Judged_by_route ->
           Ctx.respond reqd (Auth_gate.answer Auth_gate.Credential_required))
;;
