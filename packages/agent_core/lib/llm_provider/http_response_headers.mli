(** What a provider's response headers say: when to retry, the content type, the rate limits, and a redacted fingerprint of them all. *)

(** Proactive rate-limit response headers captured from provider responses
    (Anthropic [anthropic-ratelimit-*] headers: requests, input tokens, output
    tokens, and combined tokens limit / remaining / reset timestamp).
    Ref: https://platform.claude.com/docs/en/api/rate-limits *)
type rate_limit_headers =
  { requests_limit : int option
  ; requests_remaining : int option
  ; requests_reset : string option
  ; input_tokens_limit : int option
  ; input_tokens_remaining : int option
  ; input_tokens_reset : string option
  ; output_tokens_limit : int option
  ; output_tokens_remaining : int option
  ; output_tokens_reset : string option
  ; tokens_limit : int option
  ; tokens_remaining : int option
  ; tokens_reset : string option
  }

(** Parse [anthropic-ratelimit-*] headers case-insensitively from an HTTP
    response header map. Returns [None] when none of those headers are present
    (or all present values are invalid/blank). Negative or non-integer numeric
    values are ignored ([None]). *)
val rate_limit_headers_of_response_headers : Http.Header.t -> rate_limit_headers option

type response_header_evidence

(** Stable fingerprint of canonical, redacted response-header evidence. Header
    names, values, and provider-specific semantics are deliberately opaque. *)
val response_header_evidence_fingerprint : response_header_evidence -> string

(** The seconds to wait from now, by {!Http_retry_after}. *)
val retry_after_header_of_response_headers : Http.Header.t -> float option

val content_type_of_response_headers : Http.Header.t -> string option

val capture_response_header_evidence : Http.Header.t -> response_header_evidence * float option
