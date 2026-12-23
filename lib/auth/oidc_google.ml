(* See the interface. *)

open Result.Syntax

(* The two values of [iss] that Google documents for its ID tokens. *)
let issuers = [ "https://accounts.google.com"; "accounts.google.com" ]

let is_issuer text = List.exists (String.equal text) issuers
let discovery_url = "https://accounts.google.com/.well-known/openid-configuration"

type error =
  | Payload_not_an_object
  | Claim_refused of Oidc_claims.error
  | Subject_not_a_string
  | Subject_invalid of Authz_external_identity.error

let error_to_string = function
  | Payload_not_an_object -> "the ID token payload is not a JSON object"
  | Claim_refused error -> Oidc_claims.error_to_string ~provider:"Google" ~flow:"login" error
  | Subject_not_a_string -> "the ID token has no sub string"
  | Subject_invalid error ->
    "the ID token sub is not a Google subject: " ^ Authz_external_identity.error_to_string error
;;

let subject payload =
  match Json_util.get_string payload "sub" with
  | Some sub -> Result.map_error (fun error -> Subject_invalid error) (Authz_external_identity.google ~sub)
  | None -> Error Subject_not_a_string
;;

let identity ~client_id ~nonce (payload : Yojson.Safe.t) =
  match payload with
  | `Assoc _ ->
    let* () =
      Result.map_error
        (fun error -> Claim_refused error)
        (Oidc_claims.verify ~is_issuer ~client_id ~nonce payload)
    in
    subject payload
  | `Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `String _ | `List _ -> Error Payload_not_an_object
;;
