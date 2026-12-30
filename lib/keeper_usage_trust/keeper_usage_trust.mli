(** Shared trust classification for LLM usage telemetry. *)

type t =
  | Usage_missing
  | Usage_trusted
  | Usage_untrusted of string list

val reported_usage : Agent_core.Types.api_response -> Agent_core.Types.api_usage option
(** An input/output pair from a single response. An explicit decoder
    capture takes precedence over the zero-filled compatibility record.
    A typed transport may supply both counters directly. *)

val of_usage : Agent_core.Types.api_usage option -> t
(** Classify the presence and validity of this report, including zero. *)

val classify :
  usage_reported:bool ->
  usage:Agent_core.Types.api_usage ->
  t

val to_string : t -> string

val reasons : t -> string list

val warns_operator : t -> bool
(** [true] when a reported counter violates its objective non-negative
    invariant. Missing or zero-valued reports remain ordinary observations. *)

val json_fields : t -> (string * Yojson.Safe.t) list
