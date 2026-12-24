(** How an HTTP call to a provider fails: the kinds, their names, and which one an exception is.

    A network or HTTP failure is a value of {!http_error}, so a caller needs
    no [try/with] around a request. *)

(** Structured classification of network errors.
    Enables consumers to pattern-match on error kind instead of
    parsing message strings.

    @since 0.171.0 *)
type network_error_kind =
  | Connection_refused
  (** Remote endpoint actively refused the connection (ECONNREFUSED). *)
  | Dns_failure (** Hostname resolution failed or returned no results. *)
  | Unreachable
  (** No route to the remote network or host (ENETUNREACH, EHOSTUNREACH,
      ENETDOWN, EHOSTDOWN), from whichever call raised the errno, or a
      connection that had opened and whose own address left this host
      (EADDRNOTAVAIL). A lookup that returns no address is [Dns_failure]; these
      errnos name a missing route, not a missing name. It does not say whether
      this host's network or the provider's path is down. *)
  | Tls_error
  (** TLS handshake, certificate validation, trust-store discovery, or TLS
      protocol processing failed. *)
  | Timeout (** Connection or read timed out (ETIMEDOUT). *)
  | Local_resource_exhaustion
  (** Local OS resource limits reached (EMFILE, ENFILE, ENOBUFS), or no port or
      address left to open a connection from (EADDRNOTAVAIL). *)
  | Connection_reset
  (** Peer reset an established connection (ECONNRESET). Unlike
      [Connection_refused], the request may already have been sent. *)
  | End_of_file (** Peer closed the connection unexpectedly. *)
  | Unknown (** Unclassified network error. *)

(** The one snake_case label for a kind, used by logs, metrics and the
    keeper wire field alike. *)
val network_error_kind_to_string : network_error_kind -> string

(** Reads a label back into its kind; [None] for any spelling
    {!network_error_kind_to_string} does not emit. *)
val network_error_kind_of_string : string -> network_error_kind option

(** [None] for [Unknown], [Some kind] otherwise. *)
val known_network_error_kind : network_error_kind -> network_error_kind option

(** [true] for [Tls_error] and [Local_resource_exhaustion]: a retry meets the
    same certificate or configuration, or the same local shortage. The one kind
    rule that [Retry.is_retryable] and [Error.is_retryable] read for a network or
    connect failure. *)
val network_error_kind_is_non_retryable : network_error_kind -> bool

(** [true] when a {!NetworkError} of the kind says that its connection is gone:
    the peer ended it ([Connection_reset], [End_of_file]), or this host can no
    longer reach the peer over it ([Timeout], [Unreachable]). A new connection
    may carry the same request. The kernel ends an unanswered connection with
    [ETIMEDOUT] or, when it met one on the way, with the missing route or
    address, so one rule reads them all. *)
val network_error_kind_loses_connection : network_error_kind -> bool

(** What a stream was producing when it went idle: the state its last
    named production left it in. Transport-generic: provider parsers
    translate chunks into AGENT_CORE SSE events first, and the evidence
    records only the broad activity. *)
type stream_production =
  | Streaming_answer
  | Streaming_thinking
  | Streaming_tool_call
  | Streaming_heartbeat
  | Streaming_substrate
  | Streaming_done
  | Streaming_unknown
[@@deriving yojson, show]

(** Where a stream reader stands before its first output: waiting for the
    first frame, waiting for a delta after a frame that carried none, or on
    a production a frame named before any output arrived (a heartbeat, a
    block opening). Read for the message a first-token timeout carries; the
    phase of such a timeout is {!First_token}, never {!Stream_idle}, which
    is why {!timeout_phase} takes a {!stream_production}. *)
type stream_idle_state =
  | Awaiting_first_event
  | Awaiting_first_delta
  | Producing of stream_production
[@@deriving yojson, show]

(** Typed timeout source.

    [NetworkError { kind = Timeout; _ }] still exists for low-level OS or
    legacy timeouts.  New call-site-owned deadlines should surface as
    {!TimeoutError} with one of these phases so downstream policy can
    distinguish scheduler queueing, first-token wait, streaming idleness,
    whole-call wall clocks, capacity backpressure, transport/body deadlines,
    CLI stdout idleness, and generic caller budgets. *)
