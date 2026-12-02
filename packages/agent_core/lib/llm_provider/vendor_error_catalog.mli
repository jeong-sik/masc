(** Declarative external vendor API error wire-signal catalog.

    Loads and validates the compile-time embedded [packages/agent_core/vendor_errors.toml]
    into immutable lookup tables shared by {!Retry}, {!Provider_wire_boundary},
    {!Backend_glm}, and {!Gemini_context_cache}. No runtime filesystem or Eio
    I/O is performed. *)

type t

(** Semantic error class for Z.AI / ZhipuAI GLM documented numeric codes. *)
type glm_code_class =
  | Glm_auth_error
  | Glm_rate_limited
  | Glm_quota_exceeded
  | Glm_server_error
  | Glm_invalid_request
  | Glm_context_overflow

(** Parse and validate a declarative [vendor_errors.toml] document into an
    immutable lookup catalog.

    Fails closed with [Error detail] on TOML syntax errors, missing or unknown
    sections/keys, empty arrays, blank/untrimmed or duplicate items, malformed
    [key=VALUE] reason entries, unbacked machine wire tokens, overlapping GLM
    code classes, or conflicting overlaps across semantic error classes. *)
val parse_toml : string -> (t, string) result

(** Raw compile-time embedded contents of [packages/agent_core/vendor_errors.toml]. *)
val embedded_toml : string

(** Immutable default catalog parsed once from {!embedded_toml}. *)
val default : t

(** {1 Strict HTTP 400/403/422/429 wire predicates}

    Match exact case-sensitive vendor wire codes, types, and detail reasons for
    {!Retry.classify_structured_refusal} and {!Retry.classify_error}. *)

val is_http_context_overflow_code : ?catalog:t -> string -> bool
val is_http_context_overflow_type : ?catalog:t -> string -> bool
val is_http_context_overflow_reason : ?catalog:t -> string -> bool
val is_http_quota_code : ?catalog:t -> string -> bool
val is_http_quota_type : ?catalog:t -> string -> bool
val is_http_quota_reason : ?catalog:t -> string -> bool

(** {1 Status-optional structured JSON / ACP / CLI predicates}

    Trim input and apply ASCII case-folding (lowercase for codes/types/tokens,
    uppercase for detail reasons). *)

val is_structured_context_overflow_code : ?catalog:t -> string -> bool
val is_structured_context_overflow_type : ?catalog:t -> string -> bool
val is_structured_context_overflow_reason : ?catalog:t -> string -> bool
val is_structured_quota_code : ?catalog:t -> string -> bool
val is_structured_quota_type : ?catalog:t -> string -> bool
val is_structured_quota_reason : ?catalog:t -> string -> bool
val is_structured_rate_limit_token : ?catalog:t -> string -> bool
val is_structured_auth_token : ?catalog:t -> string -> bool
val is_structured_authorization_token : ?catalog:t -> string -> bool
val is_structured_unavailable_token : ?catalog:t -> string -> bool

(** {1 Exact ASCII-boundary machine wire tokens & key=VALUE reasons} *)

(** [true] when [token] matches an exact case-sensitive wire identifier declared
    in any section's [machine_wire_tokens] table. *)
val is_exact_machine_wire_token : ?catalog:t -> string -> bool

(** [is_account_quota_key_value_reason ?catalog key value] is [true] when
    [(String.lowercase_ascii key, value)] matches an exact [key=VALUE] account
    quota wire reason (such as [reason=QUOTA_EXHAUSTED]). *)
val is_account_quota_key_value_reason : ?catalog:t -> string -> string -> bool

(** {1 Provider-scoped vendor tables} *)

(** Classify a documented Z.AI / GLM numeric error code string. Returns [None]
    for undocumented codes. *)
val classify_glm_code : ?catalog:t -> string -> glm_code_class option

(** Lowercase markers identifying Gemini / Vertex [cachedContent] invalidation
    errors on HTTP 400/403 responses. *)
val gemini_cached_content_markers : ?catalog:t -> unit -> string list
