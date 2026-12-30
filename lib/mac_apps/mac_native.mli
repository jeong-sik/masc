(** macOS itself. {!start} answers false on another system, and there nothing
    else may be called.

    Each of these waits for macOS or for the app it asks, up to some seconds,
    and lets other OCaml threads run in the meantime. *)

include Mac_port.S

val asks_for_the_keyboard : string
(** {!keyboard} starts this program again with this one argument. *)

val tell_the_keyboard : unit -> unit
(** What the program does then. *)
