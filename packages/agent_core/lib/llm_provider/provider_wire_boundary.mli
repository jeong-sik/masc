(** Quarantine boundary for raw external provider JSON, wire, and token extraction.

    All untrusted JSON envelope traversal, nested [metadata.raw] decoding,
    protobuf [RetryInfo] duration parsing, balanced embedded JSON scanning, and
    ASCII-boundary wire tokenization live here so {!Retry} operates purely on
    structured {!error_signals} and declarative {!Vendor_error_catalog} tables. *)

(** Structured machine-readable classification extracted strictly from provider
    JSON error fields ([error.code], [error.error_code], [error.type],
    [error.error_type], [error.status], [error.metadata.error_type],
    [error.details[].reason], [error.details.error_code], and nested JSON
    [error.metadata.raw]), never from free-form prose messages. [codes] holds
    [error.details.error_code] when [error.details] is one object.
    [quota_resets_at] is the moment, in Unix seconds, at which a spent quota
    comes back, from an object that states both the limit and its reset
    (Muse ACP's [error.quota]). *)
type error_signals =
  { codes : string list
  ; types : string list
  ; statuses : string list
  ; detail_reasons : string list
  ; messages : string list
  ; n_ctx : int option
  ; quota_resets_at : float option
  }

val empty_signals : error_signals
val merge_signals : error_signals -> error_signals -> error_signals
val message_of_signals : ?fallback_message:string -> error_signals -> string

(** Extract a human-readable error message from a provider error body.
    Error prose remains diagnostic data only and is never classified. *)
val extract_error_message : string -> string

(** Validate a retry delay in seconds: returns [Some seconds] iff [seconds] is
    finite and non-negative, rejecting [NaN], [+/-infinity], and negatives. *)
val usable_retry_after : float -> float option

(** Strict protobuf Duration parser for ["<digits>[.<digits>]s"] (e.g. ["39s"],
    ["39.5s"]). Rejects signs, unit-less numbers, non-numeric suffixes, and
    non-finite values. *)
val parse_protobuf_duration_seconds : string -> float option

(** Extract a validated, finite, non-negative retry delay in seconds from a
    JSON provider error payload. Precedence within each object (nested [error],
    outer object, then [metadata.raw] up to depth 2):
    1. numeric [retry_after],
    2. numeric [retryAfter],
    3. Google [details[]] entry with [@type] equal to
       ["type.googleapis.com/google.rpc.RetryInfo"] or ["google.rpc.RetryInfo"]
       and strict protobuf duration [retryDelay]. *)
val retry_after_of_json : Yojson.Safe.t -> float option

(** Prefer a positive body delay, then a positive [Retry-After] header.
    Keep zero if neither states a positive delay. Both hints must be finite
    and non-negative to count. *)
val resolve_retry_after : body:string -> header:float option -> float option

(** Extract an explicit HTTP refusal status code ([400..599]) from structured
    JSON fields ([http_status], [httpStatus], [status_code], [statusCode],
    integer [status], or integer [code] inside [400..599], recursing into
    [error] and [metadata.raw] up to depth 2). *)
val http_status_of_json : Yojson.Safe.t -> int option

(** Extract machine-readable {!error_signals} directly from an already-parsed
    JSON provider error object (supporting nested [error.metadata.raw] JSON up
    to depth 2). *)
val signals_of_json : Yojson.Safe.t -> error_signals

(** Extract HTTP-scoped {!error_signals} from a raw HTTP response body. Reads
    the [error] object, or the top-level object when there is none: its [code],
    [details], [type], [metadata.error_type], [status], [message] and [n_ctx],
    recursing into [metadata.raw] up to depth 2. It does not read
    [error_code], [error_type], [kind] or [quota] and does not merge the outer
    object, unlike {!signals_of_json}. *)
val http_signals_of_body : string -> error_signals

(** Tokenize up to 16 KiB of ASCII identifier runs ([a-zA-Z0-9_]) returning
    [(start_offset, end_offset, token)] tuples. A token truncated at the 16 KiB
    byte boundary is dropped so partial prefixes are never synthesized. *)
val extract_ascii_tokens : string -> (int * int * string) list

(** Scan pre-extracted {!extract_ascii_tokens} for an explicit ASCII-boundary
    [HTTP[/ver] <status>] refusal code ([401], [402], [403], [413], [429], or
    [500..599]). *)
val explicit_http_refusal_status_in_tokens
  :  string
  -> (int * int * string) list
  -> int option

(** Extract an explicit ASCII-boundary [HTTP[/ver] <status>] refusal status
    code from plain text. *)
val http_status_of_machine_tokens : string -> int option

(** Build {!error_signals} strictly from exact ASCII-boundary machine wire
    tokens and exact [key=VALUE] account quota wire reasons declared in
    {!Vendor_error_catalog}. *)
val signals_of_machine_tokens
  :  ?catalog:Vendor_error_catalog.t
  -> string
  -> (int * int * string) list
  -> error_signals

(** Scan bounded embedded JSON object/array envelopes inside [text] (up to
    64 KiB and 8 '{'-anchored balanced object attempts), invoking [classify]
    with [~fallback_message] on each parsed JSON object or array and returning
    the first [Some] match. When the entire trimmed string is already valid
    JSON, only that top-level JSON value is classified so quoted JSON inside
    prose fields is never re-scanned. *)
val classify_embedded_json_with
  :  classify:(fallback_message:string -> Yojson.Safe.t -> 'a option)
  -> string
  -> 'a option

(** Extract all bounded top-level or embedded balanced JSON object/array slices
    discovered by {!classify_embedded_json_with} in scan order. *)
val scan_embedded_json_slices : string -> Yojson.Safe.t list
