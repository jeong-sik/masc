(* See the interface. *)

module Http = Http_server_eio
module Q = Authz_browser_request
module R = Login_routes

(* ---- the transport ---- *)

let response_of { Masc_http_client.status; headers; body } = { Login_transport.status; headers; body }

let get ~clock ~url ~headers =
  Masc_http_client.get_response_sync
    ~clock
    ~timeout_sec:Masc_http_client.default_request_timeout_sec
    ~max_body_bytes:Login_transport.max_answer_bytes
    ~url
    ~headers
    ()
  |> Result.map response_of
;;

let post ~clock ~url ~headers ~body =
  Masc_http_client.post_response_sync
    ~clock
    ~timeout_sec:Masc_http_client.default_request_timeout_sec
    ~max_body_bytes:Login_transport.max_answer_bytes
    ~url
    ~headers
    ~body
    ()
  |> Result.map response_of
;;

(* ---- reading a request ---- *)

let max_request_bytes = 16 * 1024

let method_of (request : Httpun.Request.t) =
  match request.meth with
  | `GET | `HEAD -> Q.Safe
  | `POST | `PUT | `DELETE | `CONNECT | `OPTIONS | `TRACE | `Other (_ : string) -> Q.Unsafe
;;

(* A dev origin that single-user mode allows is another origin here:
   multi-account mode allows no credentialed cross-origin request
   (design 5.3). *)
let origin_of ~request_authority request =
  match Server_auth.classify_request_origin ~request_authority request with
  | Server_auth.Single_origin { admission = Server_auth.Same_origin; origin = (_ : string) } -> Q.Same_origin
  | Server_auth.Single_origin
      { admission = Server_auth.Allowed_dev_origin | Server_auth.Rejected; origin = (_ : string) }
  | Server_auth.Multiple_origins
  | Server_auth.Malformed_origin -> Q.Other_origin
  | Server_auth.Missing_origin -> Q.No_origin
;;

let cookie request name = Server_routes_http_common.get_cookie_value request name

(* Every value of a session cookie, over every [Cookie] field, so that two of
   them are several credentials; [cookie] gives only the first. *)
let session_cookies request =
  Q.session_cookies_of_values (Server_auth_context.session_cookie_values request)
;;

let browser_request ~request_authority request =
  { Q.method_ = method_of request
  ; session_cookie = session_cookies request
  ; bearer = Server_auth.request_carries_auth_credential request
  ; query_credential = Server_auth.request_carries_query_credential request
  ; origin = origin_of ~request_authority request
  ; csrf = Http.Request.header request Q.csrf_header
  }
;;

(* Uri gives [name] with no values both for [name] and for [name=]; that is
   one pair with an empty value, which no route takes for a value. *)
let pairs query =
  List.concat_map
    (fun (name, values) ->
      match values with
      | [] -> [ name, "" ]
      | _ :: _ -> List.map (fun value -> name, value) values)
    query
;;

let query_of (request : Httpun.Request.t) = pairs (Uri.query (Uri.of_string request.target))
(* A form is sequences split by '&', and an empty sequence holds no field
   (URL standard, the application/x-www-form-urlencoded parser). Uri reads
   the empty body, a trailing '&' and "&&" as a field with an empty name, which
   the start route refuses as unknown, so the empty sequences go first. *)
let form_of body =
  String.split_on_char '&' body
  |> List.filter (fun sequence -> not (String.equal sequence ""))
  |> List.concat_map (fun sequence -> pairs (Uri.query_of_encoded sequence))
;;

(* ---- writing an answer ---- *)

let respond = Server_auth_context.respond

let with_authority reqd f =
  match Server_request_authority.current () with
  | Some request_authority -> f request_authority
  | None -> Http.Response.internal_error "the request has no admitted authority" reqd
;;

let with_body ?(max_bytes = max_request_bytes) reqd f =
  Http.Request.read_body_async_with_limit
    reqd
    ~max_bytes
    ~on_body:f
    ~on_error:(function
      | Http.Request.Too_large max_bytes ->
        Http.Response.text ~status:`Payload_too_large (Http.Request.too_large_body max_bytes) reqd
      | Http.Request.Internal exn ->
        Log.Misc.warn "login_http: the request body was not read: %s" (Printexc.to_string exn);
        Http.Response.internal_error "the request body was not read" reqd)
;;

let with_browser request reqd f =
  with_authority reqd (fun request_authority -> f (browser_request ~request_authority request))
;;

(* ---- the routes ---- *)

let allowlist_path = Login_allowlist_routes.path
let allowlist_entry_prefix = allowlist_path ^ "/"
let invites_path = Login_invite_routes.path
let invite_entry_prefix = invites_path ^ "/"
let members_path = Login_member_routes.path
let member_entry_prefix = members_path ^ "/"
let changes_path = Login_change_routes.path
let permission_sets_path = Login_permission_set_routes.path
let permission_set_entry_prefix = permission_sets_path ^ "/"
let runtime_entry_prefix = Login_runtime_grant_routes.entry_prefix
let pats_path = Login_pat_routes.path
let pat_prefix = pats_path ^ "/"
let sessions_path = Login_session_routes.path
let session_prefix = sessions_path ^ "/"

let start t provider request reqd =
  with_authority reqd (fun request_authority ->
    with_body reqd (fun body ->
      respond
        reqd
        (R.start
           t
           provider
           ~origin:(origin_of ~request_authority request)
           ~session_cookie:(session_cookies request)
           ~fields:(form_of body))))
;;

(* The transaction cookie and the query are all a callback reads (design 5.2),
   so it needs no authority. *)
let callback t provider request reqd =
  respond
    reqd
    (R.callback t provider ~transaction_cookie:(cookie request Q.transaction_cookie) ~query:(query_of request))
;;

