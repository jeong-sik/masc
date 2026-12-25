(** Reads one provider's stream: each line or SSE payload into the events the
    accumulator takes, and what the payloads say beside them (the model's name,
    token usage, timings) into readings kept until the answer is whole. *)

type t

val create
  :  config:Provider_config.t
  -> codec:Provider_http_codec.t
  -> provider:string
  -> model:string
  -> generation:Generation_dispatch.attempt option
  -> t
(** [generation] is settled with the payload that ends the answer, for the
    codecs that name one. *)

val format : Provider_http_codec.t -> Http_error.provider_wire_format

(** {1 Frames} *)

type frame
(** One line or payload, decoded. *)

val frame_of_event : Types.sse_event -> frame
val is_empty : frame -> bool
val telemetry : frame -> Telemetry_event.t option

type decoder =
  | Lines of (string -> frame)  (** NDJSON *)
  | Payloads of (event_type:string option -> string -> frame)  (** SSE *)

val decoder : t -> message_stopped:(unit -> bool) -> decoder
(** [message_stopped] says whether the accumulator has the end of the message:
    after it a chat stream may still carry metadata, and nothing else. *)

val deliver : t -> frame -> (Types.sse_event -> unit) -> unit
(** The events of a frame with the usage read so far written into them. A
    message start that repeats an earlier one is passed on without its usage
    being counted again, and one that contradicts it is a parse failure. *)

(** {1 Failures} *)

val is_failure : Types.sse_event -> bool
val event_of_failure : Types.stream_error -> Types.sse_event

(** {1 Readings} *)

val attach : t -> Types.api_response -> Types.api_response
(** The answer with everything its stream reported beside it. *)

val prompt_ms : t -> float option

val prefill_complete
  :  t
  -> provider:string
  -> model:string
  -> Types.api_response
  -> Telemetry_event.t option
(** [None] unless the provider reported both the tokens it evaluated and the
    time that took. *)
