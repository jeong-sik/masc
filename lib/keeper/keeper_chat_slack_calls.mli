(** The Slack calls of one turn: its stream calls, each method at its own pace,
    the messages that no stop or deletion has settled yet, and the state of
    the agent session, which a stop also sets. *)

type t

val create :
  ?now:(unit -> float) ->
  ?session_turn:Slack_session_turn.t ->
  ?send_status:
    (status:Keeper_chat_slack_post.session_status ->
     (unit, Keeper_chat_slack_post.error) result) ->
  unit ->
  t

(** {1 Stream calls} *)

val transport :
  t ->
  on_post:(Slack_rest_client.post_state -> unit) ->
  (on_post:(Slack_rest_client.post_state -> unit) ->
   on_stop_post:(Slack_rest_client.post_state -> unit) ->
   Keeper_chat_slack_stream.stream_transport) ->
  Keeper_chat_slack_stream.stream_transport
(** The given transport, with this pace and these records. A call made before
    Slack's [Retry-After] is over is refused here and not sent. *)

val stop_was_posted : t -> bool
(** A stop left without a result, and its POST had started. Before the POST the
    stream can still be stopped by protected cleanup. *)

val stop_waits_out_a_limit : t -> bool
(** That stop was answered with a 429 and was waiting. *)

val unfinished_cleanup : t -> (string * Keeper_chat_slack_post.error) option
(** The first failure to delete a message, or else one to end a message, with
    the method that failed. A later stop or deletion of the same message
    settles an earlier failed stop. *)

(** {1 The pace of a growing text} *)

val preview_is_due : t -> starting:bool -> bool
(** Ask before the draft is drawn. [starting]: the next text opens a message. *)

val preview_sent : t -> unit
val restart_preview : t -> unit

(** {1 The agent session}

    A failure is logged once and never settles the reply. *)

val set_status : t -> Keeper_chat_slack_post.session_status -> unit

val resume : t -> unit
(** From [suspended] back to [processing]. *)

val end_session : t -> Keeper_chat_slack_post.session_status -> unit
(** Leave the session in this state, if the turn moved it at all. *)
