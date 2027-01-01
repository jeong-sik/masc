(** Read one Anthropic SSE data payload. An invalid payload produces a typed
    parse-failure event. *)

val parse_event : string option -> string -> Types.sse_event

(** A message start with missing cache counts, lifetime details or an
    unusable input total emits an accompanying usage-only delta. It
    preserves omitted cache readings separately from measured zeroes. *)
val parse_events
  :  ?on_start:(Yojson.Safe.t -> unit)
  -> ?observe_usage:(start:bool -> Yojson.Safe.t -> Types.delta_usage)
  -> string option
  -> string
  -> Types.sse_event list
