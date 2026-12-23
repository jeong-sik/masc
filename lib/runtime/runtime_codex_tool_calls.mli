(** Answers the app-server's tool calls while a turn runs, and keeps what each call came to. *)

val dynamic_tool_spec : isolated:bool -> Runtime_codex_turn.dynamic_tool -> [> `Assoc of (string * Yojson.Safe.t) list ]

val with_turn_dispatch : Runtime_codex_wire.io -> terminal_tools_closed:bool ref -> tools:Runtime_codex_turn.dynamic_tool list -> tool_call_count:int ref -> tool_effect_attempted:bool ref -> on_stream_event:(Runtime_codex_turn.stream_event -> unit) option -> on_undelivered_tool_result:(Runtime_codex_turn.undelivered_tool_result -> (unit, string) result) -> on_tool_response_confirmed:(call_id:string -> unit) -> on_terminal_http_failure:(status:int -> received_at:Mtime.t -> unit) -> thread_id:string -> turn_id:string -> (Runtime_codex_wire.io -> ('a, Runtime_codex_error.error) result) -> ('a, Runtime_codex_error.error) result
