(** The message that shows one run while it works: its task cards, the words of
    its draft, and the moves from one Slack message to the next.

    Slack streams only append. Text that is no longer the answer is removed by
    deleting its message, and the cards go on in a new one. The calls and the
    text are Slack's, so every function that returns [unit] logs its failure and
    leaves a state that the next call can go on from. *)

type t

val create :
  ?transport:Keeper_chat_slack_stream.stream_transport ->
  calls:Keeper_chat_slack_calls.t ->
  receipt:Keeper_chat_slack_receipt.t ->
  questions:Keeper_chat_slack_questions.t ->
  mentionable:string list ->
  extra_mentionable:(unit -> string list) ->
  unit ->
  t
(** Without a [transport] nothing is shown while the run works. *)

val start_run : t -> unit
(** Delete what an earlier run left and begin with no card. *)

(** {1 While the run works} *)

val show_cards : t -> Keeper_chat_events.keeper_chat_event -> unit
(** Bring the cards that the event changed onto Slack. *)

val show_phase : t -> Keeper_chat_slack_stream.plan_phase -> unit
(** Retitle the open plan block. *)

val show_text :
  t -> response:Keeper_chat_events.text_response -> Keeper_chat_reply_draft.t -> unit
(** Bring the completed words of the draft onto Slack, when the pace allows. *)

val replace : t -> unit
(** Retire the current message before the next response or tool cards show. *)

val retire_text : t -> unit
(** {!replace} when the message holds text. *)

(** {1 The last message} *)

type line
(** The Slack calls of the turn's stream. Only the functions below make them,
    so what Slack accepted is always noted in {!stream}. *)

type place =
  | On_message of line * Keeper_chat_slack_stream.open_stream
      (** One is open, or the person stopped it. That one lists no card. *)
  | On_new_message of line
  | May_be_shown of Keeper_chat_slack_post.error
      (** A preview may still show there, and nothing can be added to it. *)
  | Off_stream

val place : t -> place
(** Where the run's last message can go. *)

val stream : t -> Keeper_chat_slack_stream.stream

val mentions : t -> string list
(** Whom the text now on the stream may mention. *)

val current_mentions : t -> string list

val last_plan_phase : t -> Keeper_chat_slack_stream.plan_phase
(** What the plan says once the turn's last message is out. *)

val last_session_status : t -> Keeper_chat_slack_post.session_status

val fail_cards : t -> unit
(** Every open card ends as an error with the next call. *)

val fresh_cards : t -> Slack_chat_stream.task list
(** The cards a last message on a new stream carries. *)

val start_last :
  ?acknowledge:(unit -> unit) ->
  t ->
  line ->
  cards:Slack_chat_stream.task list ->
  plan_phase:Keeper_chat_slack_stream.plan_phase option ->
  wire:string ->
  (Keeper_chat_slack_stream.open_stream, Slack_chat_stream.error) result
(** Start the last message on a stream of its own, with these. [acknowledge] as
    in {!Keeper_chat_slack_receipt.stream}. *)

val finish :
  t ->
  line ->
  Keeper_chat_slack_stream.open_stream ->
  chunks:Slack_chat_stream.chunk list ->
  blocks:Yojson.Safe.t list ->
  Keeper_chat_slack_stream.stream_end
(** The run's last call on its stream: [chunks] end it, after the cards
    whose latest state Slack has not taken, with [blocks] under them. *)

val delete_last :
  t ->
  line ->
  Keeper_chat_slack_stream.open_stream ->
  (unit, Keeper_chat_slack_post.error) result
(** Take the last message away, once Slack refused what {!finish} sent. *)

val discard : t -> (unit, Keeper_chat_slack_post.error) result
(** The run leaves no message: every stream message it made goes. Each
    failure is logged, and the first is returned. *)

val stop_interrupted : t -> unit
(** End the open message of an interrupted turn, its open cards as errors. *)