let logout t request reqd =
  with_browser request reqd (fun browser -> with_body reqd (fun (_ : string) -> respond reqd (R.logout t browser)))
;;

let session t request reqd =
  with_browser request reqd (fun browser -> respond reqd (R.session t browser))
;;

let register t request reqd =
  with_browser request reqd (fun browser ->
    with_body reqd (fun body -> respond reqd (Login_allowlist_routes.register t browser ~body)))
;;

(* The three lists of an Admin (plan L2d) are reads: no body, and no CSRF
   token, which the routes do not ask of a safe request. *)
let list_allowlist t request reqd =
  with_browser request reqd (fun browser -> respond reqd (Login_allowlist_routes.list t browser))
;;

let list_invites t request reqd =
  with_browser request reqd (fun browser -> respond reqd (Login_invite_routes.list t browser))
;;

let list_members t request reqd =
  with_browser request reqd (fun browser -> respond reqd (Login_member_routes.list t browser))
;;

(* [GET /api/v1/auth/changes]: a read like the member list. The query keys are
   [before] and [limit]; the route refuses any other. *)
let list_changes t request reqd =
  with_browser request reqd (fun browser ->
    respond reqd (Login_change_routes.list t browser ~query:(query_of request)))
;;

type member_post_action =
  | Disable
  | Enable
  | Grant_admin
  | Revoke_admin
  | Attach_permission_set
  | End_credentials

let parse_member_post_path rest =
  match String.split_on_char '/' rest with
  | [ user_id; "disable" ] when not (String.equal user_id "") -> Some (user_id, Disable)
  | [ user_id; "enable" ] when not (String.equal user_id "") -> Some (user_id, Enable)
  | [ user_id; "grant-admin" ] when not (String.equal user_id "") -> Some (user_id, Grant_admin)
  | [ user_id; "revoke-admin" ] when not (String.equal user_id "") -> Some (user_id, Revoke_admin)
  | [ user_id; "permission-set" ] when not (String.equal user_id "") ->
    Some (user_id, Attach_permission_set)
  | [ user_id; "end-credentials" ] when not (String.equal user_id "") ->
    Some (user_id, End_credentials)
  | _ -> None
;;

(* The router matched the prefix, so the path holds it; the rest is the id,
   which the route reads. *)
let with_entry ~prefix request reqd f =
  let path = Http.Request.path request in
  if not (String.starts_with ~prefix path)
  then Http.Response.not_found reqd
  else f (String.sub path (String.length prefix) (String.length path - String.length prefix))
;;

let member_post_action t request reqd =
  with_entry ~prefix:member_entry_prefix request reqd (fun rest ->
    match parse_member_post_path rest with
    | None -> Http.Response.not_found reqd
    | Some (user_id, Disable) ->
      with_browser request reqd (fun browser ->
        with_body reqd (fun (_ : string) ->
          respond reqd (Login_member_routes.disable t browser ~user_id)))
    | Some (user_id, Enable) ->
      with_browser request reqd (fun browser ->
        with_body reqd (fun (_ : string) ->
          respond reqd (Login_member_routes.enable t browser ~user_id)))
    | Some (user_id, Grant_admin) ->
      with_browser request reqd (fun browser ->
        with_body reqd (fun (_ : string) ->
          respond reqd (Login_member_routes.grant_admin t browser ~user_id)))
    | Some (user_id, Revoke_admin) ->
      with_browser request reqd (fun browser ->
        with_body reqd (fun body ->
          respond reqd (Login_member_routes.revoke_admin t browser ~user_id ~body)))
    | Some (user_id, Attach_permission_set) ->
      with_browser request reqd (fun browser ->
        with_body reqd (fun body ->
          respond reqd (Login_permission_set_routes.attach_member t browser ~user_id ~body)))
    | Some (user_id, End_credentials) ->
      with_browser request reqd (fun browser ->
        with_body reqd (fun (_ : string) ->
          respond reqd (Login_credential_routes.end_all_of t browser ~user_id))))
;;

(* The ids of the patches that a person owns, or [None] when they are not all
   known. Each patch is a file, and a file that the rack refuses does not say
   whose patch it is. *)
let owned_patches ~base_path user_id =
  let config_root = Patchbay_patch_store.config_root_of (Workspace.default_config base_path) in
  let { Patchbay_toml.active_patches; refused_patches } =
    Domain_pool_ref.submit_io_or_inline ~name:__FUNCTION__ (fun () ->
      Patchbay_toml.scan_dir ~config_root)
  in
  match refused_patches with
  | [] ->
    let person = Patchbay_toml.Owner.of_string (Authz_types.User_id.to_string user_id) in
    let id_when_owned (patch : Patchbay_toml.patch_doc) =
      match patch.authority with
      | Patchbay_toml.Owned owner ->
        if Patchbay_toml.Owner.equal owner person then Some patch.id else None
      | Patchbay_toml.Operator_authority | Patchbay_toml.Shared -> None
    in
    Some (List.filter_map id_when_owned active_patches)
  | _ :: _ ->
    let why (refused : Patchbay_toml.refused_patch) =
      Printf.sprintf
        "%s: %s: %s"
        refused.id_or_file
        (Patchbay_toml.refused_reason_to_string refused.reason)
        refused.detail
    in
    Log.Server.warn
      "The patches of a person are not listed, because the rack refuses files that may be theirs: %s"
      (String.concat "; " (List.map why refused_patches));
    None
;;

(* The only query key an access route reads. *)
let asked_tool (request : Httpun.Request.t) =
  Uri.get_query_param (Uri.of_string request.target) "tool"
;;

