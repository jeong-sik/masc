(** How far one streamed attempt has come, what of it was measured, and the one
    summary it ends with.

    The attempt feeds it the frames in wire order. It hands every event to the
    consumer, and from the same events it knows which budget governs the next
    wait, what a stall is reported under, and the counts and gaps of the
    summary. *)

type t

val create
  :  provider:string
  -> model:string
  -> latency:Complete_common.latency_counter
  -> on_event:(Types.sse_event -> unit)
  -> on_telemetry:(Telemetry_event.t -> unit)
  -> on_gap:(chunk_index:int -> inter_chunk_ms:float -> unit)
  -> t

val frame
  :  t
  -> is_tool_use_at:(int -> bool)
  -> empty:bool
  -> ((Types.sse_event -> unit) -> unit)
  -> unit
(** [frame t ~is_tool_use_at ~empty deliver] is one frame off the wire.
    [deliver show] calls [show] for each event the consumer is to see.
    [is_tool_use_at] says whether the block at an index is a tool call, and is
    asked after the accumulator has taken the event. [empty] says the frame decoded to no event: it is no chunk of the
    answer and is not measured. *)

val take_output : t -> Http_stream_reader.dispatched_event
(** [Output] when an event since the last call carried production, which is what
    renews the inter-token budget. A keep-alive is not one: a provider sending
    nothing but heartbeats would otherwise hold the stream for the whole turn. *)

val budget_phase : t -> Http_stream_reader.budget_phase

val first_chunk_ms : t -> float option

val waiting_label : t -> string
(** What the stream was doing when it went quiet, as a timeout names it. *)

val timed_out : t -> knob:Http_stream_reader.timeout_knob -> string -> Http_error.http_error
(** [timed_out t ~knob message] reports the timeout to the consumer and to
    telemetry, finishes the summary, and returns the error of the attempt. The
    phase, the telemetry and the label come from one fact, the position: until
    the first output the budget that ran out was the first-event one, whatever
    structural frame or ping came last. *)

val finish : t -> Telemetry_event.streaming_terminal -> unit
(** Emits the summary the first time it is called and does nothing after that:
    the paths that end an attempt early finish it before the common ones. *)
