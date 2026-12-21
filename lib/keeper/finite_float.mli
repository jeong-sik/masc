(** A float that is neither infinite nor NaN. A time read from a clock, a
    store or a provider passes {!of_float} once; a ratio of two counts is
    built by {!ratio}. A writer of one never sends [Infinity] or [NaN]. *)
type t = private float

val of_float : float -> t option
(** [None] for an infinite or NaN value. *)

val ratio : numerator:int -> denominator:int -> t option
(** [numerator / denominator]; [None] when [denominator] is not positive. *)