(* [GET /api/v1/auth/members/<id>/access]. The id is one path segment. *)
let member_access t ~base_path request reqd =
  with_entry ~prefix:member_entry_prefix request reqd (fun rest ->
    match String.split_on_char '/' rest with
    | [ user_id; "access" ] when not (String.equal user_id "") ->
      with_browser request reqd (fun browser ->
        respond
          reqd
          (Login_member_routes.access
             t
             browser
             ~patches:(owned_patches ~base_path)
             ~user_id
             ~tool:(asked_tool request)))
    | _ -> Http.Response.not_found reqd)
;;

let delete_member t request reqd =
  with_entry ~prefix:member_entry_prefix request reqd (fun rest ->
    match String.split_on_char '/' rest with
    | [ user_id ] when not (String.equal user_id "") ->
      with_browser request reqd (fun browser ->
        with_body reqd (fun (_ : string) ->
          respond reqd (Login_member_routes.delete t browser ~user_id)))
    | [ user_id; "permission-set" ] when not (String.equal user_id "") ->
      with_browser request reqd (fun browser ->
        with_body reqd (fun (_ : string) ->
          respond reqd (Login_permission_set_routes.detach_member t browser ~user_id)))
    | _ -> Http.Response.not_found reqd)
;;

let list_permission_sets t request reqd =
  with_browser request reqd (fun browser ->
    respond reqd (Login_permission_set_routes.list t browser))
;;

let create_permission_set t request reqd =
  with_browser request reqd (fun browser ->
    with_body reqd (fun body ->
      respond reqd (Login_permission_set_routes.create t browser ~body)))
;;

let revise_permission_set t request reqd =
  with_entry ~prefix:permission_set_entry_prefix request reqd (fun permission_set_id ->
    if String.equal permission_set_id "" || String.contains permission_set_id '/'
    then Http.Response.not_found reqd
    else
      with_browser request reqd (fun browser ->
        with_body reqd (fun body ->
          respond
            reqd
            (Login_permission_set_routes.revise t browser ~permission_set_id ~body))))
;;

let delete_permission_set t request reqd =
  with_entry ~prefix:permission_set_entry_prefix request reqd (fun permission_set_id ->
    if String.equal permission_set_id "" || String.contains permission_set_id '/'
    then Http.Response.not_found reqd
    else
      with_browser request reqd (fun browser ->
        with_body reqd (fun (_ : string) ->
          respond reqd (Login_permission_set_routes.delete t browser ~permission_set_id))))
;;

let remove t request reqd =
  with_entry ~prefix:allowlist_entry_prefix request reqd (fun registration_id ->
    with_browser request reqd (fun browser ->
      with_body reqd (fun (_ : string) ->
        respond reqd (Login_allowlist_routes.remove t browser ~registration_id))))
;;

let issue_invite t request reqd =
  with_browser request reqd (fun browser ->
    with_body reqd (fun body -> respond reqd (Login_invite_routes.issue t browser ~body)))
;;

let revoke_invite t request reqd =
  with_entry ~prefix:invite_entry_prefix request reqd (fun invite_id ->
    with_browser request reqd (fun browser ->
      with_body reqd (fun (_ : string) ->
        respond reqd (Login_invite_routes.revoke t browser ~invite_id))))
;;

let issue_pat t request reqd =
  with_browser request reqd (fun browser ->
    with_body reqd (fun body -> respond reqd (Login_pat_routes.issue t browser ~body)))
;;

let expected_user (request : Httpun.Request.t) =
  Httpun.Headers.get_multi request.headers "x-masc-expected-user-id"
  |> R.expected_user_of_values
;;

let own_access t ~base_path request reqd =
  with_browser request reqd (fun browser ->
    respond
      reqd
      (Login_member_routes.own_access
         ~expected_user:(expected_user request)
         t
         browser
         ~patches:(owned_patches ~base_path)
         ~tool:(asked_tool request)))
;;

let list_pats t request reqd =
  with_browser request reqd (fun browser ->
    respond reqd (Login_pat_routes.list ~expected_user:(expected_user request) t browser))
;;

let revoke_pat t request reqd =
  with_entry ~prefix:pat_prefix request reqd (fun pat_id ->
    with_browser request reqd (fun browser ->
      with_body reqd (fun (_ : string) -> respond reqd (Login_pat_routes.revoke t browser ~pat_id))))
;;

let list_sessions t request reqd =
  with_browser request reqd (fun browser ->
    respond reqd (Login_session_routes.list ~expected_user:(expected_user request) t browser))
;;

let end_session t request reqd =
  with_entry ~prefix:session_prefix request reqd (fun session_id ->
    with_browser request reqd (fun browser ->
      with_body reqd (fun (_ : string) ->
        respond reqd (Login_session_routes.end_one t browser ~session_id))))
;;

let end_other_sessions t request reqd =
  with_browser request reqd (fun browser ->
    with_body reqd (fun (_ : string) -> respond reqd (Login_session_routes.end_others t browser)))
;;

let list_credentials t request reqd =
  with_browser request reqd (fun browser -> respond reqd (Login_credential_routes.list t browser))
;;

let list_runtime_grants t request reqd =
  with_entry ~prefix:runtime_entry_prefix request reqd (fun rest ->
    match String.split_on_char '/' rest with
    | [ runtime_id; "grants" ] when not (String.equal runtime_id "") ->
      with_browser request reqd (fun browser ->
        respond
          reqd
          (Login_runtime_grant_routes.list
             ~expected_user:(expected_user request)
             t
             browser
             ~runtime_id))
    | _ -> Http.Response.not_found reqd)
;;

let issue_runtime_grant t request reqd =
  with_entry ~prefix:runtime_entry_prefix request reqd (fun rest ->
    match String.split_on_char '/' rest with
    | [ runtime_id; "grants" ] when not (String.equal runtime_id "") ->
      with_browser request reqd (fun browser ->
        with_body reqd (fun body ->
          respond reqd (Login_runtime_grant_routes.issue t browser ~runtime_id ~body)))
    | _ -> Http.Response.not_found reqd)
