(** One completion streamed over HTTP.

    A call makes at most three requests: the one that names the cached Gemini
    prefix, the same one again under a new credential when the provider answers
    401, and the plain one when it no longer knows the prefix
    ({!Completion_attempt.after_refusal}). Each is read by
    {!Complete_stream_wire} and followed by {!Complete_stream_progress}. *)

val emit_stream_event : (Types.sse_event -> unit) -> Types.sse_event -> unit
(** Hands the event to the consumer. An exception of the consumer is logged
    and does not end the stream; a cancellation does. *)

val record_streaming_metrics : Metrics.t -> Telemetry_event.t -> unit
(** The metrics that are read off telemetry: the time to the first chunk. *)

val complete_stream_http
  :  sw:Eio.Switch.t
  -> net:[ `Generic | `Unix ] Eio.Net.ty Eio.Resource.t
  -> ?clock:_ Eio.Time.clock
  -> ?latency_counter:Complete_common.latency_counter
  -> ?stream_idle_timeout_s:float
  -> ?first_event_timeout_s:float
  -> ?body_timeout_s:float
  -> ?observe_wire_chunk:Wire_observer.observe_chunk
  -> ?capture_id:string
  -> ?request_wire_observer:Request_wire_observer.try_observe
  -> ?admitted_body:Llm_transport.admitted_http_body
  -> ?on_http_status:(provider:string -> model_id:string -> status:int -> unit)
  -> ?on_telemetry:(Telemetry_event.t -> unit)
  -> ?metrics:Metrics.t
  -> ?connection_cache:Http_connection.cache
  -> config:Provider_config.t
  -> messages:Types.message list
  -> tools:Yojson.Safe.t list
  -> on_event:(Types.sse_event -> unit)
  -> unit
  -> (Types.api_response, Http_error.http_error) result Completion_outcome.t
(** The first-event and body budgets are each one window from this call to what
    they bound; [stream_idle_timeout_s] bounds the gap between two outputs.
    [metrics] defaults to the global sink; [on_http_status] replaces its status
    hook. *)
