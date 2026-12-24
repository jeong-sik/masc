(** What goes wrong with a connection, a device or a program, as text. *)

val said : exn -> string

val attempt : (unit -> 'a) -> ('a, string) result
(** Every exception but the one that cancels a fiber is an [Error]. *)

val or_fail : ('a, string) result -> 'a
(** An [Error] raises [Failure]. *)
