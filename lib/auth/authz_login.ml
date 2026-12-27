(* See the interface. *)

open Authz_types
open Authz_records
module Principals = Authz_principal_state

open Result.Syntax

type outcome =
  | Signed_in of User_id.t
  | Admitted of
      { user_id : User_id.t
      ; role : Authz_invite_event.role
      ; previously_deleted : bool
      }

type refusal =
  | Not_invited
  | Disabled of User_id.t
  | Blocked of User_id.t
  | Uncertain
  | Already_joined of User_id.t
  | Invitation_unknown
  | Issuer_ended of Invite_id.t
  | Admission_refused of Principals.refusal
  | Not_bootstrapped
  | Not_written of Authz_write.error

let refusal_to_string = function
  | Not_invited ->
    "this identity has no principal, came with no invitation, and has no open allowlist entry"
  | Disabled user_id -> Printf.sprintf "the principal %s is disabled" (User_id.to_string user_id)
  | Blocked user_id ->
    Printf.sprintf "a revocation of %s was given up and still blocks it" (User_id.to_string user_id)
  | Uncertain -> "the authorization log cannot be trusted now, so nobody signs in"
  | Already_joined user_id ->
    Printf.sprintf "this identity already joined as %s, so the invitation is left open" (User_id.to_string user_id)
  | Invitation_unknown -> "no invitation has this token"
  | Issuer_ended invite_id ->
    Printf.sprintf
      "who issued the invitation %s is no longer an Admin that acts"
      (Invite_id.to_string invite_id)
  | Admission_refused refusal -> Principals.refusal_to_string refusal
  | Not_bootstrapped -> "the installation has no workspace yet"
  | Not_written error -> Authz_write.error_to_string error
;;

let admission_refusal_label = function
  | Principals.Author_is_not_the_person { author = _; user_id = _ } -> "author_is_not_the_person"
  | Principals.Invitation consume ->
    (match consume with
     | Authz_invite_state.Invitation_not_issued (_ : Invite_id.t) -> "invitation_not_issued"
     | Authz_invite_state.Invitation_revoked (_ : Invite_id.t) -> "invitation_revoked"
     | Authz_invite_state.Invitation_consumed (_ : Invite_id.t) -> "invitation_consumed"
     | Authz_invite_state.Invitation_expired { invite_id = _; expires_at_ms = _; at_ms = _ } ->
       "invitation_expired")
  | Principals.Registration consume ->
    (match consume with
     | Authz_registration_state.Registration_not_found (_ : Registration_id.t) -> "registration_not_found"
     | Authz_registration_state.Registration_removed (_ : Registration_id.t) -> "registration_removed"
     | Authz_registration_state.Registration_consumed (_ : Registration_id.t) -> "registration_consumed"
     | Authz_registration_state.Identity_differs (_ : Registration_id.t) -> "registration_identity_differs")
  | Principals.User_id_taken (_ : User_id.t) -> "user_id_taken"
  | Principals.Identity_bound { identity = _; user_id = _ } -> "identity_bound"
  | Principals.Workspace_differs { given = _; workspace_id = _ } -> "workspace_differs"
  | Principals.Namespace_taken { namespace = _; user_id = _ } -> "namespace_taken"
;;

let refusal_label = function
  | Not_invited -> "not_invited"
  | Disabled (_ : User_id.t) -> "disabled"
  | Blocked (_ : User_id.t) -> "blocked"
  | Uncertain -> "uncertain"
  | Already_joined (_ : User_id.t) -> "already_joined"
  | Invitation_unknown -> "invitation_unknown"
  | Issuer_ended (_ : Invite_id.t) -> "issuer_ended"
  | Admission_refused refusal -> "admission_refused/" ^ admission_refusal_label refusal
  | Not_bootstrapped -> "not_bootstrapped"
  | Not_written (Authz_write.Id_not_drawn (_ : Authz_id.error)) -> "id_not_drawn"
  | Not_written (Authz_write.Body_not_built (_ : Authz_body.error)) -> "body_not_built"
  | Not_written (Authz_write.Commit_failed (_ : Authz_zone.error)) -> "commit_failed"
;;

let is_conflict = function
  | Already_joined _ -> true
  | Admission_refused refusal ->
    (match refusal with
     | Principals.Invitation consume ->
       (match consume with
        | Authz_invite_state.Invitation_consumed _ -> true
        | Authz_invite_state.Invitation_not_issued _
        | Authz_invite_state.Invitation_revoked _
        | Authz_invite_state.Invitation_expired _ -> false)
     | Principals.Registration consume ->
       (match consume with
        | Authz_registration_state.Registration_consumed _ -> true
        | Authz_registration_state.Registration_not_found _
        | Authz_registration_state.Registration_removed _
        | Authz_registration_state.Identity_differs _ -> false)
     | Principals.Identity_bound _ -> true
     | Principals.Author_is_not_the_person _
     | Principals.User_id_taken _
     | Principals.Workspace_differs _
     | Principals.Namespace_taken _ -> false)
  | Not_invited
  | Disabled _
  | Blocked _
  | Uncertain
  | Invitation_unknown
  | Issuer_ended _
  | Not_bootstrapped
  | Not_written _ -> false
;;

let signed_in (state : Authz_state.t) user_id =
  match Authz_state.standing state user_id with
  | Authz_state.Acting -> Ok (Signed_in user_id)
  | Authz_state.Inactive -> Error (Disabled user_id)
  | Authz_state.Held -> Error (Blocked user_id)
