(** The half hours a day is counted in, so that what is counted in two places
    can be drawn over one time axis. *)

val seconds : int
(** 1800: half an hour. *)

val per_day : int
(** Number of buckets in the aligned day. *)

val start_of : float -> int
(** The start of the slot that holds a Unix time: a multiple of {!seconds}. *)

val first_of_day : now:float -> int
(** The start of the first of the 48 slots that end with the one [now] is
    in. *)