;;

let revoke_runtime_grant t request reqd =
  with_entry ~prefix:runtime_entry_prefix request reqd (fun rest ->
    match String.split_on_char '/' rest with
    | [ runtime_id; "grants"; grant_id ]
      when (not (String.equal runtime_id "")) && not (String.equal grant_id "") ->
      with_browser request reqd (fun browser ->
        with_body reqd (fun (_ : string) ->
          respond reqd (Login_runtime_grant_routes.revoke t browser ~runtime_id ~grant_id)))
    | _ -> Http.Response.not_found reqd)
;;

let access = Server_route.Self_authenticated Route_access.Browser_session
let google_callback_path = "/auth/oidc/callback"
let github_callback_path = "/auth/github/callback"
let local_login_path = Login_routes.local_login_path
let local_login_links_path = Login_routes.local_login_links_path

let add_routes t router =
  router
  |> Server_route.post access "/auth/oidc/start" (start t R.Google)
  |> Server_route.get access google_callback_path (callback t R.Google)
  |> Server_route.post access "/auth/github/start" (start t R.Github)
  |> Server_route.get access github_callback_path (callback t R.Github)
  |> Server_route.post access "/auth/logout" (logout t)
  |> Server_route.get access "/auth/session" (session t)
  |> Server_route.post access allowlist_path (register t)
  |> Server_route.get access allowlist_path (list_allowlist t)
  |> Server_route.prefix_delete access allowlist_entry_prefix (remove t)
  |> Server_route.post access invites_path (issue_invite t)
  |> Server_route.get access invites_path (list_invites t)
  |> Server_route.prefix_delete access invite_entry_prefix (revoke_invite t)
  |> Server_route.get access members_path (list_members t)
  |> Server_route.get access changes_path (list_changes t)
  |> Server_route.prefix_post access member_entry_prefix (member_post_action t)
  |> Server_route.prefix_delete access member_entry_prefix (delete_member t)
  |> Server_route.get access permission_sets_path (list_permission_sets t)
  |> Server_route.post access permission_sets_path (create_permission_set t)
  |> Server_route.prefix_put access permission_set_entry_prefix (revise_permission_set t)
  |> Server_route.prefix_delete access permission_set_entry_prefix (delete_permission_set t)
  |> Server_route.prefix_get access runtime_entry_prefix (list_runtime_grants t)
  |> Server_route.prefix_post access runtime_entry_prefix (issue_runtime_grant t)
  |> Server_route.prefix_delete access runtime_entry_prefix (revoke_runtime_grant t)
  |> Server_route.post access pats_path (issue_pat t)
  |> Server_route.get access pats_path (list_pats t)
  |> Server_route.prefix_delete access pat_prefix (revoke_pat t)
  |> Server_route.get access sessions_path (list_sessions t)
  |> Server_route.post access Login_session_routes.end_others_path (end_other_sessions t)
  |> Server_route.prefix_delete access session_prefix (end_session t)
  |> Server_route.get access Login_credential_routes.path (list_credentials t)
;;

(* ---- the Slack links of a person (user decision 2026-12-14) ---- *)

(* The browser observes the connector and re-reads under its own session.
   Neither the Keeper nor the account or invitation is in the notice. *)
let respond_slack_change ?(published_on_failure = fun () -> false) reqd (answer : R.answer) =
  let changed =
    match answer.status with
    | R.Ok_200 | No_content_204 -> true
    | Service_unavailable_503 -> published_on_failure ()
    | See_other_303 | Bad_request_400 | Unauthorized_401 | Forbidden_403 | Not_found_404
    | Conflict_409 | Too_many_requests_429 | Internal_error_500 | Bad_gateway_502
    | Gateway_timeout_504 -> false
  in
  if changed then Gate_connector_announce.changed ~connector_id:Gate_connector_announce.slack;
  respond reqd answer
;;

let slack_link_page (_ : Httpun.Request.t) reqd =
  respond reqd (Slack_link_routes.page ~nonce:(Csp_nonce.draw ()))
;;

let list_slack_links t request reqd =
  with_browser request reqd (fun browser -> respond reqd (Slack_link_routes.list t browser))
;;

let start_slack_link t request reqd =
  with_browser request reqd (fun browser ->
    with_body reqd (fun body -> respond reqd (Slack_link_routes.start t browser ~body)))
;;

(* Like the callback of a login, it reads the transaction cookie and the
   query, so it needs no authority. The session cookie is read only to
   refuse a browser of another person. *)
let slack_link_callback t request reqd =
  respond_slack_change
    reqd
    (Slack_link_routes.callback
       t
       ~transaction_cookie:(cookie request Q.transaction_cookie)
       ~session_cookie:(session_cookies request)
       ~query:(query_of request))
;;

let unlink_slack_link t request reqd =
  with_browser request reqd (fun browser ->
    with_body reqd (fun body -> respond_slack_change reqd (Slack_link_routes.unlink t browser ~body)))
;;

let slack_link_code t request reqd =
  with_browser request reqd (fun browser ->
    with_body reqd (fun body -> respond reqd (Slack_link_routes.code t browser ~body)))
;;

let slack_owner_code t request reqd =
  with_browser request reqd (fun browser ->
    with_body reqd (fun body -> respond reqd (Slack_link_routes.owner_code t browser ~body)))
;;

let add_slack_link_routes t router =
  router
  |> Server_route.get Server_route.Always_public Slack_link_routes.page_path slack_link_page
  |> Server_route.get access Slack_link_routes.links_path (list_slack_links t)
  |> Server_route.post access Slack_link_routes.start_path (start_slack_link t)
  |> Server_route.get access Slack_link_routes.callback_path (slack_link_callback t)
  |> Server_route.post access Slack_link_routes.unlink_path (unlink_slack_link t)
  |> Server_route.post access Slack_link_routes.code_path (slack_link_code t)
  |> Server_route.post access Slack_link_routes.owner_code_path (slack_owner_code t)
