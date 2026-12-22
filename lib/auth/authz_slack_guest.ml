(* See the interface. *)

open Authz_types
open Authz_records

let ( let* ) = Result.bind

type error =
  | Id_not_drawn of Authz_id.error
  | Body_not_built of Authz_body.error
  | Commit_failed of Authz_zone.error

let error_to_string = function
  | Id_not_drawn error -> "a drawn id was refused: " ^ Authz_id.error_to_string error
  | Body_not_built error ->
    "the Slack guest body was not built: " ^ Authz_body.error_to_string error
  | Commit_failed error -> Authz_zone.error_to_string error
;;

let attempts = 3

let commit zone ~author event =
  let* body =
    Result.map_error (fun error -> Body_not_built error) (Authz_slack_guest_event.to_body event)
  in
  let draft =
    { Authz_zone.author = Author.Authenticated (Principal.Human author)
    ; kind = Authz_record.Kind.Slack_guest
    ; body
    }
  in
  Result.map_error (fun error -> Commit_failed error) (Authz_zone.commit zone draft)
;;

(* An id that the snapshot already names, live or revoked, is drawn again. On
   the last attempt it goes to the zone all the same, which refuses it as
   used. *)
let grant zone ~author ~engine_name ~subject ~draw =
  let rec go left =
    let* grant_id =
      Result.map_error (fun error -> Id_not_drawn error) (Slack_guest_grant_id.of_string (draw ()))
    in
    let slack_guests = (Authz_zone.snapshot zone).state.slack_guests in
    if Authz_slack_guest_state.mem slack_guests grant_id && left > 1
    then go (left - 1)
    else
      Result.map
        (fun (_ : Authz_zone.committed) -> grant_id)
        (commit zone ~author (Authz_slack_guest_event.Granted { grant_id; engine_name; subject }))
  in
  go attempts
;;

let revoke zone ~author grant_id =
  Result.map
    (fun (_ : Authz_zone.committed) -> ())
    (commit zone ~author (Authz_slack_guest_event.Revoked { grant_id }))
;;

type channel =
  { channel_team_id : Slack_team_id.t
  ; channel_id : Slack_channel_id.t
  }

type refusal =
  | Not_a_guest
  | Person_grant_revocation_pending of Slack_guest_grant_id.t
  | Channel_grant_revocation_pending of Slack_guest_grant_id.t
  | Owner_inactive of User_id.t
  | Owner_revocation_pending of User_id.t

let refusal_to_string = function
  | Not_a_guest -> "no live grant of the Keeper names the Slack person or the channel"
  | Person_grant_revocation_pending grant_id ->
    Printf.sprintf
      "a revocation of the Slack guest grant %s that names the person was given up before it reached the log"
      (Slack_guest_grant_id.to_string grant_id)
  | Channel_grant_revocation_pending grant_id ->
    Printf.sprintf
      "a revocation of the Slack guest grant %s that names the channel was given up before it reached the log"
      (Slack_guest_grant_id.to_string grant_id)
  | Owner_inactive user_id ->
    Printf.sprintf "the owner %s of the Keeper is disabled or deleted" (User_id.to_string user_id)
  | Owner_revocation_pending user_id ->
    Printf.sprintf
      "a revocation of the owner %s of the Keeper was given up before it reached the log"
      (User_id.to_string user_id)
;;

(* The owner of a Person Keeper answers for its guests. An Operator Keeper
   has no owner to ask, and a Keeper the state does not know has no grant. *)
let owner_refusal (state : Authz_state.t) engine_name =
  match
    Authz_keeper_state.engine_owner state.Authz_state.keepers (Engine_name.to_string engine_name)
  with
  | None | Some Authz_keeper_state.Operator -> None
  | Some (Authz_keeper_state.Person (owner, (_ : Keeper_id.t))) ->
    if not (Authz_principal_state.is_active state.Authz_state.principals owner)
    then Some (Owner_inactive owner)
    else (
      match Authz_state.revocation state (Subject.Principal (Principal.Human owner)) with
      | Revocation_state.Pending -> Some (Owner_revocation_pending owner)
      | Revocation_state.Not_pending -> None)
;;

let held state grant_id =
  match Authz_state.revocation state (Subject.Slack_guest_grant grant_id) with
  | Revocation_state.Pending -> true
  | Revocation_state.Not_pending -> false
;;

(* The grants that name the person come before those that name the channel.
   A Keeper has at most one live grant of each, so the list holds two ids at
   most. *)
let admits (trusted : Authz_zone.trusted) ~engine_name ~team_id ~slack_user_id ~channel =
  let state = (trusted :> Authz_zone.snapshot).Authz_zone.state in
  match owner_refusal state engine_name with
  | Some refusal -> Error refusal
  | None ->
    let grants = Authz_state.slack_guests_of state engine_name in
    let naming subject =
      List.filter_map
        (fun (grant_id, (grant : Authz_slack_guest_state.grant)) ->
          if Authz_slack_guest_event.equal_subject grant.Authz_slack_guest_state.subject subject
          then Some grant_id
          else None)
        grants
    in
    let in_channel =
      match channel with
      | None -> []
      | Some { channel_team_id; channel_id } ->
        naming (Authz_slack_guest_event.Channel { team_id = channel_team_id; channel_id })
    in
    let of_person = naming (Authz_slack_guest_event.Person { team_id; slack_user_id }) in
    (match List.find_opt (fun grant_id -> not (held state grant_id)) (of_person @ in_channel), of_person, in_channel with
     | Some grant_id, (_ : Slack_guest_grant_id.t list), (_ : Slack_guest_grant_id.t list) -> Ok grant_id
     | None, grant_id :: (_ : Slack_guest_grant_id.t list), (_ : Slack_guest_grant_id.t list) ->
       Error (Person_grant_revocation_pending grant_id)
     | None, [], grant_id :: (_ : Slack_guest_grant_id.t list) -> Error (Channel_grant_revocation_pending grant_id)
     | None, [], [] -> Error Not_a_guest)
;;

(* As the zone lets them write a grant: the owner of a Person Keeper, or an
   Admin on an Operator Keeper, while active and not held (design 8.3). *)
let granters (trusted : Authz_zone.trusted) ~engine_name =
  let state = (trusted :> Authz_zone.snapshot).Authz_zone.state in
  let principals = state.Authz_state.principals in
  let writes user_id =
    match Authz_state.revocation state (Subject.Principal (Principal.Human user_id)) with
    | Revocation_state.Pending -> false
    | Revocation_state.Not_pending -> Authz_principal_state.is_active principals user_id
  in
  match
    Authz_keeper_state.engine_owner state.Authz_state.keepers (Engine_name.to_string engine_name)
  with
  | None -> []
  | Some (Authz_keeper_state.Person (owner, (_ : Keeper_id.t))) ->
    if writes owner then [ owner ] else []
  | Some Authz_keeper_state.Operator ->
    List.filter_map
      (fun (user_id, (_ : Authz_principal_state.principal)) ->
        if Authz_principal_state.is_admin principals user_id && writes user_id
        then Some user_id
        else None)
      (Authz_principal_state.bindings principals)
;;
