(* See the interface. *)

open Authz_types
module Presentation = Authz_credential_presentation

open Result.Syntax

type binding = Authz_credential_use.credential =
  | Session of Session_id.t
  | Pat of Pat_id.t
  | Service_credential of Service_credential_id.t
  | Player_credential of Player_credential_id.t

type authenticated =
  { principal : Principal.t
  ; binding : binding
  ; pat_binding : Pat_binding.t
  ; role : Masc_domain.agent_role
  ; narrowing : Auth.permission_narrowing
  }

type allowed =
  | Anonymous
  | Authenticated of authenticated
  | Judged_by_route

type reason =
  | Credential_required
  | Several_credentials
  | Query_credential
  | Unreadable of Presentation.unreadable
  | Legacy_credential_forbidden
  | Mcp_oauth_token_not_bound
  | Session_refused of Authz_browser_request.refusal
  | Pat_refused of Authz_pat.refusal
  | Service_credential_refused of Authz_service_credential.refusal
  | Player_credential_refused of Authz_player_credential.refusal
  | Permission_denied of Masc_domain.permission
  | Permission_set_lacks of
      { permission : Masc_domain.permission
      ; permission_set_name : string
      }
  | Pat_admin_permission of Masc_domain.permission
  | Pat_scope_lacks of
      { permission : Masc_domain.permission
      ; effect_ : Effect.t
      }
  | Unregistered_tool of string
  | Service_owns_no_provider of Service_id.t
  | Player_owns_no_provider
  | Pat_scope_lacks_own_provider
  | Service_owns_no_keeper of Service_id.t
  | Player_owns_no_keeper
  | Pat_scope_lacks_own_keeper

let is_unauthenticated = function
  | Credential_required
  | Several_credentials
  | Query_credential
  | Unreadable _
  | Legacy_credential_forbidden
  | Mcp_oauth_token_not_bound
  | Pat_refused _
  | Service_credential_refused _
  | Player_credential_refused _ -> true
  | Session_refused refusal -> Authz_browser_request.is_unauthenticated refusal
  | Permission_denied _
  | Permission_set_lacks _
  | Pat_admin_permission _
  | Pat_scope_lacks _
  | Unregistered_tool _
  | Service_owns_no_provider _
  | Player_owns_no_provider
  | Pat_scope_lacks_own_provider
  | Service_owns_no_keeper _
  | Player_owns_no_keeper
  | Pat_scope_lacks_own_keeper -> false
;;

let reason_to_string = function
  | Credential_required -> "the route needs a credential"
  | Several_credentials -> "the request presents more than one credential"
  | Query_credential -> "multi-account mode reads no credential from a query string"
  | Unreadable unreadable -> Presentation.unreadable_to_string unreadable
  | Legacy_credential_forbidden -> "multi-account mode refuses a legacy bearer"
  | Mcp_oauth_token_not_bound -> "an MCP OAuth token is not bound to a session yet"
  | Session_refused refusal -> Authz_browser_request.refusal_to_string refusal
  | Pat_refused refusal -> Authz_pat.refusal_to_string refusal
  | Service_credential_refused refusal -> Authz_service_credential.refusal_to_string refusal
  | Player_credential_refused refusal -> Authz_player_credential.refusal_to_string refusal
  | Permission_denied permission ->
    "the principal does not hold " ^ Masc_domain.permission_to_string permission
  | Permission_set_lacks { permission; permission_set_name } ->
    Printf.sprintf
      "%s (permission set %s lacks %s)"
      (Masc_domain.permission_to_string permission)
      permission_set_name
      (Masc_domain.permission_to_string permission)
  | Pat_admin_permission permission ->
    "a PAT does not get " ^ Masc_domain.permission_to_string permission
  | Pat_scope_lacks { permission; effect_ } ->
    Printf.sprintf
      "the scope of the PAT does not allow %s, which %s needs"
      (Effect.to_string effect_)
      (Masc_domain.permission_to_string permission)
  | Unregistered_tool tool_name -> "no tool is registered as " ^ tool_name
  | Service_owns_no_provider service_id ->
    Printf.sprintf
      "the service %s manages no provider account: a person links their own"
      (Service_id.to_string service_id)
  | Player_owns_no_provider -> "a Player guest cannot manage provider accounts"
  | Pat_scope_lacks_own_provider ->
    "the scope of the PAT does not allow " ^ Effect.to_string Effect.Manage_own_provider
  | Service_owns_no_keeper service_id ->
    Printf.sprintf
      "the service %s manages no Keeper: a person makes their own"
      (Service_id.to_string service_id)
  | Player_owns_no_keeper -> "a Player guest cannot manage Keepers"
  | Pat_scope_lacks_own_keeper ->
    "the scope of the PAT does not allow " ^ Effect.to_string Effect.Manage_own_keeper
