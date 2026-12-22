(** Server_slack_session_stop — what Slack's agent session stop button does
    to a Keeper (RFC a-slack-app-is-one-keepers-agent §3.3).

    The current owner or a code guest stops only their own work in the same workspace,
    channel and thread. The host checks the installation and actor before
    reading the queue and again before cancelling or interrupting. A Slack turn's
    continuation names the same thread ([thread_ts]), so the button reaches
    the work that answers that thread: the Keeper's running operation is
    interrupted and its queued ones are cancelled. Every other operation of
    the Keeper stays. Slack keeps accepting writes to a stopped thread, so the
    host is the one that stops.

    Slack can deliver the stop minutes late (a Socket Mode reconnect). A
    message the person posted in the thread after pressing stop is new work,
    so only work whose Slack message was posted before [pressed_at] stops.
    Both timestamps are on Slack's clock. A frozen batch runs and settles as
    one execution. If any member falls outside this stop, all members stay. *)

type outcome =
  { interrupted : bool  (** The running operation answered the thread and was stopped. *)
  ; cancelled : int  (** Queued executions cancelled, counting a batch once. *)
  }

val stop :
  base_path:string ->
  keeper_name:string ->
  registration:string ->
  team_id:string ->
  sender_team_id:string ->
  user_id:string ->
  authorize:(unit -> (bool, string) result) ->
  channel_id:string ->
  thread_ts:string ->
  pressed_at:string ->
  (outcome, string) result
(** [registration] identifies the owner registration or code grant at
    the press. The actor's [sender_team_id] and the installation's [team_id]
    must each match their original value, including through Slack Connect.
    [authorize] checks that registration and live membership at each Owner
    effect, including cancellation after a running child requeues. It must
    also work on a store worker. A lost permission halts the walk. An
    uncertain read refuses the receipt for retry.
    [pressed_at] is the stop event's [event_ts]. [Error] when it is not a
    Slack timestamp, when the Keeper's Owner or store cannot answer, or when
    an interrupt the Owner accepted failed. Nothing found to stop is [Ok]
    with [interrupted = false] and [cancelled = 0]. *)
