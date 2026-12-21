(** The correctly rounded weighted mean of two sorted measurements.
    Requires finite [0 <= a <= b] and [0 < weight < Tool_rank_laws.scale].
    A weight of one gives [b] one hundredth of the total influence. *)
val interpolate : float -> float -> int -> float