;;

let answer reason =
  let text = reason_to_string reason in
  match reason with
  | Credential_required -> Login_routes.unsigned text
  | Session_refused refusal -> Login_routes.session_refused refusal
  | Several_credentials
  | Query_credential
  | Unreadable _
  | Legacy_credential_forbidden
  | Mcp_oauth_token_not_bound
  | Pat_refused _
  | Service_credential_refused _
  | Player_credential_refused _
  | Permission_denied _
  | Permission_set_lacks _
  | Pat_admin_permission _
  | Pat_scope_lacks _
  | Unregistered_tool _
  | Service_owns_no_provider _
  | Player_owns_no_provider
  | Pat_scope_lacks_own_provider
  | Service_owns_no_keeper _
  | Player_owns_no_keeper
  | Pat_scope_lacks_own_keeper ->
    Login_routes.json
      (if is_unauthenticated reason
       then Login_routes.Unauthorized_401
       else Login_routes.Forbidden_403)
      [ "error", `String text ]
;;

type request =
  { credentials : Presentation.request
  ; method_ : Authz_browser_request.method_
  ; origin : Authz_browser_request.origin
  ; csrf : string option
  }

(* What a kind of route asks of the request. *)
type need =
  | Nothing_needed
  | Holds of Masc_domain.permission
  | Judged_by_its_route
  | Own_provider
  | Own_keeper

let tool_permission tool_name =
  match Tool_catalog.registered_metadata tool_name with
  | Some { Tool_catalog.required_permission; _ } -> Ok required_permission
  | None -> Error (Unregistered_tool tool_name)
;;

let tool_need tool_name = Result.map (fun permission -> Holds permission) (tool_permission tool_name)

(* A read is [CanReadState]: every role that may read holds it. *)
let need_of : Route_access.t -> (need, reason) result = function
  | Route_access.Always_public | Route_access.Ready_read Route_access.Anyone ->
    Ok Nothing_needed
  | Route_access.Ready_read Route_access.Signed_in | Route_access.Read_auth ->
    Ok (Holds Masc_domain.CanReadState)
  | Route_access.Permission permission
  | Route_access.Token_permission permission
  | Route_access.Private_token_permission permission -> Ok (Holds permission)
  | Route_access.Tool { tool_name }
  | Route_access.Tool_actor { tool_name } -> tool_need tool_name
  | Route_access.Manage_own_provider -> Ok Own_provider
  | Route_access.Manage_own_keeper -> Ok Own_keeper
  | Route_access.Self_authenticated
      ( Route_access.Browser_session
      | Route_access.Person_mcp
      | Route_access.Multi_account_dashboard
      | Route_access.Signed_addon_webhook
      | Route_access.Signed_office_editor
      | Route_access.External_oauth_callback ) -> Ok Judged_by_its_route
  | Route_access.Self_authenticated
      (Route_access.Mcp_transport | Route_access.Websocket_upgrade | Route_access.Subpath_dispatch)
    -> Ok (Holds Masc_domain.CanReadState)
;;

let role_of state = function
  | Principal.Human user_id ->
    if Authz_principal_state.is_admin state.Authz_state.principals user_id
    then Masc_domain.Admin
    else if Authz_principal_state.is_player state.Authz_state.principals user_id
    then Masc_domain.Player
    else Masc_domain.Worker
  | Principal.Service _ -> Masc_domain.Worker
;;

let actor_of_principal = function
  | Principal.Human user_id -> Authz_types.User_id.to_string user_id
  | Principal.Service service_id -> Authz_types.Service_id.to_string service_id
;;

let tool_role (caller : authenticated) =
  match caller.role, caller.pat_binding with
  | Masc_domain.Admin, Pat_binding.Not_pat -> Masc_domain.Admin
  | Masc_domain.Admin, Pat_binding.Pat (_ : Pat_scope.t) -> Masc_domain.Worker
  | Masc_domain.Worker, (Pat_binding.Not_pat | Pat_binding.Pat (_ : Pat_scope.t)) ->
    Masc_domain.Worker
  | Masc_domain.Player, (Pat_binding.Not_pat | Pat_binding.Pat (_ : Pat_scope.t)) ->
    Masc_domain.Player
;;

(* The role and permission-set narrowing are read in the snapshot that
   authenticated the credential. *)
let authenticated (trusted : Authz_zone.trusted) principal binding pat_binding =
  let state = (trusted :> Authz_zone.snapshot).Authz_zone.state in
  { principal
  ; binding
  ; pat_binding
  ; role = role_of state principal
  ; narrowing = Auth.narrowing_of_principal state principal
  }
;;

let session trusted ~now_ms request cookie =
  let browser =
    { Authz_browser_request.method_ = request.method_
    ; session_cookie = Authz_browser_request.One_cookie (Authz_browser_session.Cookie.to_value cookie)
    ; bearer = false
    ; query_credential = false
    ; origin = request.origin
    ; csrf = request.csrf
    }
  in
  match Authz_browser_request.check trusted ~now_ms browser with
  | Error refusal -> Error (Session_refused refusal)
  | Ok (Authz_browser_request.Session { cookie = _; signed_in }) ->
    Ok
      (authenticated
         trusted
         (Principal.Human signed_in.Authz_browser_session.user_id)
         (Session signed_in.Authz_browser_session.session_id)
         Pat_binding.Not_pat)
  | Ok Authz_browser_request.No_session ->
    (* [browser] carries the cookie, so [check] reads it; this answer would
       mean it did not, and nothing then authenticates the request. *)
    Error Credential_required
;;

(* Who the presented credential is, or [None] when there is none. *)
let authenticate trusted ~now_ms request : (authenticated option, reason) result =
  match Presentation.read request.credentials with
  | Presentation.No_credential -> Ok None
  | Presentation.Session cookie -> Result.map Option.some (session trusted ~now_ms request cookie)
  | Presentation.Pat token ->
    (match Authz_pat.authenticate trusted ~now_ms token with
     | Error refusal -> Error (Pat_refused refusal)
     | Ok { Authz_pat.user_id; pat_id; pat_scope } ->
       Ok
         (Some
            (authenticated trusted (Principal.Human user_id) (Pat pat_id) (Pat_binding.Pat pat_scope))))
  | Presentation.Service_credential token ->
    (match Authz_service_credential.authenticate trusted token with
     | Error refusal -> Error (Service_credential_refused refusal)
     | Ok { Authz_service_credential.service_id; credential_id } ->
       Ok
         (Some
            (authenticated
               trusted
               (Principal.Service service_id)
               (Service_credential credential_id)
               Pat_binding.Not_pat)))
  | Presentation.Player_credential token ->
    (match Authz_player_credential.authenticate trusted ~now_ms token with
     | Error refusal -> Error (Player_credential_refused refusal)
     | Ok { Authz_player_credential.player_name; credential_id; expires_at_ms = _ } ->
       (match Service_id.of_string (Player_name.to_string player_name) with
        | Ok service_id ->
          Ok
            (Some
               { principal = Principal.Service service_id
               ; binding = Player_credential credential_id
               ; pat_binding = Pat_binding.Not_pat
               ; role = Masc_domain.Player
               ; narrowing = Auth.Unnarrowed
               })
        | Error (_ : Authz_id.error) ->
          Error (Player_credential_refused Authz_player_credential.Unknown)))
  | Presentation.Mcp_oauth_token -> Error Mcp_oauth_token_not_bound
  | Presentation.Legacy_bearer -> Error Legacy_credential_forbidden
  | Presentation.Query_credential -> Error Query_credential
  | Presentation.Several -> Error Several_credentials
  | Presentation.Unreadable unreadable -> Error (Unreadable unreadable)
;;

let credential trusted ~now_ms request =
  match authenticate trusted ~now_ms request with
  | Ok (Some (who : authenticated)) -> Some who.binding
  | Ok None | Error (_ : reason) -> None
;;

(* The effect a permission needs in the scope of a PAT, or [None] for the
   permissions a PAT never gets (design 4.4, user decision 2026-11-08). *)
let pat_effect : Masc_domain.permission -> Effect.t option = function
  | Masc_domain.CanReadState -> Some Effect.Read_state
  | Masc_domain.CanAddTask
  | Masc_domain.CanClaimTask
  | Masc_domain.CanCompleteTask
  | Masc_domain.CanBroadcast
  | Masc_domain.CanVote
  | Masc_domain.CanPlayMachine -> Some Effect.Use_tool
  | Masc_domain.CanInit
  | Masc_domain.CanReset
  | Masc_domain.CanAdmin -> None
;;

let is_human_member (who : authenticated) =
  match who.principal, who.role with
  | Authz_types.Principal.Human (_ : Authz_types.User_id.t), (Masc_domain.Admin | Masc_domain.Worker) -> true
  | Authz_types.Principal.Human (_ : Authz_types.User_id.t), Masc_domain.Player
  | Authz_types.Principal.Service (_ : Authz_types.Service_id.t),
    (Masc_domain.Admin | Masc_domain.Worker | Masc_domain.Player) -> false

let permits ~role ~narrowing ~pat_binding permission =
  match Auth.check_permission ~role ~narrowing ~permission with
  | Auth.Permission_outside_role -> Error (Permission_denied permission)
  | Auth.Permission_outside_set { name } ->
    Error (Permission_set_lacks { permission; permission_set_name = name })
  | Auth.Permission_allowed ->
    (match pat_binding with
     | Pat_binding.Not_pat -> Ok ()
     | Pat_binding.Pat { Pat_scope.scope; expires_at = _ } ->
       (match pat_effect permission with
        | None -> Error (Pat_admin_permission permission)
        | Some effect_ ->
          if Effect_scope.mem effect_ scope.Authorization_scope.allowed_effects
          then Ok ()
          else Error (Pat_scope_lacks { permission; effect_ })))
;;

let holds (who : authenticated) permission =
  Result.map
    (fun () -> Authenticated who)
    (permits ~role:who.role ~narrowing:who.narrowing ~pat_binding:who.pat_binding permission)
;;

(* Every active person manages what is their own, whatever their role: the
   account they link (design 5.4-5) and the Keeper they make (design 4.3).
   An Admin links none and makes none for another (design 4.2). *)
let owns ~effect_ ~service_refused ~player_refused ~scope_lacks (who : authenticated) =
  match who.principal, who.role, who.pat_binding with
  | ( (Principal.Human _ | Principal.Service _)
    , Masc_domain.Player
    , (Pat_binding.Not_pat | Pat_binding.Pat _) ) -> Error player_refused
  | ( Principal.Service service_id
    , (Masc_domain.Admin | Masc_domain.Worker)
    , (Pat_binding.Not_pat | Pat_binding.Pat _) ) -> Error (service_refused service_id)
  | ( Principal.Human _
    , (Masc_domain.Admin | Masc_domain.Worker)
    , Pat_binding.Not_pat ) -> Ok (Authenticated who)
  | ( Principal.Human _
    , (Masc_domain.Admin | Masc_domain.Worker)
    , Pat_binding.Pat { Pat_scope.scope; expires_at = _ } ) ->
    if Effect_scope.mem effect_ scope.Authorization_scope.allowed_effects
    then Ok (Authenticated who)
    else Error scope_lacks
;;

let owns_provider =
  owns
    ~effect_:Effect.Manage_own_provider
    ~service_refused:(fun service_id -> Service_owns_no_provider service_id)
    ~player_refused:Player_owns_no_provider
    ~scope_lacks:Pat_scope_lacks_own_provider
;;

let owns_keeper =
  owns
    ~effect_:Effect.Manage_own_keeper
    ~service_refused:(fun service_id -> Service_owns_no_keeper service_id)
    ~player_refused:Player_owns_no_keeper
    ~scope_lacks:Pat_scope_lacks_own_keeper
;;

let decide trusted ~now_ms access request =
  let* need = need_of access in
  match need with
  | Judged_by_its_route -> Ok Judged_by_route
  | Nothing_needed ->
    let* who = authenticate trusted ~now_ms request in
    (match who with
     | None -> Ok Anonymous
     | Some who -> Ok (Authenticated who))
  | Holds permission ->
    let* who = authenticate trusted ~now_ms request in
    (match who with
     | None -> Error Credential_required
     | Some who -> holds who permission)
  | Own_provider ->
    let* who = authenticate trusted ~now_ms request in
    (match who with
     | None -> Error Credential_required
     | Some who -> owns_provider who)
  | Own_keeper ->
    let* who = authenticate trusted ~now_ms request in
    (match who with
     | None -> Error Credential_required
     | Some who -> owns_keeper who)
;;
