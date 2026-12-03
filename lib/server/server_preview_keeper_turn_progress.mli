(** The live progress of a person's Keeper turn, for its owner's screens.

    A turn of {!Server_preview_keeper_turn} streams its answer for up to its
    timeout before the answer row is written. While it streams, a
    {!changed_event} goes to {!Sse.Account_observers}: no hub session receives
    it, and the account observer stream shows it to the Keeper's owner alone
    ({!Server_account_dashboard_bridge.observer_event_visible_to}).

    The event is [{"type", "name", "ts_unix", "activity", "text_tail"}].
    [name] is the Keeper's engine name. [activity] is the word of
    {!Keeper_turn_preview.activity_to_json}: [Awaiting_response] once the
    turn starts, [Receiving_response] once its text arrives. [text_tail] is
    the last {!Keeper_turn_preview.tail_bytes} bytes of that text, cut on a
    UTF-8 boundary. *)

val changed_event : string
(** ["person_keeper_turn_changed"]. *)

(** The progress of one turn. *)
type t

val start : engine_name:Authz_types.Engine_name.t -> now:(unit -> float) -> t
(** Nothing is sent before {!observe} sees the turn start. [now] is the wall
    clock, in seconds. *)

val observe : t -> Runtime_claude_code.stream_event -> unit
(** Takes the turn's stream events, as its [on_stream_event]. A change is sent
    when {!Server_turn_preview_broadcast.post_interval_s} has passed since the
    last send; until then it waits for a later event. The answer row that ends
    the turn is announced by [keeper_chat_appended], and its reader reads the
    whole answer, so a change still waiting when the turn ends is not sent. *)
