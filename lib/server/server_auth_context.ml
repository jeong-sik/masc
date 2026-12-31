(* See server_auth_context.mli. *)

type caller_context =
  { caller : Auth_gate.authenticated
  ; state : Authz_state.t
  }

let current_key : caller_context Eio.Fiber.key = Eio.Fiber.create_key ()

let current () = Eio.Fiber.get current_key

let caller_cache_scope_key ~(caller : Auth_gate.authenticated) ?authz_head () =
  let principal =
    match caller.Auth_gate.principal with
    | Authz_types.Principal.Human uid -> "human:" ^ Authz_types.User_id.to_string uid
    | Authz_types.Principal.Service sid -> "service:" ^ Authz_types.Service_id.to_string sid
  in
  let binding =
    match caller.Auth_gate.binding with
    | Auth_gate.Session sid -> "session:" ^ Authz_types.Session_id.to_string sid
    | Auth_gate.Pat pid -> "pat:" ^ Authz_types.Pat_id.to_string pid
    | Auth_gate.Service_credential scid ->
      "service_cred:" ^ Authz_types.Service_credential_id.to_string scid
    | Auth_gate.Player_credential pcid ->
      "player_cred:" ^ Authz_types.Player_credential_id.to_string pcid
  in
  let role =
    match caller.Auth_gate.role with
    | Masc_domain.Admin -> "admin"
    | Masc_domain.Worker -> "worker"
    | Masc_domain.Player -> "player"
  in
  let pat_binding =
    match caller.Auth_gate.pat_binding with
    | Authz_types.Pat_binding.Not_pat -> "not_pat"
    | Authz_types.Pat_binding.Pat pat_scope ->
      let scope_str =
        match Authz_scope_body.to_body pat_scope.Authz_types.Pat_scope.scope with
        | Ok body -> Authz_body.to_string body
        | Error err -> "scope_err:" ^ Authz_body.error_to_string err
      in
      let exp_str =
        match pat_scope.Authz_types.Pat_scope.expires_at with
        | None -> "none"
        | Some ts -> Int64.to_string (Int64.bits_of_float ts)
      in
      "pat:" ^ scope_str ^ "@" ^ exp_str
  in
  let narrowing =
    match caller.Auth_gate.narrowing with
    | Auth.Unnarrowed -> "unnarrowed"
    | Auth.Narrowed_by { permission_set_id; name = _; permissions } ->
      let perms =
        Authz_permission_set_event.Permissions.to_list permissions
        |> List.map Masc_domain.permission_to_string
        |> String.concat ","
      in
      "narrowed:" ^ Authz_types.Permission_set_id.to_string permission_set_id ^ ":" ^ perms
  in
  let head_part =
    match authz_head with
    | None -> "head:none"
    | Some head ->
      Printf.sprintf "head:%d:%s"
        (Authz_record.next_seq head)
        (Authz_record.Hash.to_hex (Authz_record.head_hash head))
  in
  String.concat "\000" [ principal; binding; role; pat_binding; narrowing; head_part ]
;;

let with_caller ~caller ~state ?authz_head f =
  let ctx = { caller; state } in
  let scope_key = caller_cache_scope_key ~caller ?authz_head () in
  let bind inner =
    Eio.Fiber.with_binding current_key ctx (fun () ->
      Http_server_eio.Response.with_caller_cache_scope scope_key inner)
  in
  Http_reqd.with_callback_context bind (fun () -> bind f)
;;

let keeper_caller () =
  match current () with
  | Some { caller; state = (_ : Authz_state.t) } -> Keeper_access.Caller caller
  | None -> Keeper_access.Unresolved_turn
;;

let is_admin_session = Keeper_access.is_admin_session

