(** The laws compare whole numbers, and the records hold seconds as floats. *)

val parts : float -> int
(** Since 2004 every instant that a float can hold is a whole number of these
    parts of a second, so nothing is rounded. *)

val second : float -> int
(** The whole second that an instant is in. A shift starts and ends on one, so
    it has started, or is over, at the instant exactly when it is at this
    second. *)
