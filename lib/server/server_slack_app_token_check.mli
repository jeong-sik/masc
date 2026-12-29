(** Asking Slack about an app's two tokens before they are saved.

    Saving a Keeper's own Slack app replaces its app file and starts the app
    again with the new pair. A token Slack does not accept leaves the Keeper
    unable to answer, so the save route asks Slack first and changes nothing
    unless both tokens are accepted.

    Each Slack method runs at most once. Bot identity comes from [auth.test]
    and [bots.info]. [users.info] supplies a best-effort display name.
    The URL obtained with [apps.connections.open] goes
    directly to the gateway, where the socket hello still checks the pair. *)

type token =
  | App_token
  | Bot_token

type failure =
  | Refused of { token : token; error : Slack_app.slack_call_error }
      (** Slack named its reason for saying no: the token itself has to
          change. *)
  | No_answer of { token : token; error : Slack_app.slack_call_error }
      (** Nothing from Slack to go by: the network, a rate limit, a failure on
          Slack's side, or an answer that could not be read. *)

type slack =
  { ask_bot : bot_token:string -> (Server_slack_open_call.checked_bot, Slack_app.slack_call_error) result
  ; ask_app : app_token:string -> (string, Slack_app.slack_call_error) result
  }

type checked = private
  { keeper_name : string
  ; tokens : Server_slack_keeper_apps.tokens
  ; bot : Server_slack_open_call.checked_bot
  ; opening : Slack_socket_client.opening
  }
(** One assignment to save and start. Only the two supplied tokens and
    the app ID verified by Slack belong in the private app file. *)

type refusal =
  | Token of failure
  | Already_assigned of string
  | Identification_pending

val slack_api : clock:[> float Eio.Time.clock_ty ] Eio.Resource.t -> slack

val check :
  ?other_reservations:(string * string) list ->
  slack -> keeper_name:string -> Server_slack_keeper_apps.tokens -> (checked, refusal) result
(** Bot token first. A known app conflict cannot open a second socket or
    replace an unrelated app file. Check again after the network call. *)

val failure_message : failure -> string
(** One line for an operator. Never contains a token. *)

val failure_json : failure -> Yojson.Safe.t
(** [{ token: "app" | "bot", outcome: "refused" | "no_answer", detail }] for
    the client to phrase in its own language. *)
