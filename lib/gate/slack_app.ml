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
  | Slack_api { error; _ } -> Slack_api (slack_api_error_of_string error)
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

type identity_rejection =
  | App_id_mismatch
  | Same_app_as of t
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
  | Rate_limited, Rate_limited -> true
  | Server_error a, Server_error b -> Int.equal a b
  | Http_status a, Http_status b -> Int.equal a.code b.code && String.equal a.body b.body
  | Slack_api a, Slack_api b -> slack_api_error_equal a b
  | ( ( Network _ | Rate_limited | Server_error _ | Http_status _ | Slack_api _
      | Malformed_response _ )
    , ( Network _ | Rate_limited | Server_error _ | Http_status _ | Slack_api _
      | Malformed_response _ ) ) ->
    false

let identity_rejection_equal a b =
  match a, b with
  | App_id_mismatch, App_id_mismatch | Hello_without_app_id, Hello_without_app_id -> true
  | Same_app_as a, Same_app_as b -> compare a b = 0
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

let app_to_string = function
  | Shared -> "the shared app"
  | Keeper_app { keeper_name } -> "the app of Keeper " ^ keeper_name

let close_reason_to_string = function
  | Gateway_unavailable -> "no Slack gateway is running for this app"
  | Rejected error -> "refused: " ^ call_error_to_string error
  | Identity App_id_mismatch ->
    "the app-level token and the bot token belong to different Slack apps"
  | Identity (Same_app_as other) ->
    "the same Slack app is already open as " ^ app_to_string other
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
  | Same_token_as of t
  | Rows_unreadable of Channel_gate_binding_store.binding_store_error

type not_started =
  | Rows_remain of { channels : string list; direct_messages : string list }
  | Refused of refusal

type keeper_app_entry =
  | Not_started of not_started
  | Started of keeper_app_state

type keeper_route = Shared_rows | Own_app

let token_kind_to_string = function
  | App_token -> "app_token"
  | Bot_token -> "bot_token"

let not_started_to_string = function
  | Rows_remain { channels; direct_messages } ->
    let named label = function
      | [] -> []
      | _ :: _ as ids -> [ label ^ " " ^ String.concat ", " ids ]
    in
    "shared-app binding rows still name this Keeper ("
    ^ String.concat "; " (named "channels" channels @ named "direct messages of" direct_messages)
    ^ ")"
  | Refused (Invalid_file detail) -> "the app file is not valid: " ^ detail
  | Refused (Missing_token kind) -> "the app file has no " ^ token_kind_to_string kind
  | Refused (Same_token_as other) -> "a token is the same as " ^ app_to_string other ^ "'s"
  | Refused (Rows_unreadable error) ->
    "the binding rows are unreadable: "
    ^ Channel_gate_binding_store.binding_store_error_to_string error

type unreachable =
  | App_verifying
  | App_closed of close_reason

let unreachable_to_string = function
  | App_verifying -> "the Keeper's Slack app is not verified yet"
  | App_closed reason -> "the Keeper's Slack app is closed: " ^ close_reason_to_string reason

type token_error =
  | Slack_disabled
  | Shared_token_unset
  | Slack_config_invalid of string
  | App_unreachable of unreachable
  | Shared_route_missing
  | Shared_route_unreadable of Channel_gate_binding_store.binding_store_error

let token_error_to_string = function
  | Slack_disabled -> "Slack connector disabled by [slack] enabled=false"
  | Shared_token_unset -> "SLACK_BOT_TOKEN is unset or empty"
  | Shared_route_missing -> "no matching Slack binding for this reply"
  | Shared_route_unreadable error ->
    Channel_gate_binding_store.binding_store_error_to_string error
  | Slack_config_invalid detail -> "Slack configuration rejected: " ^ detail
  | App_unreachable reason -> unreachable_to_string reason
