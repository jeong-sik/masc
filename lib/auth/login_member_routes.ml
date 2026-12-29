(* See the interface. *)

module P = Authz_principal_state
module R = Login_routes
module S = Authz_state

open Result.Syntax
let path = "/api/v1/auth/members"
let own_access_path = "/api/v1/auth/access"
let refused status text = R.json status [ "error", `String text ]

let status_name = function
  | P.Active -> "active"
  | P.Disabled -> "disabled"
;;

(* Each kind of reduction of a principal is its own change in the store
   (Revoke for the end of an Admin assignment, Disable, Delete, Policy_revoke
   for the attachment of a permission set), and a change made again closes the
   holds of that change only, so the list names them. *)
let held state user_id =
  let subject = Authz_records.Subject.Principal (Authz_types.Principal.Human user_id) in
  List.sort_uniq
    String.compare
    (List.filter_map
       (fun (held : S.held) ->
         if Authz_records.Subject.equal held.subject subject
         then Some (Authz_external_store.Change.authz_event_label held.event)
         else None)
       state.S.revocation_pending)
;;

let role_of state user_id =
  if P.has_admin_assignment state.S.principals user_id
  then Authz_invite_event.Admin
  else if P.has_player_assignment state.S.principals user_id
  then Authz_invite_event.Player
  else Authz_invite_event.Member
;;

let named state (user_id, (principal : P.principal)) =
  Result.map
    (fun identity ->
      [ "user_id", `String (Authz_types.User_id.to_string user_id)
      ; "identity", Authz_body.to_yojson identity
      ; "role", `String (Authz_invite_event.role_label (role_of state user_id))
      ])
    (Authz_external_identity.to_body principal.identity)
;;

(* What the admission of a person spent, and the Admin who wrote it, or [None]
   for the local operator. An admission through an invitation also spends the
   open allowlist entry of the identity, so the invitation is read first: it is
   the way the person came in. *)
let way_in state user_id =
  match Authz_invite_state.find_consumed_by state.S.invites user_id with
  | Some (invite_id, (invitation : Authz_invite_state.invitation)) ->
    let let_in_by =
      match invitation.issuer with
      | Authz_invite_state.Local_operator_issued -> None
      | Authz_invite_state.Admin_issued issuer -> Some issuer
    in
    Some
      ( `Assoc
          [ "kind", `String "invitation"
          ; "invite_id", `String (Authz_types.Invite_id.to_string invite_id)
          ]
      , let_in_by )
  | None ->
    Option.map
      (fun (registration_id, (registration : Authz_registration_state.registration)) ->
        ( `Assoc
            [ "kind", `String "allowlist"
            ; "registration_id", `String (Authz_types.Registration_id.to_string registration_id)
            ]
        , Some registration.registrar ))
      (Authz_registration_state.find_consumed_by state.S.registrations user_id)
;;

(* The table of uses forgets a sign-in that ended, so [None] says that no use is
   known and not that there was none. *)
let last_used_at_ms zone state user_id =
  let uses = Authz_zone.uses zone in
  let credentials =
    List.map
      (fun (session_id, (_ : Authz_session_state.session)) -> Authz_credential_use.Session session_id)
      (Authz_session_state.of_user state.S.sessions user_id)
    @ List.map
        (fun (pat_id, (_ : Authz_pat_state.pat)) -> Authz_credential_use.Pat pat_id)
        (Authz_pat_state.of_user state.S.pats user_id)
  in
  match
    List.filter_map
      (fun credential ->
        Option.map
          (fun (use : Authz_credential_use.use) -> use.at_ms)
          (Authz_credential_use.find uses credential))
      credentials
  with
  | [] -> None
  | first :: rest -> Some (List.fold_left Int.max first rest)
;;

let member zone state ((user_id, (principal : P.principal)) as person) =
  let* who =
    Result.map_error
      (fun error -> "an identity is not written: " ^ Authz_body.error_to_string error)
      (named state person)
  in
  (* One record admits a person: it gives them the time they joined and spends
     what let them in. A person without either is a state no log adds up to. *)
  let no_admission =
    Printf.sprintf "the admission of %s is not known" (Authz_types.User_id.to_string user_id)
  in
  let* joined_at_ms =
    Option.to_result ~none:no_admission (P.joined_at_ms state.S.principals user_id)
  in
  let* joined_through, let_in_by = Option.to_result ~none:no_admission (way_in state user_id) in
  Ok
    (`Assoc
        (who
         @ [ "status", `String (status_name principal.status)
           ; "held", Json_encode.string_list (held state user_id)
           ; "joined_at_ms", `Int joined_at_ms
           ; "joined_through", joined_through
           ; ( "let_in_by"
             , Json_encode.string_opt (Option.map Authz_types.User_id.to_string let_in_by) )
           ; "last_used_at_ms", Json_encode.int_opt (last_used_at_ms zone state user_id)
           ]))
;;

let list (t : R.t) request =
  match R.admin_reading t request with
  | Error answer -> answer
  | Ok state ->
    (match Masc_result_list.map (member t.R.zone state) (P.bindings state.S.principals) with
     | Error text -> refused R.Internal_error_500 ("a member is not shown: " ^ text)
     | Ok members ->
       R.json
         R.Ok_200
         [ Login_credential_answers.recorded_since t.R.zone; "members", `List members ])
;;

let revoke_admin_shape =
  {|The body is {"cause": "security_incident"} or {"cause": "operational"}.|}
;;

let cause_of_body body =
  match Yojson.Safe.from_string body with
  | exception Yojson.Json_error (_ : string) -> Error revoke_admin_shape
  | `Assoc [ ("cause", `String label) ] ->
    Option.to_result ~none:revoke_admin_shape (Authz_admin_event.cause_of_label label)
  | _ -> Error revoke_admin_shape
;;

let principal_status = function
  | P.Writer_is_not_an_admin (_ : Authz_records.Author.t) -> R.Forbidden_403
  | P.No_principal (_ : Authz_types.User_id.t) -> R.Not_found_404
  | P.Already_disabled (_ : Authz_types.User_id.t)
  | P.Not_disabled (_ : Authz_types.User_id.t)
  | P.Identity_differs { user_id = _; identity = _ }
  | P.Would_leave_no_admin (_ : Authz_types.User_id.t) -> R.Conflict_409
;;

let grant_status = function
  | P.Granter_is_not_an_admin (_ : Authz_records.Author.t) -> R.Forbidden_403
  | P.No_principal_to_grant (_ : Authz_types.User_id.t) -> R.Not_found_404
  | P.Grantee_held (_ : Authz_types.User_id.t)
  | P.Grantee_disabled (_ : Authz_types.User_id.t)
  | P.Grantee_is_player (_ : Authz_types.User_id.t)
  | P.Already_an_admin (_ : Authz_types.User_id.t) -> R.Conflict_409
;;

let revocation_status = function
  | P.Revoker_is_not_an_admin (_ : Authz_records.Author.t) -> R.Forbidden_403
  | P.Not_an_admin (_ : Authz_types.User_id.t) | P.Last_admin (_ : Authz_types.User_id.t) ->
    R.Conflict_409
;;

let state_status = function
  | S.Principal_event refusal -> principal_status refusal
  | S.Admin_assignment refusal -> revocation_status refusal
  | S.Admin_grant refusal -> grant_status refusal
  | S.Author_inactive (_ : Authz_types.User_id.t)
  | S.Revocation_pending (_ : Authz_records.Subject.t) -> R.Forbidden_403
  | S.Before_bootstrap (_ : Authz_record.Kind.t)
  | S.Accounts_off (_ : Authz_record.Kind.t) -> R.Service_unavailable_503
  | S.Mode_event_unreadable _
  | S.Mode _
  | S.Invite_unreadable _
  | S.Invite _
  | S.Admission_unreadable _
  | S.Admission _
  | S.Admin_assignment_unreadable _
  | S.Principal_unreadable _
  | S.Kind_not_read _
  | S.Admission_behind_log _
  | S.Closes_without_reduction
  | S.Closes_not_held _
  | S.Cancel_unreadable _
  | S.Canceller_is_not_an_admin _
  | S.Cancel_not_held _
  | S.Cancel_subject_differs _
  | S.Canceller_owns_the_subject _
  | S.Cancel_owner_unknown _
  | S.Registration_unreadable _
  | S.Registration _
  | S.Session_unreadable _
  | S.Session _
  | S.Slack_link_unreadable _
  | S.Slack_link _
  | S.Slack_guest_unreadable _
  | S.Slack_guest _
  | S.Pat_unreadable _
  | S.Pat _
  | S.Service_credential_unreadable _
  | S.Service_credential _
  | S.Player_credential_unreadable _
  | S.Player_credential _
  | S.Provider_account_unreadable _
  | S.Provider_account _
  | S.Runtime_unreadable _
  | S.Runtime _
  | S.Runtime_grant_unreadable _
  | S.Runtime_grant _
  | S.Permission_revocation_unreadable _
  | S.Permission_revocation _
  | S.Keeper_unreadable _
  | S.Keeper _
  | S.Purge_unreadable _
  | S.Permission_set_unreadable _
  | S.Permission_set_attachment_unreadable _
  | S.Permission_set _
  | S.Purge _ -> R.Internal_error_500
;;

let commit_error_status error =
  match Authz_write.zone_cause error with
  | Authz_write.State_refused refusal -> state_status refusal
  | Authz_write.Not_built -> R.Internal_error_500
  | Authz_write.Zone_unavailable -> R.Service_unavailable_503
;;

let commit_failed error = refused (commit_error_status error) (Authz_zone.error_to_string error)

let with_admin_mutation (t : R.t) request f =
  match R.acting_reading t request with
  | Error answer -> answer
  | Ok ({ Authz_browser_session.user_id = admin; _ }, state) ->
    if S.acts_as_admin state admin
    then f ~admin ~state
    else refused R.Forbidden_403 "only an active Admin may manage members"
;;

let with_target_user_id user_id f =
  match Authz_types.User_id.of_string user_id with
  | Error error ->
    refused R.Bad_request_400 ("the user id is refused: " ^ Authz_id.error_to_string error)
  | Ok target_id -> f target_id
;;

let commit_record (t : R.t) ~admin ~kind ~body_result ~on_ok =
  match body_result with
  | Error error ->
    refused
      R.Internal_error_500
      ("the member lifecycle body was not built: " ^ Authz_body.error_to_string error)
  | Ok body ->
    let draft =
      { Authz_zone.author = Authz_records.Author.Authenticated (Authz_types.Principal.Human admin)
      ; kind
      ; body
      }
    in
    (match Authz_zone.commit t.R.zone draft with
     | Error error -> commit_failed error
     | Ok (_ : Authz_zone.committed) -> on_ok ())
;;

let disable (t : R.t) request ~user_id =
  with_admin_mutation t request (fun ~admin ~state:(_ : S.t) ->
    with_target_user_id user_id (fun target_id ->
      commit_record
        t
        ~admin
        ~kind:Authz_record.Kind.Principal
        ~body_result:(Authz_principal_event.to_body (Authz_principal_event.Disabled { user_id = target_id }))
        ~on_ok:(fun () ->
          R.json
            R.Ok_200
            [ "user_id", `String (Authz_types.User_id.to_string target_id)
            ; "status", `String (status_name P.Disabled)
            ])))
;;

let enable (t : R.t) request ~user_id =
  with_admin_mutation t request (fun ~admin ~state:(_ : S.t) ->
    with_target_user_id user_id (fun target_id ->
      commit_record
        t
        ~admin
        ~kind:Authz_record.Kind.Principal
        ~body_result:(Authz_principal_event.to_body (Authz_principal_event.Enabled { user_id = target_id }))
        ~on_ok:(fun () ->
          R.json
            R.Ok_200
            [ "user_id", `String (Authz_types.User_id.to_string target_id)
            ; "status", `String (status_name P.Active)
            ])))
;;

let grant_admin (t : R.t) request ~user_id =
  with_admin_mutation t request (fun ~admin ~state:(_ : S.t) ->
    with_target_user_id user_id (fun target_id ->
      commit_record
        t
        ~admin
        ~kind:Authz_record.Kind.Admin_assignment
        ~body_result:(Authz_admin_event.to_body (Authz_admin_event.Granted { user_id = target_id }))
        ~on_ok:(fun () ->
          R.json
            R.Ok_200
            [ "user_id", `String (Authz_types.User_id.to_string target_id)
            ; "role", `String (Authz_invite_event.role_label Authz_invite_event.Admin)
            ])))
;;

let revoke_admin (t : R.t) request ~user_id ~body =
  with_admin_mutation t request (fun ~admin ~state:(_ : S.t) ->
    with_target_user_id user_id (fun target_id ->
      match cause_of_body body with
      | Error text -> refused R.Bad_request_400 text
      | Ok cause ->
        commit_record
          t
          ~admin
          ~kind:Authz_record.Kind.Admin_assignment
          ~body_result:
            (Authz_admin_event.to_body (Authz_admin_event.Revoked { user_id = target_id; cause }))
          ~on_ok:(fun () ->
            R.json
              R.Ok_200
              [ "user_id", `String (Authz_types.User_id.to_string target_id)
              ; "role", `String (Authz_invite_event.role_label Authz_invite_event.Member)
              ; "cause", `String (Authz_admin_event.cause_label cause)
              ])))
;;

let delete (t : R.t) request ~user_id =
  with_admin_mutation t request (fun ~admin ~state ->
    with_target_user_id user_id (fun target_id ->
      match P.find state.S.principals target_id with
      | None ->
        refused
          R.Not_found_404
          (Printf.sprintf "principal %s is not found" (Authz_types.User_id.to_string target_id))
      | Some (principal : P.principal) ->
        commit_record
          t
          ~admin
          ~kind:Authz_record.Kind.Principal
          ~body_result:
            (Authz_principal_event.to_body
               (Authz_principal_event.Deleted
                  { user_id = target_id; identity = principal.identity }))
          ~on_ok:(fun () -> R.no_content)))
;;

(* ---- what one person may do and holds ---- *)

let tool_role = function
  | Authz_invite_event.Admin -> Masc_domain.Admin
  | Authz_invite_event.Member -> Masc_domain.Worker
  | Authz_invite_event.Player -> Masc_domain.Player
;;

(* The catalog tools that need [permission], sorted. A tool the catalog
   names without metadata needs nothing it can show and is left out. *)
let tools_needing permission =
  List.filter
    (fun name ->
      match Tool_catalog.registered_metadata name with
      | None -> false
      | Some (metadata : Tool_catalog.metadata) ->
        String.equal
          (Masc_domain.permission_to_string metadata.required_permission)
          (Masc_domain.permission_to_string permission))
    (Tool_catalog.known_names ())
;;

let permission_rows ~role ~narrowing =
  List.map
    (fun permission ->
      let held =
        match Auth.check_permission ~role ~narrowing ~permission with
        | Auth.Permission_allowed -> true
        | Auth.Permission_outside_role | Auth.Permission_outside_set _ -> false
      in
      `Assoc
        [ "name", `String (Masc_domain.permission_to_string permission)
        ; "held", `Bool held
        ; "tools", `List (List.map (fun name -> `String name) (tools_needing permission))
        ])
    Masc_domain.all_of_permission
;;

let narrowed_permissions ~role = function
  | Auth.Unnarrowed -> []
  | Auth.Narrowed_by { permissions; name = _; permission_set_id = _ } ->
    List.filter_map
      (fun permission ->
        if Authz_permission_set_event.Permissions.mem permission permissions
        then None
        else Some (Masc_domain.permission_to_string permission))
      (Masc_domain.permissions_for_role role)
;;

(* What the set cuts is read off [narrowing], which the requests of the person
   are judged with. An Admin and a Player are not narrowed by a set they hold. *)
let permission_set_json state ~role ~narrowing user_id =
  match Authz_permission_set_state.held_by state.S.permission_sets user_id with
  | None -> `Null
  | Some permission_set_id ->
    let name =
      match Authz_permission_set_state.find state.S.permission_sets permission_set_id with
      | Some { Authz_permission_set_state.definition; created_at_ms = _; revised_at_ms = _ } ->
        Authz_permission_set_event.Name.to_string definition.name
      | None -> Authz_types.Permission_set_id.to_string permission_set_id
    in
    let applied =
      match narrowing with
      | Auth.Unnarrowed -> false
      | Auth.Narrowed_by { permissions = _; name = _; permission_set_id = _ } -> true
    in
    `Assoc
      [ "permission_set_id", `String (Authz_types.Permission_set_id.to_string permission_set_id)
      ; "name", `String name
      ; "applied", `Bool applied
      ; "narrowed_permissions", Json_encode.string_list (narrowed_permissions ~role narrowing)
      ]
;;

(* The Runtimes and the effects that the set of the person leaves to a turn of
   theirs ({!Authz_decision}). While a revision of the set was given up every turn
   on it is refused, so no effect is left, as {!Auth.narrowing_of_principal}
   leaves no permission. *)
let scope_left state = function
  | Auth.Unnarrowed ->
    { Authz_permission_set_event.runtimes = Authz_types.Runtime_scope.all
    ; allowed_effects = Authz_types.Effect_scope.all
    }
  | Auth.Narrowed_by { permission_set_id; permissions = _; name = _ } ->
    (match Authz_permission_set_state.find state.S.permission_sets permission_set_id with
     | None ->
       { Authz_permission_set_event.runtimes = Authz_types.Runtime_scope.empty
       ; allowed_effects = Authz_types.Effect_scope.empty
       }
     | Some { Authz_permission_set_state.definition; created_at_ms = _; revised_at_ms = _ } ->
       if S.is_held state (Authz_records.Subject.Permission_set permission_set_id)
       then { definition.scope with allowed_effects = Authz_types.Effect_scope.empty }
       else definition.scope)
;;

let effect_names effects =
  `List
    (List.map
       (fun effect_ -> `String (Authz_types.Effect.to_string effect_))
       (Authz_types.Effect.Set.elements effects))
;;

(* What the person can spend on a Runtime out of [granted], the effects of their
   grant on it. A Runtime whose provider account nothing spends gives none. *)
let use_fields
      state
      ~(left : Authz_permission_set_event.scope)
      ~runtime_id
      ~(runtime : Authz_runtime_state.runtime)
      granted
  =
  if not (Authz_types.Runtime_scope.mem runtime_id left.runtimes)
  then [ "effects", effect_names Authz_types.Effect.Set.empty; "outside_permission_set", `Bool true ]
  else (
    let effects =
      match
        Authz_provider_account.availability state ~user_id:runtime.owner runtime.provider_account_id
      with
      | Error (_ : Authz_provider_account.unavailable) -> Authz_types.Effect.Set.empty
      | Ok () ->
        Authz_types.Effect.Set.filter
          (fun effect_ -> Authz_types.Effect_scope.mem effect_ left.allowed_effects)
          granted
    in
    [ "effects", effect_names effects ])
;;

(* [expires_at_ms] of a loan in force, and [None] for a grant that lends nothing:
   one that ended, one whose revocation was given up, and the grant an owner has on
   their own Runtime. *)
let loan_end state ~now_ms (grant : Authz_records.Runtime_grant.t) =
  match grant.status, grant.kind with
  | Authz_records.Grant_status.Active, Authz_records.Runtime_grant.Delegated { expires_at } ->
    let now_s = Float.of_int now_ms /. 1000. in
    if
      Option.exists (fun deadline -> now_s >= deadline) expires_at
      || S.is_held state (Authz_records.Subject.Grant grant.id)
    then None
    else
      Some
        (Json_encode.int_opt
           (Option.map (fun deadline -> Float.to_int (Float.round (deadline *. 1000.))) expires_at))
  | Authz_records.Grant_status.Active, Authz_records.Runtime_grant.Self
  | ( (Authz_records.Grant_status.Revoked | Authz_records.Grant_status.Purged)
    , (Authz_records.Runtime_grant.Self | Authz_records.Runtime_grant.Delegated { expires_at = _ }) )
    -> None
;;

(* A deletion writes no revocation of what was lent to the person, and no one
   joins under their id again, so a loan to a deleted person is over. *)
let lent_to state ~now_ms runtime_id =
  List.filter_map
    (fun (grant_id, (grant : Authz_records.Runtime_grant.t)) ->
      match grant.grantee with
      | Authz_types.Principal.Service (_ : Authz_types.Service_id.t) -> None
      | Authz_types.Principal.Human borrower ->
        if Option.is_none (P.find state.S.principals borrower)
        then None
        else
          Option.map
            (fun expires_at_ms ->
              `Assoc
                [ "grant_id", `String (Authz_types.Grant_id.to_string grant_id)
                ; "user_id", `String (Authz_types.User_id.to_string borrower)
                ; "effects", effect_names grant.allowed_effects
                ; "expires_at_ms", expires_at_ms
                ])
            (loan_end state ~now_ms grant))
    (Authz_runtime_grant_state.of_runtime state.S.runtime_grants runtime_id)
