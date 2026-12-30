(** A Keeper's own Slack app (RFC a-keeper-has-its-own-slack-app §3.2):
    the errors on the way to opening it, why it closed, and why a Keeper
    cannot reach Slack through it. Every event a Keeper's app receives
    belongs to that Keeper, so an app is named by its Keeper's name. *)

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
      (** Slack says it may pass: [ratelimited], [service_unavailable],
          [request_timeout], the migration answers [team_added_to_org] and
          [org_login_required], and a fault of Slack's own
          ({!Slack_rest_client.May_have_applied}). The calls read here open a
          connection or ask who the app is, so one that was applied may be
          sent again. *)
  | Unknown of string  (** Any other name, as Slack sent it. *)

val slack_api_error_of_string : string -> slack_api_error
(** Exact names only. A name that differs by a character is [Unknown]. The
    type is private, so a case and the name it carries always come from
    here. *)

type slack_call_error =
  | Call_withdrawn (** The caller lost permission before sending. *)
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

val error_kind : Slack_rest_client.error -> string
(** Safe category for diagnostics. Omits request and response material. *)

(** {1 Why an app was closed} *)

(** What the [hello]'s app id showed (RFC a-keeper-has-its-own-slack-app
    §3.3). The state machine input [Identity_rejected] carries it. *)
type identity_rejection =
  | App_id_mismatch
      (** The app-level token and the bot token belong to different apps. *)
  | Same_app_as of { keeper_name : string; app_id : string }
      (** The verified [app_id] is also configured for [keeper_name].
          The ID remains claimed while a conflicting file is still loaded. *)
  | Hello_without_app_id  (** The [hello] carried no [connection_info.app_id]. *)

type close_reason =
  | Rejected of slack_call_error
      (** An opening call failed in a way that does not pass. *)
  | Identity of identity_rejection
  | Gateway_unavailable  (** No gateway is running for this app, including on stdio. *)

val close_reason_equal : close_reason -> close_reason -> bool

val close_reason_to_string : close_reason -> string
(** For the log and the status line. *)

(** {1 A Keeper's own app} (RFC a-keeper-has-its-own-slack-app §3.2) *)

type token_kind = App_token | Bot_token

(** What [auth.test] and [bots.info] said about the app's bot token. *)
type bot_identity = {
  bot_user_id : string;
  team_id : string;
  bot_app_id : string;
  bot_name : string option;
      (** The name Slack shows for the bot, for people to read and to find the
          app by: {!Slack_user_directory.label_of_user_info} of its
          [users.info] when the app opened. [None] when that was not read. *)
  team_name : string option;
      (** [auth.test]'s [team], for people to read; [None] when Slack sent none. *)
}

type keeper_app_state =
  | Verifying
      (** Waiting for [auth.test], [bots.info] and [hello]; a failure that
          may pass is being retried. *)
  | Open of { bot : bot_identity; connected : bool }
  | Closed of close_reason  (** Final while the server runs. *)

(** Why an app file did not start. *)
type refusal =
  | Invalid_file of string  (** Unreadable, or not the expected TOML; the read error. *)
  | Missing_token of token_kind
  | Same_token_as of { keeper_name : string }
      (** The app file of Keeper [keeper_name] names the same token. *)

val refusal_to_string : refusal -> string
(** For the server log: why an app file did not start. *)

(** Decided for each app file when the server starts, or when an operator
    saves one. *)
type keeper_app_entry =
  | Not_started of refusal
  | Started of keeper_app_state

(** Why a Keeper does not reach Slack now (RFC
    a-keeper-has-its-own-slack-app §3.6). *)
type unreachable =
  | No_app_file  (** The Keeper has no app file, so no app of its own. *)
  | App_not_started of refusal  (** Its app file did not start. *)
  | App_verifying
      (** Before [hello] proved the app-level token and the bot token are
          one app that no other app uses, nothing is sent in its name. *)
  | App_closed of close_reason

val unreachable_to_string : unreachable -> string
(** Operator- and Keeper-facing explanation of why the Keeper cannot act on
    Slack. *)

(** Why no bot token was chosen for a Keeper (§3.8). *)
type token_error =
  | Slack_disabled  (** runtime.toml [[slack] enabled = false]. *)
  | Slack_config_invalid of string
      (** The [[slack]] configuration was rejected, so Slack did not open. *)
  | App_unreachable of unreachable

val token_error_to_string : token_error -> string
