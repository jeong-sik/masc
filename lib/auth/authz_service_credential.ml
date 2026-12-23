(* See the interface. *)

open Authz_types
open Authz_records
module Token = Authz_credential_token.Service_credential

open Result.Syntax

let write zone event =
  Authz_write.write
    zone
    ~author:Author.Local_operator
    ~kind:Authz_record.Kind.Internal_service_credential
    (Authz_service_credential_event.to_body event)
;;

let issue zone ~service_id ~draw =
  let* credential_id =
    Authz_write.draw_id ~draw ~of_string:Service_credential_id.of_string ~taken:(fun credential_id ->
      Option.is_some
        (Authz_service_credential_state.find
           (Authz_zone.snapshot zone).state.service_credentials
           credential_id))
  in
  let token = Token.draw credential_id in
  let secret_digest = Token.secret_digest token in
  let* () =
    write zone (Authz_service_credential_event.Issued { credential_id; service_id; secret_digest })
  in
  Ok token
;;

type signed_in =
  { service_id : Service_id.t
  ; credential_id : Service_credential_id.t
  }

type refusal =
  | Unknown
  | Ended
  | Secret_differs
  | Revocation_pending

let refusal_to_string = function
  | Unknown -> "no Service credential has the id of the token"
  | Ended -> "the Service credential of the token was revoked"
  | Secret_differs -> "the token does not carry the secret of its Service credential"
  | Revocation_pending ->
    "a revocation of the Service credential of the token was given up before it reached the log"
;;

let authenticate (trusted : Authz_zone.trusted) token =
  let state = (trusted :> Authz_zone.snapshot).state in
  let credential_id = Token.id token in
  match Authz_service_credential_state.find_active state.service_credentials credential_id with
  | Error Authz_service_credential_state.Unknown -> Error Unknown
  | Error Authz_service_credential_state.Ended -> Error Ended
  | Ok { Authz_service_credential_state.service_id; secret_digest; issued_at_ms = _; status = _ } ->
    if not (Token.Digest.equal secret_digest (Token.secret_digest token))
    then Error Secret_differs
    else if Authz_state.is_held state (Subject.Service_credential credential_id)
    then Error Revocation_pending
    else Ok { service_id; credential_id }
;;

let revoke zone credential_id =
  write zone (Authz_service_credential_event.Revoked { credential_id })
;;
