(** A recorded question as the Discord message that shows it (RFC
    a-keeper-asks-in-discord-and-edits-its-own-post D2, the fourth row of its
    table). masc posts it, not the Keeper: it is made from the record, in the
    same form as the Slack question post, and carries no button, so an
    answer is given on the dashboard. *)

val post_args : Keeper_ask.ask -> Yojson.Safe.t option
(** The [keeper_surface_post] arguments that put the question in the Discord
    conversation it returns to, as a reply to the message that led to it.
    They name no one and carry no file. [None] when that is not a Discord
    conversation. *)

val outcome_json : Keeper_tool_execution.t -> Yojson.Safe.t
(** What the asking Keeper is told about the post, in the four states of
    {!Keeper_ask_slack_message.outcome_json}. *)