;;

let runtime_rows state ~left ~now_ms user_id =
  List.map
    (fun (runtime_id, (runtime : Authz_runtime_state.runtime)) ->
      `Assoc
        ([ "runtime_id", `String (Authz_types.Runtime_id.to_string runtime_id)
         ; ( "provider_account_id"
           , `String (Authz_types.Provider_account_id.to_string runtime.provider_account_id) )
         ]
         @ use_fields state ~left ~runtime_id ~runtime runtime.self_effects
         @ [ "lent_to", `List (lent_to state ~now_ms runtime_id) ]))
    (Authz_runtime_state.owned_by state.S.runtimes user_id)
;;

(* {!Authz_decision} asks the owner of a Runtime to act for every turn on it, so
   a lender who does not act lends nothing now. *)
let borrowed_rows state ~left ~now_ms user_id =
  let grantee = Authz_types.Principal.Human user_id in
  let from_lender lender =
    List.filter_map
      (fun (runtime_id, (runtime : Authz_runtime_state.runtime)) ->
        Option.bind
          (Authz_runtime_grant_state.find_for state.S.runtime_grants ~grantee ~runtime_id)
          (fun (grant : Authz_records.Runtime_grant.t) ->
            Option.map
              (fun expires_at_ms ->
                `Assoc
                  ([ "runtime_id", `String (Authz_types.Runtime_id.to_string runtime_id)
                   ; "lender", `String (Authz_types.User_id.to_string lender)
                   ]
                   @ use_fields state ~left ~runtime_id ~runtime grant.allowed_effects
                   @ [ "expires_at_ms", expires_at_ms ]))
              (loan_end state ~now_ms grant)))
      (Authz_runtime_state.owned_by state.S.runtimes lender)
  in
  List.map fst (P.bindings state.S.principals)
  |> List.filter (S.acts state)
  |> List.concat_map from_lender
;;

(* How far the removal of an account got, and [None] once it went through:
   nothing of the account is left then, and only its records stay in the log. *)
let removal_shown state ~owner provider_account_id =
  match S.account_removal state ~owner provider_account_id with
  | S.Removal_not_begun -> Some `Null
  | S.Removal_start_given_up -> Some (`String "start_given_up")
  | S.Removal_stayed Authz_purge_event.Key_not_removed -> Some (`String "key_not_removed")
  | S.Removal_stayed Authz_purge_event.Home_not_removed -> Some (`String "home_not_removed")
  | S.Removal_begun ->
    (match
       Authz_purge_state.find_account
         state.S.purges
         { Authz_purge_event.owner; provider_account_id }
     with
     | Some Authz_purge_state.Account_purged -> None
     | Some (Authz_purge_state.Account_pending | Authz_purge_state.Account_failed { failed_stage = _ })
     | None -> Some (`String "begun"))
;;

let provider_account_rows state user_id =
  let row provider_account_id (account : Authz_provider_account_state.account) removal =
    let kind, integration_id =
      match account.kind with
      | Authz_provider_account_state.Login { integration_id } -> "login", integration_id
      | Authz_provider_account_state.Key { integration_id; generation = _ } -> "key", integration_id
    in
    `Assoc
      [ ( "provider_account_id"
        , `String (Authz_types.Provider_account_id.to_string provider_account_id) )
      ; "kind", `String kind
      ; "integration_id", `String (Authz_types.Integration_id.to_string integration_id)
      ; "removal", removal
      ]
  in
  List.filter_map
    (fun provider_account_id ->
      Option.bind
        (Authz_provider_account_state.find state.S.provider_accounts provider_account_id)
        (fun account ->
          Option.map
            (row provider_account_id account)
            (removal_shown state ~owner:user_id provider_account_id)))
    (Authz_provider_account.owned state user_id)
