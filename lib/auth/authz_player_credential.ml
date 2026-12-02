(* See the interface. *)

open Authz_types
open Authz_records
module Token = Authz_credential_token.Player_credential

let ( let* ) = Result.bind

type error =
  | Id_not_drawn of Authz_id.error
  | Body_not_built of Authz_body.error
  | Commit_failed of Authz_zone.error

let error_to_string = function
  | Id_not_drawn error -> "a drawn credential id was refused: " ^ Authz_id.error_to_string error
  | Body_not_built error ->
    "the Player credential body was not built: " ^ Authz_body.error_to_string error
  | Commit_failed error -> Authz_zone.error_to_string error
;;

let attempts = 3

let commit zone ~author event =
  let* body =
    Result.map_error
      (fun error -> Body_not_built error)
      (Authz_player_credential_event.to_body event)
  in
  let draft = { Authz_zone.author; kind = Authz_record.Kind.Player_credential; body } in
  Result.map_error (fun error -> Commit_failed error) (Authz_zone.commit zone draft)
;;

let issue zone ~author ~player_name ~expires_at_ms ~draw =
  let rec go left =
    let* credential_id =
      Result.map_error
        (fun error -> Id_not_drawn error)
        (Player_credential_id.of_string (draw ()))
    in
    match
      Authz_player_credential_state.find
        (Authz_zone.snapshot zone).state.player_credentials
        credential_id
    with
    | Some (_ : Authz_player_credential_state.credential) when left > 1 -> go (left - 1)
    | Some (_ : Authz_player_credential_state.credential) | None ->
      let token = Token.draw credential_id in
      let secret_digest = Token.secret_digest token in
      let* (_ : Authz_zone.committed) =
        commit
          zone
          ~author
          (Authz_player_credential_event.Issued
             { credential_id; player_name; secret_digest; expires_at_ms })
      in
      Ok token
  in
  go attempts
;;

type signed_in =
  { player_name : Player_name.t
  ; credential_id : Player_credential_id.t
  ; expires_at_ms : int
  }

type refusal =
  | Unknown
  | Ended
  | Expired
  | Secret_differs
  | Revocation_pending

let refusal_to_string = function
  | Unknown -> "no Player credential has the id of the token"
  | Ended -> "the Player credential of the token was revoked"
  | Expired -> "the Player credential of the token has expired"
  | Secret_differs -> "the token does not carry the secret of its Player credential"
  | Revocation_pending ->
    "a revocation of the Player credential of the token was given up before it reached the log"
;;

let authenticate (trusted : Authz_zone.trusted) ~now_ms token =
  let state = (trusted :> Authz_zone.snapshot).state in
  let credential_id = Token.id token in
  match Authz_player_credential_state.find_active state.player_credentials credential_id ~now_ms with
  | Error Authz_player_credential_state.Unknown -> Error Unknown
  | Error Authz_player_credential_state.Ended -> Error Ended
  | Error Authz_player_credential_state.Expired -> Error Expired
  | Ok
      { Authz_player_credential_state.player_name
      ; secret_digest
      ; issued_at_ms = _
      ; expires_at_ms
      ; status = _
      } ->
    if not (Token.Digest.equal secret_digest (Token.secret_digest token))
    then Error Secret_differs
    else (
      match Authz_state.revocation state (Subject.Player_credential credential_id) with
      | Revocation_state.Pending -> Error Revocation_pending
      | Revocation_state.Not_pending -> Ok { player_name; credential_id; expires_at_ms })
;;

let revoke zone ~author credential_id =
  Result.map
    (fun (_ : Authz_zone.committed) -> ())
    (commit zone ~author (Authz_player_credential_event.Revoked { credential_id }))
;;