;;

(* ---- the Slack guests of a Keeper (user decision 2026-12-14) ---- *)

(* The caller a browser session is, as the gate authenticates its cookie: the
   person of the session with the role and the narrowing read in the same
   state, and no PAT. *)
let session_caller state { Authz_browser_session.user_id; session_id; expires_at_ms = _ } =
  let principal = Authz_types.Principal.Human user_id in
  Keeper_access.Caller
    { Auth_gate.principal
    ; binding = Auth_gate.Session session_id
    ; pat_binding = Authz_types.Pat_binding.Not_pat
    ; role = Auth_gate.role_of state principal
    ; narrowing = Auth.narrowing_of_principal state principal
    }
;;

let slack_guest_routes ~base_path (login : R.t) ~installation =
  let profiles =
    Server_slack_guest_names.profiles ~users_info:(fun ~bot_token ~user_id ->
      Slack_rest_client.users_info ~wait:Return_at_once ?clock:(Eio_context.get_clock_opt ())
        ~token:bot_token ~user_id ())
  in
  { Slack_guest_routes.login
  ; installation
  ; may_change =
      (fun state signed_in engine_name ->
        Keeper_access.check
          ~state
          ~caller:(session_caller state signed_in)
          ~scope:Keeper_access_scope.Private_mutate
          ~keeper:(Authz_types.Engine_name.to_string engine_name))
  ; codes = Slack_guest_codes.in_workspace ~base_path
  ; open_path = Server_slack_guest_patch.open_path ~base_path ~zone:login.zone
  ; path_state = Server_slack_guest_patch.path_state ~base_path
  ; guest_name = Server_slack_guest_names.recall ~base_path
  ; channel_name =
      (fun engine_name ->
        Server_slack_guest_names.channel
          ~keeper_name:(Authz_types.Engine_name.to_string engine_name))
  ; profiles =
      (fun engine_name -> profiles ~keeper_name:(Authz_types.Engine_name.to_string engine_name))
  ; app_name =
      (fun engine_name ->
        Option.bind
          (Slack_apps.open_keeper_bot
             ~keeper_name:(Authz_types.Engine_name.to_string engine_name))
          (fun ((bot : Slack_app.bot_identity), (_ : string)) -> bot.bot_name))
  }
;;

let list_slack_guests t request reqd =
  with_browser request reqd (fun browser ->
    respond reqd (Slack_guest_routes.list t browser ~query:(query_of request)))
;;

let list_slack_profiles t request reqd =
  with_browser request reqd (fun browser ->
    respond reqd (Slack_guest_routes.profiles t browser ~query:(query_of request)))
;;

let revoke_slack_guest (t : Slack_guest_routes.t) request reqd =
  with_entry ~prefix:Slack_guest_routes.entry_prefix request reqd (fun grant_id ->
    with_browser request reqd (fun browser ->
      with_body reqd (fun (_ : string) ->
        (* A failed write can already have published a hold, or even the
           revocation. These snapshots decide only whether to notify. *)
        let zone = t.login.zone in
        let before = Authz_zone.snapshot zone in
        let published_on_failure () =
          match Authz_types.Slack_guest_grant_id.of_string grant_id with
          | Error _ -> false
          | Ok id ->
            let observed (snapshot : Authz_zone.snapshot) =
              ( Option.is_some (Authz_slack_guest_state.find snapshot.state.slack_guests id)
              , Authz_state.revocation snapshot.state (Authz_records.Subject.Slack_guest_grant id) )
            in
            observed before <> observed (Authz_zone.snapshot zone)
        in
        respond_slack_change ~published_on_failure reqd
          (Slack_guest_routes.revoke t browser ~grant_id ~query:(query_of request)))))
;;

let slack_guest_code t request reqd =
  with_browser request reqd (fun browser ->
    with_body reqd (fun body -> respond_slack_change reqd (Slack_guest_routes.code t browser ~body)))
;;

let withdraw_slack_invitation t request reqd =
  with_entry ~prefix:Slack_guest_routes.code_entry_prefix request reqd (fun invitation_id ->
    with_browser request reqd (fun browser ->
      with_body reqd (fun (_ : string) ->
        respond_slack_change reqd (Slack_guest_routes.withdraw t browser ~invitation_id ~query:(query_of request)))))
;;

let add_slack_guest_routes t router =
  router
  |> Server_route.get access Slack_guest_routes.path (list_slack_guests t)
  |> Server_route.get access Slack_guest_routes.profiles_path (list_slack_profiles t)
  |> Server_route.prefix_delete access Slack_guest_routes.entry_prefix (revoke_slack_guest t)
  |> Server_route.post access Slack_guest_routes.code_path (slack_guest_code t)
  |> Server_route.prefix_delete access Slack_guest_routes.code_entry_prefix (withdraw_slack_invitation t)
;;

(* ---- the pages and the routes of a person (plan, preview scope P3, S1a-3b) ---- *)

let whoami_path = "/api/v1/auth/whoami"
let ms_per_second = 1000.
let now_ms (t : R.t) = int_of_float (Ptime.to_float_s (t.now ()) *. ms_per_second)

let gate_request ~request_authority (request : Httpun.Request.t) =
  Server_auth_gate_wrappers.gate_request ~request_authority request
;;

let query_param request name =
  match List.filter (fun (key, (_ : string)) -> String.equal key name) (query_of request) with
  | [ (_, value) ] -> Some value
  | [] | _ :: _ :: _ -> None
;;

