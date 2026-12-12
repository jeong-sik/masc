type t =
  | Shared
  | Keeper_app of { keeper_name : string }

let compare a b =
  match a, b with
  | Shared, Shared -> 0
  | Shared, Keeper_app _ -> -1
  | Keeper_app _, Shared -> 1
  | Keeper_app { keeper_name = a }, Keeper_app { keeper_name = b } -> String.compare a b

type slack_api_error =
  | Auth_rejected of string
  | Missing_scope
  | Transient of string
  | Unknown of string

let slack_api_error_of_string = function
  | ( "not_authed" | "invalid_auth" | "token_expired" | "token_revoked"
    | "not_allowed_token_type" | "account_inactive" | "missing_args" ) as name ->
    Auth_rejected name
  | "missing_scope" -> Missing_scope
  | ( "ratelimited" | "internal_error" | "fatal_error" | "service_unavailable"
    | "request_timeout" | "team_added_to_org" | "org_login_required" ) as name ->
    Transient name
  | other -> Unknown other

type slack_call_error =
  | Network of string
  | Rate_limited
  | Server_error of int
  | Http_status of { code : int; body : string }
  | Slack_api of slack_api_error
  | Malformed_response of string

let call_error_of_rest : Slack_rest_client.error -> slack_call_error = function
  | Network detail -> Network detail
  | Http_status { code; body = _ } when code = Slack_rest_client.http_too_many_requests ->
    Rate_limited
  | Http_status { code; body = _ } when code >= 500 && code <= 599 -> Server_error code
  | Http_status { code; body } -> Http_status { code; body }
  | Slack_api { error } -> Slack_api (slack_api_error_of_string error)
  | Other detail -> Malformed_response detail

let retryable = function
  | Network _ | Rate_limited | Server_error _ | Slack_api (Transient _) -> true
  | Http_status _
  | Slack_api (Auth_rejected _ | Missing_scope | Unknown _)
  | Malformed_response _ ->
    false

let slack_api_error_to_string = function
  | Auth_rejected name | Transient name | Unknown name -> name
  | Missing_scope -> "missing_scope"

let call_error_to_string = function
  | Network detail -> "network: " ^ detail
  | Rate_limited -> "HTTP 429"
  | Server_error code -> Printf.sprintf "HTTP %d" code
  | Http_status { code; body } -> Printf.sprintf "HTTP %d: %s" code body
  | Slack_api error -> "Slack: " ^ slack_api_error_to_string error
  | Malformed_response detail -> "unreadable answer: " ^ detail