;;

let keeper_rows state user_id =
  List.map
    (fun ((_ : Authz_types.Keeper_id.t), (keeper : Authz_keeper_state.keeper)) ->
      `Assoc
        [ "engine_name", `String (Authz_types.Engine_name.to_string keeper.engine_name)
        ; ( "runtime_id"
          , match keeper.runtime with
            | None -> `Null
            | Some runtime_id -> `String (Authz_types.Runtime_id.to_string runtime_id) )
        ])
    (Authz_keeper_state.owned_by state.S.keepers user_id)
;;

let open_pats state user_id ~now_ms =
  List.length (Authz_pat_state.active_of_user state.S.pats user_id ~now_ms)
;;

(* A Slack account acts as the person while the person acts and no unlink of it
   was given up ({!Authz_slack_link.owner}). *)
let slack_accounts state user_id =
  if S.acts state user_id
  then
    List.length
      (List.filter
         (fun (link_id, (_ : Authz_slack_link_state.link)) ->
           not (S.is_held state (Authz_records.Subject.Slack_link link_id)))
         (S.slack_links_of state user_id))
  else 0
;;

(* The Slack app of a Keeper lets nobody in without the person who registered it,
   so its guests stand with that person: the owner of a person's Keeper, and an
   Admin for an Operator Keeper. [S.slack_owner] gives no registration of a person
   who does not act, so none is counted for them. *)