let is_local_operator_session ~state (caller : Auth_gate.authenticated) =
  is_admin_session caller
  &&
  match
    ( caller.Auth_gate.principal
    , Authz_principal_state.find_identity
        state.Authz_state.principals
        Authz_external_identity.local_operator )
  with
  | Authz_types.Principal.Human caller_id, Some local_id ->
    Authz_types.User_id.equal caller_id local_id
    && Authz_state.acts state caller_id
  | (Authz_types.Principal.Human _ | Authz_types.Principal.Service _), (Some _ | None) ->
    false
;;

let actor_of_principal = Auth_gate.actor_of_principal

let attachment_readers ~state caller =
  if Auth_gate.is_human_member caller
  then Masc_board_handlers.Board_access.names (Keeper_access.board_reader ~state caller)
  else []
;;

let may_read_attachment
      ~state
      ~(caller : Auth_gate.authenticated)
      store
      (meta : Attachment_store.meta)
  =
  if not (Auth_gate.is_human_member caller)
  then Ok false
  else (
    match meta.retention with
    | Attachment_store.Durable -> Ok true
    | Attachment_store.Ephemeral _ ->
      let readers = attachment_readers ~state caller in
      Systhread_host.run ~label:__FUNCTION__ (fun () ->
        Attachment_store.readable_by store ~readers meta))
;;

type keeper_access_scope = Keeper_access_scope.t =
  | Private_read
  | Private_mutate
  | Sandbox_or_stop
  | Operator_admin

(* An HTTP route judges the caller its gate authenticated. *)
let check_keeper_access ~state ~caller ~scope ~keeper =
  Keeper_access.check ~state ~caller:(Keeper_access.Caller caller) ~scope ~keeper
;;

let can_read_keeper_private ~state caller ~keeper =
  check_keeper_access ~state ~caller ~scope:Private_read ~keeper
;;

let can_read_keeper_sandbox ~state caller ~keeper =
  check_keeper_access ~state ~caller ~scope:Sandbox_or_stop ~keeper
;;

let authorization_header_name = "authorization"
let internal_token_header_name = "x-masc-internal-token"

let strip_single_user_auth_headers (request : Httpun.Request.t) =
  let should_strip_header name =
    let lower = String.lowercase_ascii name in
    String.equal lower authorization_header_name
    || String.equal lower internal_token_header_name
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
  (* The path and each query segment that stays are carried over as received.
     Rebuilding the path through [Uri] decodes the percent-escapes of unreserved
     characters, so a handler would read a different route than the one the
     router matched and judged. A GraphQL document arrives in the query, and
     decoding it here to encode it again costs more than the rest of this. *)
  let request_target = request.Httpun.Request.target in
  let target =
    match String.index_opt request_target '?' with
    | None -> request_target
    | Some mark ->
      let path = String.sub request_target 0 mark in
      (match
         Server_utils.query_segments request_target
         |> List.filter_map (fun (key, segment) ->
           if should_strip_query key then None else Some segment)
       with
       | [] -> path
       | _ :: _ as kept -> path ^ "?" ^ String.concat "&" kept)
  in
  Httpun.Request.create
    ~version:request.Httpun.Request.version
    ~headers
    request.Httpun.Request.meth
    target
;;

let request_carries_any_query_token (request : Httpun.Request.t) =
  Server_utils.query_segments request.Httpun.Request.target
  |> List.exists (fun (key, (_ : string)) ->
    let lower = String.lowercase_ascii key in
    String.equal lower "token" || String.equal lower "access_token")
;;

let session_cookie_values (request : Httpun.Request.t) =
  Httpun.Headers.get_multi request.headers "cookie"
  |> List.concat_map (fun raw ->
    Cohttp.Header.init_with "cookie" raw |> Cohttp.Cookie.Cookie_hdr.extract)
  |> List.filter_map (fun (name, value) ->
    match String.equal name Authz_browser_request.session_cookie, String.trim value with
    | false, (_ : string) | true, "" -> None
    | true, value -> Some value)
;;

let presented ~query_credential (request : Httpun.Request.t) =
  { Authz_credential_presentation.authorization =
      Httpun.Headers.get_multi request.headers authorization_header_name
  ; internal_token = Httpun.Headers.get_multi request.headers internal_token_header_name
  ; session_cookies = session_cookie_values request
  ; query_credential
  }
