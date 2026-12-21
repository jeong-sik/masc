(** The recorded question as an accessible Discord message. A direct
    conversation with a known opener can carry native Components V2. *)

val interactive :
  redaction:Keeper_secret_redaction.t -> Keeper_ask.ask -> Discord_question.t option

val post_args : Keeper_ask.ask -> Yojson.Safe.t option
(** The [keeper_surface_post] arguments that put the question in the Discord
    conversation it returns to, as a reply to the message that led to it.
    They name no one and carry no file. [None] when that is not a Discord
    conversation. *)

val outcome_json : Keeper_tool_execution.t -> Yojson.Safe.t
(** What the asking Keeper is told about the post, in the four states of
    {!Keeper_ask_slack_message.outcome_json}. *)