let cookie_transport_of_authority authority =
  let scheme =
    match Server_request_authority.scheme authority with
    | Server_request_authority.Https -> `Https
    | Server_request_authority.Http -> `Http
  in
  Q.cookie_transport_status
    ~scheme
    ~is_loopback:(Host_address.is_loopback_host (Server_request_authority.host authority))
;;

let page answer_of (t : R.t) (request : Httpun.Request.t) reqd =
  let return_to = query_param request "return_to" in
  let cookie_transport =
    Option.map cookie_transport_of_authority (Server_request_authority.current ())
  in
  respond
    reqd
    (answer_of
       ?return_to
       ?cookie_transport
       ~google:(Option.is_some t.google)
       ~nonce:(Csp_nonce.draw ())
       ~github:(Option.is_some t.github)
       ())
;;

(* A request is judged on one snapshot of the zone, and only on one the zone
   could be trusted for. A zone whose file stopped, or whose files disagree,
   gives none, and the request gets a 503 before any credential is read. *)
let on_trusted (t : R.t) reqd f =
  match Authz_zone.read t.zone with
  | Error uncertain -> respond reqd (R.zone_uncertain uncertain)
  | Ok trusted -> f trusted
;;

type observer_position =
  Authz_zone.trusted
  -> now_ms:int
  -> request_authority:Server_request_authority.authority
  -> Httpun.Request.t
  -> Sse_wire.observer_cursor option

(* The dashboard resumes its first observer stream from the position a
   signed-in answer carries, in the header pair a stream request sends back.
   The browser sends the reads of a new session only after this answer, so the
   replay holds every change those reads could miss and no view reads again. *)
let with_observer_cursor ~cursor (answer : R.answer) =
  match answer.R.status with
  | R.Ok_200 ->
    { answer with R.headers = answer.R.headers @ Sse_wire.observer_cursor_headers (cursor ()) }
  | R.No_content_204 | R.See_other_303 | R.Bad_request_400 | R.Unauthorized_401
  | R.Forbidden_403 | R.Not_found_404 | R.Conflict_409 | R.Too_many_requests_429
  | R.Internal_error_500 | R.Bad_gateway_502 | R.Service_unavailable_503
  | R.Gateway_timeout_504 -> answer
;;

let whoami (t : R.t) ~(observer_cursor : observer_position) request reqd =
  with_authority reqd (fun request_authority ->
    on_trusted t reqd (fun trusted ->
      let now_ms = now_ms t in
      respond
        reqd
        (with_observer_cursor
           ~cursor:(fun () -> observer_cursor trusted ~now_ms ~request_authority request)
           (Auth_preview.whoami trusted ~now_ms (gate_request ~request_authority request)))))
;;

(* The one a route of a person acts for, judged by [gate]. [f] gets the state
   of the snapshot that judged the request. *)
let as_gated (t : R.t) ~gate request reqd f =
  with_authority reqd (fun request_authority ->
    on_trusted t reqd (fun trusted ->
      match gate trusted ~now_ms:(now_ms t) (gate_request ~request_authority request) with
      | Error answer -> respond reqd answer
      | Ok who -> f (trusted :> Authz_zone.snapshot).Authz_zone.state who))
;;

(* The person a subscription route acts for; the connect handler checks the
   session of a login against them again on every status and control
   request. *)
let as_person t request reqd f = as_gated t ~gate:Auth_preview.person request reqd f

let person_of (t : R.t) { Auth_preview.user_id; namespace } =
  { Server_setup_account_login.zone = t.zone; user_id; namespace }
;;

let owner_of t person = Server_setup_account_login.Person (person_of t person)

(* The answer streams until the person has signed in at the provider, so it
   outlives the judgement of [as_person], and the response judges the request
   again ([Server_sse_response]). *)
let connect t ~base_path request reqd =
  with_authority reqd (fun request_authority ->
    let admission =
      Server_keeper_event_readers.admission
        Auth_preview.person_access
        (gate_request ~request_authority request)
    in
    Server_keeper_event_readers.with_admission admission (fun () ->
      as_person t request reqd (fun (_ : Authz_state.t) person ->
        with_body reqd (fun body ->
          Server_setup_account_login.start ~owner:(owner_of t person) ~base_path ~body request reqd))))
;;

let login_status t ~base_path request reqd =
  as_person t request reqd (fun (_ : Authz_state.t) person ->
    Server_setup_account_login.status ~owner:(owner_of t person) ~base_path request reqd)
;;

let login_control t ~base_path request reqd =
  as_person t request reqd (fun (_ : Authz_state.t) person ->
    with_body reqd (fun body ->
      Server_setup_account_login.control ~owner:(owner_of t person) ~base_path ~body request reqd))
;;

let verify t ~base_path request reqd =
  as_person t request reqd (fun (_ : Authz_state.t) person ->
    with_body reqd (fun body ->
      Server_setup_account_login.verify ~person:(person_of t person) ~base_path ~body request reqd))
;;

(* The registration of a key puts files of the person on the server, so the
   gate of their own provider accounts judges it, as it judges a login. The
   body holds the key: it goes to {!Server_key_account.register} and to
   nothing else. *)
let register_key_account t ~base_path request reqd =
  as_person t request reqd (fun (_ : Authz_state.t) person ->
    with_body reqd (fun body ->
      respond reqd (Server_key_account.register ~person:(person_of t person) ~base_path ~body)))
;;

(* The removal of a key account takes files of the person off the server, so
   the gate of their own provider accounts judges it. The body is read to
   its end and not used. *)
let remove_key_account t ~base_path request reqd =
  with_entry ~prefix:Server_key_account.entry_prefix request reqd (fun provider_account_id ->
    as_person t request reqd (fun (_ : Authz_state.t) person ->
      with_body reqd (fun (_ : string) ->
        respond
          reqd
          (Server_key_account.remove ~person:(person_of t person) ~base_path ~provider_account_id))))
;;