;;

(* Select fixed labels before logging to any sink. Paths may contain resource
   ids, and authentication errors may carry provider or storage diagnostics. *)
let log_refusal ~protocol ~path ~status =
  let protocol = match protocol with
    | "h1" -> "h1" | "h2" -> "h2" | "mcp" -> "mcp" | _ -> "other" in
  let route =
    if String.equal protocol "mcp" then "mcp_tool"
    else match path with
      | "/auth/github/callback" -> "github_callback"
      | "/auth/oidc/callback" -> "oidc_callback"
      | "/auth/session" -> "login_session"
      | "/auth/logout" -> "logout"
      | "/api/v1/keeper/chat" -> "keeper_chat"
      | "/api/v1/auth/whoami" -> "whoami"
      | "/mcp" -> "mcp"
      | path when String.starts_with ~prefix:"/api/v1/auth/" path -> "account_api"
      | path when String.starts_with ~prefix:"/auth/" path -> "login"
      | _ -> "other_http" in
  let reason = match status with
    | 401 -> "authentication"
    | 403 -> "authorization"
    | 503 -> "unavailable"
    | _ -> "request_rejected" in
  Log.Auth.emit Log.Warn
    ~details:(`Assoc
      [ "protocol", `String protocol; "route", `String route; "status", `Int status
      ; "reason", `String reason ])
    ~category:Log.Routine
    (Printf.sprintf "HTTP auth rejected: %s %s -> %d" protocol route status)
;;

(* A 401 carries a challenge (RFC 9110 section 15.5.2), and so does the page a
   browser gets. [Bearer] starts no password prompt there: Chromium answers
   Basic, Digest, NTLM and Negotiate itself and shows the page when a 401
   names none of them (its net/http/http_auth_controller.cc, read 2026-12-26). *)
let challenge = function
  | Login_routes.Unauthorized_401 -> [ "www-authenticate", "Bearer" ]
  | Login_routes.Ok_200
  | Login_routes.No_content_204
  | Login_routes.See_other_303
  | Login_routes.Bad_request_400
  | Login_routes.Forbidden_403
  | Login_routes.Not_found_404
  | Login_routes.Conflict_409
  | Login_routes.Too_many_requests_429
  | Login_routes.Internal_error_500
  | Login_routes.Bad_gateway_502
  | Login_routes.Service_unavailable_503
  | Login_routes.Gateway_timeout_504 -> []
;;

let respond reqd { Login_routes.status; headers; body; refusal } =
  let code = Login_routes.status_code status in
  Option.iter
    (fun _ ->
      let request = Http_reqd.request reqd in
      log_refusal
        ~protocol:(Transport_metrics.http_protocol_to_string (Http_reqd.protocol reqd))
        ~path:(Http_server_eio.Request.path request)
        ~status:code)
    refusal;
  let headers =
    headers @ challenge status @ [ "content-length", string_of_int (String.length body) ]
  in
  Http_reqd.respond_with_string
    reqd
    (Httpun.Response.create
       ~headers:(Httpun.Headers.of_list headers)
       (Httpun.Status.of_code code))
    body
;;

let refused status text = Login_routes.json status [ "error", `String text ]

