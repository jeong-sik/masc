(** Directory bindings for native verification sources. *)
type t

val observe : string -> t
(** Observe the named entry, including a symlink's spelling. *)

val changed : (string * t) list -> bool

val protect : add:(guards:(string * t) list -> string -> unit) -> string -> unit
(** Track every ancestor and link destination of the given launch path.
    Use only above a no-follow boundary. Missing components retain their
    nearest directory guard. Filesystem errors propagate to the worker. *)
