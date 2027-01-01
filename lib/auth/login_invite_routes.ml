(* See the interface. *)

module E = Authz_invite_event
module R = Login_routes
module S = Authz_state

let path = "/api/v1/auth/invites"

let shape =
  {|Give role, optionally permission_set_id for a member, then optionally request_id (canonical UUIDv7).|}
;;

let only_a_member_is_narrowed =
  {|A permission set narrows a Member: "permission_set_id" stands beside the role "member" only.|}
;;

let refused status text = R.json status [ "error", `String text ]

let gives_of_fields = function
  | [ ("role", `String label) ] ->
    (match E.role_of_label label with
     | Some role -> Ok (Authz_invite.Role role)
     | None -> Error shape)
  | [ ("role", `String label); ("permission_set_id", `String id) ] ->
    (match E.role_of_label label with
     | Some E.Member ->
       (match Authz_types.Permission_set_id.of_string id with
        | Ok permission_set_id -> Ok (Authz_invite.Narrowed_member permission_set_id)
        | Error error ->
          Error ("the permission set id is refused: " ^ Authz_id.error_to_string error))
     | Some (E.Admin | E.Player) -> Error only_a_member_is_narrowed
     | None -> Error shape)
  | _ -> Error shape
;;

(* The optional last member gives the client a public address to check
   after a lost answer. No attempt id is ever used as an invitation token. *)
let gives_of_body body =
  let open Result.Syntax in
  match Yojson.Safe.from_string body with
  | exception Yojson.Json_error (_ : string) -> Error shape
  | `Assoc fields ->
    (match List.rev fields with
     | ("request_id", `String raw) :: rest ->
       (match Random_id.parse_uuid_v7 raw, Authz_types.Invite_id.of_string raw with
        | Ok canonical, Ok id when String.equal raw canonical ->
          let+ gives = gives_of_fields (List.rev rest) in
          Some id, gives
        | (Ok _ | Error _), (Ok _ | Error _) -> Error shape)
     | _ ->
       let+ gives = gives_of_fields fields in
       None, gives)
  | _ -> Error shape
;;

let invite_status = function
  | Authz_invite_state.Author_is_not_an_admin (_ : Authz_types.Principal.t) -> R.Forbidden_403
  | Authz_invite_state.Not_issued (_ : Authz_types.Invite_id.t) -> R.Not_found_404
  | Authz_invite_state.Already_revoked (_ : Authz_types.Invite_id.t)
  | Authz_invite_state.Already_consumed (_ : Authz_types.Invite_id.t) -> R.Conflict_409
  (* The id and the token are drawn fresh, and the author is the human
     principal of the session: no local operator, and one that may write an
     invite record. *)
  | Authz_invite_state.Already_issued (_ : Authz_types.Invite_id.t)
  | Authz_invite_state.Token_digest_taken (_ : Authz_types.Invite_id.t)
  | Authz_invite_state.Local_operator_invites_only_admins
  | Authz_invite_state.Not_an_invite_author (_ : Authz_records.Author.t) -> R.Internal_error_500
;;

(* What the state says of an invite record that an Admin's session wrote.
   Only the invitation itself, the permission set it names, the author, and the
   mode can refuse it; the other refusals are of other kinds of record, or of a
   record that closes a reduction, which this one does not. *)
let state_status = function
  | S.Invite refusal -> invite_status refusal
  | S.Permission_set refusal -> Login_permission_set_routes.permission_set_status refusal
  | S.Author_inactive (_ : Authz_types.User_id.t) | S.Revocation_pending (_ : Authz_records.Subject.t) ->
    R.Forbidden_403
  | S.Before_bootstrap (_ : Authz_record.Kind.t) | S.Accounts_off (_ : Authz_record.Kind.t) ->
    R.Service_unavailable_503
  | S.Invite_unreadable (_ : E.error)
  | S.Mode_event_unreadable _
  | S.Mode _
  | S.Admission_unreadable _
  | S.Admission _
  | S.Admin_assignment_unreadable _
  | S.Admin_assignment _
  | S.Admin_grant _
  | S.Principal_unreadable _
  | S.Principal_event _
  | S.Registration_unreadable _
  | S.Registration _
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
  | S.Purge _ -> R.Internal_error_500
;;

let error_status error =
  match Authz_write.cause error with
  | Authz_write.State_refused refusal -> state_status refusal
  | Authz_write.Not_built -> R.Internal_error_500
  | Authz_write.Zone_unavailable -> R.Service_unavailable_503
;;

let failed error = refused (error_status error) (Authz_write.error_to_string error)

