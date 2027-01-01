(** Read one installation request from stdin and write its plan to stdout.
    All documents are supplied by value. No live files, credentials or
    station records are opened and no signal is sent. *)

val main : unit -> int
