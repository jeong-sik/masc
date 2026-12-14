(* See the interface. *)

module P = Authz_principal_state
module R = Login_routes
module S = Authz_state

let path = "/api/v1/auth/members"
let refused status text = R.json status [ "error", `String text ]

let status_name = function
  | P.Active -> "active"
  | P.Disabled -> "disabled"
;;

(* Each kind of reduction of a principal is its own change in the store
   (Revoke for the end of an Admin assignment, Disable, Delete), and a change
   made again closes the holds of that change only, so the list names them. *)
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

let member state (user_id, (principal : P.principal)) =
  match Authz_external_identity.to_body principal.identity with
  | Error error -> Error error
  | Ok identity ->
    let role = role_of state user_id in
    Ok
      (`Assoc
          [ "user_id", `String (Authz_types.User_id.to_string user_id)
          ; "identity", Authz_body.to_yojson identity
          ; "role", `String (Authz_invite_event.role_label role)
          ; "status", `String (status_name principal.status)
          ; "held", `List (List.map (fun label -> `String label) (held state user_id))
          ])
;;

let list (t : R.t) request =
  match R.admin_reading t request with
  | Error answer -> answer
  | Ok state ->
    let rec members acc = function
      | [] -> Ok (List.rev acc)
      | one :: rest ->
        (match member state one with
         | Error error -> Error error
         | Ok json -> members (json :: acc) rest)
    in
    (match members [] (P.bindings state.S.principals) with
     | Error error -> refused R.Internal_error_500 ("an identity is not shown: " ^ Authz_body.error_to_string error)
     | Ok members -> R.json R.Ok_200 [ "members", `List members ])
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

let commit_error_status = function
  | Authz_zone.Refused refusal -> state_status refusal
  | Authz_zone.Record_not_built _ | Authz_zone.Log_holds_records _ -> R.Internal_error_500
  | Authz_zone.Store_stopped _
  | Authz_zone.Log_stopped _
  | Authz_zone.Uncertain _
  | Authz_zone.Store_holds_no_answer
  | Authz_zone.Store_entry_refused _
  | Authz_zone.Abort_not_confirmed _
  | Authz_zone.Settlement_not_written _
  | Authz_zone.Intent_not_written _
  | Authz_zone.Record_not_appended _
  | Authz_zone.Answer_not_written _ -> R.Service_unavailable_503
;;

let commit_failed error = refused (commit_error_status error) (Authz_zone.error_to_string error)

let is_acting_admin state user_id =
  let subject = Authz_records.Subject.Principal (Authz_types.Principal.Human user_id) in
  match P.is_admin state.S.principals user_id, S.revocation state subject with
  | true, Authz_records.Revocation_state.Not_pending -> true
  | false, (Authz_records.Revocation_state.Not_pending | Authz_records.Revocation_state.Pending)
  | true, Authz_records.Revocation_state.Pending -> false
;;

let with_admin_mutation (t : R.t) request f =
  match R.acting_reading t request with
  | Error answer -> answer
  | Ok ({ Authz_browser_session.user_id = admin; _ }, state) ->
    if is_acting_admin state admin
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
          ~on_ok:(fun () ->
            { R.status = R.No_content_204; headers = [ "cache-control", "no-store" ]; body = "" })))
;;

(* ---- what one person may do ---- *)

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

let permission_set_json state ~invite_role ~role user_id =
  match Authz_permission_set_state.held_by state.S.permission_sets user_id with
  | None -> `Null
  | Some permission_set_id ->
    let applied =
      match invite_role with
      | Authz_invite_event.Member -> true
      | Authz_invite_event.Admin | Authz_invite_event.Player -> false
    in
    let name, narrowed =
      match Authz_permission_set_state.find state.S.permission_sets permission_set_id with
      | Some { Authz_permission_set_state.definition; created_at_ms = _; revised_at_ms = _ } ->
        let cut =
          if applied
          then
            List.filter
              (fun permission ->
                not
                  (Authz_permission_set_event.Permissions.mem
                     permission
                     definition.permissions))
              (Masc_domain.permissions_for_role role)
          else []
        in
        Authz_permission_set_event.Name.to_string definition.name, cut
      | None ->
        let cut = if applied then Masc_domain.permissions_for_role role else [] in
        Authz_types.Permission_set_id.to_string permission_set_id, cut
    in
    `Assoc
      [ "permission_set_id", `String (Authz_types.Permission_set_id.to_string permission_set_id)
      ; "name", `String name
      ; "applied", `Bool applied
      ; ( "narrowed_permissions"
        , `List
            (List.map
               (fun permission -> `String (Masc_domain.permission_to_string permission))
               narrowed) )
      ]
;;

let effect_names effects =
  `List
    (List.map
       (fun effect_ -> `String (Authz_types.Effect.to_string effect_))
       (Authz_types.Effect.Set.elements effects))
;;

let runtime_rows state user_id =
  List.map
    (fun (runtime_id, (runtime : Authz_runtime_state.runtime)) ->
      `Assoc
        [ "runtime_id", `String (Authz_types.Runtime_id.to_string runtime_id)
        ; ( "provider_account_id"
          , `String (Authz_types.Provider_account_id.to_string runtime.provider_account_id) )
        ; "effects", effect_names runtime.self_effects
        ])
    (Authz_runtime_state.owned_by state.S.runtimes user_id)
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

(* A PAT acts until it is revoked or its deadline passes. *)
let open_pats state user_id ~now_ms =
  List.length
    (List.filter
       (fun ((_ : Authz_types.Pat_id.t), (pat : Authz_pat_state.pat)) ->
         match pat.status, pat.expires_at_ms with
         | Authz_pat_state.Revoked, (None | Some _) -> false
         | Authz_pat_state.Open, None -> true
         | Authz_pat_state.Open, Some deadline -> now_ms < deadline)
       (Authz_pat_state.of_user state.S.pats user_id))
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
  `Assoc
    ([ "name", `String tool_name; "answer", `String answer; "permission", permission ] @ set_field)
;;

let access (t : R.t) request ~user_id ~tool =
  match R.admin_reading t request with
  | Error answer -> answer
  | Ok state ->
    with_target_user_id user_id (fun user_id ->
      match P.find state.S.principals user_id with
      | None -> refused R.Not_found_404 "no such member"
      | Some (principal : P.principal) ->
        let invite_role = role_of state user_id in
        let role = tool_role invite_role in
        let narrowing =
          Auth.narrowing_of_principal state (Authz_types.Principal.Human user_id)
        in
        let held = held state user_id in
        let acts =
          match principal.status, held with
          | P.Active, [] -> true
          | P.Active, _ :: _ | P.Disabled, ([] | _ :: _) -> false
        in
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
           ; "held", `List (List.map (fun label -> `String label) held)
           ; "acts", `Bool acts
           ; "permission_set", permission_set_json state ~invite_role ~role user_id
           ; "permissions", `List (permission_rows ~role ~narrowing)
           ; "runtimes", `List (runtime_rows state user_id)
           ; "keepers", `List (keeper_rows state user_id)
           ; "open_pats", `Int (open_pats state user_id ~now_ms:(R.ms_of (t.R.now ())))
           ]
           @ tool_field))
;;
