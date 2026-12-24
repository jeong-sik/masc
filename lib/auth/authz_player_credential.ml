(* See the interface. *)

open Authz_types
open Authz_records
module Token = Authz_credential_token.Player_credential

open Result.Syntax

let write zone ~author event =
  Authz_write.write
    zone
    ~author
    ~kind:Authz_record.Kind.Player_credential
    (Authz_player_credential_event.to_body event)
;;

let issue zone ~author ~player_name ~expires_at_ms ~draw =
  let* credential_id =
    Authz_write.draw_id ~draw ~of_string:Player_credential_id.of_string ~taken:(fun credential_id ->
      Option.is_some
        (Authz_player_credential_state.find
           (Authz_zone.snapshot zone).state.player_credentials
           credential_id))
  in
  let token = Token.draw credential_id in
  let secret_digest = Token.secret_digest token in
  let* () =
    write
      zone
      ~author
      (Authz_player_credential_event.Issued
         { credential_id; player_name; secret_digest; expires_at_ms })
  in
  Ok token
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
    else if Authz_state.is_held state (Subject.Player_credential credential_id)
    then Error Revocation_pending
    else Ok { player_name; credential_id; expires_at_ms }
;;

let revoke zone ~author credential_id =
  write zone ~author (Authz_player_credential_event.Revoked { credential_id })
;;
