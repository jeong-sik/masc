(* See the interface. *)

let ( let* ) = Result.bind
let http_ok = 200

type kept =
  { value : string
  ; fresh_until_ms : int
  }

type cache =
  { mutex : Mutex.t
  ; mutable jwks : kept option
  }

let cache () = { mutex = Mutex.create (); jwks = None }
let scope = "openid profile"

let authorization_url ?team_id client ~state ~nonce =
  let workspace =
    match team_id with
    | Some team -> [ "team", Authz_types.Slack_team_id.to_string team ]
    | None -> []
  in
  Oidc_slack.authorization_endpoint
  ^ "?"
  ^ Login_transport.form
      ([ "response_type", "code"
      ; "scope", scope
      ; "client_id", Login_client.client_id client
      ; "redirect_uri", Login_client.redirect_uri client
      ; "state", state
      ; "nonce", nonce
      ] @ workspace)
;;

type error =
  | Token_unavailable of string
  | Token_refused of
      { status : int
      ; error : string option
      }
  | Token_answer_malformed
  | Keys_unavailable of string
  | Identity_refused of Oidc_slack.error

let error_to_string = function
  | Token_unavailable detail -> "the Slack token endpoint could not be reached: " ^ detail
  | Token_refused { status; error } ->
    Printf.sprintf
      "Slack refused the code (HTTP %d%s)"
      status
      (match error with
       | Some error -> ", " ^ error
       | None -> "")
  | Token_answer_malformed -> "the Slack token answer has no ID token"
  | Keys_unavailable detail -> "the Slack keys could not be read: " ^ detail
  | Identity_refused error -> Oidc_slack.error_to_string error
;;

let json_members body =
  match Yojson.Safe.from_string body with
  | exception Yojson.Json_error (_ : string) -> None
  | `Assoc members -> Some members
  | `Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `String _ | `List _ -> None
;;

let string_member name members =
  match List.assoc_opt name members with
  | Some (`String value) -> Some value
  | Some (`Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `List _ | `Assoc _) | None -> None
;;

