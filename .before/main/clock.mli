(** Time, which the tests let pass as they like. All of it is in seconds. *)

type t = { now : unit -> float; sleep : float -> unit }

val find : t -> every:float -> most:float -> (unit -> 'a option) -> 'a option
(** Looks again and again until there is something, or [most] seconds are over. *)

val until : t -> every:float -> most:float -> (unit -> bool) -> bool
(** The same for something that only has to hold. False when it never did. *)
