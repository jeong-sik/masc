(** Read one Anthropic SSE data payload. An invalid payload produces a typed
    parse-failure event. *)

val parse_event : string option -> string -> Types.sse_event

(** A message start with a reported cache-write lifetime also emits a
    usage-only delta, immediately after the start. *)
val parse_events : string option -> string -> Types.sse_event list
