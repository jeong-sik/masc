(** OTel Spans — OpenTelemetry span lifecycle for masc.

    While enabled via {!Otel_config.enabled} or {!set_runtime_enabled},
    creates spans and exports them over OTLP. Otherwise every operation only
    runs its body.

    @since 2.103.0 *)

(** [is_exporter_active ()] reports whether an OTLP exporter backend is registered. *)
val is_exporter_active : unit -> bool

(** [is_exporter_degraded ()] reports whether the exporter backend exists but
    its tick fiber stopped after an unrecoverable internal error. *)
val is_exporter_degraded : unit -> bool

(** [last_degradation_error ()] returns the last exporter degradation cause. *)
val last_degradation_error : unit -> string option

(** [last_successful_export ()] returns the Unix timestamp of the last
    successful export, or [None] if the exporter has never been active. *)
val last_successful_export : unit -> float option

(** [consecutive_failures ()] returns the number of consecutive health check
    or export failures since the last successful connection. *)
val consecutive_failures : unit -> int

(** Stop the currently installed export backend's send loop. The probe
    supervisor remains: a reachable collector installs a fresh backend. *)
val stop_current_export_backend : unit -> unit

(** Persistently override the enabled resolution for span operations and the
    exporter. [false] also retires the exporter's probe supervisor on its next
    tick, so a runtime telemetry disable fully stops OTel fibers. *)
val set_runtime_enabled : bool -> unit

(** Setup OTLP exporter with a custom setup thunk.
    No-op when [enabled=false]. Sets [is_exporter_active] accordingly. *)
val setup_exporter_with :
  ?enabled:bool -> endpoint:string -> setup:(unit -> unit) -> unit -> unit

(** Setup OTLP exporter using the cohttp-eio HTTP/protobuf backend.
    Forks a 500ms tick fiber under [sw] for periodic batch flush.
    [endpoint] defaults to {!Otel_config.endpoint}. When OTel is disabled,
    which it is until {!Otel_config.load} has run, only writes a warning if
    [OTEL_EXPORTER_OTLP_ENDPOINT] is set. *)
val setup_exporter
  :  ?endpoint:string
  -> ?probe_interval:float
  -> sw:Eio.Switch.t
  -> Eio_unix.Stdenv.base
  -> unit

(** [service_of_uri uri] is the service [probe_endpoint] connects to: the
    port [uri] names, or else its scheme (["http"] when it has none), which
    getaddrinfo maps to that scheme's port. cohttp-eio, the exporter's HTTP
    client, picks the port the same way. Pure. *)
val service_of_uri : Uri.t -> string

(** Why [probe_endpoint] could not reach the collector. [No_address] is a
    host that resolved to nothing, which is also how [Unix.getaddrinfo]
    reports an unknown host or a resolver failure. [Probe_raised] carries the
    exception the connect (or the resolver call itself) raised, such as a
    refused or unreachable connection. *)
type probe_failure =
  | No_address
  | Probe_raised of exn

(** Text of a [probe_failure] for the health-check log lines. A
    [Probe_raised] text is [Printexc.to_string] of the exception and can span
    two lines. *)
val probe_failure_to_string : probe_failure -> string

(** [probe_endpoint ~env endpoint] resolves the host of [endpoint], opens a TCP
    connection and closes it again. [Ok ()] means the collector accepted the
    connection. Cancellation is re-raised, never returned as a failure. *)
val probe_endpoint :
  env:Eio_unix.Stdenv.base -> string -> (unit, probe_failure) result

(** Flush pending spans and remove the OTLP backend.
    Safe to call when disabled (no-op). Resets [is_exporter_active] to [false]. *)
val shutdown : ?enabled:bool -> unit -> unit

(** [with_span ~name ~kind ~attrs f] wraps [f] in an OTel span.
    When disabled (by config or runtime override), calls [f] with a no-op
    trace-id extractor.
    [f] receives a thunk that returns [Some (trace_id_hex, span_id_hex)]
    inside a span, [None] otherwise.

    [force_new_trace_id] starts a fresh trace root instead of nesting under
    the ambient parent. Use at operation boundaries to keep traces small. *)
val with_span :
  name:string ->
  ?kind:Opentelemetry.Span.kind ->
  ?attrs:Opentelemetry.key_value list ->
  ?force_new_trace_id:bool ->
  ((unit -> (string * string) option) -> 'a) ->
  'a

(** [without_span f] runs [f] with no span open. A fiber starts with the span of
    the fiber that made it. One that outlives that span opens its work here:
    otherwise its spans stay children of an ended one, and what it adds to the
    active span is lost. *)
val without_span : (unit -> 'a) -> 'a

(** [add_event ~name ~attrs ()] appends an event to the active OTel span.
    No-op when OTel is disabled or when no ambient span exists. *)
val add_event :
  name:string -> ?attrs:Opentelemetry.key_value list -> unit -> unit

(** [add_attrs ~attrs ()] appends attributes to the active OTel span.
    No-op when OTel is disabled or when no ambient span exists. *)
val add_attrs : ?attrs:Opentelemetry.key_value list -> unit -> unit

(** Mark the current operation as failed once its result is known.
    An individual attempt may still recover inside that operation. *)
val mark_error : error_type:string -> unit

(** Temporarily override event emission and enabled resolution for focused
    tests, restoring the previous override on return or exception. *)
val with_test_event_emitter :
  enabled:bool ->
  emit_event:(name:string -> attrs:Opentelemetry.key_value list -> unit) ->
  ?emit_attrs:(attrs:Opentelemetry.key_value list -> unit) ->
  ?set_status:(Opentelemetry.Span_status.t -> unit) ->
  (unit -> 'a) ->
  'a

(** [current_trace_id ()] returns the active OTel trace ID as hex, or [None]
    when disabled or when no ambient span exists. *)
val current_trace_id : unit -> string option

module For_testing : sig
  (** Run [f] and restore the previous runtime-enabled override on return or
      exception. *)
  val preserve_runtime_enabled : (unit -> 'a) -> 'a
end
