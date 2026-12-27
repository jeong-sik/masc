(** A day of the calendar. *)

type t

val at : Iana_zone.t -> int -> (t, string) result
(** The local date at an instant. [Error] after the year 9999. *)

val of_day : int -> (t, string) result
(** Local day number, as for {!day}. *)

val start_of_month : t -> int -> (t, string) result
(** The first day of the month at this offset from the given date. *)

val stamp : Iana_zone.t -> float -> (string, string) result
(** The station's ISO date and time with seconds, optional microseconds
    and the UTC offset in force at this instant. *)

val of_string : string -> (t, string) result
(** [2026-12-25] and no other way to write it. *)

val to_string : t -> string

val minute : Iana_zone.t -> int -> (string, string) result
(** The local date and time of this UTC second, to the minute, with its
    offset. Two occurrences of the same local hour have distinct labels. *)

val month_to_string : int -> int -> string
(** [2026-12] of a year and a month. *)

val day : t -> int
(** Days since 1970-01-01, as {!Iana_zone.local_day} counts them. *)

val year : t -> int
val month : t -> int
val day_of_month : t -> int
val compare : t -> t -> int