;;

let drawn of_string draw =
  Result.map_error
    (fun error -> Not_written (Authz_write.Id_not_drawn error))
    (of_string (draw ()))
;;

(* An entry of the allowlist names one identity, and every Admin sees it and can
   remove it, so it outlives the Admin who wrote it. An invitation does not:
   nobody sees who holds its token. *)
let issuer_stands (state : Authz_state.t) = function
  | Authz_admission_event.Registration (_ : Registration_id.t) -> Ok ()
  | Authz_admission_event.Invite invite_id ->
    (match Authz_invite_state.find state.invites invite_id with
     | None -> Error Invitation_unknown
     | Some invitation ->
       if Authz_state.issuer_acts state invitation then Ok () else Error (Issuer_ended invite_id))
;;

(* One try: draw the ids, check the admission on [snapshot], then commit it.
   [`Again] is a refusal that a new draw or a new snapshot can lift. The issuer
   is asked for twice. The state the record lands on decides, so an Admin who is
   demoted while a person signs in lets nobody in. The snapshot is asked first
   because the zone reads the record before it asks: the permission set of an
   invitation whose issuer ended may be deleted, and the person is told of the
   issuer and not of the set. *)
let try_admission zone ~(snapshot : Authz_zone.snapshot) ~now_ms ~draw ~identity ~through ~workspace_id =
  let state = snapshot.state in
  let* user_id = drawn User_id.of_string draw in
  let* account_home_namespace = drawn Account_home_namespace.of_string draw in
  let event =
    { Authz_admission_event.user_id
    ; identity
    ; through
    ; membership = { workspace_id; account_home_namespace }
    }
  in
  let author = Author.Authenticated (Principal.Human user_id) in
  match
    Principals.admit
      state.principals
      ~invites:state.invites
      ~registrations:state.registrations
      ~workspace_id
      ~author
      ~at_ms:(now_ms ())
      event
  with
  | Error ((Principals.User_id_taken _ | Principals.Namespace_taken _) as refusal) ->
    Ok (`Again (Admission_refused refusal))
  | Error
      ((Principals.Author_is_not_the_person _
       | Principals.Invitation _
       | Principals.Registration _
       | Principals.Identity_bound _
       | Principals.Workspace_differs _) as refusal) -> Error (Admission_refused refusal)
  | Ok { Principals.role; _ } ->
    let* () = issuer_stands state through in
    (match
       Authz_write.commit_if
         zone
         ~guard:(fun state ~at_ms:(_ : int) -> issuer_stands state through)
         ~author
         ~kind:Authz_record.Kind.Admission
         (Authz_admission_event.to_body event)
     with
     | Ok (Error refusal) -> Error refusal
     | Ok (Ok committed) ->
       Ok
         (`Done
             (Admitted
                { user_id
                ; role
                ; previously_deleted = Principals.was_deleted committed.snapshot.state.principals identity
                }))
     | Error error ->
       let retryable =
         match Authz_write.cause error with
         | Authz_write.State_refused (_ : Authz_state.refusal) -> true
         | Authz_write.Not_built | Authz_write.Zone_unavailable -> false
       in
       let moved =
         Authz_record.next_seq (Authz_zone.snapshot zone).head <> Authz_record.next_seq snapshot.head
       in
       if retryable && moved then Ok (`Again (Not_written error)) else Error (Not_written error))
;;

(* The way in, read from each snapshot: the invitation whose token came with
   the login, or the open allowlist entry of the identity (plan C2d). *)
let through_invitation invite (state : Authz_state.t) =
  match Authz_invite_state.find_by_token_digest state.invites invite with
  | None -> Error Invitation_unknown
  | Some (invite_id, _) -> Ok (Authz_admission_event.Invite invite_id)
;;

let through_registration identity (state : Authz_state.t) =
  match Authz_registration_state.find_open state.registrations identity with
  | None -> Error Not_invited
  | Some (registration_id, _) -> Ok (Authz_admission_event.Registration registration_id)
;;

let admission zone ~now_ms ~draw ~identity ~through_of =
  let rec go left =
    let snapshot = Authz_zone.snapshot zone in
    let state = snapshot.state in
    match Principals.find_identity state.principals identity with
    | Some user_id -> Error (Already_joined user_id)
    | None ->
      let* through = through_of state in
      (match Authz_mode_state.workspace state.mode with
       | None -> Error Not_bootstrapped
       | Some workspace_id ->
         let* result = try_admission zone ~snapshot ~now_ms ~draw ~identity ~through ~workspace_id in
         (match result with
          | `Done outcome -> Ok outcome
          | `Again last -> if left > 1 then go (left - 1) else Error last))
  in
  go Authz_write.attempts
;;

let sign_in zone ~now_ms ~draw ~identity ~invite =
  match Authz_zone.read zone with
  | Error (_ : Authz_zone.uncertain) -> Error Uncertain
  | Ok trusted ->
    let state = (trusted :> Authz_zone.snapshot).state in
    let principals = state.principals in
    (match Principals.find_identity principals identity, invite with
     | Some user_id, None -> signed_in state user_id
     | Some user_id, Some _ -> Error (Already_joined user_id)
     | None, None -> admission zone ~now_ms ~draw ~identity ~through_of:(through_registration identity)
     | None, Some invite -> admission zone ~now_ms ~draw ~identity ~through_of:(through_invitation invite))
;;
