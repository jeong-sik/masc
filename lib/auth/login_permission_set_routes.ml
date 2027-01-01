(* See the interface. *)

module E = Authz_permission_set_event
module Pss = Authz_permission_set_state
module R = Login_routes
module S = Authz_state

open Result.Syntax
let path = "/api/v1/auth/permission-sets"
let refused status text = R.json status [ "error", `String text ]

let with_admin_mutation (t : R.t) request f =
  match R.acting_reading t request with
  | Error answer -> answer
  | Ok ({ Authz_browser_session.user_id = admin; _ }, state) ->
    if S.acts_as_admin state admin
    then f ~admin
    else refused R.Forbidden_403 "only an active Admin may manage permission sets"
;;

let permissions_of_body = function
  | Authz_body.List items ->
    let rec read acc = function
      | [] -> Ok (List.rev acc)
      | item :: rest ->
        (match Authz_body.string_value item with
         | None -> Error "permissions must be a list of permission names"
         | Some label ->
           (match Masc_domain.permission_of_string label with
            | Some permission -> read (permission :: acc) rest
            | None -> Error (Printf.sprintf "%S is not a permission" label)))
    in
    let* parsed = read [] items in
    let canonical = E.Permissions.of_list parsed in
    if List.length parsed = List.length (E.Permissions.to_list canonical)
    then Ok canonical
    else Error "permissions cannot repeat"
  | Authz_body.Null
  | Authz_body.Bool _
  | Authz_body.Int _
  | Authz_body.String _
  | Authz_body.Object _ -> Error "permissions must be a list of permission names"
;;

let scope_shape =
  {|the scope is not {"runtimes": ..., "allowed_effects": ...} with these two members in this order|}
;;

(* RFC §8 Q4: the Admin API neither accepts nor returns [channels]. We inject
   ["channels": "all"] only to reuse {!Authz_scope_body.of_body} for runtime
   and effect validation. *)
let scope_of_body = function
  | Authz_body.Object [ ("runtimes", runtimes); ("allowed_effects", allowed_effects) ] ->
    let* all = Result.map_error Authz_body.error_to_string (Authz_body.string "all") in
    let* full =
      Result.map_error
        Authz_body.error_to_string
        (Authz_body.object_
           [ "runtimes", runtimes; "channels", all; "allowed_effects", allowed_effects ])
    in
    let* scope =
      Result.map_error
        (fun error -> "the scope is refused: " ^ Authz_scope_body.error_to_string error)
        (Authz_scope_body.of_body full)
    in
    Ok
      { E.runtimes = scope.Authz_types.Authorization_scope.runtimes
      ; allowed_effects = scope.Authz_types.Authorization_scope.allowed_effects
      }
  | Authz_body.Null
  | Authz_body.Bool _
  | Authz_body.Int _
  | Authz_body.String _
  | Authz_body.List _
  | Authz_body.Object _ -> Error scope_shape
;;

let definition_shape =
  {|the body is not {"name": ..., "permissions": [...], "scope": ...} with these three members in this order|}
;;

let definition_of_body body =
  match Yojson.Safe.from_string body with
  | exception Yojson.Json_error (_ : string) -> Error "the body is not JSON"
  | json ->
    let* body = Result.map_error Authz_body.error_to_string (Authz_body.of_yojson json) in
    (match body with
     | Authz_body.Object
         [ ("name", Authz_body.String raw_name)
         ; ("permissions", raw_permissions)
         ; ("scope", raw_scope)
         ] ->
       let* name =
         Result.map_error
           (fun error -> "the name is refused: " ^ E.Name.error_to_string error)
           (E.Name.of_string raw_name)
       in
       let* permissions = permissions_of_body raw_permissions in
       let* scope = scope_of_body raw_scope in
       Ok { E.name; permissions; scope }
     | Authz_body.Null
     | Authz_body.Bool _
     | Authz_body.Int _
     | Authz_body.String _
     | Authz_body.List _
     | Authz_body.Object _ -> Error definition_shape)
;;

let attach_shape = {|the body is not {"permission_set_id": "..."}|}

let attach_id_of_body body =
  match Yojson.Safe.from_string body with
  | exception Yojson.Json_error (_ : string) -> Error "the body is not JSON"
  | json ->
    let* body = Result.map_error Authz_body.error_to_string (Authz_body.of_yojson json) in
    (match body with
     | Authz_body.Object [ ("permission_set_id", Authz_body.String raw_id) ] ->
       Result.map_error
         (fun error -> "the permission set id is refused: " ^ Authz_id.error_to_string error)
         (Authz_types.Permission_set_id.of_string raw_id)
     | Authz_body.Null
     | Authz_body.Bool _
     | Authz_body.Int _
     | Authz_body.String _
     | Authz_body.List _
     | Authz_body.Object _ -> Error attach_shape)
;;

let permission_set_status = function
  | Pss.Not_an_admin (_ : Authz_records.Author.t) -> R.Forbidden_403
  | Pss.Unknown_permission_set (_ : Authz_types.Permission_set_id.t)
  | Pss.Not_a_principal (_ : Authz_types.User_id.t)
  | Pss.Not_attached (_ : Authz_types.User_id.t) -> R.Not_found_404
  | Pss.Already_created (_ : Authz_types.Permission_set_id.t)
  | Pss.Name_taken { name = _; holder = _ }
  | Pss.Still_held { permission_set_id = _; holders = _ }
  | Pss.Still_named { permission_set_id = _; ways_in = _ }
  | Pss.Holder_is_an_admin (_ : Authz_types.User_id.t)
  | Pss.Holder_is_a_player (_ : Authz_types.User_id.t)
  | Pss.Already_attached { user_id = _; permission_set_id = _ } -> R.Conflict_409
;;

let state_status = function
  | S.Permission_set refusal -> permission_set_status refusal
  | S.Author_inactive (_ : Authz_types.User_id.t)
  | S.Revocation_pending (_ : Authz_records.Subject.t) -> R.Forbidden_403
  | S.Before_bootstrap (_ : Authz_record.Kind.t)
  | S.Accounts_off (_ : Authz_record.Kind.t) -> R.Service_unavailable_503
  | S.Permission_set_unreadable (_ : E.error)
  | S.Permission_set_attachment_unreadable (_ : Authz_permission_set_attachment_event.error)
  | S.Runtime_grant_unreadable _
  | S.Runtime_grant _
  | S.Permission_revocation_unreadable _
  | S.Permission_revocation _
  | S.Mode_event_unreadable _
  | S.Mode _
  | S.Invite_unreadable _
  | S.Invite _
  | S.Admission_unreadable _
  | S.Admission _
  | S.Admin_assignment_unreadable _
  | S.Admin_assignment _
  | S.Admin_grant _
  | S.Principal_unreadable _
  | S.Principal_event _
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
  | S.Keeper_unreadable _
  | S.Keeper _
  | S.Purge_unreadable _
  | S.Purge _ -> R.Internal_error_500
;;

let error_status error =
  match Authz_write.cause error with
  | Authz_write.State_refused refusal -> state_status refusal
  | Authz_write.Not_built -> R.Internal_error_500
  | Authz_write.Zone_unavailable -> R.Service_unavailable_503
;;

let failed error =
  let status = error_status error in
  let text =
    match status with
    | R.Internal_error_500 -> "an internal authorization error occurred"
    | R.Ok_200
    | R.No_content_204
    | R.See_other_303
    | R.Bad_request_400
    | R.Unauthorized_401
    | R.Forbidden_403
    | R.Not_found_404
    | R.Conflict_409
    | R.Too_many_requests_429
    | R.Bad_gateway_502
    | R.Service_unavailable_503
    | R.Gateway_timeout_504 -> Authz_write.error_to_string error
  in
  refused status text
;;

let scope_to_yojson scope =
  match Authz_scope_body.to_body (E.authorization_scope scope) with
  | Error error -> Error (Authz_body.error_to_string error)
  | Ok
      (Authz_body.Object
         [ ("runtimes", runtimes)
         ; ("channels", (_ : Authz_body.t))
         ; ("allowed_effects", allowed_effects)
         ]) ->
    Ok
      (`Assoc
          [ "runtimes", Authz_body.to_yojson runtimes
          ; "allowed_effects", Authz_body.to_yojson allowed_effects
          ])
  | Ok
      ( Authz_body.Null
      | Authz_body.Bool _
      | Authz_body.Int _
      | Authz_body.String _
      | Authz_body.List _
      | Authz_body.Object _ ) -> Error "scope body shape changed unexpectedly"