type timeout_phase =
  | Queue
  (** Waiting for an internal scheduler, slot, or provider queue before the
      request starts producing provider output. *)
  | First_token
  (** Request was accepted and submitted, but no first user-visible token or
      delta arrived before the deadline. *)
  | Wall_clock
  (** Whole operation wall-clock deadline, independent of streaming progress. *)
  | Capacity_backpressure
  (** Provider or local capacity pressure rejected or delayed the request
      before normal request execution. *)
  | Http_operation
  | Non_streaming_body
  | Stream_body
  | Stream_idle of stream_production
  | Provider_step
  | Unknown_timeout
[@@deriving yojson, show]

(** Provider-internal terminal condition reported via structured exit.

    Distinct from {!network_error_kind}: the subprocess/API ran to
    completion and emitted a structured stop reason on stdout.  Burying
    these as [NetworkError] loses the information that downstream
    callers need to handle the condition without treating it as a flaky
    network failure.

    @since 0.178.0 *)
type provider_terminal_kind =
  | Session_conflict
  (** The managed provider reported that this session cannot continue because
      another owner/process has the same session lease.  This is deliberately
      typed so downstream policy never parses CLI prose. *)
  | Other of string
  (** Forward-compatible bucket for unrecognized subtypes
          (e.g. [error_during_execution], [error_max_thinking_tokens]).
          Carries the raw subtype string so consumers can log it
          without flag day for new variants. *)

(** Scope attached to provider failure classifications.

    This is deliberately about the failed lane, not about retry policy.
    Retry policy lives above this transport layer. *)
type provider_failure_scope =
  | Failure_scope_model
  | Failure_scope_account
  | Failure_scope_region
  | Failure_scope_provider
  | Failure_scope_unknown

val provider_failure_scope_to_string : provider_failure_scope -> string

(** Typed managed-CLI startup failure.  Human diagnostics stay in the enclosing
    [ProviderFailure.message]; control flow branches only on this closed type. *)
type cli_startup_failure_reason =
  | Executable_unavailable
  | Authentication_unavailable
  | Session_conflict_at_startup
  | Configuration_invalid
  | Unknown_cli_startup_failure
[@@deriving yojson, show]

val cli_startup_failure_reason_to_string : cli_startup_failure_reason -> string

(** Transport-independent wire format observed after the HTTP response was
    accepted.  The format is evidence about the provider response, not a
    retry decision. *)
type provider_wire_format =
  | Sse
  | Ndjson

(** Closed classification of a provider wire failure.  The diagnostic
    message retains the parser's detail; control flow branches on this type,
    never on that message. *)
type provider_wire_error_kind =
  | Malformed_payload
  | Unknown_event
  | Incomplete_stream
  | Oversized_payload
  (** One payload unit — a joined SSE event, or a single line — exceeded the
        byte limit this client reads under. Distinct from
        [Malformed_payload]: the bytes are well-formed, there are too many. *)

val provider_wire_format_to_string : provider_wire_format -> string

val provider_wire_error_kind_to_string : provider_wire_error_kind -> string

(** Provider/runtime failure surfaced by a transport after it has parsed
    provider-specific HTTP/CLI details at the edge.

    Downstream code should pattern-match on this type instead of parsing
    stderr, HTTP bodies, or vendor-specific status strings. *)
