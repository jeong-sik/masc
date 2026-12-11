(** Server_slack_session_stop — what Slack's agent session stop button does
    to a Keeper (RFC a-slack-app-is-one-keepers-agent §3.3).

    The stop event names the session by its channel and thread. A Slack turn's
    continuation names the same thread ([thread_ts]), so the button reaches
    the work that answers that thread: the Keeper's running operation is
    interrupted and its queued ones are cancelled. Every other operation of
    the Keeper stays. Slack keeps accepting writes to a stopped thread, so the
    host is the one that stops.

    Slack can deliver the stop minutes late (a Socket Mode reconnect). A
    message the person posted in the thread after pressing stop is new work,
    so only work whose Slack message was posted before [pressed_at] stops.
    Both timestamps are on Slack's clock. *)

type outcome =
  { interrupted : bool  (** The running operation answered the thread and was stopped. *)
  ; cancelled : int  (** Queued operations that answered the thread. *)
  }

val stop :
  base_path:string ->
  keeper_name:string ->
  channel_id:string ->
  thread_ts:string ->
  pressed_at:string ->
  (outcome, string) result
(** [pressed_at] is the stop event's [event_ts]. [Error] when it is not a
    Slack timestamp, when the Keeper's Owner or store cannot answer, or when
    an interrupt the Owner accepted failed. Nothing found to stop is [Ok]
    with [interrupted = false] and [cancelled = 0]. *)