;;

let named state = function
  | None -> `Null
  | Some permission_set_id ->
    let name =
      Option.map
        (fun (set : Pss.permission_set) -> E.Name.to_string set.definition.E.name)
        (Pss.find state.S.permission_sets permission_set_id)
    in
    `Assoc
      [ "permission_set_id", `String (Authz_types.Permission_set_id.to_string permission_set_id)
      ; "name", Json_encode.string_opt name
      ]
;;

let entry state ~at_ms (permission_set_id, (set : Pss.permission_set)) =
  let* scope = scope_to_yojson set.definition.E.scope in
  let permissions =
    List.map
      (fun permission -> `String (Masc_domain.permission_to_string permission))
      (E.Permissions.to_list set.definition.E.permissions)
  in
  let holders =
    List.map
      (fun user_id -> `String (Authz_types.User_id.to_string user_id))
      (Pss.holders state.S.permission_sets permission_set_id)
  in
  let { Pss.invitations; registrations } = S.ways_in state ~at_ms permission_set_id in
  Ok
    (`Assoc
        [ "permission_set_id", `String (Authz_types.Permission_set_id.to_string permission_set_id)
        ; "name", `String (E.Name.to_string set.definition.E.name)
        ; "permissions", `List permissions
        ; "world_access", World_access.for_browser ~acts:true ~role:Masc_domain.Worker
            ~narrowing:(Auth.narrowing_of_set state permission_set_id)
        ; "scope", scope
        ; "holders", `List holders
        ; "open_invitations", `Int (List.length invitations)
        ; "open_registrations", `Int (List.length registrations)
        ; ( "revocation_pending"
          , `Bool (S.is_held state (Authz_records.Subject.Permission_set permission_set_id)) )
        ; "created_at_ms", `Int set.created_at_ms
        ; "revised_at_ms", `Int set.revised_at_ms
        ])
;;

(* The names an Admin picks from. They come from the types, so a screen needs
   no list of its own to fall behind. *)
let member_rights = Masc_domain.permissions_for_role Masc_domain.Worker

let member_permissions : Yojson.Safe.t =
  `List
    (List.map
       (fun permission -> `String (Masc_domain.permission_to_string permission))
       member_rights)
;;

let read_only : Yojson.Safe.t =
  let module Effect = Authz_types.Effect in
  let permission = Masc_domain.CanReadState in
  if List.mem permission member_rights && List.mem Effect.Read_state Effect.all
  then
    `Assoc
      [ "permission", `String (Masc_domain.permission_to_string permission)
      ; "effect", `String (Effect.to_string Effect.Read_state)
      ]
  else `Null
;;

let effects : Yojson.Safe.t =
  let module Effect = Authz_types.Effect in
  `List
    (List.map
       (fun effect_ -> `String (Effect.to_string effect_))
       (Effect.Set.elements (Effect.Set.of_list Effect.all)))
;;

let world_access =
  let preview role = World_access.for_browser ~acts:true ~role ~narrowing:Auth.Unnarrowed in
  `Assoc [ "member", preview Masc_domain.Worker; "admin", preview Masc_domain.Admin ]
;;

let list (t : R.t) request =
  match R.admin_reading t request with
  | Error answer -> answer
  | Ok state ->
    let at_ms = R.ms_of (t.R.now ()) in
    let rec entries acc = function
      | [] -> Ok (List.rev acc)
      | one :: rest ->
        let* json = entry state ~at_ms one in
        entries (json :: acc) rest
    in
    (match entries [] (Pss.bindings state.S.permission_sets) with
     | Error text -> refused R.Internal_error_500 ("a permission set is not shown: " ^ text)
     | Ok entries ->
       R.json
         R.Ok_200
         [ "permission_sets", `List entries
         ; "world_access", world_access
         ; "member_permissions", member_permissions
         ; "effects", effects
         ; "read_only", read_only
         ])
;;

let create (t : R.t) request ~body =
  with_admin_mutation t request (fun ~admin ->
    match definition_of_body body with
    | Error text -> refused R.Bad_request_400 text
    | Ok definition ->
      (match Authz_permission_set.create t.R.zone ~admin ~draw:t.R.draw definition with
       | Error error -> failed error
       | Ok permission_set_id ->
         R.json
           R.Ok_200
           [ ( "permission_set_id"
             , `String (Authz_types.Permission_set_id.to_string permission_set_id) )
           ]))
;;

let with_permission_set_id raw f =
  match Authz_types.Permission_set_id.of_string raw with
  | Error error ->
    refused R.Bad_request_400 ("the permission set id is refused: " ^ Authz_id.error_to_string error)
  | Ok permission_set_id -> f permission_set_id
;;

let with_user_id raw f =
  match Authz_types.User_id.of_string raw with
  | Error error ->
    refused R.Bad_request_400 ("the user id is refused: " ^ Authz_id.error_to_string error)
  | Ok user_id -> f user_id
;;

let revise (t : R.t) request ~permission_set_id ~body =
  with_admin_mutation t request (fun ~admin ->
    with_permission_set_id permission_set_id (fun permission_set_id ->
      match definition_of_body body with
      | Error text -> refused R.Bad_request_400 text
      | Ok definition ->
        (match Authz_permission_set.revise t.R.zone ~admin permission_set_id definition with
         | Error error -> failed error
         | Ok () -> R.no_content)))
;;

let delete (t : R.t) request ~permission_set_id =
  with_admin_mutation t request (fun ~admin ->
    with_permission_set_id permission_set_id (fun permission_set_id ->
      match Authz_permission_set.delete t.R.zone ~admin permission_set_id with
      | Error error -> failed error
      | Ok () -> R.no_content))
;;

let attach_member (t : R.t) request ~user_id ~body =
  with_admin_mutation t request (fun ~admin ->
    with_user_id user_id (fun user_id ->
      match attach_id_of_body body with
      | Error text -> refused R.Bad_request_400 text
      | Ok permission_set_id ->
        (match Authz_permission_set.attach t.R.zone ~admin ~user_id permission_set_id with
         | Error error -> failed error
         | Ok () -> R.no_content)))
;;

let detach_member (t : R.t) request ~user_id =
  with_admin_mutation t request (fun ~admin ->
    with_user_id user_id (fun user_id ->
      match Authz_permission_set.detach t.R.zone ~admin ~user_id with
      | Error error -> failed error
      | Ok () -> R.no_content))
;;