let active_binding_state ~permission binding =
  match Runtime_account_access.current_multi_account_zone () with
  | None -> None
  | Some (zone, now_ms) ->
    (match Authz_zone.read zone with
     | Error (_ : Authz_zone.uncertain) -> None
     | Ok trusted ->
       let state = (trusted :> Authz_zone.snapshot).Authz_zone.state in
       let now_ms = now_ms () in
       let human_active ~as_pat user_id =
         match Authz_principal_state.find state.Authz_state.principals user_id with
         | None -> false
         | Some { Authz_principal_state.status = Authz_principal_state.Disabled; _ } -> false
         | Some { Authz_principal_state.status = Authz_principal_state.Active; _ } ->
           let role =
             if (not as_pat) && Authz_principal_state.is_admin state.Authz_state.principals user_id
             then Masc_domain.Admin
             else if Authz_principal_state.is_player state.Authz_state.principals user_id
             then Masc_domain.Player
             else Masc_domain.Worker
           in
           let narrowing =
             Auth.narrowing_of_principal state (Authz_types.Principal.Human user_id)
           in
           let permitted =
             match Auth.check_permission ~role ~narrowing ~permission with
             | Auth.Permission_allowed -> true
             | Auth.Permission_outside_role | Auth.Permission_outside_set _ -> false
           in
           permitted && Authz_state.acts state user_id
       in
       let active = match binding with
       | Auth_gate.Player_credential cid ->
         (match
            Authz_player_credential_state.find_active
              state.Authz_state.player_credentials
              cid
              ~now_ms
          with
          | Ok (_ : Authz_player_credential_state.credential) ->
            Masc_domain.has_permission Masc_domain.Player permission
            && not (Authz_state.is_held state (Authz_records.Subject.Player_credential cid))
          | Error
              ( Authz_player_credential_state.Unknown
              | Authz_player_credential_state.Ended
              | Authz_player_credential_state.Expired ) -> false)
       | Auth_gate.Session sid ->
         (match Authz_session_state.find_active state.Authz_state.sessions sid ~now_ms with
          | Ok session ->
            not (Authz_state.is_held state (Authz_records.Subject.Session sid))
            && human_active ~as_pat:false session.Authz_session_state.user_id
          | Error
              ( Authz_session_state.Unknown
              | Authz_session_state.Ended
              | Authz_session_state.Expired ) -> false)
       | Auth_gate.Pat pid ->
         (match Authz_pat_state.find_active state.Authz_state.pats pid ~now_ms with
          | Ok pat ->
            not (Authz_state.is_held state (Authz_records.Subject.Pat pid))
            && Authz_types.Effect_scope.mem
                 Authz_types.Effect.Use_tool
                 pat.Authz_pat_state.scope.Authz_types.Authorization_scope.allowed_effects
            && human_active ~as_pat:true pat.Authz_pat_state.user_id
          | Error
              ( Authz_pat_state.Unknown
              | Authz_pat_state.Ended
              | Authz_pat_state.Expired ) -> false)
       | Auth_gate.Service_credential scid ->
         (match
            Authz_service_credential_state.find_active
              state.Authz_state.service_credentials
              scid
          with
          | Ok (_ : Authz_service_credential_state.credential) ->
            Masc_domain.has_permission Masc_domain.Worker permission
            && not (Authz_state.is_held state (Authz_records.Subject.Service_credential scid))
          | Error
              ( Authz_service_credential_state.Unknown
              | Authz_service_credential_state.Ended ) -> false)
       in
       if active then Some state else None)
;;

let multi_account_binding_active ~permission binding =
  Option.is_some (active_binding_state ~permission binding)
;;

let multi_account_binding_expires_at ~(state : Authz_state.t) = function
  | Auth_gate.Player_credential cid ->
    (match Authz_player_credential_state.find state.Authz_state.player_credentials cid with
     | Some cred -> Some (float_of_int cred.Authz_player_credential_state.expires_at_ms /. 1000.0)
     | None -> None)
  | Auth_gate.Session sid ->
    (match Authz_session_state.find state.Authz_state.sessions sid with
     | Some session ->
       Some
         (float_of_int (session.Authz_session_state.issued_at_ms + Authz_session_state.lifetime_ms)
          /. 1000.0)
     | None -> None)
  | Auth_gate.Pat pid ->
    (match Authz_pat_state.find state.Authz_state.pats pid with
     | Some pat ->
       Option.map (fun ms -> float_of_int ms /. 1000.0) pat.Authz_pat_state.expires_at_ms
     | None -> None)
  | Auth_gate.Service_credential (_ : Authz_types.Service_credential_id.t) -> None
;;
