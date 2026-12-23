val run : string -> unit
(** Fsyncs a directory, so that the names created, renamed or removed in it
    survive a crash. Blocks, and raises [Unix.Unix_error] when the directory
    cannot be opened or synced: call it from a system-thread boundary. *)
