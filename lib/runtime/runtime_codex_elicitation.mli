(** Answers an MCP server that asks the user for input through Codex. *)

(** Cancels the request: nobody here can type an answer. *)
val cancel
  :  Runtime_codex_wire.io
  -> turn:Runtime_codex_notification.turn
  -> on_stream_event:(Runtime_codex_turn.stream_event -> unit) option
  -> id:Yojson.Safe.t
  -> Yojson.Safe.t
  -> (unit, Runtime_codex_error.error) result