(* The replacement of the key of a key account puts a file of the person on
   the server, so the gate of their own provider accounts judges it. The
   body holds the key: it goes to {!Server_key_account.replace} and to
   nothing else. *)
let replace_key_of_account t ~base_path request reqd =
  with_entry ~prefix:Server_key_account.entry_prefix request reqd (fun provider_account_id ->
    as_person t request reqd (fun (_ : Authz_state.t) person ->
      with_body reqd (fun body ->
        respond
          reqd
          (Server_key_account.replace ~person:(person_of t person) ~base_path ~provider_account_id ~body))))
;;

let as_keeper_owner t request reqd f = as_gated t ~gate:Auth_preview.keeper_owner request reqd f

let keepers t request reqd =
  as_keeper_owner t request reqd (fun state user_id ->
    match R.require_expected_user (expected_user request) user_id with
    | Error answer -> respond reqd answer
    | Ok () -> respond reqd (Auth_preview_keeper.list state user_id))
;;

let make_keeper (t : R.t) ~base_path request reqd =
  as_keeper_owner t request reqd (fun (_ : Authz_state.t) user_id ->
    with_body ~max_bytes:Auth_preview_keeper.max_make_body_bytes reqd (fun body ->
      respond reqd (Auth_preview_keeper.make t.zone user_id ~base_path ~body)))
;;

let assign_keeper (t : R.t) request reqd =
  as_keeper_owner t request reqd (fun (_ : Authz_state.t) user_id ->
    with_body reqd (fun body -> respond reqd (Auth_preview_keeper.assign t.zone user_id ~body)))
;;

let readers_keeper (t : R.t) request reqd =
  as_keeper_owner t request reqd (fun (_ : Authz_state.t) user_id ->
    with_body reqd (fun body -> respond reqd (Auth_preview_keeper.set_readers t.zone user_id ~body)))
;;

(* A conversation is recorded under the namespace of the person, so the gate
   that gives it judges the request. The token is not read: starting a
   conversation calls no model. *)
let new_keeper_conversation t ~env ~base_path request reqd =
  as_gated
    t
    ~gate:Auth_preview.keeper_turn_caller
    request
    reqd
    (fun (_ : Authz_state.t) { Auth_preview.person; pat = (_ : Authz_types.Pat_binding.t) } ->
       with_body reqd (fun body ->
         respond
           reqd
           (Server_preview_keeper_conversation.start
              ~env
              ~person:(person_of t person)
              ~base_path
              ~body)))
;;

(* What a person asked and was answered is read by one judged both as the
   owner of the Keeper and as a reader of state: a token that lists Keepers
   and has no [read_state] does not read their conversations (plan S1b-3). *)
let keeper_conversation t ~base_path request reqd =
  as_gated
    t
    ~gate:Auth_preview.keeper_conversation_reader
    request
    reqd
    (fun (_ : Authz_state.t) person ->
       respond
         reqd
         (Server_preview_keeper_conversation.read
            ~person:(person_of t person)
            ~base_path
            ~query:(query_of request)))
;;

(* A deletion removes a conversation recorded under the namespace of the
   person, so the gate that gives it judges the request, as for a new
   conversation. It asks the vendor CLI to drop its copy and calls no model,
   so the token is not read. The body is not read either. *)
let delete_keeper_conversation t ~env ~base_path request reqd =
  with_entry ~prefix:Auth_preview_keeper.conversation_entry_prefix request reqd (fun conversation_id ->
    as_gated
      t
      ~gate:Auth_preview.keeper_turn_caller
      request
      reqd
      (fun (_ : Authz_state.t) { Auth_preview.person; pat = (_ : Authz_types.Pat_binding.t) } ->
         with_body reqd (fun (_ : string) ->
           respond
             reqd
             (Server_preview_keeper_conversation.delete
                ~env
                ~person:(person_of t person)
                ~base_path
                ~conversation_id))))
;;

(* A turn starts the client of the person's account on a home under their
   namespace, inside the scope of the token that authenticated the request,
   so its gate gives both. *)
let keeper_turn t ~env ~base_path request reqd =
  as_gated
    t
    ~gate:Auth_preview.keeper_turn_caller
    request
    reqd
    (fun (_ : Authz_state.t) { Auth_preview.person; pat } ->
       with_body reqd (fun body ->
         respond
           reqd
           (Server_preview_keeper_turn.run ~env ~person:(person_of t person) ~pat ~base_path ~body)))
;;

(* Judge before reading a plan. The original credential is checked against
   the current zone again inside the call, at each tool and on return. *)
let with_planner t request reqd f =
  with_authority reqd (fun request_authority ->
    let gate = gate_request ~request_authority request in
    let expected = expected_user request in
    let current () = Server_patch_plan_runtime.caller t ~expected gate in
    match current () with
    | Error answer -> respond reqd answer
    | Ok caller -> f ~current caller)
;;

let patch_plan_choices t ~base_path request reqd =
  with_planner t request reqd (fun ~current:_ caller ->
    respond reqd (Server_patch_plan_runtime.choices ~base_path caller))
;;

let patch_plan t handle request reqd =
  with_planner t request reqd (fun ~current _ ->
    with_body ~max_bytes:(Http.Request.max_body_bytes ()) reqd (fun body ->
      respond reqd (handle ~current ~body)))
;;

(* ---- the unified MCP endpoint (D3) ---- *)

let mcp_access = Server_route.Self_authenticated Route_access.Person_mcp

(* The credential is judged via Auth_gate before the body is read; when the
   engine is running, personal tools (masc_my_*, masc_whoami) route through
   Server_person_mcp while workspace tools gate on Tool_catalog permissions. *)
