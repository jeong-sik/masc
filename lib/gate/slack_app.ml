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
  | ( "ratelimited" | "service_unavailable" | "request_timeout" | "team_added_to_org"
    | "org_login_required" ) as name ->
    Transient name
  | other ->
    (match Slack_rest_client.refusal_outcome_of_code other with
     | May_have_applied -> Transient other
     | Applied_nothing | Refused_request -> Unknown other)

let error_kind (error : Slack_rest_client.error) =
  match error with
  | Delivery_withdrawn -> "delivery_withdrawn"
  | Network (Request_failed (Timed_out _ | Idle_timed_out _)) -> "timeout"
  | Network (Pool_unavailable | Request_failed
      (Connect_failed _ | Connect_held_back _ | Body_limit_exceeded _
      | Exchange_failed _ | Invalid_request _)) -> "network"
  | Http_status { code; _ } -> Printf.sprintf "http_%d" code
  | Slack_api { error; _ } ->
    (match slack_api_error_of_string error with
     | Missing_scope -> "missing_scope"
     | Auth_rejected _ -> "auth_rejected"
     | Transient _ -> "transient"
     | Unknown _ -> "slack_api")
  | Other _ -> "other"
;;

type slack_call_error =
  | Call_withdrawn
  | Network of string
  | Rate_limited
  | Server_error of int
  | Http_status of { code : int; body : string }
  | Slack_api of slack_api_error
  | Malformed_response of string

let call_error_of_rest : Slack_rest_client.error -> slack_call_error = function
  | Delivery_withdrawn -> Call_withdrawn
  | Network failure -> Network (Masc_http_client.failure_to_string failure)
  | Http_status { code; body = _ } when code = Slack_rest_client.http_too_many_requests ->
    Rate_limited
  | Http_status { code; body = _ } when code >= 500 && code <= 599 -> Server_error code
  | Http_status { code; body } -> Http_status { code; body }
  | Slack_api { error; _ } -> Slack_api (slack_api_error_of_string error)
  | Other detail -> Malformed_response detail

let retryable = function
  | Network _ | Rate_limited | Server_error _ | Slack_api (Transient _) -> true
  | Http_status _
  | Slack_api (Auth_rejected _ | Missing_scope | Unknown _)
  | Call_withdrawn | Malformed_response _ ->
    false

let slack_api_error_to_string = function
  | Auth_rejected name | Transient name | Unknown name -> name
  | Missing_scope -> "missing_scope"

let call_error_to_string = function
  | Call_withdrawn -> "Slack call no longer authorized"
  | Network detail -> "network: " ^ detail
  | Rate_limited -> "HTTP 429"
  | Server_error code -> Printf.sprintf "HTTP %d" code
  | Http_status { code; _ } -> Printf.sprintf "HTTP %d" code
  | Slack_api error -> "Slack: " ^ slack_api_error_to_string error
  | Malformed_response detail -> "unreadable answer: " ^ detail

type identity_rejection =
  | App_id_mismatch
  | Same_app_as of { keeper_name : string; app_id : string }
  | Hello_without_app_id

type close_reason =
  | Rejected of slack_call_error
  | Identity of identity_rejection
  | Gateway_unavailable

let slack_api_error_equal a b =
  match a, b with
  | Auth_rejected a, Auth_rejected b | Transient a, Transient b | Unknown a, Unknown b ->
    String.equal a b
  | Missing_scope, Missing_scope -> true
  | ( (Auth_rejected _ | Missing_scope | Transient _ | Unknown _)
    , (Auth_rejected _ | Missing_scope | Transient _ | Unknown _) ) ->
    false

let call_error_equal a b =
  match a, b with
  | Network a, Network b | Malformed_response a, Malformed_response b -> String.equal a b
  | Call_withdrawn, Call_withdrawn | Rate_limited, Rate_limited -> true
  | Server_error a, Server_error b -> Int.equal a b
  | Http_status a, Http_status b -> Int.equal a.code b.code && String.equal a.body b.body
  | Slack_api a, Slack_api b -> slack_api_error_equal a b
  | ( ( Network _ | Rate_limited | Server_error _ | Http_status _ | Slack_api _
      | Call_withdrawn | Malformed_response _ )
    , ( Network _ | Rate_limited | Server_error _ | Http_status _ | Slack_api _
      | Call_withdrawn | Malformed_response _ ) ) ->
    false

let identity_rejection_equal a b =
  match a, b with
  | App_id_mismatch, App_id_mismatch | Hello_without_app_id, Hello_without_app_id -> true
  | Same_app_as a, Same_app_as b ->
    String.equal a.keeper_name b.keeper_name && String.equal a.app_id b.app_id
  | ( (App_id_mismatch | Same_app_as _ | Hello_without_app_id)
    , (App_id_mismatch | Same_app_as _ | Hello_without_app_id) ) ->
    false

let close_reason_equal a b =
  match a, b with
  | Rejected a, Rejected b -> call_error_equal a b
  | Identity a, Identity b -> identity_rejection_equal a b
  | Gateway_unavailable, Gateway_unavailable -> true
  | (Rejected _ | Identity _ | Gateway_unavailable), (Rejected _ | Identity _ | Gateway_unavailable) ->
    false

let app_of keeper_name = "the app of Keeper " ^ keeper_name

let close_reason_to_string = function
  | Gateway_unavailable -> "no Slack gateway is running for this app"
  | Rejected error -> "refused: " ^ call_error_to_string error
  | Identity App_id_mismatch ->
    "the app-level token and the bot token belong to different Slack apps"
  | Identity (Same_app_as { keeper_name; _ }) ->
    "Keeper " ^ keeper_name ^ " also claimed this Slack app ID. "
    ^ "Keep the app on one Keeper, then save that Keeper's app settings again to reload it."
  | Identity Hello_without_app_id -> "Slack's hello named no app id"

type token_kind = App_token | Bot_token

type bot_identity = {
  bot_user_id : string;
  team_id : string;
  bot_app_id : string;
  bot_name : string option;
  team_name : string option;
}

type keeper_app_state =
  | Verifying
  | Open of { bot : bot_identity; connected : bool }
  | Closed of close_reason

type refusal =
  | Invalid_file of string
  | Missing_token of token_kind
  | Same_token_as of { keeper_name : string }

type keeper_app_entry =
  | Not_started of refusal
  | Started of keeper_app_state

let token_kind_to_string = function
  | App_token -> "app_token"
  | Bot_token -> "bot_token"

let refusal_to_string = function
  | Invalid_file detail -> "the app file is not valid: " ^ detail
  | Missing_token kind -> "the app file has no " ^ token_kind_to_string kind
  | Same_token_as { keeper_name } -> "a token is the same as " ^ app_of keeper_name ^ "'s"

type unreachable =
  | No_app_file
  | App_not_started of refusal
  | App_verifying
  | App_closed of close_reason

let unreachable_to_string = function
  | No_app_file -> "the Keeper has no Slack app of its own"
  | App_not_started refusal -> "the Keeper's Slack app did not start: " ^ refusal_to_string refusal
  | App_verifying -> "the Keeper's Slack app is not verified yet"
  | App_closed reason -> "the Keeper's Slack app is closed: " ^ close_reason_to_string reason

type token_error =
  | Slack_disabled
  | Slack_config_invalid of string
  | App_unreachable of unreachable

let token_error_to_string = function
  | Slack_disabled -> "Slack connector disabled by [slack] enabled=false"
  | Slack_config_invalid detail -> "Slack configuration rejected: " ^ detail
  | App_unreachable reason -> unreachable_to_string reason
