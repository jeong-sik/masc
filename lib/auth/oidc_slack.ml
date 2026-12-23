(* See the interface. *)

open Result.Syntax
let issuer = "https://slack.com"
let authorization_endpoint = "https://slack.com/openid/connect/authorize"
let token_endpoint = "https://slack.com/api/openid.connect.token"
let jwks_uri = "https://slack.com/openid/connect/keys"
let team_id_claim = "https://slack.com/team_id"
let user_id_claim = "https://slack.com/user_id"

type verified_identity =
  { team_id : Authz_types.Slack_team_id.t
  ; slack_user_id : Authz_types.Slack_user_id.t
  }

let team_id identity = identity.team_id
let slack_user_id identity = identity.slack_user_id

type error =
  | Signature_refused of Oidc_id_token_signature.error
  | Payload_not_an_object
  | Claim_refused of Oidc_claims.error
  | Team_id_missing
  | Team_id_invalid of Authz_id.error
  | User_id_missing
  | User_id_invalid of Authz_id.error

let error_to_string = function
  | Signature_refused error ->
    "the ID token is refused: " ^ Oidc_id_token_signature.error_to_string error
  | Payload_not_an_object -> "the ID token payload is not a JSON object"
  | Claim_refused error -> Oidc_claims.error_to_string ~provider:"Slack" ~flow:"link" error
  | Team_id_missing -> "the ID token has no Slack team id"
  | Team_id_invalid error -> "the ID token team id is refused: " ^ Authz_id.error_to_string error
  | User_id_missing -> "the ID token has no Slack user id"
  | User_id_invalid error -> "the ID token user id is refused: " ^ Authz_id.error_to_string error
;;

let claimed_id payload ~claim ~missing ~invalid of_string =
  match Json_util.get_string payload claim with
  | None -> Error missing
  | Some text -> Result.map_error invalid (of_string text)
;;

let verify ~jwks ~now ~client_id ~nonce token =
  let* payload =
    Result.map_error
      (fun error -> Signature_refused error)
      (Oidc_id_token_signature.verify_signature_and_expiry ~jwks ~now token)
  in
  match payload with
  | `Assoc _ ->
    let* () =
      Result.map_error
        (fun error -> Claim_refused error)
        (Oidc_claims.verify ~is_issuer:(String.equal issuer) ~client_id ~nonce payload)
    in
    let* team_id =
      claimed_id
        payload
        ~claim:team_id_claim
        ~missing:Team_id_missing
        ~invalid:(fun error -> Team_id_invalid error)
        Authz_types.Slack_team_id.of_string
    in
    let* slack_user_id =
      claimed_id
        payload
        ~claim:user_id_claim
        ~missing:User_id_missing
        ~invalid:(fun error -> User_id_invalid error)
        Authz_types.Slack_user_id.of_string
    in
    Ok { team_id; slack_user_id }
  | `Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `String _ | `List _ -> Error Payload_not_an_object
;;
