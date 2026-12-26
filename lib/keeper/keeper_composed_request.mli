(** The request a candidate composed last in one walk attempt, counted as the
    carried range line counts it: the [measure_message_bytes] sum of the
    carried messages, system prompt and tools left out (RFC-0521 §4.3). An
    official client sends its own request and a candidate refused before its
    projection ran composed none: both are [Not_composed]. *)
type t =
  | Composed of { transmitted_bytes : int }
  | Scope_probe_only
      (** Only the scope check reached the provider. No native turn began. *)
  | Not_composed

(** The bytes, or ["not_composed"]. *)
val to_string : t -> string
