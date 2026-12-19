(** Asking Slack about an app's two tokens before they are saved.

    Saving a Keeper's own Slack app replaces its app file and starts the app
    again with the new pair. A token Slack does not accept leaves the Keeper
    unable to answer, so the save route asks Slack first and changes nothing
    unless both tokens are accepted.

    Each token is asked once, with the call the app itself makes first when it
    starts: [auth.test] for the bot token, then [apps.connections.open] for
    the app-level token. Nothing is retried: the caller is an HTTP request. *)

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

(** The two questions, as Slack answers them. *)
type slack =
  { ask_bot : bot_token:string -> (unit, Slack_app.slack_call_error) result
  ; ask_app : app_token:string -> (unit, Slack_app.slack_call_error) result
  }

val slack_api : clock:[> float Eio.Time.clock_ty ] Eio.Resource.t -> slack
(** Slack itself: [auth.test] and [apps.connections.open], each bounded by its
    request timeout. *)

val check : slack -> app_token:string -> bot_token:string -> (unit, failure) result
(** Bot token first. The app token is not asked when the bot token already
    failed. *)

val failure_message : failure -> string
(** One line for an operator. Never contains a token. *)

val failure_json : failure -> Yojson.Safe.t
(** [{ token: "app" | "bot", outcome: "refused" | "no_answer", detail }] for
    the client to phrase in its own language. *)
