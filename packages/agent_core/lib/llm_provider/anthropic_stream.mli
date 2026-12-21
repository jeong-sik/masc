(** Read one Anthropic SSE data payload. An invalid payload produces a typed
    parse-failure event. *)

val parse_event : string option -> string -> Types.sse_event

(** A message start with a reported cache-write lifetime also emits a
    usage-only delta, immediately after the start. *)
val parse_events
  :  ?on_start:(Yojson.Safe.t -> unit)
  -> ?on_usage_json:(Yojson.Safe.t -> unit)
  -> string option
  -> string
  -> Types.sse_event list
