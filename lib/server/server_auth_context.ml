(* See server_auth_context.mli. *)

type caller_context =
  { caller : Auth_gate.authenticated
  ; state : Authz_state.t
  }

let current_key : caller_context Eio.Fiber.key = Eio.Fiber.create_key ()

let current () = Eio.Fiber.get current_key

let with_caller ~caller ~state f =
  let ctx = { caller; state } in
  Http_reqd.with_callback_context
    (fun inner -> Eio.Fiber.with_binding current_key ctx inner)
    (fun () -> Eio.Fiber.with_binding current_key ctx f)
;;

let is_admin_session (caller : Auth_gate.authenticated) =
  match caller.Auth_gate.role, caller.Auth_gate.pat_binding with
  | Masc_domain.Admin, Authz_types.Pat_binding.Not_pat -> true
  | Masc_domain.Admin, Authz_types.Pat_binding.Pat (_ : Authz_types.Pat_scope.t)
  | (Masc_domain.Worker | Masc_domain.Player),
    (Authz_types.Pat_binding.Not_pat | Authz_types.Pat_binding.Pat (_ : Authz_types.Pat_scope.t)) ->
    false
;;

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
    &&
    (match
       Authz_state.revocation
         state
         (Authz_records.Subject.Principal (Authz_types.Principal.Human caller_id))
     with
     | Authz_records.Revocation_state.Not_pending -> true
     | Authz_records.Revocation_state.Pending -> false)
  | (Authz_types.Principal.Human _ | Authz_types.Principal.Service _), (Some _ | None) ->
    false
;;

let effective_tool_role (caller : Auth_gate.authenticated) =
  match caller.Auth_gate.role, caller.Auth_gate.pat_binding with
  | Masc_domain.Admin, Authz_types.Pat_binding.Not_pat -> Masc_domain.Admin
  | Masc_domain.Admin, Authz_types.Pat_binding.Pat (_ : Authz_types.Pat_scope.t) ->
    Masc_domain.Worker
  | Masc_domain.Worker, (Authz_types.Pat_binding.Not_pat | Authz_types.Pat_binding.Pat _) ->
    Masc_domain.Worker
  | Masc_domain.Player, (Authz_types.Pat_binding.Not_pat | Authz_types.Pat_binding.Pat _) ->
    Masc_domain.Player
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

let visible_keeper_names ~state (caller : Auth_gate.authenticated) =
  let owned = owned_keeper_names ~state caller in
  if is_admin_session caller
  then List.sort_uniq String.compare (owned @ operator_keeper_names ~state)
  else owned
;;

let board_reader_of ~state (caller : Auth_gate.authenticated) =
  Masc_board_handlers.Board_access.Workspace_member
    { actor_id = actor_of_principal caller.Auth_gate.principal
    ; owned_keeper_ids = visible_keeper_names ~state caller
    }
;;

let caller_owns_person_keeper (caller : Auth_gate.authenticated) owner =
  match caller.Auth_gate.principal with
  | Authz_types.Principal.Human user_id -> Authz_types.User_id.equal user_id owner
  | Authz_types.Principal.Service (_ : Authz_types.Service_id.t) -> false
;;

type keeper_access_scope =
  | Private_read
  | Private_mutate
  | Sandbox_or_stop
  | Operator_admin

(* RFC keeper-events-reach-their-readers D6: the shared pool is every
   credential that holds [CanReadState]; a PAT also needs [Read_state] in its
   scope. Operator Keepers are in the pool when the published runtime.toml
   says [keeper_readers] operator_keepers = "everyone". With no published
   configuration they are not. *)
let holds_read_state caller =
  match Auth_gate.holds caller Masc_domain.CanReadState with
  | Ok (_ : Auth_gate.allowed) -> true
  | Error (_ : Auth_gate.reason) -> false
;;

let in_operator_keeper_pool caller =
  match Runtime.operator_keeper_readers () with
  | Some Runtime_keeper_readers.Everyone -> holds_read_state caller
  | Some Runtime_keeper_readers.Admins | None -> false
;;

let not_revoked (state : Authz_state.t) subject =
  match Authz_state.revocation state subject with
  | Authz_records.Revocation_state.Not_pending -> true
  | Authz_records.Revocation_state.Pending -> false
;;

(* A Person Keeper is in the same pool while its owner put it there and the
   owner acts: active, and not held by a revocation the store gave up (D6). *)
let in_person_keeper_pool ~state caller ~owner ~keeper_id =
  match Authz_keeper_state.find state.Authz_state.keepers ~owner keeper_id with
  | Some { Authz_keeper_state.readers = Authz_keeper_event.Shared_pool; _ } ->
    Authz_principal_state.is_active state.Authz_state.principals owner
    && not_revoked state (Authz_records.Subject.Principal (Authz_types.Principal.Human owner))
    && holds_read_state caller
  | Some { Authz_keeper_state.readers = Authz_keeper_event.Owner_only; _ } | None -> false
;;

(* A browser session may change a Keeper; a PAT may only when its scope holds
   [Manage_own_keeper]. *)
let pat_allows_keeper_mutation (caller : Auth_gate.authenticated) =
  match caller.Auth_gate.pat_binding with
  | Authz_types.Pat_binding.Not_pat -> true
  | Authz_types.Pat_binding.Pat { Authz_types.Pat_scope.scope; expires_at = _ } ->
    Authz_types.Effect_scope.mem
      Authz_types.Effect.Manage_own_keeper
      scope.Authz_types.Authorization_scope.allowed_effects
;;

