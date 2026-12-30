(** Sends requests to a provider: GET, POST, a POST that is dispatched once, and a POST whose answer is streamed. *)

val with_post_guard : (unit -> (unit, string) result) -> (unit -> 'a) -> 'a
(** Recheck the caller's authority after connection setup, before any
    per-request account claim and before POST dispatch. The guard applies to
    this Eio fiber and inherited children, including token counts, cache
    creation and retries. Nesting retains outer guards. A refusal is a local
    [AcceptRejected]. A successful account claim commits this send. *)

val check_post_guard : unit -> (unit, string) result
(** A shared admission authority can be delayed settling older requests.
    Call again after those waits and before applying for a new grant.
    This does not acquire an account or affect outstanding settlements. *)

val is_success_status : int -> bool
(** Whether the actual HTTP status is in the 200--299 success class, including
    codes that the HTTP library does not name individually. *)

(** Canonical resolution of an optional caller-owned deadline.

    [Unbounded] means no timeout was requested and therefore needs no clock.
    [Bounded] carries the exact clock and timeout supplied by the caller.

    Private: [resolve_explicit_deadline] is the only way to build one, so the
    check it makes is the only shape that exists. A [Bounded] carrying
    [infinity] reads as a deadline everywhere and bounds nothing -- an eio
    sleep of an infinite span never wakes -- and the resolver rejects it along
    with [nan] and anything not greater than zero. Consumers still match on
    the constructors; they just cannot build one.

    @stability Internal *)
type 'clock explicit_deadline = private
  | Unbounded
  | Bounded of 'clock * float

(** Resolve the timeout/clock contract before any operation I/O. [timeout_s =
    None] returns [Unbounded]. An explicit timeout must be finite and greater
    than zero; an invalid value or a missing clock returns the typed
    [AcceptRejected] error instead of silently disarming the deadline.

    @stability Internal *)
val resolve_explicit_deadline
  :  operation:string
  -> parameter:string
  -> clock:'clock option
  -> timeout_s:float option
  -> ('clock explicit_deadline, Http_error.http_error) result

(** Run [f] unbounded or under the resolved Eio deadline. An [f] that
    finished as the deadline passed is the answer: the deadline raises
    [Eio.Time.Timeout] only when [f] had not finished, and the owning call
    site must project it to its phase-specific [TimeoutError].

    @stability Internal *)
val with_explicit_deadline : _ Eio.Time.clock explicit_deadline -> (unit -> 'a) -> 'a

(** Raw response from a synchronous dispatch
    ({!get_sync}, {!post_sync}, {!post_sync_once}). No provider-specific body parsing or
    retry policy has run. *)
type raw_sync_response =
  { status : int
  ; body : string
  ; retry_after_header : float option
  ; content_type : string option
        (** Raw [Content-Type] response header, trimmed, or [None] when the
          response carried none. Kept unparsed: deciding whether a body is the
          media the caller asked for belongs to the caller, not to transport. *)
  ; rate_limit_headers : Http_response_headers.rate_limit_headers option
        (** Parsed [anthropic-ratelimit-*] headers when carried by the response,
          otherwise [None]. *)
  }

(** GET a URL synchronously, returning the full response.
    Returns status, body, and the response-header evidence the caller needs
    ([Retry-After], [Content-Type]) on success — the same
    {!raw_sync_response} {!post_sync} returns.

    Without [cache], the connection is closed immediately after the
    request completes. With [cache], the connection is bound to the
    cache's switch and parked back in the cache on success for reuse.

    When [cache] is supplied the [connection: close] request header is
    omitted so HTTP keep-alive can work.

    The entire operation (connect + response + body read) is bounded only when
    [timeout_s] is explicitly supplied. Enforcing that deadline also requires
    [clock]; supplying [timeout_s] without [clock] returns [AcceptRejected]. A
    timeout owned by this wrapper surfaces as
    [TimeoutError { phase = Http_operation; _ }].

    The response returned is the final one: interim 1xx responses before it
    are read past (RFC 9110 §15.2). A body the peer's close ends before its
    [Content-Length] or before the chunked coding's last chunk is incomplete
    (RFC 9112 §8) and is returned as [NetworkError { kind = End_of_file; _ }],
    not as a response. A response that declares neither ends where the
    server closes the connection (RFC 9112 §6.3). The peer's close before any
    response is the same [NetworkError], with or without [cache].
    {!post_sync} and {!post_sync_once} read a response the same way. *)
val get_sync
  :  ?cache:Http_connection.cache
  -> ?clock:_ Eio.Time.clock
  -> ?timeout_s:float
  -> sw:Eio.Switch.t
  -> net:[ `Generic | `Unix ] Eio.Net.ty Eio.Resource.t
  -> url:string
  -> headers:(string * string) list
  -> unit
  -> (raw_sync_response, Http_error.http_error) result

(** POST JSON body synchronously, returning the full response.
    Returns status, body, and the response-header evidence the caller needs
    ([Retry-After], [Content-Type]) on success.

    Without [cache], the connection is closed immediately after the
    request completes. With [cache], the connection is bound to the
    cache's switch and parked back in the cache on success for reuse.

    When [cache] is supplied the [connection: close] request header is
    omitted so HTTP keep-alive can work.

    The entire operation is bounded only when [timeout_s] is explicitly
    supplied. Enforcing that deadline also requires [clock]; supplying
    [timeout_s] without [clock] returns [AcceptRejected]. A timeout owned by
    this wrapper surfaces as [TimeoutError { phase = Http_operation; _ }]. *)
val post_sync
  :  ?cache:Http_connection.cache
  -> ?clock:_ Eio.Time.clock
  -> ?timeout_s:float
  -> ?max_response_bytes:int
  -> sw:Eio.Switch.t
  -> net:[ `Generic | `Unix ] Eio.Net.ty Eio.Resource.t
  -> url:string
  -> headers:(string * string) list
  -> body:string
  -> unit
  -> (raw_sync_response, Http_error.http_error) result

(** Observable phase of a single HTTP dispatch.

    [Before_dispatch] covers request validation, URL resolution, and connection
    establishment before the HTTP request is submitted. [Dispatch_started]
    begins immediately before the sole [Cohttp_eio.Client.post] call.
    [Response_received] begins once response headers and status are available;
    response-body reads happen in this phase. *)
type one_dispatch_phase =
  | Before_dispatch
  | Dispatch_started
  | Response_received

(** URI, headers, and body admitted before transport effects begin. The URI has
    an explicit HTTP(S) scheme, non-empty host, and resolved port; callers cannot
    reopen those optional URI fields after this boundary. *)
type validated_sync_request

(** Successful one-dispatch receipt. Status, body, retry evidence, and canonical
    response-header evidence stay together through downstream parsing. *)
type sync_transport_receipt =
  { response : raw_sync_response
  ; body_receipt : Http_error.refusal_body
      (** Whether the full body was received inside the caller's window. *)
  ; response_header_evidence : Http_response_headers.response_header_evidence
  }

(** Validate a synchronous POST request without performing DNS, connection, or
    HTTP effects. Unsupported schemes, missing hosts, invalid ports, a server
    that is not read as it is written, and invalid headers fail before
    dispatch. *)
val prepare_sync_request
  :  url:string
  -> headers:(string * string) list
  -> body:string
  -> (validated_sync_request, Http_error.http_error) result

(** Failure evidence from {!post_sync_once}. The variant makes phase/status
    combinations explicit: only a received response can carry an HTTP status. *)
type post_sync_once_error =
  | Before_dispatch_error of Http_error.http_error
  | Dispatch_started_error of Http_error.http_error
  | Response_received_error of
      { status : int
      ; error : Http_error.http_error
      }

(** The failure evidence for [error], read from how far the request got. A
    phase and status that cannot go together raise [Invalid_argument]. So does
    a [Connect_failed] after dispatch began: it comes only from a connection
    function, which ends before the request is dispatched (RFC #52028 §2.3). *)
val dispatch_failure
  :  phase:one_dispatch_phase
  -> status:int option
  -> Http_error.http_error
  -> post_sync_once_error

(** Execute one already-validated request. This is the effect boundary for
    callers that must observe or persist pre-dispatch evidence only after all
    request decoding has succeeded. *)
val dispatch_sync_request
  :  ?cache:Http_connection.cache
  -> ?before_send:(unit -> (unit, Http_error.http_error) result)
  -> ?clock:_ Eio.Time.clock
  -> ?connect_timeout_s:float
  -> ?body_timeout_s:float
  -> ?max_response_bytes:int
  -> net:[ `Generic | `Unix ] Eio.Net.ty Eio.Resource.t
  -> validated_sync_request
  -> unit
  -> (sync_transport_receipt, post_sync_once_error) result

(** Submit exactly one HTTP POST and return the unparsed response.

    This function never retries and invokes [Cohttp_eio.Client.post] at most
    once. [headers] and [body] are forwarded without adding or removing request
    headers; callers that require [Content-Length] or [Connection] must freeze
    those headers before calling. Supplying [cache] permits connection reuse
    only and does not change the wire request.

    [connect_timeout_s] separately bounds connection establishment plus the
    request/response-header phase. [body_timeout_s] is the caller-owned total
    deadline across connection establishment, request/response headers, and
    full response-body consumption. The earlier deadline wins. Each explicit
    timeout requires [clock]. A body that outruns the total deadline ends a
    successful status as [TimeoutError { phase = Wall_clock; _ }], the body
    being the answer; under a status that is not a success the answer is
    already in hand, and the response is returned with that status, its
    headers, and an empty body, the connection released and not parked.
    Caller-owned cancellation and a nested [Eio.Time.Timeout] are re-raised
    only after the checked-out connection has been closed. *)
val post_sync_once
  :  ?cache:Http_connection.cache
  -> ?clock:_ Eio.Time.clock
  -> ?connect_timeout_s:float
  -> ?body_timeout_s:float
  -> net:[ `Generic | `Unix ] Eio.Net.ty Eio.Resource.t
  -> url:string
  -> headers:(string * string) list
  -> body:string
  -> unit
  -> (raw_sync_response, post_sync_once_error) result

(** Evidence-bearing transport variant. It performs the same sole POST as
    {!post_sync_once}, while also returning opaque canonical response-header
    evidence in one typed receipt. [before_send] runs after validation,
    connection and final admission as in {!dispatch_sync_request}. The
    public wrapper discards the evidence. Neither path retries. *)
val post_sync_once_with_evidence
  :  ?cache:Http_connection.cache
  -> ?before_send:(unit -> (unit, Http_error.http_error) result)
  -> ?clock:_ Eio.Time.clock
  -> ?connect_timeout_s:float
  -> ?body_timeout_s:float
  -> net:[ `Generic | `Unix ] Eio.Net.ty Eio.Resource.t
  -> url:string
  -> headers:(string * string) list
  -> body:string
  -> unit
  -> (sync_transport_receipt, post_sync_once_error) result

(** Run a caller's observation inside the body reader of {!with_post_stream}.
    The transport closes the connection and propagates the observer's
    exception and backtrace even after EOF or when it raises a timeout. *)
val run_stream_observer : (unit -> unit) -> unit

(** POST a JSON body and read the SSE/NDJSON response under a managed
    connection lifetime. [f] receives the reader; when [f] returns the
    connection is closed and its fd is released immediately.

    When [cache] is supplied, the streaming connection is bound to the
    cache's long-lived switch and is parked back after [f] returns, so
    it can be reused across requests. [f] must consume the full response
    body; leaving unread bytes on the reader will corrupt the next reuse.

    The phase before the response headers -- the connection (TCP, TLS),
    the request and the wait for the status line -- runs under the
    narrower of [connect_timeout_s] and [first_event_timeout_s]; either
    requires [clock], and a budget supplied without it returns
    [AcceptRejected]. A stall the connect budget ends surfaces as
    [TimeoutError { phase = Http_operation; _ }]; one the first-event
    budget ends surfaces as [TimeoutError { phase = First_token; _ }], the
    provider having sent no status line in the whole time allowed before a
    first token. A refusing status line is the provider's answer: its body
    is read under what the window has left, and a body that does not
    arrive in time still yields [HttpError] with the status and the
    Retry-After received and the body [Not_received_in_window], not a
    timeout. A connection handed back as the window closes is the
    connection: the window's verdict stands only when nothing had returned,
    and a connection it cut off before the handoff is closed.
    With neither budget supplied the phase is unbounded. Two steps run
    outside the window's reach: DNS resolution, in a systhread the window
    cannot cancel (a closed window is observed once the lookup returns, and
    until then the resolver's own timeout is the bound), and the trust-store
    load an https connection makes synchronously on this domain, cached
    once it succeeds and repeated by every connection while it fails; on a
    connection that loads the store the two run as one stretch and the
    window is observed after their sum. [f] receives
    [pre_header_elapsed_s], the seconds this phase took on [clock] (0
    without one), and arms what is left of the
    first-event budget on the reader ({!read_sse}, {!read_ndjson}): the
    budget is one window from the request to the first token, not one in
    front of the headers and another after them.

    Body consumption in [f] runs OUTSIDE [catch_network]. A body-phase
    [Eio.Time.Timeout] (first-token / prefill wait, inter-chunk idle)
    is therefore NOT mapped to [Http_operation] here. Stream-state-aware
    callers (see {!Complete_stream}) catch it inside [f] and
    emit the precise phase (prefill → [First_token], inter-chunk →
    [Stream_idle]); callers that let it propagate get
    [TimeoutError { phase = Unknown_timeout; _ }] as a safe default.

    A cached connection is parked only when BOTH hold: the response body
    source itself reported end-of-file while [f] was consuming it, and the
    response says the connection may persist (HTTP version, [Connection],
    upgrade, and self-delimiting framing). EOF alone is not enough — a
    response with neither content-length nor chunked framing is delimited by
    the close itself, so its EOF means the peer went away. If [f] returns
    before EOF, or the underlying transport reaches EOF, the connection is
    closed regardless of [f]'s return value. *)
val with_post_stream
  :  ?cache:Http_connection.cache
  -> ?before_send:(unit -> (unit, Http_error.http_error) result)
  -> ?clock:_ Eio.Time.clock
  -> ?connect_timeout_s:float
  -> ?first_event_timeout_s:float
  -> ?on_response_status:(int -> unit)
  -> ?on_rate_limit_headers:(Http_response_headers.rate_limit_headers -> unit)
  -> net:[ `Generic | `Unix ] Eio.Net.ty Eio.Resource.t
  -> url:string
  -> headers:(string * string) list
  -> body:string
  -> f:(pre_header_elapsed_s:float -> Eio.Buf_read.t -> 'a)
  -> unit
  -> ('a, Http_error.http_error) result

(** [safe_cohttp_response_flow source] wraps a [cohttp-eio] response body flow
    so underlying reads use buffers of at least 64KB, buffering any remainder
    for smaller caller reads.

    [scripts/opam-pin-external-deps.sh] pins a corrected [cohttp-eio] fork:
    [Reader_flow] continues partial deliveries from the current position
    rather than offset 0. With that pin applied, this wrapper is defensive
    redundancy, not a fix for an active partial-read bug. It still allocates
    a reusable 64KB buffer per wrapped flow and copies smaller reads. *)
val safe_cohttp_response_flow :
  [> Eio.Flow.source_ty ] Eio.Resource.t -> [> Eio.Flow.source_ty ] Eio.Resource.t