let slack_guests state user_id =
  List.filter_map
    (fun engine_name ->
      match S.slack_owner state engine_name with
      | Some ((_ : Authz_slack_link_state.binding), (account : Authz_slack_link_state.link))
        when Authz_types.User_id.equal account.owner user_id ->
        (match
           List.filter
             (fun (guest : Authz_slack_guest.guest) -> guest.admitted)
             (Authz_slack_guest.guests state ~engine_name)
         with
         | [] -> None
         | _ :: _ as admitted ->
           Some
             (`Assoc
                 [ "keeper", `String (Authz_types.Engine_name.to_string engine_name)
                 ; "guests", `Int (List.length admitted)
                 ]))
      | Some ((_ : Authz_slack_link_state.binding), (_ : Authz_slack_link_state.link)) | None -> None)
    (S.keepers_with_slack_guests state)
;;

(* The invitations of the person that {!Login_invite_routes.list} calls ["open"].
   No one joins before the latest record of the log, whatever the clock says. *)
let open_invitations state user_id ~now_ms =
  let joins_at_ms = Option.fold ~none:now_ms ~some:(Int.max now_ms) state.S.latest_at_ms in
  let lets_in (invite_id, (invitation : Authz_invite_state.invitation)) =
    match invitation.status, invitation.issuer with
    | Authz_invite_state.Open, Authz_invite_state.Admin_issued issuer ->
      Authz_types.User_id.equal issuer user_id
      && joins_at_ms < invitation.expires_at_ms
      && S.issuer_acts state invitation
      && not (S.is_held state (Authz_records.Subject.Invite invite_id))
    | Authz_invite_state.Open, Authz_invite_state.Local_operator_issued
    | ( ( Authz_invite_state.Cut_off
        | Authz_invite_state.Revoked
        | Authz_invite_state.Consumed (_ : Authz_types.User_id.t) )
      , ( Authz_invite_state.Local_operator_issued
        | Authz_invite_state.Admin_issued (_ : Authz_types.User_id.t) ) ) -> false
  in
  List.length (List.filter lets_in (Authz_invite_state.bindings state.S.invites))
;;

(* The allowlist entries of the person that {!Login_allowlist_routes.list} calls
   ["open"]. An entry names who joins through it, so it stays open when the Admin
   who wrote it is gone. *)
let open_registrations state user_id =
  let lets_in (registration_id, (registration : Authz_registration_state.registration)) =
    match registration.status with
    | Authz_registration_state.Open ->
      Authz_types.User_id.equal registration.registrar user_id
      && not (S.is_held state (Authz_records.Subject.Registration registration_id))
    | Authz_registration_state.Removed
    | Authz_registration_state.Consumed (_ : Authz_types.User_id.t) -> false
  in
  List.length (List.filter lets_in (Authz_registration_state.bindings state.S.registrations))
;;

(* What a tool asks of the Keeper a call is for, when a browser session of a
   person with this role makes the call. [Keeper_access.check], which judges the
   call, stands above this library, so its rules are said again here, and
   test_login_member_routes.ml holds the two against each other. *)
let keeper_asked ~role = function
  | Keeper_access_scope.No_keeper -> "none"
  | Keeper_access_scope.Own_keepers -> "own_keeper"
  | Keeper_access_scope.Carries_keepers -> "readable_keeper"
  | Keeper_access_scope.Resolves_keeper -> "resolved_keeper"
  | Keeper_access_scope.Names_keeper { scope; argument = _ }
  | Keeper_access_scope.Names_keeper_or_agent { scope; argument = _ }
  | Keeper_access_scope.Names_keeper_maybe_unregistered { scope; argument = _; allowed_by = _ } ->
    (match scope, role with
     | ( Keeper_access_scope.Private_read
       , (Masc_domain.Admin | Masc_domain.Worker | Masc_domain.Player) ) -> "readable_keeper"
     | Keeper_access_scope.Private_mutate, Masc_domain.Admin -> "own_or_operator_keeper"
     | Keeper_access_scope.Sandbox_or_stop, Masc_domain.Admin -> "any_keeper"
     | ( (Keeper_access_scope.Private_mutate | Keeper_access_scope.Sandbox_or_stop)
       , (Masc_domain.Worker | Masc_domain.Player) ) -> "own_keeper"
     | ( Keeper_access_scope.Operator_admin
       , (Masc_domain.Admin | Masc_domain.Worker | Masc_domain.Player) ) ->
       "operator_keeper_admin_session")
;;

let tool_answer ~acts ~role ~narrowing tool_name =
  let answer, permission, set_field =
    match acts, Auth.tool_access ~role ~narrowing ~tool_name with
    | ( false
      , ( Auth.Tool_in_role permission
        | Auth.Tool_outside_role permission
        | Auth.Tool_outside_permission_set { permission; permission_set_name = _ } ) ) ->
      "not_acting", `String (Masc_domain.permission_to_string permission), []
    | false, Auth.Tool_unregistered -> "not_acting", `Null, []
    | true, Auth.Tool_in_role permission ->
      "allowed", `String (Masc_domain.permission_to_string permission), []
    | true, Auth.Tool_outside_role permission ->
      "outside_role", `String (Masc_domain.permission_to_string permission), []
    | true, Auth.Tool_outside_permission_set { permission; permission_set_name } ->
      ( "outside_permission_set"
      , `String (Masc_domain.permission_to_string permission)
      , [ "permission_set_name", `String permission_set_name ] )
    | true, Auth.Tool_unregistered -> "unregistered", `Null, []
  in
  let keeper =
    Json_encode.string_opt (Option.map (keeper_asked ~role) (Tool_catalog.keeper_column tool_name))
  in
  `Assoc
    ([ "name", `String tool_name; "answer", `String answer; "permission", permission ]
     @ set_field
     @ [ "keeper", keeper ])
;;

(* {!access} and {!own_access} are this one answer: what an Admin reads of a
   person is what the person reads of themselves. *)
let answer_about (t : R.t) state ~patches ~tool user_id =
  match P.find state.S.principals user_id with
  | None -> refused R.Not_found_404 "no such member"
  | Some (principal : P.principal) ->
    let now_ms = R.ms_of (t.R.now ()) in
    let invite_role = role_of state user_id in
    let role = tool_role invite_role in
    let narrowing = Auth.narrowing_of_principal state (Authz_types.Principal.Human user_id) in
    let left = scope_left state narrowing in
    let acts = S.acts state user_id in
    let tool_field =
      match tool with
      | None -> []
      | Some tool_name -> [ "tool", tool_answer ~acts ~role ~narrowing tool_name ]
    in
    R.json
      R.Ok_200
      ([ "user_id", `String (Authz_types.User_id.to_string user_id)
       ; "role", `String (Authz_invite_event.role_label invite_role)
       ; "status", `String (status_name principal.status)
       ; "held", Json_encode.string_list (held state user_id)
       ; "acts", `Bool acts
       ; "world_access", World_access.for_browser ~acts ~role ~narrowing
       ; "permission_set", permission_set_json state ~role ~narrowing user_id
       ; "permissions", `List (permission_rows ~role ~narrowing)
       ; "runtimes", `List (runtime_rows state ~left ~now_ms user_id)
       ; "borrowed_runtimes", `List (borrowed_rows state ~left ~now_ms user_id)
       ; "provider_accounts", `List (provider_account_rows state user_id)
       ; "keepers", `List (keeper_rows state user_id)
       ; "open_pats", `Int (open_pats state user_id ~now_ms)
       ; "slack_accounts", `Int (slack_accounts state user_id)
       ; "slack_guests", `List (slack_guests state user_id)
       ; "open_invitations", `Int (open_invitations state user_id ~now_ms)
       ; "open_registrations", `Int (open_registrations state user_id)
       ; "patches", Json_encode.option Json_encode.string_list (patches user_id)
       ]
       @ tool_field)
;;

let access (t : R.t) request ~patches ~user_id ~tool =
  match R.admin_reading t request with
  | Error answer -> answer
  | Ok state -> with_target_user_id user_id (answer_about t state ~patches ~tool)
;;

let own_access ?(expected_user = R.expected_user_of_values []) (t : R.t) request ~patches ~tool =
  let read =
    let* ({ Authz_browser_session.user_id; _ }, state) = R.acting_reading t request in
    let* () = R.require_expected_user expected_user user_id in
    Ok (user_id, state)
  in
  match read with
  | Error answer -> answer
  | Ok (user_id, state) -> answer_about t state ~patches ~tool user_id
;;
