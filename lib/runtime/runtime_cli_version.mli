(** The version an official CLI prints, as three numbers. *)

type t = int * int * int
(** Major, minor and patch. *)

val of_string : string -> t option
(** [MAJOR.MINOR.PATCH], all three decimal digits; anything else is [None]. *)

val to_string : t -> string
val compare : t -> t -> int
