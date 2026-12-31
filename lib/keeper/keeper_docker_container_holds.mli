(** Which persistent Docker containers the runtimes of this process are using.

    A container's name says how it was made, so a changed setting gives the
    next turn another container. The one before it may go only when no runtime
    uses it any more: a turn, or a command that runs on after its turn. *)

type holder
(** One runtime's holds. *)

val holder : unit -> holder

val hold : holder -> string -> unit
(** The runtime uses the container of this name until {!release}. Holding a
    name twice is holding it once. Call it before the start of the container
    is asked for, so that a removal sees the hold or runs before the start. *)

val release : holder -> unit
(** Ends every hold of the runtime. *)

val is_held : string -> bool