(* RFC keeper-events-reach-their-readers D7: a PAT reads Operator Keepers like
   an Admin session when its scope names [Manage_operator_keeper] and its owner
   is an Admin. The role comes from the snapshot that authenticated this
   request ([Auth_gate.role_of]), so demoting the owner takes effect on the
   next request. A scope of [All] does not name the effect. *)
let pat_operates_operator_keepers (caller : Auth_gate.authenticated) =
  match caller.Auth_gate.role, caller.Auth_gate.pat_binding with
  | Masc_domain.Admin, Authz_types.Pat_binding.Pat { Authz_types.Pat_scope.scope; expires_at = _ } ->
    Authz_types.Effect_scope.names
      Authz_types.Effect.Manage_operator_keeper
      scope.Authz_types.Authorization_scope.allowed_effects
  | Masc_domain.Admin, Authz_types.Pat_binding.Not_pat
  | (Masc_domain.Worker | Masc_domain.Player),
    (Authz_types.Pat_binding.Not_pat | Authz_types.Pat_binding.Pat (_ : Authz_types.Pat_scope.t)) ->
    false
;;

(* On an Operator Keeper every scope but [Private_read] changes the Keeper or
   reads its sandbox, so such a PAT also needs [Manage_own_keeper] there. The
   judgment asks it, not the route: a turn over chat/stream or an AG-UI run
   does not look at the method. *)
let check_keeper_access ~state ~caller ~scope ~keeper =
  match Authz_keeper_state.engine_owner state.Authz_state.keepers keeper with
  | Some Authz_keeper_state.Operator ->
    let operates = is_admin_session caller || pat_operates_operator_keepers caller in
    (match scope with
     | Private_read -> operates || in_operator_keeper_pool caller
     | Private_mutate | Sandbox_or_stop | Operator_admin ->
       operates && pat_allows_keeper_mutation caller)
  | Some (Authz_keeper_state.Person (owner, keeper_id)) ->
    (match scope with
     | Private_read ->
       caller_owns_person_keeper caller owner
       || in_person_keeper_pool ~state caller ~owner ~keeper_id
     | Private_mutate -> caller_owns_person_keeper caller owner
     | Sandbox_or_stop -> is_admin_session caller || caller_owns_person_keeper caller owner
     | Operator_admin -> false)
  | None -> false
;;

let can_read_keeper_private ~state caller ~keeper =
  check_keeper_access ~state ~caller ~scope:Private_read ~keeper
;;

let can_read_keeper_sandbox ~state caller ~keeper =
  check_keeper_access ~state ~caller ~scope:Sandbox_or_stop ~keeper
;;

let current_private_reader () =
  match current () with
  | Some { caller; state } -> fun keeper -> can_read_keeper_private ~state caller ~keeper
  | None -> fun (_ : string) -> false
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

let request_carries_any_query_token (request : Httpun.Request.t) =
  let query = Uri.query (Uri.of_string request.Httpun.Request.target) in
  List.exists
    (fun (key, (_ : string list)) ->
      let lower = String.lowercase_ascii key in
      String.equal lower "token" || String.equal lower "access_token")
    query
;;

let respond reqd { Login_routes.status; headers; body } =
  let headers = headers @ [ "content-length", string_of_int (String.length body) ] in
  Http_reqd.respond_with_string
    reqd
    (Httpun.Response.create
       ~headers:(Httpun.Headers.of_list headers)
       (Httpun.Status.of_code (Login_routes.status_code status)))
    body
;;

let refused status text = Login_routes.json status [ "error", `String text ]

let gate_error_answer reason =
  let status =
    if Auth_gate.is_unauthenticated reason
    then Login_routes.Unauthorized_401
    else Login_routes.Forbidden_403
  in
  refused status (Auth_gate.reason_to_string reason)
;;

let multi_account_binding_active ~permission binding =
  match Runtime_account_access.current_multi_account_zone () with
  | None -> false
  | Some (zone, now_ms) ->
    (match Authz_zone.read zone with
     | Error (_ : Authz_zone.uncertain) -> false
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
           Masc_domain.has_permission role permission
           && not_revoked
                state
                (Authz_records.Subject.Principal (Authz_types.Principal.Human user_id))
       in
       match binding with
       | Auth_gate.Player_credential cid ->
         (match
            Authz_player_credential_state.find_active
              state.Authz_state.player_credentials
              cid
              ~now_ms
          with
          | Ok (_ : Authz_player_credential_state.credential) ->
            Masc_domain.has_permission Masc_domain.Player permission
            && not_revoked state (Authz_records.Subject.Player_credential cid)
          | Error
              ( Authz_player_credential_state.Unknown
              | Authz_player_credential_state.Ended
              | Authz_player_credential_state.Expired ) -> false)
       | Auth_gate.Session sid ->
         (match Authz_session_state.find_active state.Authz_state.sessions sid ~now_ms with
          | Ok session ->
            not_revoked state (Authz_records.Subject.Session sid)
            && human_active ~as_pat:false session.Authz_session_state.user_id
          | Error
              ( Authz_session_state.Unknown
              | Authz_session_state.Ended
              | Authz_session_state.Expired ) -> false)
       | Auth_gate.Pat pid ->
         (match Authz_pat_state.find_active state.Authz_state.pats pid ~now_ms with
          | Ok pat ->
            not_revoked state (Authz_records.Subject.Pat pid)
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
            && not_revoked state (Authz_records.Subject.Service_credential scid)
          | Error
              ( Authz_service_credential_state.Unknown
              | Authz_service_credential_state.Ended ) -> false))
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
