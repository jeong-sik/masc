(** Token counts reported by ACP hosts and their canonical spend accounting. *)

val nonneg : int -> int

type usage =
  { input_tokens : int
  ; output_tokens : int
  ; input_reported : bool
  ; output_reported : bool
      (** Primary count presence is independent of its numeric value. *)
  ; cached_read_tokens : int option
  ; cached_write_tokens : int option
      (** [None]: the client's frame did not carry the count, which is not a
          count of zero. *)
  ; thought_tokens : int
  ; total_tokens : int
  ; context_used : int option
  ; context_size : int option
  }

val empty_usage : usage

val at_completion : streamed:usage -> terminal:usage -> usage
(** Retain a positive stream sample if all terminal counters reset to zero.
    Without such a sample a reported zero is distinct from no report. *)

type normalized_usage =
  { input_tokens : int
  ; output_tokens : int
  ; cache_creation_input_tokens : int
  ; cache_read_input_tokens : int
  }

val normalize_usage : Runtime_acp_driver.driver -> usage -> normalized_usage
(** Convert wire {!usage} into canonical inclusive input/output token counts
    using the driver's declared {!Runtime_acp_driver.input_accounting} and {!Runtime_acp_driver.output_accounting},
    preventing double-counting of cached or thought tokens. *)

val valid_usage_counts : Runtime_acp_driver.usage_count_span -> int option -> int option -> bool

val stream_primary_count : span:Runtime_acp_driver.usage_count_span -> int option -> int option

val decode_payload :
  channel:Runtime_acp_driver.usage_channel -> span:Runtime_acp_driver.usage_count_span ->
  Yojson.Safe.t -> usage