let id_token_of_answer ({ status; body; headers = _ } : Login_transport.response) =
  let members = json_members body in
  let error_of members = Option.bind members (string_member "error") in
  if status <> http_ok
  then Error (Token_refused { status; error = error_of members })
  else (
    match members with
    | None -> Error Token_answer_malformed
    | Some fields ->
      (match List.assoc_opt "ok" fields with
       | Some (`Bool false) -> Error (Token_refused { status; error = error_of members })
       | Some (`Bool true) ->
         (match string_member "id_token" fields with
          | Some token when String.length token <= Login_transport.max_answer_bytes -> Ok token
          | Some _ | None -> Error Token_answer_malformed)
       | Some (`Null | `Int _ | `Intlit _ | `Float _ | `String _ | `List _ | `Assoc _) | None ->
         Error Token_answer_malformed))
;;

let id_token_of_code ~(post : Login_transport.post) client ~code =
  let body =
    Login_transport.form
      ([ "grant_type", "authorization_code"; "code", code ] @ Login_client.token_request_fields client)
  in
  let headers = [ "content-type", "application/x-www-form-urlencoded"; "accept", "application/json" ] in
  match post ~url:Oidc_slack.token_endpoint ~headers ~body with
  | Error detail -> Error (Token_unavailable detail)
  | Ok answer -> id_token_of_answer answer
;;

let fetch_jwks ~(get : Login_transport.get) =
  match get ~url:Oidc_slack.jwks_uri ~headers:[] with
  | Error detail -> Error (Keys_unavailable detail)
  | Ok { status; _ } when status <> http_ok ->
    Error (Keys_unavailable (Printf.sprintf "HTTP %d" status))
  | Ok { body; _ } when String.length body > Login_transport.max_answer_bytes ->
    Error (Keys_unavailable "the answer is too long")
  | Ok answer -> Ok answer
;;

(* Only an unknown key ID can mean that Slack rotated its keys after the
   cache was filled; every other failure is the same with any JWKS. *)
let rotated : Oidc_slack.error -> bool = function
  | Oidc_slack.Signature_refused Oidc_id_token_signature.Unknown_key_id -> true
  | Oidc_slack.Signature_refused
      ( Oidc_id_token_signature.Malformed_token
      | Oidc_id_token_signature.Algorithm_not_allowed
      | Oidc_id_token_signature.Unsupported_critical_header
      | Oidc_id_token_signature.Missing_key_id
      | Oidc_id_token_signature.Malformed_jwks
      | Oidc_id_token_signature.Key_not_rs256
      | Oidc_id_token_signature.Key_too_short
      | Oidc_id_token_signature.Invalid_signature
      | Oidc_id_token_signature.Invalid_expiry
      | Oidc_id_token_signature.Expired )
  | Oidc_slack.Payload_not_an_object
  | Oidc_slack.Issuer_not_slack
  | Oidc_slack.Audience_is_a_list
  | Oidc_slack.Audience_not_this_client
  | Oidc_slack.Nonce_differs
  | Oidc_slack.Team_id_missing
  | Oidc_slack.Team_id_invalid (_ : Authz_id.error)
  | Oidc_slack.User_id_missing
  | Oidc_slack.User_id_invalid (_ : Authz_id.error) -> false
;;

(* A JWKS that is not well formed is not kept for its whole Cache-Control
   lifetime: the next link reads it again. *)
let keeps_the_jwks : (Oidc_slack.verified_identity, Oidc_slack.error) result -> bool = function
  | Error (Oidc_slack.Signature_refused Oidc_id_token_signature.Malformed_jwks) -> false
  | Ok (_ : Oidc_slack.verified_identity)
  | Error
      ( Oidc_slack.Signature_refused
          ( Oidc_id_token_signature.Malformed_token
          | Oidc_id_token_signature.Algorithm_not_allowed
          | Oidc_id_token_signature.Unsupported_critical_header
          | Oidc_id_token_signature.Missing_key_id
          | Oidc_id_token_signature.Unknown_key_id
          | Oidc_id_token_signature.Key_not_rs256
          | Oidc_id_token_signature.Key_too_short
          | Oidc_id_token_signature.Invalid_signature
          | Oidc_id_token_signature.Invalid_expiry
          | Oidc_id_token_signature.Expired )
      | Oidc_slack.Payload_not_an_object
      | Oidc_slack.Issuer_not_slack
      | Oidc_slack.Audience_is_a_list
      | Oidc_slack.Audience_not_this_client
      | Oidc_slack.Nonce_differs
      | Oidc_slack.Team_id_missing
      | Oidc_slack.Team_id_invalid (_ : Authz_id.error)
      | Oidc_slack.User_id_missing
      | Oidc_slack.User_id_invalid (_ : Authz_id.error) ) -> true
;;

let verified ~get cache ~now ~now_ms client ~nonce token =
  let check jwks =
    Oidc_slack.verify ~jwks ~now ~client_id:(Login_client.client_id client) ~nonce token
  in
  let read_and_check () =
    let* answer = fetch_jwks ~get in
    let outcome = check answer.body in
    if keeps_the_jwks outcome
    then
      Mutex.protect cache.mutex (fun () ->
        cache.jwks
        <- Option.map
             (fun lifetime_ms -> { value = answer.body; fresh_until_ms = now_ms + lifetime_ms })
             (Oidc_google_exchange.cache_lifetime_ms answer.headers));
    Result.map_error (fun error -> Identity_refused error) outcome
  in
  match
    Mutex.protect cache.mutex (fun () ->
      match cache.jwks with
      | Some { value; fresh_until_ms } when now_ms < fresh_until_ms -> Some value
      | Some _ | None -> None)
  with
  | None -> read_and_check ()
  | Some jwks ->
    (match check jwks with
     | Ok identity -> Ok identity
     | Error error when rotated error -> read_and_check ()
     | Error error -> Error (Identity_refused error))
;;

let identity ~get ~post cache ~now ~now_ms client ~code ~nonce =
  let* token = id_token_of_code ~post client ~code in
  verified ~get cache ~now ~now_ms client ~nonce token
;;
