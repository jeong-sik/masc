(** Standalone LLM completion: build request, send via transport, parse response.

    Self-contained in llm_provider -- no agent_core dependency.
    Consumers can call these functions directly.

    @since 0.46.0  Sync completion
    @since 0.53.0  Streaming
    @since 0.54.0  Optional cache + metrics hooks
    @since 0.78.0  Transport abstraction

    @stability Internal
    @since 0.93.1 *)

type model_identity = Reported_model | Configured_model_fallback
(** [Reported_model] preserves the provider-parsed model, including absence as
    an empty string, for callers that must validate attribution. It bypasses
    response caches, which may already contain fallback-annotated identities. *)

(** {1 Canonical Prepared Request} *)

(** One opaque completion request after all caller-owned projection. *)
type prepared_request

(** The request paired with the exact admitted built-in HTTP serialization. *)
type serialized_request

(** The same request paired with provider-native measurement evidence. *)
type measured_request

(** The measured request after its declared context window admits it. *)
type admitted_request

type context_fit =
  { input_tokens : int
  ; reserved_output_tokens : int
  ; max_context_tokens : int
  }

type fit_error =
  | Context_limit_unknown of { model_id : string }
  | Invalid_context_limit of
      { model_id : string
      ; max_context_tokens : int
      }
  | Output_reservation_unknown of { model_id : string }
  | Context_window_exceeded of context_fit
  | Serving_constraint_rejected of
      { constraint_ : Serving_constraint.t
      ; reason : Serving_constraint.admission_error
      }

(** Build the single request value used by measurement and dispatch. Existing
    [complete] and [complete_stream] calls are compatibility wrappers over this
    constructor; they no longer own a separate request projection. *)
val prepare_request
  :  config:Provider_config.t
  -> messages:Types.message list
  -> ?tools:Yojson.Safe.t list
  -> ?trace_context:(string * string) list
  -> ?capture_id:string
  -> ?stream_idle_timeout_s:float
  -> ?first_event_timeout_s:float
  -> ?body_timeout_s:float
  -> unit
  -> prepared_request

(** Serialize and admit the exact final completion body before any optional
    provider-native token-measurement round-trip. [stream = true] includes every
    transport-owned stream-field injection. The returned immutable artifact
    freezes the codec, body bytes, and digest consumed by a later admitted
    built-in HTTP dispatch. The check is pure; the body is the provider's to
    accept or refuse. *)
val admit_request_body
  :  stream:bool
  -> prepared_request
  -> (serialized_request, Http_error.http_error) result

(** Retain the serialization fact owned by an admitted body when a later
    measurement or local admission rejects the request before completion.
    This does not assert dispatch or provider acceptance. *)
val serialized_outcome : serialized_request -> 'a -> 'a Completion_outcome.t

(** What the measurement is ahead of, and the caller's bounds for it; see
    {!Prepared_completion_request.next_stage}. *)
