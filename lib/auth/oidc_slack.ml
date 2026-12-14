(* See the interface. *)

let ( let* ) = Result.bind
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
  | Issuer_not_slack
  | Audience_is_a_list
  | Audience_not_this_client
  | Nonce_differs
  | Team_id_missing
  | Team_id_invalid of Authz_id.error
  | User_id_missing
  | User_id_invalid of Authz_id.error

let error_to_string = function
  | Signature_refused error ->
    "the ID token is refused: " ^ Oidc_id_token_signature.error_to_string error
  | Payload_not_an_object -> "the ID token payload is not a JSON object"
  | Issuer_not_slack -> "the ID token was not issued by Slack"
  | Audience_is_a_list -> "the ID token names several audiences"
  | Audience_not_this_client -> "the ID token was issued for another client"
  | Nonce_differs -> "the ID token nonce is not the nonce of this link"
  | Team_id_missing -> "the ID token has no Slack team id"
  | Team_id_invalid error -> "the ID token team id is refused: " ^ Authz_id.error_to_string error
  | User_id_missing -> "the ID token has no Slack user id"
  | User_id_invalid error -> "the ID token user id is refused: " ^ Authz_id.error_to_string error
;;

let string_member name members =
  match List.assoc_opt name members with
  | Some (`String value) -> Some value
  | Some (`Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `List _ | `Assoc _) | None -> None
;;

let check condition error = if condition then Ok () else Error error

let same_issuer members =
  check
    (match string_member "iss" members with
     | Some iss -> String.equal iss issuer
     | None -> false)
    Issuer_not_slack
;;

let audience ~client_id members =
  match List.assoc_opt "aud" members with
  | Some (`String aud) -> check (String.equal aud client_id) Audience_not_this_client
  | Some (`List _) -> Error Audience_is_a_list
  | Some (`Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `Assoc _) | None ->
    Error Audience_not_this_client
;;

let same_nonce ~nonce members =
  check
    (match string_member "nonce" members with
     | Some claimed -> Eqaf.equal claimed nonce
     | None -> false)
    Nonce_differs
;;

let claimed_id members ~claim ~missing ~invalid of_string =
  match string_member claim members with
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
  | `Assoc members ->
    let* () = same_issuer members in
    let* () = audience ~client_id members in
    let* () = same_nonce ~nonce members in
    let* team_id =
      claimed_id
        members
        ~claim:team_id_claim
        ~missing:Team_id_missing
        ~invalid:(fun error -> Team_id_invalid error)
        Authz_types.Slack_team_id.of_string
    in
    let* slack_user_id =
      claimed_id
        members
        ~claim:user_id_claim
        ~missing:User_id_missing
        ~invalid:(fun error -> User_id_invalid error)
        Authz_types.Slack_user_id.of_string
    in
    Ok { team_id; slack_user_id }
  | `Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `String _ | `List _ -> Error Payload_not_an_object
;;
