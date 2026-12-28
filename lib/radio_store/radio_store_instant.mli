(** The laws compare whole numbers, and the records hold seconds as floats. *)

val rounded : float -> int
(** Nearest whole number, with ties going to the even one. *)

val parts : float -> int
(** From 2004 on every instant that a float can hold is a whole number of these
    parts of a second, so nothing is rounded. Seconds of 2{^40} and more, from
    the year 36812 on, do not fit into an [int]. *)

val instant : int -> float
(** The instant that {!parts} counted. *)

val second : float -> int
(** The whole second that an instant is in. A shift starts and ends on one, so
    it has started, or is over, at the instant exactly when it is at this
    second. *)

val scale : int
(** Parts in a second. *)

val exact : string -> float -> (int, string) result
(** Convert a clock instant, refusing overflow and unrepresentable instants. *)

val duration : string -> float -> (int, string) result
(** Convert a positive duration to the smallest number of parts that covers
    it. Against a deadline counted in parts this preserves the comparison. *)

val advance : int -> int -> (int, string) result
(** Add two nonnegative clock counts, refusing overflow. *)
