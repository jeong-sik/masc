(** What an adapter that waits for the end of one chat run reads from the run's
    events. It needs four things: the reply details, the end of the run, an
    error, and the bus closing. Every other event is progress it ignores. *)

type t =
  | Closed  (** The publisher closed the bus; no event follows. *)
  | Reply of Keeper_chat_events.reply_details
  | Finished  (** The run ended; the adapter delivers what it collected. *)
  | Failed of Keeper_chat_events.terminal_failure
  | Progress

val of_event : Keeper_chat_events.keeper_chat_event -> t
(** One arm per event variant and no wildcard: a new variant does not compile
    until it is classified here. *)

val is_terminal : Keeper_chat_events.keeper_chat_event -> bool
(** [true] for the event that ends a run, [Finished] or [Failed _]. A reader
    that holds events outside the bus, such as the journal or the Dashboard
    projection, asks the same question here. *)

val read : Keeper_chat_events.t -> t
(** The next event of the bus, classified. Blocks like
    {!Keeper_chat_events.subscribe}. *)

type reply_stage = Intermediate | Final_answer

val reply_stage : Keeper_chat_blocks.connector_projection option -> reply_stage
(** Classify the run before the channel hides a waiting status. *)

val withheld_notice : reply_stage -> string
(** A decision on intermediate media says nothing about the final answer. *)

val answer_not_sent_notice : string
(** Public notice for a response withheld before the channel received it.
    Neither the withheld draft nor the reviewer's decision is interpolated. *)

val failure_notice : Keeper_chat_notice.t -> string
(** The text a chat channel sends when the run ends in [Failed _].
    Discord, Slack and Telegram send this same notice, so the asker learns
    the run failed whichever channel asked. *)

val visible_text : Keeper_chat_events.reply_details -> string option
(** The text a plain-text channel sends for a reply: the words of the answer,
    or the words of a turn that stops for an approval, when they are not blank.
    Every other outcome has no text to send, because the turn spoke somewhere
    else or said nothing. *)
