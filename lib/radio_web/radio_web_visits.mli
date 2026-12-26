(** How often one listener may ask for the same thing. *)

type t

val create : unit -> t

val seconds : _ Eio.Time.Mono.t -> float
(** The clock for {!allows}, which nobody sets back. *)

val allows : t -> most:int -> string -> now:float -> bool
(** Whether this one may ask now, having asked at most [most] times in the last
    minute. A visit that was refused does not count. Beyond 4,096 names the one
    not heard for the longest time is forgotten. *)
