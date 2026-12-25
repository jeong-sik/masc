(** The consumers that keep tool request originals under
    [tool-request-owners], told apart by the scope their records are stored
    under.

    The deploy preflight decides per consumer and matches this type without a
    wildcard, so a consumer that is added here has to be answered there before
    the tree compiles.

    [Lane_addon_tool_request_owner.retain] takes its scope as a string, so
    nothing ties a consumer to this type when it starts keeping originals. The
    next preflight refuses the records of one that is missing here. *)

(** Each consumer keeps every original under one scope. *)
type t =
  | Completion_review
  | Goal_proof_review
  | Candle_appraisal
  | Media_reading
[@@deriving enumerate]

val scope : t -> string
(** The scope the consumer's own module retains its originals under. *)

val of_scope : string -> t option
(** The consumer whose originals are stored under the scope, or [None] when no
    consumer of this build keeps originals there. *)
