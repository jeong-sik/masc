(** Abstract transport for LLM completions.

    Decouples the completion logic (cache, retry, request execution) from
    the underlying I/O mechanism (HTTP, subprocess, etc.).

    @since 0.78.0

    @stability Internal
    @since 0.93.1 *)

(** The built-in HTTP serialization admitted for one request, with the
    [config], [messages] and [tools] it was built from. [stream] says whether
    the bytes carry the streaming fields. The body holds no request identity:
    the pre-dispatch observation is made when the body is sent, under the
    [capture_id] of the request that sends it. *)
type admitted_http_body = private
  { serialized_request : Complete_common.serialized_http_request
  ; stream : bool
  ; config : Provider_config.t
  ; messages : Types.message list
  ; tools : Yojson.Safe.t list
  }

(** A standalone HTTP invocation uses the global sink. When [Complete]
    owns the stream it already observes the first chunk via telemetry.
    The parser alone has every interval, so forward those to the request's
    callback. Preserve this choice across transport adapters and fibers. *)
type stream_metrics =
  | Standalone_metrics
  | Caller_observes_stream of Metrics.streaming_chunk_observer

(** A completion request: everything needed to produce a response. *)
type completion_request =
  { config : Provider_config.t
  ; messages : Types.message list
  ; tools : Yojson.Safe.t list
  ; admitted_http_body : admitted_http_body option
    (** The body admitted for this request before dispatch, when there is one.
        {!Complete} sets it on the request it hands a transport. The built-in
        HTTP transport sends these bytes instead of serializing [config],
        [messages] and [tools] a second time; it reads the field through
        {!admitted_http_body_of_request}. A transport with its own request
        projection leaves it unused. *)
  ; capture_id : string option
    (** Exact caller-owned request/run identity for raw wire observation.
        [None] never triggers identity inference. *)
  ; stream_metrics : stream_metrics
  ; observe_http_status :
      (provider:string -> model_id:string -> status:int -> unit) option
    (** Optional caller-owned sink for the HTTP status an HTTP-backed
        transport actually observed. Set by the caller so a transport arm
        reports the same status the direct arm does, instead of the caller
        reconstructing one from the result — an accepted 200 that later
        becomes a typed wire failure is invisible to any such reconstruction.
        Non-HTTP transports leave it unused: they never saw an HTTP response,
        and inventing one would be a fabricated metric. *)
  ; observe_wire_chunk : Wire_observer.observe_chunk option
    (** Optional AGENT_CORE-owned sink for raw provider chunks. A custom streaming
        transport that participates in wire observation calls this sink once
        for every raw provider chunk. The sink, rather than the transport,
        owns redaction, caller delivery, typed failure telemetry, and ordinary
        callback-exception isolation. The original caller callback is never
        exposed through the transport request. *)
  ; request_wire_observer : Request_wire_observer.try_observe option
    (** Optional caller-owned observer for pre-dispatch serialization evidence.
        Built-in HTTP transports invoke it exactly once after final body
        admission and before attempting dispatch. The observation does not
        prove that transport dispatch started or completed. Custom transports
        that do their own serialization must provide the same evidence boundary
        if they participate. *)
  ; stream_idle_timeout_s : float option
    (** Inter-chunk idle deadline for streaming reads, in seconds. Bounds the
        gap between streamed SSE/NDJSON lines, not total stream duration.
        [None] preserves pre-0.205.0 behaviour (no idle deadline). Armed only
        when the transport also holds a clock (closed over at construction).
        See Agent Core contract. @since 0.205.0 *)
  ; first_event_timeout_s : float option
    (** Agent Core contract: time-to-first-event (TTFT / prefill) deadline, in
        seconds, distinct from [stream_idle_timeout_s]. Bounds only the wait
        for the first streaming event; inter-token idle arms after it. [None]
        falls back to [body_timeout_s], then to [stream_idle_timeout_s] (the
        bound that applied before Agent Core contract); inter-token idle still guards
        once the stream produces. @since 0.218.0 *)
  ; body_timeout_s : float option
    (** Agent Core contract §4.2: total body budget, in seconds. On the streaming path
        it is the fallback bound for the first-event (TTFT/prefill) wait when
        [first_event_timeout_s] is [None] — the common production shape, since
        callers wire [body_timeout_s] but not [first_event_timeout_s]. [None]
        leaves the first-event wait to [stream_idle_timeout_s], and unarmed if
        that is [None] too. Armed only when the transport also holds a clock.
        @since 0.218.0 *)
  }

(** Result of a sync completion. *)
type sync_result =
  { response : (Types.api_response, Http_error.http_error) result
  ; latency_ms : int option
  }

(** Result of a streaming completion. *)
type stream_result = (Types.api_response, Http_error.http_error) result

(** Transport interface.

    Both [complete_sync] and [complete_stream] handle the full
    request → I/O → response pipeline for their transport kind.

    - HTTP transport: build request body, POST, parse response
    - Subprocess transport: write stdin, read stdout, parse output

    A custom [complete_stream] is the event producer for its injected path. It
    must emit only canonical typed events and return an [api_response] assembled
    from the same decisions: cumulative text snapshots are reduced to unseen
    suffixes only when explicitly typed as [TextSnapshot], ordinary [TextDelta]
    values always append, and invalid raw input becomes one typed failure rather
    than an accepted content callback. *)
type callbacks =
  { complete_sync : completion_request -> sync_result
  ; complete_stream :
      ?on_telemetry:(Telemetry_event.t -> unit)
      -> on_event:(Types.sse_event -> unit)
      -> completion_request
      -> stream_result
  }

(** Native/observed transport invocations carry their outcome unchanged.
    Wrappers must forward the outcome, not unwrap and rebuild its provenance. *)
type t =
  { invoke_sync : completion_request -> sync_result Completion_outcome.t
  ; invoke_stream :
      ?on_telemetry:(Telemetry_event.t -> unit)
      -> on_event:(Types.sse_event -> unit)
      -> completion_request
      -> stream_result Completion_outcome.t
  }

(** Pair a serialized body with the values it was built from. [stream],
    [config], [messages] and [tools] are the ones the serializer read. *)
val admit_http_body
  :  serialized_request:Complete_common.serialized_http_request
  -> stream:bool
  -> config:Provider_config.t
  -> messages:Types.message list
  -> tools:Yojson.Safe.t list
  -> admitted_http_body

val admitted_http_body_for
  :  config:Provider_config.t
  -> messages:Types.message list
  -> tools:Yojson.Safe.t list
  -> admitted_http_body option
  -> admitted_http_body option
(** Retain a prepared body only while all three serialization inputs still
    match by identity. The direct HTTP entry points use this check too. *)

(** The request's admitted body while the request still holds the very
    [config], [messages] and [tools] the body was built from (physical
    equality). [None] when no body was admitted, or when a wrapper replaced
    one of the three: that request is serialized afresh, never sent with the
    earlier bytes. *)
val admitted_http_body_of_request : completion_request -> admitted_http_body option

(** Construct an injected transport from simple callbacks. Its returned values
    are explicitly unobserved: neither config nor provider response is used to
    fabricate a native output-token receipt. *)
val custom : callbacks -> t
