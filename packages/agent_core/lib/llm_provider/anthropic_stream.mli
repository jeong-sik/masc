(** Read one Anthropic SSE data payload. An invalid payload produces a typed
    parse-failure event. *)

val parse_event : string option -> string -> Types.sse_event

(** A message start with write details or an unusable input total also
    emits a usage-only delta carrying its independent observations. *)
val parse_events
  :  ?on_start:(Yojson.Safe.t -> unit)
  -> ?observe_usage:(start:bool -> Yojson.Safe.t -> Types.delta_usage)
  -> string option
  -> string
  -> Types.sse_event list
