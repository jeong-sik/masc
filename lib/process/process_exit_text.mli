(** Human-readable process endings and stable status labels.

    [Unix.process_status] and Eio's [`Signaled] carry OCaml's own signal
    numbers ([Sys.sigkill] is -7), which no operator can look up. This module
    names them. It depends on nothing else in this library, so every module
    here can use it, [Posix_spawn_detached] included. *)

val signal_name : int -> string
(** The name of a signal in OCaml's numbering, such as ["SIGTERM"] for
    [Sys.sigterm]. A signal the runtime does not name arrives as the host's
    positive number and reads ["signal N"]. *)

val of_status : Unix.process_status -> string
(** ["exited with status N"], ["was killed by SIGKILL"] or
    ["was stopped by SIGTSTP"]: the predicate of a sentence whose subject is
    the process. *)

val label : Unix.process_status -> string
(** Compact diagnostics stored by Gates, jobs, inspections and sandboxes.
    Preserve the numeric OCaml signal in [signal=N] and [stopped=N] for
    existing records. Use {!of_status} for an operator-facing sentence. *)

val short : Unix.process_status -> string
(** ["exit N"], ["signal N"] or ["stopped N"], the words a failure message
    puts before what the command wrote. [N] of a signal is OCaml's number. *)
