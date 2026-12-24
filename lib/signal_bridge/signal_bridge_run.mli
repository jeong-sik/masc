(** All routes of one bridge at once. *)

val run : Eio_unix.Stdenv.base -> Signal_bridge_config.route list -> (unit, string) result
(** Until a route fails: it stops the others, and says which one and why. Only
    a route on the standard input can end without failing. *)
