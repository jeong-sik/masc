(** The task cards of one run across the messages that show them.

    A message holds at most {!Keeper_chat_slack_stream.max_cards_per_message}
    cards. When a message ends or is deleted while the run goes on, the next
    one shows the cards still open again, and the closed ones that would be
    lost with it. *)

type t

val create : unit -> t

val on_event : t -> Keeper_chat_events.keeper_chat_event -> Slack_chat_stream.task list
(** The cards that the event changed ({!Keeper_chat_slack_cards.on_event}).
    Only events of a tool call, of a runtime attempt and of a quarantined call
    change any. *)

val any_open : t -> bool

(** {1 What Slack has taken} *)

val not_taken : t -> Slack_chat_stream.task list -> unit
(** The call that carried the latest state of these cards failed. The next call
    on their message carries them. *)

val taken : t -> Slack_chat_stream.task list -> unit

val untaken : t -> string list -> Slack_chat_stream.task list
(** The cards among these ids whose latest state Slack has not taken, oldest
    first. *)

val fail_open : t -> unit
(** Close every open card as an error that Slack has not taken yet. *)

(** {1 From one message to the next} *)

val carry : t -> string list -> unit
(** The message with these cards is being deleted. *)

val carry_none : t -> unit

val for_next_message : t -> also:Slack_chat_stream.task list -> Slack_chat_stream.task list
(** The cards for a message that starts with cards alone. [also]: closed ones
    whose end the last message did not show. *)

val for_fresh_message : t -> also:Slack_chat_stream.task list -> Slack_chat_stream.task list
(** The open cards and the closed ones that were carried or are in [also], in
    the order of the run. Past the limit the oldest closed ones are left out. *)

val started_with : t -> Slack_chat_stream.task list -> unit
(** Slack took a new message with these cards. *)
