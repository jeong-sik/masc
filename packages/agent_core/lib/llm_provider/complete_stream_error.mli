(** The event that tells a stream's consumer of this failure. *)
val event_of_failure : Types.stream_error -> Types.sse_event

(** Terminal telemetry label for a stream that ended with this failure, given
    the [http_error] the stream returns for it. A provider's error envelope and
    a capability AGENT_CORE does not project are not wire failures: the response
    was structurally valid. A provider condition declared inside the stream (429
    or 5xx) is returned as [HttpError] by {!http_error_of_stream_error} and is
    labelled with that status, e.g. ["sse_stream_error: HTTP 502"]. *)
val terminal_label
  :  wire_format:Http_error.provider_wire_format
  -> Types.stream_error
  -> Http_error.http_error
  -> string

(** Terminal telemetry label for a wire-contract failure in the given format.
    Derived from the same format value as the returned typed error, so the
    published summary cannot name a different wire format than the failure. *)
val wire_error_terminal_label : Http_error.provider_wire_format -> string

(** One payload unit (a joined SSE event, or a single line) exceeded the byte
    limit the reader was armed with. *)
val http_error_of_oversized_payload
  :  wire_format:Http_error.provider_wire_format
  -> actual_bytes:int option
  -> limit_bytes:int
  -> Http_error.http_error

(** A full refused frame for the optional diagnostic sink. [raw] is kept
    intact here; the sink redacts it before writing and records whether its
    bytes changed. This value does not read the environment or write a file. *)
type refused_frame = Complete_stream_diagnostic.refused_frame =
  { wire_format : Http_error.provider_wire_format
  ; reason : string
  ; raw : string
  }

type projection =
  { error : Http_error.http_error
  ; diagnostic : refused_frame option
      (** [None] unless the stream failure is a malformed SSE/NDJSON frame. *)
  }

(** Pure projection of a stream failure and its optional diagnostic intent.
    The streaming finalizer owns executing the diagnostic after its failure
    event and before its terminal summary. *)
val project_stream_error
  :  ?wire_format:Http_error.provider_wire_format
  -> Types.stream_error
  -> projection

(** Pure error-only projection. A provider envelope that
    declares a provider condition ([Types.provider_status]: 429 or 5xx) is
    [HttpError] with that status and only the error object as its body, so it
    is classified as the same status line before the stream would be; any other
    envelope is [ProviderFailure Provider_reported_error]. *)
val http_error_of_stream_error
  :  ?wire_format:Http_error.provider_wire_format
  -> Types.stream_error
  -> Http_error.http_error
