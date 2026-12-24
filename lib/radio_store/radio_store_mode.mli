(** Whether the station plays. *)

type t = Live | Rehearsal | Off

val to_string : t -> string
val of_string : string -> t option

val read : Radio_store_database.t -> (t, string) result
(** A station that nobody has set plays. *)

val on_air : Radio_store_database.t -> (bool, string) result
