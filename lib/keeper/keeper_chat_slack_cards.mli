(** Keeper_chat_slack_cards — one run's tool calls as Slack task cards
    (RFC a-slack-app-is-one-keepers-agent §3.4).

    A call opens a card [in_progress] when it starts, and the card turns
    [complete] or [error] when its result is ready. A card is titled by
    {!Keeper_chat_tool_trail.label}: the tool's name, then the one argument
    it acted on once the arguments arrive. The result text never goes on a
    card: [Tool_result_ready] carries none, and its digest is not redacted.

    A card's id comes from the call's stream occurrence. Within a run the
    stream scope only grows ({!Keeper_stream_tool_accum}), retried responses
    included, so one id names one call for the whole run. *)

type t

val create : unit -> t

val on_event :
  t ->
  trail:Keeper_chat_tool_trail.t ->
  Keeper_chat_events.keeper_chat_event ->
  Slack_chat_stream.task list
(** The cards [event] changed, as Slack should now show them, or [] when it
    changed none. Feed [trail] the same event first.

    - [Tool_call_start] and a named [Native_tool_start] open a card. A native
      tool the provider did not name opens none: a card needs a title, and
      no title is better than a made-up one.
    - [Tool_call_admitted] and [Tool_call_end] retitle an open card once the
      trail names it by more than its start did.
    - [Tool_result_ready] closes a card: [is_error = Some true] is [error];
      [Some false] and [None] are [complete], [None] meaning the call ended
      and was not reported as failed.
    - [Native_tool_end] closes a card: a reported error, a decline, an error
      result or a non-zero exit is [error]. Any other end was not reported as
      a failure and is [complete], as [Tool_result_ready] with [None] is.
    - [Agent_core_runtime_attempt_started] closes every open card as
      [error]: the attempt that opened them is gone.
    - [Agent_core_stream_protocol_error] with a quarantined occurrence closes
      that call's card as [error]: no result follows it. *)

val cards : t -> Slack_chat_stream.task list
(** Every card as it now is, oldest first. *)

val open_cards : t -> Slack_chat_stream.task list
(** The cards still [in_progress], oldest first. A new stream writes them
    again. *)

val fail_open : t -> Slack_chat_stream.task list
(** Close every open card as [error] and return them, oldest first. *)