let issue (t : R.t) request ~body =
  match R.acting t request with
  | Error answer -> answer
  | Ok ((_ : Authz_browser_session.Cookie.t), { Authz_browser_session.user_id = admin; _ }) ->
    (match gives_of_body body with
     | Error text -> refused R.Bad_request_400 text
     | Ok (request_id, gives) ->
       (match
          Authz_invite.issue
            ?request_id
            t.R.zone
            ~admin
            ~draw:t.R.draw
            ~now_ms:(fun () -> R.ms_of (t.R.now ()))
            gives
        with
        | Error error ->
          (match request_id, Authz_write.cause error with
           | Some expected, Authz_write.State_refused (S.Invite (Authz_invite_state.Already_issued id))
             when Authz_types.Invite_id.equal expected id ->
             R.json R.Conflict_409
               [ "error", `String "This invitation request was recorded already. Check the invitation list."
               ; "code", `String "invite_already_issued"
               ; "invite_id", `String (Authz_types.Invite_id.to_string id)
               ]
           | (Some _ | None), (Authz_write.State_refused _ | Authz_write.Not_built | Authz_write.Zone_unavailable) ->
             failed error)
        | Ok { Authz_invite.invite_id; token; expires_at_ms; role } ->
          R.json
            R.Ok_200
            [ "invite_id", `String (Authz_types.Invite_id.to_string invite_id)
            ; "role", `String (E.role_label role)
            ; "expires_at_ms", `Int expires_at_ms
            ; "link", `String (Authz_activation.invitation_path ^ "#" ^ token)
            ]))
;;

let revoke (t : R.t) request ~invite_id =
  match R.acting t request with
  | Error answer -> answer
  | Ok ((_ : Authz_browser_session.Cookie.t), { Authz_browser_session.user_id = admin; _ }) ->
    (match Authz_types.Invite_id.of_string invite_id with
     | Error error -> refused R.Bad_request_400 ("the invite id is refused: " ^ Authz_id.error_to_string error)
     | Ok invite_id ->
       (match Authz_invite.revoke t.R.zone ~admin invite_id with
        | Error error -> failed error
        | Ok () -> R.no_content))
;;

(* A held revocation comes first: the invitation lets no one join whatever
   the clock says, and a revoke made again closes it (design 8.3). Expiry is
   the comparison {!Authz_invite_state.consume} makes, at [joins_at_ms]. A
   revocation is refused before its intent for an invitation that is not
   open, so only an open one is held. *)
let status_name state ~joins_at_ms invite_id (invitation : Authz_invite_state.invitation) =
  match invitation.status, S.revocation state (Authz_records.Subject.Invite invite_id) with
  | (Authz_invite_state.Open | Authz_invite_state.Cut_off), Authz_records.Revocation_state.Pending ->
    "revocation_pending"
  | (Authz_invite_state.Open | Authz_invite_state.Cut_off), Authz_records.Revocation_state.Not_pending ->
    if joins_at_ms >= invitation.expires_at_ms
    then "expired"
    else if S.issuer_acts state invitation
    then "open"
    else "issuer_ended"
  | ( Authz_invite_state.Revoked
    , (Authz_records.Revocation_state.Not_pending | Authz_records.Revocation_state.Pending) ) -> "revoked"
  | ( Authz_invite_state.Consumed (_ : Authz_types.User_id.t)
    , (Authz_records.Revocation_state.Not_pending | Authz_records.Revocation_state.Pending) ) -> "consumed"
;;

let issuer_json = function
  | Authz_invite_state.Local_operator_issued -> `Assoc [ "kind", `String "local_operator" ]
  | Authz_invite_state.Admin_issued user_id ->
    `Assoc [ "kind", `String "admin"; "user_id", `String (Authz_types.User_id.to_string user_id) ]
;;

let invitation_json state ~joins_at_ms (invite_id, (invitation : Authz_invite_state.invitation)) =
  let spent =
    match invitation.status with
    | Authz_invite_state.Consumed user_id -> [ "user_id", `String (Authz_types.User_id.to_string user_id) ]
    | Authz_invite_state.Open | Authz_invite_state.Cut_off | Authz_invite_state.Revoked -> []
  in
  `Assoc
    ([ "invite_id", `String (Authz_types.Invite_id.to_string invite_id)
     ; "role", `String (E.role_label invitation.role)
     ; "permission_set", Login_permission_set_routes.named state invitation.narrowed_to
     ; "issuer", issuer_json invitation.issuer
     ; "expires_at_ms", `Int invitation.expires_at_ms
     ; "status", `String (status_name state ~joins_at_ms invite_id invitation)
     ]
     @ spent)
;;

let list (t : R.t) request =
  match R.admin_reading t request with
  | Error answer -> answer
  | Ok state ->
    (* The earliest time an admission can be judged at: {!Authz_state} refuses
       one whose time is before the latest record it read, so a clock set back
       joins no one until it passes that time. *)
    let joins_at_ms =
      let now_ms = R.ms_of (t.R.now ()) in
      match state.S.latest_at_ms with
      | Some latest_at_ms -> max now_ms latest_at_ms
      | None -> now_ms
    in
    R.json
      R.Ok_200
      [ "invites", `List (List.map (invitation_json state ~joins_at_ms) (Authz_invite_state.bindings state.S.invites)) ]
;;