let person_mcp (t : R.t) ~sw ~env ~base_path request reqd =
  let person_installation = { Server_person_mcp.zone = t.zone; env; base_path; sw } in
  Server_routes_http_common.handle_unified_post_mcp
    ~person_installation
    ~zone_override:(t.zone, fun () -> now_ms t)
    ~profile:Server_mcp_transport_http.Full
    request
    reqd
;;

(* The local routes take a request whose peer and Host are both this
   computer. Another request is refused before its body is read. *)
let local_peer request_authority =
  Server_request_authority.current_peer_is_loopback ()
  && Host_address.is_loopback_host (Server_request_authority.host request_authority)
;;

let local_route answer request reqd =
  with_authority reqd (fun request_authority ->
    let is_loopback_peer = local_peer request_authority in
    let answer =
      answer
        ~is_loopback_peer
        ~origin:(origin_of ~request_authority request)
        ~content_type:(Http.Request.header request "content-type")
        ~session_cookie:(session_cookies request)
    in
    if not is_loopback_peer
    then respond reqd (answer ~body:"")
    else with_body reqd (fun body -> respond reqd (answer ~body)))
;;

let local_login (t : R.t) ~links ~base_path =
  local_route (fun ~is_loopback_peer ~origin ~content_type ~session_cookie ~body ->
    R.local_login t ~links ~base_path ~is_loopback_peer ~origin ~content_type ~session_cookie ~body)
;;

let local_login_link (t : R.t) ~links ~base_path =
  local_route
    (fun ~is_loopback_peer ~origin ~content_type ~session_cookie:(_ : Q.session_cookies) ~body ->
       R.local_login_link t ~links ~base_path ~is_loopback_peer ~origin ~content_type ~body)
;;

(* [/] offers the local operator's path only to a request from this
   computer, the one place where [masc dashboard] can open a link. *)
let home (t : R.t) ~base_path request reqd =
  let local_operator =
    match Server_request_authority.current () with
    | Some request_authority ->
      local_peer request_authority && R.local_operator_available t ~base_path
    | None -> false
  in
  page (Auth_preview.home_page ~local_operator) t request reqd
;;

(* The link names its dashboard page in the query; a value no page has, or
   two values, get the 400 page rather than a guess. *)
let local_link_page (_ : R.t) (request : Httpun.Request.t) reqd =
  let named =
    List.filter_map
      (fun (key, value) ->
         if String.equal key Dashboard_page.query_key then Some value else None)
      (query_of request)
  in
  let nonce = Csp_nonce.draw () in
  respond
    reqd
    (match Dashboard_page.of_query named with
     | Some page ->
       Auth_preview.local_link_page
         ?cookie_transport:
           (Option.map cookie_transport_of_authority (Server_request_authority.current ()))
         ~page
         ~nonce
         ()
     | None -> Auth_preview.unknown_dashboard_page ~nonce ())
;;

let add_person_routes t ~sw ~env ~base_path ~observer_cursor router =
  (* The codes of [masc dashboard] live as long as this router: one server. *)
  let links = Local_login_link.create () in
  router
  |> Server_route.get Server_route.Always_public "/" (home t ~base_path)
  |> Server_route.get Server_route.Always_public Authz_activation.invitation_path (page Auth_preview.invite_page t)
  |> Server_route.get Server_route.Always_public Login_routes.local_link_page_path (local_link_page t)
  |> Server_route.post access local_login_path (local_login t ~links ~base_path)
  |> Server_route.post access local_login_links_path (local_login_link t ~links ~base_path)
  |> Server_route.get access whoami_path (whoami t ~observer_cursor)
  |> Server_route.prefix_get access member_entry_prefix (member_access t ~base_path)
  |> Server_route.get access Login_member_routes.own_access_path (own_access t ~base_path)
  |> Server_route.post access Auth_preview.connect_path (connect t ~base_path)
  |> Server_route.post access Auth_preview.verify_path (verify t ~base_path)
  |> Server_route.get access Auth_preview_keeper.keepers_path (keepers t)
  |> Server_route.post access Auth_preview_keeper.keepers_path (make_keeper t ~base_path)
  |> Server_route.post access Auth_preview_keeper.assign_path (assign_keeper t)
  |> Server_route.post access Auth_preview_keeper.readers_path (readers_keeper t)
  |> Server_route.post access Auth_preview_keeper.turn_path (keeper_turn t ~env ~base_path)
  |> Server_route.get access Server_patch_plan_http.choices_path (patch_plan_choices t ~base_path)
  |> Server_route.post access Server_patch_plan_http.path
       (patch_plan t (Server_patch_plan_http.run ~env ~base_path))
  |> Server_route.post access Server_patch_plan_http.review_path
       (patch_plan t (Server_patch_plan_http.review ~base_path))
  |> Server_route.post access Server_patch_plan_http.rehearse_path
       (patch_plan t (Server_patch_plan_http.rehearse ~base_path))
  |> Server_route.post
       access
       Auth_preview_keeper.conversation_path
       (new_keeper_conversation t ~env ~base_path)
  |> Server_route.get access Auth_preview_keeper.conversation_path (keeper_conversation t ~base_path)
  |> Server_route.prefix_delete
       access
       Auth_preview_keeper.conversation_entry_prefix
       (delete_keeper_conversation t ~env ~base_path)
  |> Server_route.post access Server_key_account.path (register_key_account t ~base_path)
  |> Server_route.prefix_delete access Server_key_account.entry_prefix (remove_key_account t ~base_path)
  |> Server_route.prefix_put access Server_key_account.entry_prefix (replace_key_of_account t ~base_path)
  |> Server_route.prefix_get access Auth_preview.connect_prefix (login_status t ~base_path)
  |> Server_route.prefix_post access Auth_preview.connect_prefix (login_control t ~base_path)
  |> Server_route.post mcp_access Server_person_mcp.path (person_mcp t ~sw ~env ~base_path)
;;
