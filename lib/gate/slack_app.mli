(** Which Slack app a gateway, a status reading or a token belongs to
    (RFC a-keeper-has-its-own-slack-app §3.2).

    [Shared] is the server-wide app: its tokens are [SLACK_APP_TOKEN] and
    [SLACK_BOT_TOKEN], and its events reach Keepers through binding rows.
    [Keeper_app] is one Keeper's own app; every event it receives belongs to
    that Keeper. *)
type t =
  | Shared
  | Keeper_app of { keeper_name : string }

val compare : t -> t -> int
(** Total order for map keys: [Shared] first, then Keeper apps by name. *)

(** {1 Errors on the way to opening an app}

    RFC a-keeper-has-its-own-slack-app §3.3. [auth.test], [bots.info] and
    [apps.connections.open] share one list of [error] names (each method's
    Errors table, read 2026-12-12). This module reads only the names that
    decide what happens next. Every case keeps the name Slack sent, for the
    log and the status line. *)

type slack_api_error = private
  | Auth_rejected of string
      (** The token is missing, invalid, expired, revoked, of the wrong kind,
          or belongs to a deleted account: [not_authed], [invalid_auth],
          [token_expired], [token_revoked], [not_allowed_token_type],
          [account_inactive], [missing_args]. *)
  | Missing_scope  (** [missing_scope] *)
  | Transient of string
      (** Slack says it may pass: [ratelimited], [internal_error],
          [fatal_error], [service_unavailable], [request_timeout], and the
          migration answers [team_added_to_org], [org_login_required]. *)
  | Unknown of string  (** Any other name, as Slack sent it. *)

val slack_api_error_of_string : string -> slack_api_error
(** Exact names only. A name that differs by a character is [Unknown]. The
    type is private, so a case and the name it carries always come from
    here. *)

type slack_call_error =
  | Network of string
  | Rate_limited  (** HTTP 429 *)
  | Server_error of int  (** HTTP 5xx *)
  | Http_status of { code : int; body : string }  (** Any other status outside 2xx. *)
  | Slack_api of slack_api_error  (** [ok=false] *)
  | Malformed_response of string  (** Not Slack's JSON, or a field the call needs is missing. *)

val call_error_of_rest : Slack_rest_client.error -> slack_call_error
(** For [auth.test] and [bots.info] answers. [Slack_rest_client.Other] is what
    those parsers return for a body they cannot read. *)

val retryable : slack_call_error -> bool
(** [Network], [Rate_limited], [Server_error] and [Slack_api (Transient _)]. *)

val call_error_to_string : slack_call_error -> string

(** {1 Why an app was closed} *)

(** What the [hello]'s app id showed (RFC a-keeper-has-its-own-slack-app
    §3.3). The state machine input [Identity_rejected] carries it. *)
type identity_rejection =
  | App_id_mismatch
      (** The app-level token and the bot token belong to different apps. *)
  | Same_app_as of t  (** Another open app has the same app id. *)
  | Hello_without_app_id
      (** A Keeper app's [hello] carried no [connection_info.app_id]. *)

type close_reason =
  | Rejected of slack_call_error
      (** An opening call failed in a way that does not pass. *)
  | Identity of identity_rejection

val close_reason_equal : close_reason -> close_reason -> bool

val close_reason_to_string : close_reason -> string
(** For the log and the status line. *)
