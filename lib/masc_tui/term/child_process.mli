(** POSIX child-process cleanup helpers shared across clipboard, diagram
    rendering, and desktop handoff runners. *)

val safe_close_fd : Unix.file_descr -> unit
(** Close [fd], ignoring [Unix.Unix_error] (e.g. already closed). *)

val kill_and_reap : int -> unit
(** Send [SIGKILL] to [pid] (ignoring [Unix.Unix_error]) and reap it with an
    [EINTR]-safe [Unix.waitpid] loop. *)