type provider_failure_kind =
  | Capacity_exhausted of
      { scope : provider_failure_scope
      ; retry_after : float option
      ; model : string option
      }
  | Hard_quota of { retry_after : float option }
  | Capability_mismatch of { capability : string option }
  | Cli_policy_invalid of
      { tool_name : string option
      ; rule : int option
      }
  | Cli_startup_failed of { reason : cli_startup_failure_reason }
  | Provider_parse_error of { parser : string option }
  | Provider_wire_error of
      { format : provider_wire_format
      ; kind : provider_wire_error_kind
      }
  (** The HTTP response was accepted, but its provider-owned stream did not
      satisfy the declared wire contract.  This is distinct from an HTTP
      status such as 429 and from a provider-reported error envelope. *)
  | Provider_reported_error of { error_type : string option }
  (** The provider sent a structurally valid error envelope inside an
      otherwise accepted response.  [error_type] is provider-owned diagnostic
      data; AGENT_CORE does not infer rate-limit or retry semantics from it. *)
  | Provider_interrupted
  (** The provider accepted the request, began a choice and ended it with an
      error it did not describe: the choice's finish reason says [error]
      ({!Stop_reason_wire.is_provider_error_finish}) and no error object
      arrived anywhere in the response. Distinct from
      [Provider_reported_error], which has an envelope to read a type or a
      status from, and from [Provider_wire_error], where what arrived breaks
      the declared wire contract. The generation stopped part-way for a
      reason the provider kept to itself. *)
  | Response_body_too_large of { limit_bytes : int }
  (** The provider response exceeded the explicit in-memory parser boundary.
      The connection is closed immediately; AGENT_CORE never drains an unbounded
      remainder merely to preserve connection reuse. *)
  | Empty_completion of { stop_reason : Types.stop_reason }
  (** agent-core boundary: a 200 with no deliverable content (no thinking/text/tool_calls).
      The typed stop reason is preserved so downstream policy can distinguish,
      for example, [MaxTokens] from [EndTurn] without parsing diagnostics. *)
  | Context_overflow of { limit : int option }
  (** agent-core boundary: the provider reported in its error envelope that the request
      exceeded the model context window (e.g. glm code 1261 "Prompt exceeds
      max length"). Distinct from an empty completion whose
      [stop_reason] is [ContextWindowExceeded] (the same condition reported
      through a 200). Retrying or rotating replays the same oversized prompt;
      only the consumer's context recovery (compaction/shrink) can make
      progress. [limit] is the provider-reported token limit when the
      envelope carries one. *)
  | Unknown_provider_failure of { reason : string option }

(** What a response's [Content-Type] header declares about its body, read only
    as far as a refusal body needs it: JSON or not. *)
type declared_media =
  | Json_media
      (** [application/json], or a media type with the [+json] structured
          syntax suffix (RFC 6839 §3.1), such as [application/problem+json]. *)
  | Other_media of string
      (** Any other declared media type, such as [text/html] or
          [text/plain]: [type/subtype] in lower case, parameters dropped. *)
  | Undeclared_media
      (** No [Content-Type] header, or one with no media type before its
          parameters. Nothing says the body is not JSON. *)

(** Read a raw [Content-Type] value, as {!raw_sync_response} keeps it. *)
val declared_media_of_content_type : string option -> declared_media

(** The body of a refusing response. [Received] is what the provider sent,
    empty when it sent nothing. [Received_not_json] is a body that arrived
    under a [Content-Type] naming {!Other_media}, such as the HTML error page
    of a proxy or CDN in front of the provider. Only its media type and length
    are kept, not its text: such a page is mostly markup, can show the
    caller's own address, and has no field a classifier reads.
    [Not_received_in_window] is a body the caller's own window closed on
    before it arrived: the status line and its headers are the answer, and
    the reason they carried is unread. [Received] and
    [Not_received_in_window] are not the same fact -- a provider code that
    names a recoverable cause is absent from one and unknown in the other --
    so they are not the same value. *)
type refusal_body =
  | Received of string
  | Received_not_json of
      { media_type : string  (** As {!Other_media} holds it. *)
      ; bytes : int  (** Length of the body that arrived. *)
      }
  | Not_received_in_window

(** The text to show for a refusal body: the body as received; for
    [Received_not_json], a note naming the declared media type and the length
    of the body that was not kept; empty when none arrived. For rendering; a
    decision reads the variant. *)
val refusal_body_text : refusal_body -> string

(** The refusal body to carry for a body a transport received, decided by the
    response's raw [Content-Type]. A non-empty [Received] body declared as
    {!Other_media} becomes [Received_not_json]. A body declared JSON, a body
    with {!Undeclared_media}, an empty body and [Not_received_in_window] come
    back unchanged. Every place that turns an HTTP response into {!HttpError}
    passes the response body through here. *)
val refusal_body_of_response
  :  content_type:string option
  -> refusal_body
  -> refusal_body

(** Transport-level error. *)
type http_error =
  | HttpError of
      { code : int
      ; body : refusal_body
      ; retry_after_header : float option
        (** Parsed [Retry-After] response header (RFC 9110 S10.2.3), resolved
          to a delay in seconds relative to when the response was observed.
          [None] when the header was absent or malformed. Every synchronous
          path now carries response headers, so an absent value means the
          response really had none.
          This is diagnostic transport evidence only; provider-specific
          JSON body fields (e.g. an [error.retry_after] number) remain the
          more precise signal and take priority over this field wherever
          both are consulted. *)
      }
  | NetworkError of
      { message : string
      ; kind : network_error_kind
      }
  | Connect_failed of
      { message : string
      ; kind : network_error_kind
      }
  (** A connection function could not open a connection to the origin: the
      name lookup, the TLS setup, the TCP connect or the TLS handshake
      failed. No byte of the request was written. Only the connection
      functions of this module and of the exact-output measurement transport
      return it, and only before a request is dispatched: {!post_sync_once}
      refuses a [Connect_failed] carried in {!Dispatch_started_error} or
      {!Response_received_error}. Every other failure, including a failure on
      an open connection, stays {!NetworkError}. [kind] is read the way
      {!classify_network_exn} reads the same exception. *)
  | TimeoutError of
      { message : string
      ; phase : timeout_phase
      }
  | AcceptRejected of { reason : string }
  (** The request cannot be accepted because the caller built it wrongly, such
      as a CLI provider without an injected subprocess transport, an HTTP
      deadline without the clock capability required to enforce it, or a
      streaming body that cannot take the [stream] fields.
      Distinct from {!NetworkError} so callers can treat it as a bug on their
      side rather than a transient failure. *)
  | ProviderTerminal of
      { kind : provider_terminal_kind
      ; message : string
      }
  (** Provider reported a structured terminal condition on its
          completion stream.  Distinct from {!NetworkError} so callers
          and the agent runtime can preserve it as provider evidence rather
          than treat it as a transient network failure.

          @since 0.178.0 *)
  | ProviderFailure of
      { kind : provider_failure_kind
      ; message : string
      }
  (** Provider/runtime failure classified at the transport edge.
      Examples: model capacity exhaustion from a CLI stderr stream,
      invalid CLI policy, or a request that requires a capability the
      transport cannot provide. *)

(** Shared transport-edge exception classification. Exact-output measurement
    uses the same typed Unix/Eio/TLS facts as ordinary provider requests. The
    exception is read as one from a connection that had opened;
    {!connection_failure} reads one from a connection that was being opened.
    [None] means the exception is not a known transport failure; in particular
    caller cancellation and reserved exceptions must still propagate. *)
val classify_network_exn : exn -> http_error option

(** [connection_failure exn bt] is what a connection function returns for
    [exn], raised while it was opening a connection (RFC #52028 §2.3). An
    exception that {!classify_network_exn} reads as a {!NetworkError} becomes
    a {!Connect_failed} of the same [kind], except that [EADDRNOTAVAIL] is
    [Local_resource_exhaustion] here; a [Failure] becomes a
    [Connect_failed] of kind [Unknown]. A reserved exception, a deadline and
    an unclassified exception are raised again with [bt]. Every connection
    function calls this one, so the provider transport and the exact-output
    measurement transport read the same exception the same way. *)
val connection_failure : exn -> Printexc.raw_backtrace -> ('a, http_error) result

(** [true] for {!Connect_failed}. A receipt that carries it after dispatch
    began cannot happen: only a connection function builds it. *)
val is_connect_failed : http_error -> bool

(** Diagnostic rendering only. Consumers must branch on [provider_failure_kind]
    directly and never parse this string. *)
val provider_failure_kind_to_string : provider_failure_kind -> string

val provider_failure_to_string : kind:provider_failure_kind -> message:string -> string

(** Construct the canonical fail-closed transport error for a provider response
    with no thinking, text, or tool calls. Sync and streaming completion paths
    must use this helper so the typed stop reason and diagnostic stay aligned. *)
val empty_completion_error : stop_reason:Types.stop_reason -> http_error

val stream_production_to_label : stream_production -> string

val stream_idle_state_to_label : stream_idle_state -> string

val timeout_phase_to_label : timeout_phase -> string

(** Strict inverse of {!timeout_phase_to_label}. *)
val timeout_phase_of_label : string -> timeout_phase option

type connection_phase =
  | Opening
  | Opened

val classify_unix_error : phase:connection_phase -> Unix.error -> network_error_kind

val classify_eio_backend_error : phase:connection_phase -> Eio.Exn.Backend.t -> network_error_kind option

val https_init_error_network_kind : Api_common.https_init_error -> network_error_kind

exception Response_head_too_large of { limit_bytes : int }

exception Too_many_interim_responses of { limit : int }

val catch_network : (unit -> ('a, http_error) result) -> ('a, http_error) result