type 'clock measurement_next_stage = 'clock Prepared_completion_request.next_stage =
  | Completion of { call_window : 'clock Deadline_window.t }
  | Stream of
      { admission_window : 'clock Deadline_window.t
      ; first_event_timeout_s : float option
      }

(** Validate and measure the exact prepared request through the provider-native
    count protocol. Invalid local configuration fails before admission or I/O;
    the count round-trip uses the same provider admission authority as
    completion dispatch, so it waits for the endpoint's permit like the stage
    after it. [timeout_s] bounds the count round trip on its own;
    [next_stage] carries the bounds of the stage the measurement is ahead of,
    which the permit wait and the round trip run under (the phases are named
    there). A first-event budget given without [clock] is refused as
    [AcceptRejected] before any I/O, never applied loosely; the call and
    admission windows carry their own clock. Unsupported protocols return the
    existing typed [Unsupported] measurement error; no estimate is used. *)
val measure_request
  :  ?connection_cache:Http_connection.cache
  -> ?clock:'clock Eio.Time.clock
  -> ?timeout_s:float
  -> next_stage:'clock Eio.Time.clock measurement_next_stage
  -> ?permit_wait:Provider_admission.permit_wait Atomic.t
  -> sw:Eio.Switch.t
  -> net:[ `Generic | `Unix ] Eio.Net.ty Eio.Resource.t
  -> serialized_request
  -> (measured_request, Count_tokens_sync.completion_request_error) result

(** Seconds the count round trip took, the permit wait excluded; [None] when
    it was not timed (no clock). *)
val count_round_trip_s : measured_request -> float option

(** The admitted request with the first-event budget the stream stage will
    arm: what the count round trip left of the caller's. *)
val with_first_event_timeout_s : float -> admitted_request -> admitted_request

(** Resolve the validated positive context-token limit from the explicit
    [max_context] config value, or the exact model capability when none was
    supplied. Pure: performs no measurement I/O. [Context_limit_unknown] when no
    limit is declared, [Invalid_context_limit] when it is non-positive. Callers
    resolve this before measurement so a pre-knowable limit failure never costs a
    count round-trip. *)
val resolve_context_limit : prepared_request -> (int, fit_error) result

val requires_token_measurement : prepared_request -> bool
val serving_constraint : prepared_request -> Serving_constraint.t option

(** Admit the measured request against the [max_context_tokens] resolved by
    {!resolve_context_limit}. The output-token reservation is the effective value
    carried by the same provider request artifact. A missing reservation and
    context overflow are explicit. *)
val admit_request
  :  now_unix_s:int
  -> max_context_tokens:int
  -> measured_request
  -> (admitted_request, fit_error) result

val admitted_fit : admitted_request -> context_fit

(** Serialize the exact final body shape that the built-in HTTP transport would
    send and return metadata only. Streaming inspection includes every
    transport-owned field injection such as [stream_options.include_usage].

    The function performs no network I/O; callers may use [body_bytes] to
    project an input. All other request validation remains active. The request body, headers, prompts, and
    tool arguments are not returned. *)
val inspect_serialized_request
  :  stream:bool
  -> config:Provider_config.t
  -> messages:Types.message list
  -> ?tools:Yojson.Safe.t list
  -> unit
  -> (Request_wire_observer.observation, Http_error.http_error) result

(** {1 Transport} *)

(** Opaque handle for a monotonic latency measurement.
    See {!Complete_common.start_latency_counter} for creation. *)
type latency_counter = Complete_common.latency_counter

(** Create an HTTP-based transport.
    Wraps the internal HTTP completion pipeline into a
    {!Llm_transport.t} value that can be passed to [complete]
    or [complete_stream] via [?transport].

    When [connection_cache] is supplied, the transport reuses idle
    HTTP connections and parks them back after each request.

    When [latency_counter] is supplied, the transport's streaming
    path shares that counter instead of allocating its own. The
    per-request [complete_stream] entry point already shares its
    counter for the direct-HTTP path; this parameter is useful when
    constructing a transport that should also share a counter with
    its caller. Arbitrary non-HTTP transports still use their own
    latency measurement because [Llm_transport.t.invoke_stream]
    does not accept a counter.

    Streaming idle deadlines are request-owned. Configure them through
    [complete_stream] or the agent option that populates
    [Llm_transport.completion_request.stream_idle_timeout_s]; the transport
    constructor does not carry a competing timeout value.

    @since 0.78.0 *)
val make_http_transport
  :  ?clock:_ Eio.Time.clock
  -> ?body_timeout_s:float
  -> ?connection_cache:Http_connection.cache
  -> ?latency_counter:latency_counter
  -> sw:Eio.Switch.t
  -> net:[ `Generic | `Unix ] Eio.Net.ty Eio.Resource.t
  -> unit
  -> Llm_transport.t

(** {1 Sync Completion} *)

(** Execute a single LLM completion round-trip.

    When [transport] is provided, uses that transport for I/O.
    Otherwise falls back to the built-in HTTP transport.

    With the built-in HTTP transport and a static credential, [cache] checks
    the exact serialized request before I/O and stores successful responses.
    Injected transports and refreshable credentials bypass this optional
    response cache. Injected transports still run normally, without requiring
    an HTTP codec or serialization. Provider prompt caching is independent.
    When [connection_cache] is provided, the built-in HTTP transport reuses idle
    connections. It has no effect when a custom [transport] is supplied.
    When [metrics] is provided, fires lifecycle callbacks. Injected
    transports receive [observe_http_status] for statuses observed on the
    wire, including when response parsing subsequently fails. A completion
    by itself supplies no HTTP status.

    Returns the response result together with immutable request provenance.
    [Cache_reused] describes the current lookup body, without asserting a new
    dispatch or reconstructing the original cached call. Native provenance
    survives errors and response annotation; observers are independent.

    @return an outcome with [Ok api_response] on success (possibly from cache)
    @return an outcome with [Error http_error] on failure. A response with no content blocks
    fails closed as [ProviderFailure { kind = Empty_completion { stop_reason } }]
    for built-in HTTP, cache, and injected transports alike. *)
val complete
  :  sw:Eio.Switch.t
  -> net:[ `Generic | `Unix ] Eio.Net.ty Eio.Resource.t
  -> ?clock:_ Eio.Time.clock
  -> ?transport:Llm_transport.t
  -> config:Provider_config.t
  -> messages:Types.message list
  -> ?tools:Yojson.Safe.t list
  -> ?trace_context:(string * string) list
  -> ?model_identity:model_identity
  -> ?cache:Cache.t
  -> ?connection_cache:Http_connection.cache
  -> ?metrics:Metrics.t
  -> ?body_timeout_s:float
  -> ?call_timeout_s:float
  -> ?capture_id:string
  -> ?request_wire_observer:Request_wire_observer.try_observe
  -> unit
  -> (Types.api_response, Http_error.http_error) result Completion_outcome.t

(** Dispatch an already measured and admitted request. The transport receives
    the request owned by [admitted_request]; callers cannot substitute config,
    messages, tools, or trace context after measurement.

    [call_window] is the whole-call window the caller opened before measuring
    the request, the one the measurement already spent from. The completion
    spends what is left of it from the same [deadline_at], with the
    [call_timeout_s] contract below: a permit wait still going when it closes
    ends as [Queue] with nothing sent, a round trip as [Non_streaming_body],
    and the messages name [call_timeout_s] with the budget as declared. *)
val complete_admitted
  :  sw:Eio.Switch.t
  -> net:[ `Generic | `Unix ] Eio.Net.ty Eio.Resource.t
  -> ?clock:'a Eio.Time.clock
  -> ?transport:Llm_transport.t
  -> admitted_request
  -> ?cache:Cache.t
  -> ?connection_cache:Http_connection.cache
  -> ?metrics:Metrics.t
  -> ?body_timeout_s:float
  -> call_window:'a Eio.Time.clock Deadline_window.t
  -> ?permit_wait:Provider_admission.permit_wait Atomic.t
  -> ?request_wire_observer:Request_wire_observer.try_observe
  -> unit
  -> (Types.api_response, Http_error.http_error) result Completion_outcome.t

(** Dispatch a request whose exact final body already passed byte admission,
    without attaching token-fit evidence. This is the typed body-only path;
    callers that require token fit must use {!complete_admitted}. *)
val complete_serialized
  :  sw:Eio.Switch.t
  -> net:[ `Generic | `Unix ] Eio.Net.ty Eio.Resource.t
  -> ?clock:_ Eio.Time.clock
  -> ?transport:Llm_transport.t
  -> serialized_request
  -> ?cache:Cache.t
  -> ?connection_cache:Http_connection.cache
  -> ?metrics:Metrics.t
  -> ?body_timeout_s:float
  -> ?call_timeout_s:float
  -> ?permit_wait:Provider_admission.permit_wait Atomic.t
  -> ?request_wire_observer:Request_wire_observer.try_observe
  -> unit
  -> (Types.api_response, Http_error.http_error) result Completion_outcome.t
(** [body_timeout_s] is the caller-owned deadline, in seconds, for the provider
    round-trip of a non-streaming call after a cache miss. It must be finite and
    greater than zero and requires [clock].

    It starts once the endpoint's admission permit is held, not when [complete]
    is called. When [config.max_concurrent_requests] is declared and the
    endpoint is saturated, the wait for a permit is queueing (see
    {!Provider_admission}) and is unbounded by this value, so a caller that sets 30 seconds can still wait
    longer than that in total.

    [permit_wait] is the caller's cell a bounded wait for the admission
    permit writes as it begins and ends ({!Provider_admission.permit_wait});
    an unbounded wait writes nothing, and a permit granted at once is no
    wait. A caller that stands its own watchdog down while a permit wait is
    on can, because the wait it sees always has a deadline of its own, and
    the instant the wait settled is the one it counts from again.

    [call_timeout_s] bounds both, in seconds from the call: the wait for the
    admission permit and the round trip after it. It must be finite and
    greater than zero and requires [clock]. When the permit is not granted in
    time the result is [Error (TimeoutError { phase = Queue; _ })], no request
    was sent, and the waiter has left its queue. After the permit the round
    trip runs under what the wait left and ends as
    [Error (TimeoutError { phase = Non_streaming_body; _ })]. A declared
    [body_timeout_s] still arms inside it, so whichever bound is narrower
    fires and its message names that parameter (#27888).

    Both contracts are validated before
    cache lookup, so an invalid value or missing clock is rejected as [Error
    (AcceptRejected _)] even when a cached response exists.

    With no injected [transport], the built-in HTTP path owns the single
    deadline around [Http_client.post_sync]; [config.connect_timeout_s] is not
    added as a nested sync deadline. With an injected [transport], [complete] applies the resolved
    deadline around [Llm_transport.t.invoke_sync]. On expiry the result is
    [Error (TimeoutError { phase = Non_streaming_body; _ })] with a
    message that identifies the body deadline. The typed failure is returned
    unchanged so the caller can schedule any later attempt independently.
    Only expiry of this outer deadline is projected that way; an exception
    raised by an injected transport is not relabelled as caller-deadline expiry.

    Distinct from {!complete_stream}'s [stream_idle_timeout_s] (which
    has no analogue here — there are no intermediate lines to count).
    Omitting this argument adds no caller-owned deadline around either sync
    path; an injected transport may still enforce its own internal contract.
    @since 0.195.0 *)

(** {1 Streaming Completion} *)

(** Execute a streaming LLM completion.
    On the built-in HTTP path, raw provider events enter one canonical stream
    state before [on_event]: accepted events are projected in order, exact
    explicitly typed cumulative [TextSnapshot] values are reduced to their
    unseen suffix, exact snapshot replays are suppressed, ordinary [TextDelta]
    chunks always append, and an invalid raw event is replaced by one typed failure.
    The returned {!Types.api_response} is assembled from those same canonical
    decisions. An injected {!Llm_transport.t} owns the equivalent normalization
    contract and must keep its callbacks consistent with its returned response.
    Non-fatal exceptions raised by [on_event] are logged and do not abort the
    stream assembly.

    [capture_id], when present, is the exact caller-owned request/run identity
    carried through injected transports and the built-in HTTP path. Raw-wire
    observation never synthesizes an identity when it is absent.

    [wire_observer], when present, receives provider chunks only after
    {!Wire_observer} best-effort redaction. It is a caller-owned synchronous
    nonblocking offer: AGENT_CORE owns no queue, persistence, capacity, retry, path,
    or worker. Rejection and ordinary callback exceptions are emitted as typed
    {!Telemetry_event.Wire_observer_failure} observations without changing the
    provider result. Without [on_telemetry], failures are written to the
    diagnostic sink instead of disappearing silently.

    The built-in HTTP transport offers every raw provider chunk. An injected
    streaming transport receives only an AGENT_CORE-owned
    {!Llm_transport.completion_request.observe_wire_chunk} sink, never the
    caller callback; it must call that sink for every raw provider chunk if it
    participates in wire observation. AGENT_CORE therefore retains redaction and
    failure handling even for a custom transport, while the custom transport
    retains responsibility for identifying its raw chunk boundary.

    Redaction is diagnostic sanitization rather than proof that an observation
    is non-sensitive. Callers must retain observations as sensitive data.

    [request_wire_observer], when present, receives one metadata-only
    pre-dispatch serialization observation after stream-field injection and
    exact byte admission, before HTTP dispatch is attempted. It contains the
    exact byte length and SHA-256 digest but no body or headers. It does not
    prove that transport dispatch started or completed. Rejection and ordinary
    observer exceptions are diagnostic and do not change the provider result.

    Supports both Anthropic native SSE and OpenAI-compatible SSE formats,
    dispatched by {!Provider_config.t.kind}.

    A finalized response with no content blocks fails closed as
    [ProviderFailure { kind = Empty_completion { stop_reason } }] for built-in
    HTTP and injected transports alike.

    [clock] and [stream_idle_timeout_s] bound inter-line stalls on every HTTP
    streaming path. The idle deadline covers Ollama native NDJSON
    (see {!Http_stream_reader.read_ndjson}) and the SSE format used by
    Anthropic, OpenAI-compatible, Gemini, and Glm
    (see {!Http_stream_reader.read_sse}). The deadline resets after each
    payload-bearing line. Thinking, answer, tool-call, heartbeat, substrate,
    and terminal lines are all liveness; there is no thinking-only or total
    stream wall-clock cutoff. SSE keepalive comments do not renew the
    deadline (see {!Http_stream_reader.read_sse}).
    A stall before the first output surfaces as
    [TimeoutError { phase = First_token; _ }]; a stall after it as
    [TimeoutError { phase = Stream_idle state; _ }], where [state] is the
    production the last frame left the stream in: answer deltas, thinking
    deltas, tool-call deltas, heartbeat/substrate, or completion. A frame
    that is not a production, a text block's stop or a usage-only message
    delta, leaves the state where it was. The typed failure is returned
    unchanged so downstream
    orchestration can distinguish streaming/thinking idleness from total-call
    deadlines and schedule any later attempt independently. Non-HTTP transports
    (CLI subprocess) ignore
    [stream_idle_timeout_s].

    Agent Core contract: [first_event_timeout_s], when set, bounds the whole
    wait for the first token-bearing streaming event separately from
    [stream_idle_timeout_s]. Until a text, thinking, tool-argument, media or
    redacted-thinking payload arrives the read is bounded by one
    [first_event_timeout_s] window from the first body read;
    [stream_idle_timeout_s] arms for inter-token idle only after it. A
    provider's opening frame (Responses [response.created], Anthropic
    [message_start]) arrives before prefill and neither ends that window nor
    extends it. This
    prevents a slow-but-alive silent prefill on a large context (no
    keepalives) from being cancelled as [phase=first_token] under the short
    inter-token idle value. When omitted the first-event wait falls back
    to [body_timeout_s] (below), then to [stream_idle_timeout_s] — the bound
    that applied before this change — and stays unarmed when the caller wired
    none of the three. Inter-token idle still guards once the stream produces,
    and the connect timeout still guards connection setup.

    Agent Core contract §4.2: [body_timeout_s] is the total body budget also used by
    the non-streaming path. On the streaming path it is the fallback bound for
    the first-event wait when [first_event_timeout_s] is [None] — the common
    production shape (callers wire [body_timeout_s], not
    [first_event_timeout_s]).

    [admission_timeout_s] bounds the one part of a stream call that is not the
    stream: the wait for the provider's admission permit
    ([max_concurrent_requests]). A call still queued when it runs out ends as
    [TimeoutError { phase = Queue }] with nothing sent; once the permit is
    granted the stream runs under its own budgets and this value plays no
    further part. Requires [clock]; omitted, the wait is unbounded. The same
    parameter is on {!complete_stream_serialized}; {!complete_stream_admitted}
    takes the window the caller opened before measuring instead. *)
val complete_stream
  :  sw:Eio.Switch.t
  -> net:[ `Generic | `Unix ] Eio.Net.ty Eio.Resource.t
  -> ?clock:_ Eio.Time.clock
  -> ?admission_timeout_s:float
  -> ?stream_idle_timeout_s:float
  -> ?first_event_timeout_s:float
  -> ?body_timeout_s:float
  -> ?transport:Llm_transport.t
  -> ?capture_id:string
  -> ?wire_observer:Wire_observer.try_observe
  -> ?request_wire_observer:Request_wire_observer.try_observe
  -> config:Provider_config.t
  -> messages:Types.message list
  -> ?tools:Yojson.Safe.t list
  -> ?trace_context:(string * string) list
  -> on_event:(Types.sse_event -> unit)
  -> ?metrics:Metrics.t
  -> ?connection_cache:Http_connection.cache
  -> ?on_telemetry:(Telemetry_event.t -> unit)
  -> unit
  -> (Types.api_response, Http_error.http_error) result Completion_outcome.t

(** Streaming counterpart of {!complete_admitted}. Capture identity and idle
    deadline are fixed when the request is prepared. Pre-dispatch serialization
    observation remains an AGENT_CORE-owned operational sink and cannot alter provider
    payload fields.

    [admission_window] is the admission window the caller opened before
    measuring the request; the measurement's permit wait and count round trip
    already spent from it. The stream's permit wait ends at the same
    [deadline_at] as [TimeoutError { phase = Queue }] with nothing sent, and
    the message names [admission_timeout_s] with the budget as declared. *)
val complete_stream_admitted
  :  sw:Eio.Switch.t
  -> net:[ `Generic | `Unix ] Eio.Net.ty Eio.Resource.t
  -> ?clock:'a Eio.Time.clock
  -> admission_window:'a Eio.Time.clock Deadline_window.t
  -> ?permit_wait:Provider_admission.permit_wait Atomic.t
  -> ?transport:Llm_transport.t
  -> ?wire_observer:Wire_observer.try_observe
  -> ?request_wire_observer:Request_wire_observer.try_observe
  -> admitted_request
  -> on_event:(Types.sse_event -> unit)
  -> ?metrics:Metrics.t
  -> ?connection_cache:Http_connection.cache
  -> ?on_telemetry:(Telemetry_event.t -> unit)
  -> unit
  -> (Types.api_response, Http_error.http_error) result Completion_outcome.t

(** Streaming counterpart of {!complete_serialized}. *)
val complete_stream_serialized
  :  sw:Eio.Switch.t
  -> net:[ `Generic | `Unix ] Eio.Net.ty Eio.Resource.t
  -> ?clock:_ Eio.Time.clock
  -> ?admission_timeout_s:float
  -> ?permit_wait:Provider_admission.permit_wait Atomic.t
  -> ?transport:Llm_transport.t
  -> ?wire_observer:Wire_observer.try_observe
  -> ?request_wire_observer:Request_wire_observer.try_observe
  -> serialized_request
  -> on_event:(Types.sse_event -> unit)
  -> ?metrics:Metrics.t
  -> ?connection_cache:Http_connection.cache
  -> ?on_telemetry:(Telemetry_event.t -> unit)
  -> unit
  -> (Types.api_response, Http_error.http_error) result Completion_outcome.t
