(** Answers the app-server's tool calls while a turn runs, and keeps what each call came to. *)

val dynamic_tool_spec :
  isolated:bool ->
  Runtime_codex_turn.dynamic_tool ->
  [> `Assoc of (string * Yojson.Safe.t) list ]
(** How a tool is declared to a thread. An isolated thread takes no deferred
    tool, so its declaration carries every schema at once. *)

val with_turn_dispatch :
  Runtime_codex_wire.io ->
  tools:Runtime_codex_turn.dynamic_tool list ->
  tool_call_count:int ref ->
  tool_effect_attempted:bool ref ->
  on_stream_event:(Runtime_codex_turn.stream_event -> unit) option ->
  on_undelivered_tool_result:
    (Runtime_codex_turn.undelivered_tool_result -> (unit, string) result) ->
  on_tool_response_confirmed:(call_id:string -> unit) ->
  on_terminal_http_failure:(status:int -> received_at:Mtime.t -> unit) ->
  turn:Runtime_codex_notification.turn ->
  (Runtime_codex_wire.io -> ('a, Runtime_codex_error.error) result) ->
  ('a, Runtime_codex_error.error) result
(** [with_turn_dispatch io ~turn … read_turn] runs [read_turn] with an [io] that
    answers the tool calls of [turn] itself and hands over every other message.
    The message that ends the turn comes last, once every admitted call is
    settled.

    An answer that can no longer reach the turn goes to
    [on_undelivered_tool_result]. [on_tool_response_confirmed] runs when the
    server's own item shows the answer that was written to it. *)
